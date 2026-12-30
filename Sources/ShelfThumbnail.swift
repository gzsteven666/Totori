import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// 浮窗缩略图：后台生成、内存有界、按文件版本校验，
/// 绘制阶段只读缓存，不解码、不跑 ffprobe、不写磁盘。
private actor RenderGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if active < limit { active += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()          // 直接把名额转交，active 不变
        } else {
            active -= 1
        }
    }
}

struct ShelfThumbnailStore: Sendable {
    static let shared = ShelfThumbnailStore()
    private let cache = FilePreviewCache<CGImage>(limit: 96)
    private let gate = RenderGate(limit: 3)

    /// 浮窗和主列表使用同一尺寸，采用结果前由调用者核对文件版本。
    func load(_ url: URL) async -> (stamp: FileMetadataKey, image: CGImage?)? {
        let key = FileMetadataKey(url)
        let image = await cache.load(key) {
            await gate.acquire()
            let value = await Self.render(url, maxPixel: 220)
            await gate.release()
            return value
        }
        return Task.isCancelled ? nil : (key, image)
    }

    #if TOTORI_CHECKS
    func cached(_ url: URL) async -> Bool { await cache.contains(FileMetadataKey(url)) }
    #endif

    private static func render(_ url: URL, maxPixel: CGFloat) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if isVideo(url) { return await videoFrame(url, maxPixel: maxPixel) }
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }
        guard !Task.isCancelled else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel),
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    static func isVideo(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    private static func videoFrame(_ url: URL, maxPixel: CGFloat) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let request = VideoThumbnailRequest(generator)
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                request.start { image in continuation.resume(returning: image) }
            }
        }, onCancel: { request.cancel() })
    }
}

/// 注册取帧与取消串行化，避免取消先于异步取帧注册而失效。
private final class VideoThumbnailRequest: @unchecked Sendable {
    private let lock = NSLock()
    private let generator: AVAssetImageGenerator
    private var cancelled = false

    init(_ generator: AVAssetImageGenerator) { self.generator = generator }

    func start(_ completion: @escaping (CGImage?) -> Void) {
        lock.lock()
        guard !cancelled else { lock.unlock(); completion(nil); return }
        generator.generateCGImageAsynchronously(for: .zero) { image, _, _ in completion(image) }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        generator.cancelAllCGImageGeneration()
        lock.unlock()
    }
}
