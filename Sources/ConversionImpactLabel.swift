import SwiftUI

extension OutputFormat {
    var conversionHint: String { ext == "jpg" && kind == .image ? "有损，适合照片" : hint }
}

/// 列表或元数据变化时重读，切换格式只重算提示。进度刷新不拼接路径或扫描简介。
struct ConversionImpactLabel: View, Equatable {
    enum Input: Equatable {
        case main([InputFile], revision: Int), more([URL])
    }
    let input: Input
    let format: OutputFormat
    @State private var sources: [FileMetadataSnapshot] = []

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.format == rhs.format && lhs.input == rhs.input }

    var body: some View {
        let text = ConversionImpact.text(format: format, sources: sources)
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
        .task(id: input) {
            sources = []
            let urls: [URL]
            switch input {
            case .main(let files, _): urls = files.map(\.url)
            case .more(let paths): urls = paths
            }
            let snapshots = await ConversionImpact.read(urls)
            if !Task.isCancelled { sources = snapshots }
        }
    }
}

extension ConversionImpactLabel {
    init(urls: [URL], format: OutputFormat) { self.init(input: .more(urls), format: format) }
}
