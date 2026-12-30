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
        let staging = directory.appendingPathComponent(".totori-output-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let pending = staging.appendingPathComponent(ext.isEmpty ? base : "\(base).\(ext)")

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
            return try publish(produced, as: directory.appendingPathComponent(produced.lastPathComponent))
        }
    }

    private static let publishLock = NSLock()

    /// 只在发布时选一次名字。文件夹的点是主名的一部分，不拆扩展名。
    static func publish(_ pending: URL, as preferred: URL) throws -> URL {
        let folder = try pending.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        return try publishLock.withLock {
            let target = OutputNaming.available(for: preferred, folder: folder)
            try FileManager.default.moveItem(at: pending, to: target)
            return target
        }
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
