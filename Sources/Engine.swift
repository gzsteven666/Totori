import Foundation
import ImageIO
import Darwin
import os

// MARK: - 转换引擎

/// 一次文件写入的输入、临时目的地与编码设置。发布前不会写进最终路径。
struct Engine {
    let source, destination: URL
    let format: OutputFormat
    let options: CompressionOptions
    let progress: (Double) -> Void
    var ext: String { format.outputExtension }


    /// 与目标同卷，作用域结束时一并回收编码器可能产生的附属文件。
    final class Workspace {
        let directory: URL
        let root: URL
        /// 同一批连续同名输出复用编号。目录变化或不可读时从头找，最终由独占移动裁决。
        fileprivate let hint = OSAllocatedUnfairLock(initialState: (name: String, next: Int, stamp: FileMetadataKey)?.none)
        init(_ directory: URL) throws {
            self.directory = directory
            root = directory.appendingPathComponent(".totori-output-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func finish(_ result: URL, named name: String? = nil, companions: [String] = []) throws -> URL {
            try ConversionCancellation.current?.check()
            let preferred = directory.appendingPathComponent(name ?? result.lastPathComponent,
                                                             isDirectory: result.hasDirectoryPath)
            return try Engine.publish(result, as: preferred, workspace: self, companions: companions)
        }
    }

    /// 编辑和文件工具与批量转换一样，在输出通过校验后才分配名字。
    static func export(_ source: URL, suffix: String, ext: String? = nil, companions: [String] = [],
                       write: (URL) throws -> Void) throws -> URL {
        let workspace = try Workspace(source.deletingLastPathComponent())
        let ending = ext ?? source.pathExtension
        let name = source.deletingPathExtension().lastPathComponent + suffix + (ending.isEmpty ? "" : ".\(ending)")
        let pending = workspace.root.appendingPathComponent(name)
        try write(pending)
        return try workspace.finish(pending, companions: companions)
    }

    private static let fallbackLock = NSLock()

    /// fileExists 会跟随链接，断开的链接仍然占名。
    private static func entry(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    static func byteCount(_ url: URL) -> Int64? { entry(url)?.st_size }

    private static func occupied(_ url: URL) -> Bool { byteCount(url) != nil }

    static func available(_ preferred: URL) -> URL {
        occupied(preferred) ? numbered(preferred, folder: false) { !occupied($0) } : preferred
    }

    private static func numbered(_ preferred: URL, folder: Bool, workspace: Workspace? = nil,
                                 accept: (URL) throws -> Bool) rethrows -> URL {
        let base = (folder ? preferred : preferred.deletingPathExtension()).lastPathComponent
        let ext = folder || preferred.pathExtension.isEmpty ? "" : "." + preferred.pathExtension
        let directory = preferred.deletingLastPathComponent()
        let name = preferred.lastPathComponent
        var index = 2
        if let hint = workspace?.hint.withLock({ $0 }), hint.name == name,
           hint.stamp.modified != nil, hint.stamp == FileMetadataKey(directory) {
            index = hint.next
        }
        while true {
            let child = directory.appendingPathComponent("\(base) \(index)\(ext)", isDirectory: folder)
            if try accept(child) {
                workspace?.hint.withLock { [index] in $0 = (name, index + 1, FileMetadataKey(directory)) }
                return child
            }
            index += 1
        }
    }

    /// 暂存目录在目标卷上。断链、目录和并发写入的同名文件都不能替换。
    private static func moveExclusive(_ pending: URL, to target: URL) throws -> Bool {
        if Darwin.renamex_np(pending.path, target.path, UInt32(RENAME_EXCL)) == 0 { return true }
        let code = errno
        switch code {
        case EEXIST, EISDIR, ENOTEMPTY: return false
        case ENOTDIR where occupied(target): return false
        case ENOTSUP, EOPNOTSUPP:
            return try fallbackLock.withLock {
                guard !occupied(target) else { return false }
                try FileManager.default.moveItem(at: pending, to: target)
                return true
            }
        default:
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: target.path])
        }
    }

    /// 附件与主文件共用一个编号。逐项独占移动，主文件最后出现，竞争失败时先还原本组。
    static func publish(_ pending: URL, as preferred: URL, workspace: Workspace? = nil,
                        companions: [String] = []) throws -> URL {
        func move(to target: URL) throws -> Bool {
            guard !companions.isEmpty else { return try moveExclusive(pending, to: target) }
            try ConversionCancellation.current?.check()
            guard !occupied(target) else { return false }
            let files = companions.map { (pending.deletingPathExtension().appendingPathExtension($0),
                                          target.deletingPathExtension().appendingPathExtension($0)) }
            guard !files.contains(where: { occupied($0.1) }) else { return false }
            var moved: [(URL, URL, stat)] = []
            do {
                for (source, dest) in files {
                    guard let key = entry(source) else { throw ConversionError.failed("暂存的字幕文件不存在") }
                    guard try moveExclusive(source, to: dest) else { break }
                    moved.append((source, dest, key))
                }
                if moved.count == files.count, try moveExclusive(pending, to: target) { return true }
            } catch {
                try restore()
                throw error
            }
            try restore()
            return false

            func restore() throws {
                for (source, dest, before) in moved.reversed() {
                    guard let current = entry(dest), current.st_dev == before.st_dev, current.st_ino == before.st_ino,
                          current.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                          current.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec, current.st_size == before.st_size,
                          try moveExclusive(dest, to: source) else {
                        throw ConversionError.failed("同名字幕已变化，无法撤回：\(dest.lastPathComponent)")
                    }
                }
            }
        }
        if try move(to: preferred) { return preferred }
        let folder = try pending.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        return try numbered(preferred, folder: folder, workspace: workspace, accept: move)
    }

    // MARK: 压缩包

    static func convertArchive(source: URL,
                                       destination: URL,
                                       progress: @escaping (Double) -> Void) throws {
        progress(0.05)
        guard let ditto = Shell.which("ditto") else {
            throw ConversionError.toolMissing("系统缺少 ditto")
        }
        let result = try Shell.run(ditto, ["-c", "-k", "--sequesterRsrc", "--keepParent",
                                           source.path, destination.path])
        guard result.status == 0 else {
            throw ConversionError.failed("打包失败：\(result.stderr.suffix(200))")
        }
        progress(1.0)
    }

    // MARK: 工具

    static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }
}

extension ConversionPlan {
    /// 在调用者已选定的队列执行。直接写入与批量写入共享同一组选项。
    func write(_ source: URL, cancellation: ConversionCancellation? = nil,
               progress: @escaping (Double) -> Void = { _ in }) throws -> URL {
        try runFile(source, cancellation: cancellation, progress: progress).output ?? source
    }

    func runFile(_ source: URL, cancellation: ConversionCancellation?, batch: BatchResources? = nil,
                 preparedImage: CGImageSource? = nil, progress: @escaping (Double) -> Void) throws -> ConversionResult {
        let cancellation = cancellation ?? ConversionCancellation.current
        try cancellation?.check()
        let before = batch != nil || compress ? Engine.byteCount(source) : nil
        if compress && before == nil { throw ConversionError.failed("读不到文件大小：" + source.lastPathComponent) }
        let directory = directory ?? source.deletingLastPathComponent()
        let detected = FormatCatalog.effectiveExtension(of: source)
        let kind = FormatCatalog.kind(of: source, ext: detected)
        let ext = format.outputExtension
        let base: String
        if kind == .archive {
            // 外层 ZIP 保留原扩展名，解压和重新打包则去掉整个压缩后缀。
            base = format.ext == "zip" ? source.lastPathComponent : Engine.archiveBaseName(source)
        } else {
            base = source.deletingPathExtension().lastPathComponent
        }
        let preparedDocument = batch?.documents?.take(source)
        let shared = kind == .image && batch?.images?.directory == directory ? batch?.images : nil
        let workspace = try shared ?? Engine.Workspace(directory)
        let staging = workspace.root
        let filename = ext.isEmpty ? base : "\(base).\(ext)"
        let pending = staging.appendingPathComponent(shared == nil ? filename : "\(UUID()).\(ext)", isDirectory: false)

        // 没有扩展名（或扩展名不认识）的文件按文件头识别过类型；LibreOffice 等引擎仍要靠扩展名判断，
        // 所以在暂存目录里放一个带正确扩展名的符号链接当输入。输出名仍沿用原文件名。
        var input = source
        if kind != .archive, kind != .unknown,
           source.pathExtension.lowercased() != detected {
            let link = staging.appendingPathComponent("input-\(UUID().uuidString).\(detected)")
            if (try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)) != nil {
                input = link
            }
        }

        return try ConversionCancellation.withCurrent(cancellation) {
            try cancellation?.check()
            // 逐页图片可能产出一个文件夹（多页时），发布时换成文件夹名
            var produced = pending
            var companions = [String]()
            // ImageIO/CoreImage 等同步系统调用只能在调用前后协作停止。
            // 子进程则继承本线程 token，取消时终止本次 Process。
            let job = Engine(source: input, destination: pending, format: format, options: options, progress: progress)
            switch kind {
            case .media,
                 .image where FormatCatalog.animatedOnlyImageExts.contains(ext):
                companions = try job.convertMedia(encoder: batch?.encoder)
            case .image where FormatCatalog.iconExts.contains(ext):
                try job.convertIcon()
            case .image:
                try job.convertImage(preparedImage, stripMetadata: stripMetadata)
            case .document where FormatCatalog.pageImageExts.contains(ext):
                let folderName = Engine.pageFolderName(for: source, ext: ext)
                if preparedDocument != nil { progress(0.6) }
                produced = try Engine.convertToPageImages(source: preparedDocument ?? input, ext: ext, file: pending,
                                                   folder: staging.appendingPathComponent(folderName, isDirectory: true),
                                                   pageBaseName: source.deletingPathExtension().lastPathComponent,
                                                   layout: options.spreadsheetPDFLayout) { value in
                    progress(preparedDocument == nil ? value : 0.6 + 0.4 * value)
                }
            case .document where detected == "pdf" && ext == "txt":
                progress(0.05)
                try Engine.extractPDFText(source: input, destination: pending)
                progress(1)
            case .document:
                if let preparedDocument {
                    try FileManager.default.copyItem(at: preparedDocument, to: pending)
                    progress(1)
                } else {
                    try Engine.convertDocument(source: input, ext: ext, destination: pending,
                                        layout: options.spreadsheetPDFLayout, progress: progress)
                }
            case .archive where format.ext == "zip":
                try Engine.convertArchive(source: source, destination: pending, progress: progress)
            case .archive:
                produced = try job.convertArchiveContents()
            case .unknown:
                throw ConversionError.unsupported("无法识别的文件类型：\(source.pathExtension)")
            }
            // 在暂存区比较整组大小。压缩无收益时不发布视频或字幕，也不用删除公开路径。
            try cancellation?.check()
            var summary: ConversionOutputSummary?
            if let before, var after = Engine.byteCount(produced) {
                for suffix in companions {
                    let file = produced.deletingPathExtension().appendingPathExtension(suffix)
                    guard let size = Engine.byteCount(file) else { throw ConversionError.failed("暂存的字幕文件不存在") }
                    after += size
                }
                let output = ConversionOutputSummary(sourceExtension: source.pathExtension, outputExtension: produced.pathExtension,
                                                     sourceBytes: before, outputBytes: after)
                if compress && !output.isSmaller {
                    if shared != nil { try FileManager.default.removeItem(at: produced) }
                    return ConversionResult(source: source, outcome: .keptOriginal, outputSummary: output)
                }
                summary = output
            } else if compress { throw ConversionError.failed("读不到压缩后文件大小") }
            let url = try workspace.finish(produced, named: shared == nil ? nil : filename, companions: companions)
            return ConversionResult(source: source, outcome: .converted(url), outputSummary: summary)
        }
    }
}
