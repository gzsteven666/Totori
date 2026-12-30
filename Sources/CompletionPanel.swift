import AppKit
import SwiftUI

/// 保留源文件与输出的一一对应，避免批量结果打开错误的对比对象。
struct OutputComparison: Sendable {
    let source: URL
    let output: URL
}

@MainActor
final class CompletionPanel {
    static let shared = CompletionPanel()

    private let panel = PanelKit()

    func present(message: String, outputs: [URL], detail: String?, comparisons: [OutputComparison] = [], retry: (() -> Void)? = nil,
                 symbol: String = "checkmark.circle.fill") {
        let content = CompletionView(message: message, outputs: outputs, detail: detail, comparisons: comparisons,
                                     retry: retry, symbol: symbol) { [weak self] in self?.panel.hide() }
        panel.show("Totori · 操作结果", width: 520, height: 360, id: "totori.completion", content: content)
    }
}

private struct CompletionView: View {
    let message: String
    let outputs: [URL]
    let detail: String?
    let comparisons: [OutputComparison]
    let retry: (() -> Void)?
    let symbol: String
    let close: () -> Void

    var body: some View {
        let comparable = Set(comparisons.map(\.output))
        VStack(alignment: .leading, spacing: 12) {
            Label(message, systemImage: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let detail {
                        Text(detail).font(.system(size: Palette.TypeSize.label)).foregroundStyle(Palette.textSecondary)
                            .textSelection(.enabled)
                    }
                    ForEach(outputs, id: \.self) { url in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(url.lastPathComponent).font(.system(size: Palette.TypeSize.label, weight: .medium))
                            FileSummaryLabel(url: url)
                            Text(url.deletingLastPathComponent().path)
                                .font(.system(size: Palette.TypeSize.micro)).foregroundStyle(Palette.textSecondary)
                                .lineLimit(2).textSelection(.enabled)
                            if comparable.contains(url) {
                                Button("对比结果") {
                                    ComparisonWindow.shared.present(pairs: comparisons, selectedOutput: url)
                                }
                                    .controlSize(.small)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if !outputs.isEmpty {
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting(outputs)
                    }
                    .accessibilityIdentifier("completion.reveal")
                }
                Spacer()
                if let retry {
                    Button("重试失败项") { close(); retry() }
                        .help("只重试失败项，沿用本次任务设置")
                }
                Button("完成", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .tint(Palette.brand)
        .foregroundStyle(Palette.textPrimary)
        .background(Palette.surface)
    }
}
