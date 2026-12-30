import SwiftUI

extension OutputFormat {
    var conversionHint: String { ext == "jpg" && kind == .image ? "有损，适合照片" : hint }
    /// 是否读取源文件和最终提示使用同一条规则。
    var sourceWarning: (message: String, applies: (FileMetadataSnapshot) -> Bool)? {
        switch ext {
        case "jpg": return ("JPEG 不保留透明背景", { $0.isImage && $0.hasAlpha == true })
        case "gif": return ("转为动图，不保留声音", { $0.isVideo })
        case let ext where FormatCatalog.audioOutputExts.contains(ext):
            return ("仅保留声音，不含画面", { $0.isVideo })
        default: return nil
        }
    }
}

/// 只说明当前输入与目标之间确定的变化，不估算体积、不改变转换参数。
enum ConversionImpact {
    static func text(format: OutputFormat, sources: [FileMetadataSnapshot]) -> String {
        var changes: [String] = []
        if let warning = format.sourceWarning, sources.contains(where: { $0.isReadable && warning.applies($0) }) {
            changes.append(warning.message)
        }
        if format.ext == "txt", format.kind == .document {
            changes.append("仅保留文字，不保留排版与图片")
        }
        if format.kind == .document, FormatCatalog.pageImageExts.contains(format.ext) {
            changes.append("每页生成一张图片；多页 PDF 的图片放在一个新文件夹里")
        }
        if format.ext == "pdf", format.kind == .image {
            changes.append("每张图片单独生成单页 PDF")
        }
        return changes.isEmpty ? format.conversionHint : changes.joined(separator: "；")
    }

    /// 有界并发，离开界面会取消；不在拖动轮询或绘制阶段读取文件。
    static func read(_ urls: [URL]) async -> [FileMetadataSnapshot] {
        var result: [FileMetadataSnapshot] = []
        for start in stride(from: 0, to: urls.count, by: 4) {
            guard !Task.isCancelled else { return [] }
            let end = min(start + 4, urls.count)
            let batch = await withTaskGroup(of: (Int, FileMetadataSnapshot).self) { group in
                for index in start..<end {
                    group.addTask { (index, await FileMetadataReader.read(urls[index])) }
                }
                var entries: [(Int, FileMetadataSnapshot)] = []
                for await value in group { entries.append(value) }
                return entries.sorted { $0.0 < $1.0 }.map(\.1)
            }
            result.append(contentsOf: batch)
        }
        return Task.isCancelled ? [] : result
    }
}

/// 只有提示依赖透明度或视频轨时才读取简介。静态提示不扫描整批文件。
struct ConversionImpactLabel: View, Equatable {
    enum Input: Equatable {
        case main([InputFile], revision: Int), more([URL])
    }
    let input: Input
    let format: OutputFormat
    @State private var sources: [FileMetadataSnapshot] = []

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.format == rhs.format && lhs.input == rhs.input }

    var body: some View {
        let request = format.sourceWarning == nil ? nil : input
        let text = ConversionImpact.text(format: format, sources: request == nil ? [] : sources)
        VStack(alignment: .leading, spacing: 0) {
            switch input {
            case .main:
                if text != format.conversionHint {
                    Label(text, systemImage: "info.circle").padding(.bottom, 10)
                        .accessibilityIdentifier("conversion.impact")
                }
            case .more: Text(text).accessibilityIdentifier("moreFormats.impact")
            }
        }
        .font(.system(size: Palette.TypeSize.caption)).foregroundStyle(Palette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: request) {
            sources = []
            guard let request else { return }
            let urls: [URL]
            switch request {
            case .main(let files, _): urls = files.map(\.url)
            case .more(let paths): urls = paths
            }
            let snapshots = await ConversionImpact.read(urls)
            if !Task.isCancelled { sources = snapshots }
        }
    }
}
