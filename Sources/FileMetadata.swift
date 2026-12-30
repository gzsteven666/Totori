import Foundation
import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 只记录从文件读到的值；缺失字段保持 nil，不把读取失败显示成 0。
struct FileMetadataSnapshot: Sendable {
    let url: URL
    var formatName: String
    var byteCount: Int64?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var duration: Double?
    var pageCount: Int?
    var frameCount: Int?
    var isImage = false
    var isVideo = false
    var isAudio = false
    var isDirectory = false
    var isReadable = true
    /// ImageIO 的通道标记；nil 表示未读到，不能据此断言图片不透明。
    var hasAlpha: Bool? = nil

    var sizeText: String? {
        byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    var resolutionText: String? {
        guard let width = pixelWidth, let height = pixelHeight else { return nil }
        return "\(width) × \(height)"
    }

    var durationText: String? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        let seconds = Int(duration.rounded())
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        if duration < 1 { return String(format: "%.2f 秒", duration) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// 用于列表的一行简介。完整精确字节数可在详情或帮助文本中展示。
    var summary: String {
        var parts = [formatName]
        if let resolutionText { parts.append("\(resolutionText) 像素") }
        if let durationText { parts.append(durationText) }
        if let pageCount { parts.append("\(pageCount) 页") }
        if let frameCount, frameCount > 1 { parts.append("\(frameCount) 帧") }
        if let sizeText { parts.append(sizeText) }
        if !isReadable { parts.append("无法读取") }
        return parts.joined(separator: " · ")
    }

    var exactSizeText: String? {
        guard let byteCount, let sizeText else { return nil }
        return "\(sizeText)（\(byteCount.formatted()) 字节）"
    }
}

struct FileMetadataKey: Hashable, Sendable {
    let path: String
    let targetPath: String
    let inode: UInt64?
    let byteCount: Int64?
    let modified: Duration?
    private let device: dev_t?
    private let created: Duration?
    private let changed: Duration?
    let isDirectory: Bool
    let isReadable: Bool

    init(_ url: URL) {
        path = url.standardizedFileURL.path
        targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        // 一次 stat 同时读取文件身份和纳秒时间，覆盖原位等长改写后还原 mtime 的情况。
        var info = stat()
        let exists = stat(targetPath, &info) == 0
        func stamp(_ time: timespec) -> Duration? {
            exists ? .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec) : nil
        }
        device = exists ? info.st_dev : nil
        inode = exists ? info.st_ino : nil
        isDirectory = exists && (info.st_mode & S_IFMT) == S_IFDIR
        byteCount = exists && !isDirectory ? info.st_size : nil
        modified = stamp(info.st_mtimespec)
        created = stamp(info.st_birthtimespec)
        changed = stamp(info.st_ctimespec)
        isReadable = exists && FileManager.default.isReadableFile(atPath: path)
    }
}

/// 同一版本的并发请求共用一次读取。最后一个等待者离开才取消底层任务。
actor FilePreviewCache<Value: Sendable> {
    private let limit: Int
    private var cache: [FileMetadataKey: Value] = [:]
    private var order: [FileMetadataKey] = []
    private var pending: [FileMetadataKey: (task: Task<Value?, Never>, readers: Set<UUID>)] = [:]

    init(limit: Int) { self.limit = limit }

    func load(_ key: FileMetadataKey, read: @escaping @Sendable () async -> Value?) async -> Value? {
        guard !Task.isCancelled else { return nil }
        if let hit = cache[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        let reader = UUID()
        let task = pending[key]?.task ?? Task.detached(priority: .utility, operation: read)
        pending[key, default: (task, [])].readers.insert(reader)
        let value = await withTaskCancellationHandler(operation: { await task.value }, onCancel: {
            Task { await self.cancel(reader, key) }
        })
        guard !Task.isCancelled else { return nil }
        if pending[key]?.task == task {
            pending[key] = nil
            if let value, key.isReadable, key == FileMetadataKey(URL(fileURLWithPath: key.path)) {
                cache[key] = value
                order.append(key)
                if order.count > limit { cache[order.removeFirst()] = nil }
            }
        }
        return value
    }

    private func cancel(_ reader: UUID, _ key: FileMetadataKey) {
        guard pending[key]?.readers.remove(reader) != nil, pending[key]?.readers.isEmpty == true else { return }
        pending.removeValue(forKey: key)?.task.cancel()
    }

    #if TOTORI_CHECKS
    func contains(_ key: FileMetadataKey) -> Bool { cache[key] != nil }
    #endif
}

enum FileMetadataReader {
    private static let audioExtensions = FormatCatalog.audioExts.union(["alac"])

    private static let cache = FilePreviewCache<FileMetadataSnapshot>(limit: 128)

    static func read(_ url: URL) async -> FileMetadataSnapshot {
        let source = url.standardizedFileURL
        let key = FileMetadataKey(source)
        if let value = await cache.load(key, read: { await inspect(source, key: key) }) {
            if Task.isCancelled || key == FileMetadataKey(source) { return value }
        }
        return await inspect(source, key: FileMetadataKey(source))
    }

    private static func inspect(_ url: URL, key: FileMetadataKey) async -> FileMetadataSnapshot {
        let ext = url.pathExtension.lowercased()
        var value = FileMetadataSnapshot(url: url, formatName: formatName(url),
                                         byteCount: key.byteCount, isDirectory: key.isDirectory,
                                         isReadable: key.isReadable)
        if key.isDirectory { value.formatName = "文件夹"; return value }
        guard key.isReadable, !Task.isCancelled else { return value }

        let type = UTType(filenameExtension: ext)
        if type?.conforms(to: .image) == true || FormatCatalog.kind(of: url) == .image {
            value.isImage = true
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            if let image = CGImageSourceCreateWithURL(url as CFURL, options) {
                let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, options) as? [CFString: Any]
                value.hasAlpha = (properties?[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue
                if let properties,
                   let width = positiveInt(properties[kCGImagePropertyPixelWidth]),
                   let height = positiveInt(properties[kCGImagePropertyPixelHeight]) {
                    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                    let rotates = (5...8).contains(orientation)
                    value.pixelWidth = rotates ? height : width
                    value.pixelHeight = rotates ? width : height
                }
                let count = CGImageSourceGetCount(image)
                if count > 1 { value.frameCount = count }
            }
        } else if ext == "pdf" {
            if let document = PDFDocument(url: url), document.pageCount > 0 {
                value.pageCount = document.pageCount
            }
        } else if type?.conforms(to: .movie) == true || type?.conforms(to: .audio) == true ||
                    FormatCatalog.kind(of: url) == .media {
            let audioOnly = type?.conforms(to: .audio) == true || audioExtensions.contains(ext)
            let asset = AVURLAsset(url: url)
            let nativeDuration = try? await asset.load(.duration).seconds
            value.duration = validDuration(nativeDuration)
            guard !Task.isCancelled else { return value }
            if !audioOnly, let track = try? await asset.loadTracks(withMediaType: .video).first {
                value.isVideo = true
                if let size = try? await track.load(.naturalSize),
                   let transform = try? await track.load(.preferredTransform) {
                    let rect = CGRect(origin: .zero, size: size).applying(transform)
                    if rect.width.isFinite, rect.height.isFinite, abs(rect.width) > 0, abs(rect.height) > 0 {
                        value.pixelWidth = Int(abs(rect.width).rounded())
                        value.pixelHeight = Int(abs(rect.height).rounded())
                    }
                }
            }
            if !value.isVideo { value.isAudio = (try? await asset.loadTracks(withMediaType: .audio).isEmpty) == false }
            guard !Task.isCancelled else { return value }
            if value.duration == nil || (!value.isVideo && !value.isAudio) || (value.isVideo && value.pixelWidth == nil) {
                applyProbe(url, to: &value, audioOnly: audioOnly)
            }
        }
        return value
    }

    private static func positiveInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, number.intValue > 0 else { return nil }
        return number.intValue
    }

    private static func validDuration(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value < Double(Int.max / 2) else { return nil }
        return value
    }

    private static func formatName(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "JPEG"
        case "tif", "tiff": return "TIFF"
        case "webp": return "WebP"
        case "aif", "aiff": return "AIFF"
        case "": return "文件"
        default: return url.pathExtension.uppercased()
        }
    }

    /// 仅询问容器/流头信息，不读取所有帧、不解压内容。
    private static func applyProbe(_ url: URL, to value: inout FileMetadataSnapshot, audioOnly: Bool) {
        guard !Task.isCancelled, let probe = try? Engine.probeMedia(url, timeout: 5) else { return }
        if value.duration == nil { value.duration = validDuration(probe.duration) ?? probe.streamDuration }
        if !audioOnly, probe.videoCodec != nil {
            value.isVideo = true
            value.isAudio = false
            if value.pixelWidth == nil, let width = positiveInt(probe.width), let height = positiveInt(probe.height) {
                let rotation = probe.rotation
                let angle = rotation.isFinite ? rotation.truncatingRemainder(dividingBy: 360) * .pi / 180 : 0
                value.pixelWidth = Int((abs(Double(width) * cos(angle)) + abs(Double(height) * sin(angle))).rounded())
                value.pixelHeight = Int((abs(Double(width) * sin(angle)) + abs(Double(height) * cos(angle))).rounded())
            }
        } else if !probe.audio.isEmpty {
            value.isAudio = true
        }
    }
}
