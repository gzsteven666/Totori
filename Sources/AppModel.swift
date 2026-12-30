import SwiftUI

struct InputFile: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let kind: FileKind
    var name: String { url.lastPathComponent }

    static func make(_ url: URL) -> InputFile {
        InputFile(url: url, kind: FormatCatalog.kind(of: url))
    }
}

/// 单个输入只能有一种终态。体积摘要独立保留，压缩无收益时也可说明原因。
struct ConversionResult: Identifiable, Sendable, Equatable {
    enum Outcome: Sendable, Equatable {
        case converted(URL), keptOriginal, cancelled, failed(String)
    }
    let id = UUID()
    let source: URL
    let outcome: Outcome
    let outputSummary: ConversionOutputSummary?

    var output: URL? { if case .converted(let url) = outcome { url } else { nil } }
    var error: String? { if case .failed(let reason) = outcome { reason } else { nil } }
    var ok: Bool { output != nil }
    var comparison: OutputComparison? { output.map { OutputComparison(source: source, output: $0) } }
}

struct ConversionCounts {
    private(set) var converted = 0, retained = 0, cancelled = 0, failed = 0

    init(_ results: some Sequence<ConversionResult>) {
        for item in results {
            switch item.outcome {
            case .converted: converted += 1
            case .keptOriginal: retained += 1
            case .cancelled: cancelled += 1
            case .failed: failed += 1
            }
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var files: [InputFile] = [] {
        didSet { cachedFormats = nil }
    }
    private var cachedFormats: [OutputFormat]?
    @Published var selectedFormat: OutputFormat?
    @Published var useSourceFolder = true
    @Published var stripMetadata = false
    @Published var taskQuality: TaskConversionQuality = .defaults
    @Published var spreadsheetPDFLayout: SpreadsheetPDFLayout = .original
    @Published var outputDirectory: URL = FileManager.default
        .urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory())

    @Published var importNotice: String?
    @Published var progress: Double = 0
    @Published var statusText = "把文件拖进窗口，或点「选择文件」"
    @Published var activeCancellation: ConversionCancellation? {
        didSet { metadataRevision += 1 }
    }
    private(set) var metadataRevision = 0
    var isConverting: Bool { activeCancellation != nil }
    var cancelRequested: Bool { activeCancellation?.isCancelled == true }

    enum Job: Equatable {
        case queued, running(Double?), finished(ConversionResult)

        var result: ConversionResult? { if case .finished(let item) = self { item } else { nil } }
    }

    /// 按 URL 原地更新，随 files、进度或任务状态一起发布。列表顺序始终由 files 决定。
    var jobs: [URL: Job] = [:] {
        didSet { cachedCounts = nil }
    }
    var results: [ConversionResult] { files.compactMap { jobs[$0.url]?.result } }
    private var cachedCounts: ConversionCounts?
    private var counts: ConversionCounts {
        if let cachedCounts { return cachedCounts }
        let total = ConversionCounts(jobs.values.lazy.compactMap(\.result))
        cachedCounts = total
        return total
    }
    var succeededCount: Int { counts.converted }
    var failedCount: Int { counts.failed }
    var cancelledCount: Int { counts.cancelled }

    /// 新增输入没有任务，重试只处理当前列表内仍未成功的项，并沿用原参数。
    private struct BatchPlan {
        let format: OutputFormat
        let directory: URL?
        let stripMetadata: Bool
        let options: CompressionOptions
    }
    private var lastPlan: BatchPlan?
    private var activeGroup = 0..<0

    var currentKind: FileKind? { files.first?.kind }

    var supportsSpreadsheetPDFLayout: Bool {
        selectedFormat?.ext == "pdf" && files.contains { SpreadsheetPDFLayout.supports($0.url) }
    }

    var availableFormats: [OutputFormat] {
        guard let kind = currentKind else { return [] }
        if let cachedFormats { return cachedFormats }
        let urls = files.map(\.url)
        let result = FormatCatalog.formats(for: kind, sources: urls)
        if urls.allSatisfy(FormatCatalog.hasStableOutputs) { cachedFormats = result }
        return result
    }

    private func reconcileSelection() {
        let formats = availableFormats
        selectedFormat = formats.first { $0.ext == selectedFormat?.ext } ?? formats.first
        statusText = files.isEmpty ? "把文件拖进窗口，或点「选择文件」" : "已选 \(files.count) 个文件"
    }

    func add(urls: [URL]) {
        guard !isConverting else {
            importNotice = "正在转换，先把这一批跑完再加文件"
            return
        }
        var seen = Set(files.map(\.url))
        var accepted: [InputFile] = []
        var rejected: [String] = []
        for url in urls {
            let name = url.lastPathComponent
            if seen.contains(url) {
                rejected.append("\(name)：重复")
                continue
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                rejected.append("\(name)：不是文件")
                continue
            }
            let file = InputFile.make(url)
            guard file.kind != .unknown else {
                let ext = url.pathExtension.isEmpty ? "无扩展名" : ".\(url.pathExtension)"
                rejected.append("\(name)：不支持的类型 \(ext)")
                continue
            }
            if let kind = currentKind ?? accepted.first?.kind, file.kind != kind {
                rejected.append("\(name)：类型与这一批不一致（本批是\(kind.title)）")
                continue
            }
            seen.insert(url)
            accepted.append(file)
        }
        files.append(contentsOf: accepted)
        reconcileSelection()
        importNotice = rejected.isEmpty ? nil : "未导入 \(rejected.count) 个文件：\n" + rejected.joined(separator: "\n")
    }

    func clear() {
        guard !isConverting else {
            importNotice = "正在转换，先等这一批结束"
            return
        }
        jobs.removeAll()
        files.removeAll()
        metadataRevision += 1
        lastPlan = nil
        taskQuality = .defaults
        spreadsheetPDFLayout = .original
        importNotice = nil
        progress = 0
        reconcileSelection()
    }

    func remove(_ file: InputFile) { remove(ids: [file.id]) }

    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        guard !isConverting else {
            importNotice = "正在转换，先等这一批结束"
            return
        }
        files.removeAll { file in
            guard ids.contains(file.id) else { return false }
            jobs[file.url] = nil
            return true
        }
        reconcileSelection()
    }

    /// 空选择和过期 ID 不会触发整批转换。
    func convertAll() { beginBatch(files) }
    func convertSelected(ids: Set<UUID>) { beginBatch(files.filter { ids.contains($0.id) }) }

    private func beginBatch(_ inputs: [InputFile]) {
        guard !isConverting, let format = selectedFormat, !inputs.isEmpty else { return }
        var options = format.supportsTaskQuality ? taskQuality.options : .none
        if supportsSpreadsheetPDFLayout { options.spreadsheetPDFLayout = spreadsheetPDFLayout }
        let plan = BatchPlan(format: format, directory: useSourceFolder ? nil : outputDirectory,
                             stripMetadata: stripMetadata, options: options)
        lastPlan = plan
        jobs.removeAll()
        start(plan, urls: inputs.map(\.url))
    }

    func cancelConversion() {
        guard let activeCancellation, !activeCancellation.isCancelled else { return }
        activeCancellation.cancel()
        statusText = "正在取消…当前处理步骤结束后停止，已完成文件保留"
    }

    func retryFailed() { retry(includeCancelled: false) }
    func resumeUnfinished() { retry(includeCancelled: true) }

    private func retry(includeCancelled: Bool) {
        guard !isConverting, let lastPlan else { return }
        let pending = files.compactMap { file -> URL? in
            guard let item = jobs[file.url]?.result else { return nil }
            return item.error != nil || (includeCancelled && item.outcome == .cancelled) ? file.url : nil
        }
        if !pending.isEmpty { start(lastPlan, urls: pending) }
    }

    private func start(_ plan: BatchPlan, urls: [URL]) {
        let cancellation = ConversionCancellation()
        let count = Double(urls.count)
        for url in urls { jobs[url] = .queued }
        activeCancellation = cancellation
        progress = 0
        statusText = "准备转换 → \(plan.format.name)"

        // 取消令牌同时标记本次执行，旧任务迟到的回调不能覆盖新批次。
        @Sendable func update(_ apply: @escaping @MainActor (AppModel) -> Void) {
            DispatchQueue.main.async {
                guard self.activeCancellation === cancellation else { return }
                apply(self)
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let executed = ConversionService.batch(urls, format: plan.format, options: plan.options,
                cancellation: cancellation, strip: plan.stripMetadata, directory: { _ in plan.directory },
                start: { range in
                update { model in
                    guard !model.cancelRequested else { return }
                    model.activeGroup = range
                    for index in range { model.jobs[urls[index]] = .running(nil) }
                    let first = range.lowerBound
                    model.statusText = "正在转换 \(urls[first].lastPathComponent)（\(first + 1)/\(urls.count)）"
                }
            }, progress: { index, value, average in
                update { model in
                    let url = urls[index]
                    guard !model.cancelRequested, case .running = model.jobs[url] else { return }
                    model.jobs[url] = .running(value)
                    // 只看这次执行的分组，移除旧成功项不会改变进度的分子或分母。
                    let range = model.activeGroup
                    model.progress = (Double(range.lowerBound) + average * Double(range.count)) / count
                }
            }, finish: { end, items in
                update { model in
                    for item in items { model.jobs[item.source] = .finished(item) }
                    if !model.cancelRequested { model.progress = Double(end) / count }
                }
            })
            update { model in
                model.activeCancellation = nil
                model.statusText = model.taskSummary
                RecentTasksStore.shared.record(RecentTaskRecord(
                    title: "转换为 \(plan.format.name)", origin: .mainWindow, items: executed))
            }
        }
    }

    func revealLastOutput() {
        let urls = results.compactMap(\.output)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}
