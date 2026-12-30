import SwiftUI

/// 花瓣和压缩面板的串行队列拥有自己的进度浮层，独立于主窗口批次。
@MainActor
final class ConversionRunner: ObservableObject {
    var animatesHandprints: Bool { visible && fraction < 1 }

    static let shared = ConversionRunner()

    @Published var visible = false { didSet { setVisible(visible) } }
    @Published var title = ""
    @Published var detail = ""
    @Published var fraction: Double = 0
    @Published private(set) var cancellation: ConversionCancellation?
    var isCancelling: Bool { cancellation?.isCancelled == true }
    private var fileCount = 0
    private var hideWork: DispatchWorkItem?

    func begin(title: String, files: Int, cancellation: ConversionCancellation) {
        hideWork?.cancel()
        self.cancellation = cancellation
        self.title = title
        fileCount = files
        detail = ""
        nextGroup(0..<1)
        withAnimation(.easeOut(duration: 0.16)) { visible = true }
    }

    func nextGroup(_ range: Range<Int>) {
        guard !isCancelling else { return }
        fraction = 0
        let end = range.count > 1 ? "–\(range.upperBound)" : ""
        if fileCount > 1 { detail = "第 \(range.lowerBound + 1)\(end) / \(fileCount) 个" }
    }

    /// 按钮立即反馈；同步图片处理会在当前步骤结束后停止，外部编码进程接收终止请求。
    func cancel() {
        guard let cancellation, !isCancelling else { return }
        cancellation.cancel()
        detail = "正在取消，已完成文件保留"
    }

    func finish(message: String) {
        cancellation = nil
        detail = message
        fraction = 1
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeIn(duration: 0.18)) { self?.visible = false }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private(set) var panel: NSPanel?

    func attach() {
        guard panel == nil else { return }
        let size = NSSize(width: 340, height: 112)
        let panel = NSPanel(overlay: size)
        let host = NSHostingView(rootView: ProgressHUDView().environmentObject(self))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        self.panel = panel
    }

    private func setVisible(_ visible: Bool) {
        guard let panel else { return }
        if visible {
            if let screen = NSScreen.main {
                let frame = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: frame.midX - 170, y: frame.minY + 120))
            }
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    if self?.visible == false { self?.panel?.orderOut(nil) }
                }
            }
        }
    }

    /// 串行队列：以前是个 bool 锁，「正在转换时来的请求直接丢掉」，
    /// 一旦有一次转换卡住，后面所有转换都静默失效。改成排队执行。
    private let queue = DispatchQueue(label: "totori.convert", qos: .userInitiated)

    /// 滚轮/压缩任务与主窗口使用相同取消令牌和结果对比入口；失败可沿用原设置重试。
    func run(urls: [URL], plan: ConversionPlan) {
        let cancellation = ConversionCancellation()
        DiagLog.write("convert 入队 \(urls.count) 个 → \(plan.format.name)")
        queue.async { [self] in
            DispatchQueue.main.async {
                self.begin(title: "正在转换 → \(plan.format.name)", files: urls.count, cancellation: cancellation)
            }
            let historyItems = plan.batch(urls, cancellation: cancellation, start: { range in
                DispatchQueue.main.async { self.nextGroup(range) }
            }, progress: { _, _, value in
                DispatchQueue.main.async {
                    if !cancellation.isCancelled { self.fraction = value }
                }
            })
            let failed = historyItems.compactMap { item in item.error.map { (source: item.source, reason: $0) } }
            let cancelledCount = ConversionCounts(historyItems).cancelled
            var notes: [String] = []
            var savedBytes: Int64 = 0
            for item in historyItems where plan.compress {
                guard let summary = item.outputSummary else { continue }
                if item.outcome == .keptOriginal {
                    notes.append("\(item.source.lastPathComponent)：本次编码没有减小体积，保留原文件（\(summary.sourceBytes) → \(summary.outputBytes) 字节）。")
                } else { savedBytes += summary.sourceBytes - summary.outputBytes }
            }
            if plan.compress, savedBytes > 0 {
                notes.insert("实际节省 \(ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file))（\(savedBytes) 字节）", at: 0)
            }
            if cancelledCount > 0 { notes.append("已取消 \(cancelledCount) 个未完成文件，已生成的结果保留。") }
            notes += failed.map { "\($0.source.lastPathComponent)：\($0.reason)" }
            let retryURLs = failed.map(\.source)
            let record = RecentTaskRecord(title: "\(plan.compress ? "压缩为" : "转换为") \(plan.format.name)",
                                          origin: plan.compress ? .compression : .petals, items: historyItems,
                                          detail: notes.isEmpty ? nil : notes.joined(separator: "\n"))
            let wasCancelled = cancellation.isCancelled
            DispatchQueue.main.async {
                let completed = record.outputs
                let title = wasCancelled ? "已取消" : (!failed.isEmpty ? "有 \(failed.count) 个失败" : (completed.isEmpty ? "已保留原文件" : "已完成 \(completed.count) 个文件"))
                self.finish(message: title)
                RecentTasksStore.shared.record(record)
                let retry: (() -> Void)? = retryURLs.isEmpty ? nil : {
                    self.run(urls: retryURLs, plan: plan)
                }
                CompletionPanel.shared.present(message: title, outputs: completed, detail: record.detail,
                                               comparisons: record.comparisons, retry: retry,
                                               symbol: wasCancelled ? "stop.circle" : (!failed.isEmpty ? "exclamationmark.circle" : "checkmark.circle.fill"))
            }
        }
    }
}

struct ProgressHUDView: View {
    @EnvironmentObject var center: ConversionRunner
    @AppStorage("totori.theme") private var theme: FanTheme = .forest


    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(center.title)
                    .font(.system(size: Palette.TypeSize.body, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Spacer()
                Text(center.detail)
                    .font(.system(size: Palette.TypeSize.caption))
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.35))
                    Capsule()
                        .fill(LinearGradient(colors: [Palette.brand, Palette.brandHover], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, geo.size.width * center.fraction))
                }
            }
            .frame(height: 6)
            if center.cancellation != nil {
                HStack {
                    Spacer()
                    Button(center.isCancelling ? "取消中…" : "取消任务") { center.cancel() }
                        .controlSize(.small)
                        .disabled(center.isCancelling)
                }
            }
        }
        .padding(14)
        .frame(width: 340, height: 112, alignment: .topLeading)
        .background(
            GlassSurface(tintOpacity: 0.12)
                // 冥滩：转换期间浮层里陆续浮现 BT 手印，压在文字下面。
                // 必须同时看 visible：浮层平时只是隐藏，进度停在 0，只看 fraction 会让 30 帧的时间轴在后台一直跑。
                .overlay(
                    HandprintField(active: theme.isBeach && center.animatesHandprints, size: 30, maxOpacity: 0.16)
                        .clipShape(RoundedRectangle(cornerRadius: Palette.Radius.popover, style: .continuous))
                )
        )
    }
}
