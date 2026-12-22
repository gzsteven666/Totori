import Foundation

/// 每次批量转换独占一个预取目录。只在文档队列消费，不在不同批次之间共享或清空。
final class DocumentPrefetch {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("totori-lo-batch-\(UUID())")
    private var outputs: [FileMetadataKey: URL] = [:]
    private(set) var hits = 0

    deinit { try? FileManager.default.removeItem(at: directory) }

    func take(_ source: URL) -> URL? {
        guard let file = outputs.removeValue(forKey: FileMetadataKey(source)),
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        hits += 1
        return file
    }

    static func plan(sources: [URL], ext: String, layout: SpreadsheetPDFLayout) -> (String, [URL]) {
        // 文档逐页出图先批量生成中间 PDF，再沿用单文件渲染。原生 PDF 和 SVG 不送给 LibreOffice。
        let pages = FormatCatalog.pageImageExts.contains(ext.lowercased())
        let outputExt = pages ? "pdf" : ext.lowercased()
        var seen: [String: Int] = [:]
        for url in sources { seen[url.deletingPathExtension().lastPathComponent.lowercased(), default: 0] += 1 }
        let eligible = sources.filter { url in
            let lower = url.pathExtension.lowercased()
            let fitsWidth = layout == .fitWidth && outputExt == "pdf" && SpreadsheetPDFLayout.supports(url)
            // 靠文件头识别、没有正确扩展名的文件交给单文件流程（那里会补上扩展名）
            let knownExtension = lower == FormatCatalog.effectiveExtension(of: url)
            let pdfRenderer = lower == "pdf" && (pages || outputExt == "txt")
            return FormatCatalog.kind(of: url) == .document && lower != "svg" && !fitsWidth && knownExtension
                && !pdfRenderer
                && seen[url.deletingPathExtension().lastPathComponent.lowercased()] == 1
        }
        return (outputExt, eligible)
    }

    init?(sources: [URL], format: OutputFormat, options: CompressionOptions, cancellation: ConversionCancellation?) {
        guard format.kind == .document, sources.count > 1, let soffice = Engine.resolveSoffice() else { return nil }
        let (ext, eligible) = Self.plan(sources: sources, ext: format.ext, layout: options.spreadsheetPDFLayout)
        guard eligible.count >= 2 else { return nil }

        // 转换期间替换源文件也必须失效。缺少文件标识时走单文件路径。
        let keys = eligible.map(FileMetadataKey.init)
        let out = directory.appendingPathComponent("out")
        try? ConversionCancellation.withCurrent(cancellation) {
            _ = try Engine.withSharedProfile(fallback: directory.appendingPathComponent("profile")) { profile in
                try? FileManager.default.removeItem(at: out)
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                guard try Engine.runOffice(soffice, profile: profile, inputs: eligible,
                                           filter: Engine.libreOfficeFilter(for: ext), output: out) else { return false }
                for (url, key) in zip(eligible, keys) {
                    guard key.inode != nil, key.byteCount != nil, key.modified != nil else { continue }
                    let file = out.appendingPathComponent(url.deletingPathExtension().lastPathComponent + "." + ext)
                    if Engine.fileSize(file) > 0 { outputs[key] = file }
                }
                return !outputs.isEmpty
            }
        }
    }
}
