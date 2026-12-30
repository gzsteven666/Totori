import Foundation
import ImageIO
import Darwin
import os

// MARK: - 转换引擎

enum Engine {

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

        func finish(_ result: URL, named name: String? = nil) throws -> URL {
            try ConversionCancellation.current?.check()
            let preferred = directory.appendingPathComponent(name ?? result.lastPathComponent,
                                                             isDirectory: result.hasDirectoryPath)
            return try Engine.publish(result, as: preferred, workspace: self)
        }
    }

    /// 执行一次转换，返回输出文件 URL。
    static func convert(source: URL,
                        format: OutputFormat,
                        to directory: URL,
                        stripMetadata: Bool = false,
                        options: CompressionOptions = .none,
                        cancellation: ConversionCancellation? = nil,
                        images: Workspace? = nil,
                        preparedImage: CGImageSource? = nil,
                        preparedDocument: URL? = nil,
                        progress: @escaping (Double) -> Void) throws -> URL {
        let cancellation = cancellation ?? ConversionCancellation.current
        try cancellation?.check()
        let detected = FormatCatalog.effectiveExtension(of: source)
        let kind = FormatCatalog.kind(of: source, ext: detected)
        let ext = format.outputExtension
        let base: String
        if kind == .archive {
            // 外层 ZIP 保留原扩展名，解压和重新打包则去掉整个压缩后缀。
            base = format.ext == "zip" ? source.lastPathComponent : archiveBaseName(source)
        } else {
            base = source.deletingPathExtension().lastPathComponent
        }
        let shared = kind == .image && images?.directory == directory ? images : nil
        let workspace = try shared ?? Workspace(directory)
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
            // ImageIO/CoreImage 等同步系统调用只能在调用前后协作停止。
            // 子进程则继承本线程 token，取消时终止本次 Process。
            switch kind {
            case .media,
                 .image where FormatCatalog.animatedOnlyImageExts.contains(ext):
                try convertMedia(source: input, format: format, destination: pending,
                                 options: options, progress: progress)
            case .image where FormatCatalog.iconExts.contains(ext):
                try convertIcon(source: input, ext: ext, destination: pending, progress: progress)
            case .image:
                try convertImage(source: input, image: preparedImage, ext: ext, destination: pending,
                                 stripMetadata: stripMetadata, options: options, progress: progress)
            case .document where FormatCatalog.pageImageExts.contains(ext):
                let folderName = pageFolderName(for: source, ext: ext)
                if preparedDocument != nil { progress(0.6) }
                produced = try convertToPageImages(source: preparedDocument ?? input, ext: ext, file: pending,
                                                   folder: staging.appendingPathComponent(folderName, isDirectory: true),
                                                   pageBaseName: source.deletingPathExtension().lastPathComponent,
                                                   layout: options.spreadsheetPDFLayout) { value in
                    progress(preparedDocument == nil ? value : 0.6 + 0.4 * value)
                }
            case .document where detected == "pdf" && ext == "txt":
                progress(0.05)
                try extractPDFText(source: input, destination: pending)
                progress(1)
            case .document:
                if let preparedDocument {
                    try FileManager.default.copyItem(at: preparedDocument, to: pending)
                    progress(1)
                } else {
                    try convertDocument(source: input, ext: ext, destination: pending,
                                        layout: options.spreadsheetPDFLayout, progress: progress)
                }
            case .archive where format.ext == "zip":
                try convertArchive(source: source, destination: pending, progress: progress)
            case .archive:
                produced = try convertArchiveContents(source: source, formatExt: format.ext,
                                                      destination: pending, progress: progress)
            case .unknown:
                throw ConversionError.unsupported("无法识别的文件类型：\(source.pathExtension)")
            }
            // 发布后即为完成的文件；后到的取消保留这一结果，在下个文件前停止。
            return try workspace.finish(produced, named: shared == nil ? nil : filename)
        }
    }

    /// 编辑和文件工具与批量转换一样，在输出通过校验后才分配名字。
    static func export(_ source: URL, suffix: String, ext: String? = nil, write: (URL) throws -> Void) throws -> URL {
        let workspace = try Workspace(source.deletingLastPathComponent())
        let ending = ext ?? source.pathExtension
        let name = source.deletingPathExtension().lastPathComponent + suffix + (ending.isEmpty ? "" : ".\(ending)")
        let pending = workspace.root.appendingPathComponent(name)
        try write(pending)
        return try workspace.finish(pending)
    }

    private static let fallbackLock = NSLock()

    /// fileExists 会跟随链接，断开的链接仍然占名。
    private static func occupied(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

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

    /// 暂存目录在目标卷上。先原子移入，只有重名时才查询文件类型并计算编号。
    static func publish(_ pending: URL, as preferred: URL, workspace: Workspace? = nil) throws -> URL {
        let source = pending.path
        func move(to target: URL) throws -> Bool {
            if Darwin.renamex_np(source, target.path, UInt32(RENAME_EXCL)) == 0 { return true }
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
