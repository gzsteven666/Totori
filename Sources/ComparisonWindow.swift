import AppKit
import SwiftUI
import Quartz

/// 转换结果入口。每次打开替换上一次请求，关闭窗口后不再接收迟到结果。
@MainActor
final class ComparisonWindow: NSObject, NSWindowDelegate {
    static let shared = ComparisonWindow()
    private lazy var window: NSWindow = {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = AppIdentity.title("转换前后对比")
        window.identifier = NSUserInterfaceItemIdentifier("totori.comparison")
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }()

    private var model: ComparisonModel?
    private var previewWindows: [NSWindow] = []

    /// 仅图片结果组成连续对比；点开非图片结果时保留原有快速查看入口。
    func present(pairs: [OutputComparison], selectedOutput: URL? = nil) {
        guard let first = pairs.first else { return }
        let selected = selectedOutput.flatMap { selected in pairs.first { $0.output == selected } }
        let batch: [OutputComparison]
        if let selected, !ComparisonBatch.isImagePair(selected) {
            batch = [selected]
        } else {
            let images = ComparisonBatch.imagePairs(pairs)
            batch = images.isEmpty ? [first] : images
        }
        let model = ComparisonModel(pairs: batch, selectedOutput: selectedOutput)
        self.model?.cancel()
        self.model = model
        window.contentView = NSHostingView(rootView: ComparisonView(model: model) { [weak self] url in
            self?.quickLook(url)
        }.followsTheme())
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        model.load()
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === window { model?.releaseHold() }
    }

    private func quickLook(_ url: URL) {
        guard let preview = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 760, height: 560), style: .normal) else {
            NSWorkspace.shared.open(url)
            return
        }
        preview.autostarts = false
        preview.shouldCloseWithWindow = true
        preview.previewItem = url as NSURL
        let window = NSWindow(contentRect: preview.frame, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "快速查看 · \(url.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = preview
        previewWindows.append(window)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing === window {
            model?.cancel()
            model = nil
            window.contentView = nil
            for preview in previewWindows { preview.close() }
            previewWindows.removeAll()
        } else {
            previewWindows.removeAll { $0 === closing }
        }
    }
}

@MainActor
final class ComparisonModel: ObservableObject {
    @Published private(set) var pairs: [OutputComparison]
    @Published private(set) var selectedIndex: Int
    var source: URL { pairs.indices.contains(selectedIndex) ? pairs[selectedIndex].source : URL(fileURLWithPath: "/") }
    var output: URL { pairs.indices.contains(selectedIndex) ? pairs[selectedIndex].output : URL(fileURLWithPath: "/") }
    var canMovePrevious: Bool { selectedIndex > 0 }
    var canMoveNext: Bool { selectedIndex + 1 < pairs.count }
    var positionText: String { "第 \(selectedIndex + 1) / \(pairs.count) 张" }
    private let imageBatch: Bool
    var hasImageBatch: Bool { imageBatch && !pairs.isEmpty }

    @Published private var preview: ComparisonPairPreview?
    var sourceMetadata: FileMetadataSnapshot? { preview?.sourceMetadata }
    var outputMetadata: FileMetadataSnapshot? { preview?.outputMetadata }
    var sourceBitmap: CGImage? { preview?.sourceImage }
    var outputBitmap: CGImage? { preview?.outputImage }
    var loading: Bool { preview == nil && !pairs.isEmpty }
    var fileMissing: Bool { sourceMetadata?.isReadable == false || outputMetadata?.isReadable == false }
    @Published var fit = true
    @Published var zoom = 1.0
    @Published var anchor = CGPoint(x: 0.5, y: 0.5)

    enum ComparisonMode: String {
        case sideBySide, divider
        var title: String { self == .sideBySide ? "并排" : "分界" }
    }

    @Published var preferredMode: ComparisonMode = .sideBySide
    var mode: ComparisonMode { canUseDivider ? preferredMode : .sideBySide }
    var dividerUnavailable: Bool { preferredMode != mode && !loading }
    @Published private(set) var divider: Double = 0.5
    @Published var holdOriginal = false      // 按住查看
    @Published var lockOriginal = false      // 可访问替代：锁定查看

    var showingOriginalOnly: Bool { holdOriginal || lockOriginal }

    /// 像素尺寸一致才允许分界，否则无法逐像素对齐
    var canUseDivider: Bool {
        guard let width = sourceMetadata?.pixelWidth, let height = sourceMetadata?.pixelHeight else { return false }
        return width == outputMetadata?.pixelWidth && height == outputMetadata?.pixelHeight &&
            sourceBitmap != nil && outputBitmap != nil
    }

    func setDivider(_ value: Double) {
        divider = min(max(value, 0), 1)
    }

    func previous() { select(index: selectedIndex - 1) }
    func next() { select(index: selectedIndex + 1) }

    private func select(index: Int) {
        guard pairs.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        load()
    }

    func releaseHold() { holdOriginal = false }

    private var task: Task<Void, Never>?
    private(set) var request = UUID()
    private let previewLoader: @Sendable (URL, URL) async -> ComparisonPairPreview

    init(pairs: [OutputComparison], selectedOutput: URL? = nil,
         previewLoader: @escaping @Sendable (URL, URL) async -> ComparisonPairPreview = { source, output in
             await ComparisonPairPreview.read(source, output)
         }) {
        precondition(!pairs.isEmpty, "对比需要至少一组文件")
        self.pairs = pairs
        imageBatch = pairs.allSatisfy(ComparisonBatch.isImagePair)
        selectedIndex = selectedOutput.flatMap { selected in pairs.firstIndex { $0.output == selected } } ?? 0
        self.previewLoader = previewLoader
    }

    var hasImagePair: Bool {
        sourceMetadata?.isImage == true && outputMetadata?.isImage == true &&
            sourceBitmap != nil && outputBitmap != nil
    }

    var previewIsReduced: Bool {
        [sourceMetadata, outputMetadata].compactMap { $0 }.contains {
            max($0.pixelWidth ?? 0, $0.pixelHeight ?? 0) > ComparisonPairPreview.maximumSide
        }
    }

    /// 体积减少使用强调色，增大/相同使用中性色（格式转换的体积变化本身不代表质量好坏）
    var volumeDecreased: Bool {
        guard let before = sourceMetadata?.byteCount,
              let after = outputMetadata?.byteCount else { return false }
        return after < before
    }

    var changeText: String? {
        var parts: [String] = []
        if let before = sourceMetadata?.byteCount, let after = outputMetadata?.byteCount {
            let summary = ConversionOutputSummary(sourceExtension: source.pathExtension,
                                                  outputExtension: output.pathExtension,
                                                  sourceBytes: before, outputBytes: after)
            parts.append(summary.deltaText)
        }
        if let before = sourceMetadata?.resolutionText, let after = outputMetadata?.resolutionText {
            parts.append(before == after ? "像素尺寸相同" : "\(before) → \(after) 像素")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func reset() {
        request = UUID()
        task?.cancel()
        task = nil
        releaseHold()
        preview = nil
    }

    func load() {
        guard !pairs.isEmpty else { return }
        reset()
        task = Task { [weak self, source, output, previewLoader, request] in
            let pair = await previewLoader(source, output)
            guard !Task.isCancelled else { return }
            self?.accept(pair, for: request)
        }
    }

    func accept(_ pair: ComparisonPairPreview, for token: UUID) {
        guard token == request, !pairs.isEmpty else { return }
        preview = pair
        task = nil
    }

    func cancel() {
        pairs.removeAll()
        selectedIndex = 0
        reset()
    }
}
