import Darwin
import Foundation

// MARK: - 转换引擎

enum Engine {

    /// 执行一次转换，返回输出文件 URL。
    static func convert(source: URL,
                        format: OutputFormat,
                        to directory: URL,
                        stripMetadata: Bool = false,
                        options: CompressionOptions = .none,
                        cancellation: ConversionCancellation? = nil,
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
        let filename = ext.isEmpty ? base : "\(base).\(ext)"
        let needsLink = kind != .archive && kind != .unknown && source.pathExtension.lowercased() != detected
        let image = kind == .image && !needsLink ? reserveImage(in: directory, ext: ext) : nil
        let staging = image ?? directory.appendingPathComponent(".totori-output-\(UUID())", isDirectory: true)
        if image == nil { try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true) }
        let pending = image ?? staging.appendingPathComponent(filename)
        var published = false
        defer {
            if image == nil { try? FileManager.default.removeItem(at: staging) }
            else if !published { _ = unlink(pending.path) }
        }

        // 嗅探出的格式仍用独立目录中的带扩展名链接，输出保留原名。
        var input = source
        if needsLink {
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
                try convertImage(source: input, ext: ext, destination: pending,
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
            try cancellation?.check()
            // 发布后即为完成的文件；后到的取消保留这一结果，在下个文件前停止。
            let name = image == nil ? produced.lastPathComponent : filename
            let preferred = directory.appendingPathComponent(name, isDirectory: produced.hasDirectoryPath)
            let result = try publish(produced, as: preferred)
            published = true
            return result
        }
    }

    /// ImageIO 单文件输出只需独占一个临时文件。目录尚不存在或无法占用时沿用原暂存流程。
    private static func reserveImage(in directory: URL, ext: String) -> URL? {
        guard ["jpg", "jpeg", "png", "bmp", "tiff", "heic"].contains(ext) else { return nil }
        let file = directory.appendingPathComponent(".totori-output-\(UUID()).\(ext)", isDirectory: false)
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o666))
        guard fd >= 0 else { return nil }
        close(fd)
        return file
    }

    private static let fallbackLock = NSLock()

    /// 暂存目录在目标卷上。先原子移入，只有重名时才查询文件类型并计算编号。
    static func publish(_ pending: URL, as preferred: URL) throws -> URL {
        let source = pending.path
        func move(to target: URL) throws -> Bool {
            if Darwin.renamex_np(source, target.path, UInt32(RENAME_EXCL)) == 0 { return true }
            let code = errno
            switch code {
            case EEXIST, EISDIR, ENOTEMPTY: return false
            case ENOTDIR where OutputNaming.occupied(target): return false
            case ENOTSUP, EOPNOTSUPP:
                return try fallbackLock.withLock {
                    guard !OutputNaming.occupied(target) else { return false }
                    try FileManager.default.moveItem(at: pending, to: target)
                    return true
                }
            default:
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: target.path])
            }
        }
        if try move(to: preferred) { return preferred }
        let folder = try pending.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let stem = folder ? preferred : preferred.deletingPathExtension()
        return try OutputNaming.first(in: preferred.deletingLastPathComponent(), base: stem.lastPathComponent,
                                      ext: folder ? nil : preferred.pathExtension, startingAt: 2, accept: move)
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
