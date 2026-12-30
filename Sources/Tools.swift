import AppKit
import PDFKit

/// 统一的收尾提示
@MainActor
enum Feedback {
    static func success(_ message: String, outputs: [URL] = [], detail: String? = nil,
                        comparisons: [OutputComparison] = []) {
        NSSound(named: "Glass")?.play()
        CompletionPanel.shared.present(message: message, outputs: outputs, detail: detail, comparisons: comparisons)
    }

    static func alert(_ text: String, detail: String? = nil, button: String? = nil) {
        let alert = NSAlert()
        alert.messageText = text
        if let detail { alert.informativeText = detail }
        if let button { alert.addButton(withTitle: button) }
        alert.runModal()
    }

    static func save(_ source: URL, dismiss: () -> Void, write: () throws -> URL) {
        do {
            let output = try write()
            dismiss()
            success("已保存", outputs: [output], comparisons: [OutputComparison(source: source, output: output)])
        } catch {
            alert((error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }

    static func failure(_ failures: [String]) {
        guard !failures.isEmpty else { return }
        alert(failures.count == 1 ? "有一个文件没成功" : "有 \(failures.count) 个文件没成功",
              detail: failures.joined(separator: "\n"))
    }
}

// MARK: - 转换

enum ConversionRunner {
    /// 串行队列：以前是个 bool 锁，「正在转换时来的请求直接丢掉」，
    /// 一旦有一次转换卡住，后面所有转换都静默失效。改成排队执行。
    private static let queue = DispatchQueue(label: "totori.convert", qos: .userInitiated)

    /// 滚轮/压缩任务与主窗口使用相同取消令牌和结果对比入口；失败可沿用原设置重试。
    static func run(urls: [URL], format: OutputFormat,
                    options: CompressionOptions? = nil,
                    isCompression: Bool = false) {
        let optionsSnapshot = options ?? CompressionOptions.fromDefaults()
        let cancellation = ConversionCancellation()
        DiagLog.write("convert 入队 \(urls.count) 个 → \(format.name)")
        queue.async {
            DispatchQueue.main.async {
                ProgressCenter.shared.begin(title: "正在转换 → \(format.name)", files: urls.count,
                                            onCancel: { cancellation.cancel() })
            }
            let historyItems = ConversionService.batch(urls, format: format, options: optionsSnapshot,
                                                       cancellation: cancellation, compress: isCompression,
                                                       start: { range in
                DispatchQueue.main.async { ProgressCenter.shared.nextGroup(range) }
            }, progress: { _, _, value in
                DispatchQueue.main.async {
                    if !cancellation.isCancelled { ProgressCenter.shared.update(value) }
                }
            })
            let failed = historyItems.compactMap { item in item.error.map { (source: item.source, reason: $0) } }
            let cancelledCount = ConversionCounts(historyItems).cancelled
            var notes: [String] = []
            var savedBytes: Int64 = 0
            for item in historyItems where isCompression {
                guard let summary = item.outputSummary else { continue }
                if item.outcome == .keptOriginal {
                    notes.append("\(item.source.lastPathComponent)：本次编码没有减小体积，保留原文件（\(summary.sourceBytes) → \(summary.outputBytes) 字节）。")
                } else { savedBytes += summary.sourceBytes - summary.outputBytes }
            }
            if isCompression, savedBytes > 0 {
                notes.insert("实际节省 \(ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file))（\(savedBytes) 字节）", at: 0)
            }
            if cancelledCount > 0 { notes.append("已取消 \(cancelledCount) 个未完成文件，已生成的结果保留。") }
            notes += failed.map { "\($0.source.lastPathComponent)：\($0.reason)" }
            let retryURLs = failed.map(\.source)
            let record = RecentTaskRecord(title: "\(isCompression ? "压缩为" : "转换为") \(format.name)",
                                          origin: isCompression ? .compression : .petals, items: historyItems,
                                          detail: notes.isEmpty ? nil : notes.joined(separator: "\n"))
            let wasCancelled = cancellation.isCancelled
            DispatchQueue.main.async {
                let completed = record.outputs
                let title = wasCancelled ? "已取消" : (!failed.isEmpty ? "有 \(failed.count) 个失败" : (completed.isEmpty ? "已保留原文件" : "已完成 \(completed.count) 个文件"))
                ProgressCenter.shared.finish(message: title)
                RecentTasksStore.shared.record(record)
                let retry: (() -> Void)? = retryURLs.isEmpty ? nil : {
                    run(urls: retryURLs, format: format, options: optionsSnapshot, isCompression: isCompression)
                }
                CompletionPanel.shared.present(message: title, outputs: completed, detail: record.detail,
                                               comparisons: record.comparisons, retry: retry,
                                               symbol: wasCancelled ? "stop.circle" : (!failed.isEmpty ? "exclamationmark.circle" : "checkmark.circle.fill"))
            }
        }
    }
}

extension ToolRunner {
    /// 合并 PDF：把所有输入并成一份
    static func mergePDF(urls: [URL]) throws -> URL {
        guard let first = urls.first else {
            throw ConversionError.failed("没有选中文件")
        }
        let merged = PDFDocument()
        for url in urls {
            guard let doc = PDFDocument(url: url) else {
                throw ConversionError.failed("打不开 \(url.lastPathComponent)")
            }
            for index in 0..<doc.pageCount {
                if let page = doc.page(at: index) {
                    merged.insert(page, at: merged.pageCount)
                }
            }
        }
        guard merged.pageCount > 0 else {
            throw ConversionError.failed("没有可合并的页面")
        }
        return try Engine.export(first, suffix: "-合并", ext: "pdf") {
            guard merged.write(to: $0) else { throw ConversionError.failed("写出失败") }
        }
    }

    /// 拆分 PDF：一页一个文件，放进同名文件夹
    @discardableResult
    static func splitPDF(_ url: URL) throws -> [URL] {
        guard let doc = PDFDocument(url: url) else {
            throw ConversionError.failed("打不开 \(url.lastPathComponent)")
        }
        let base = url.deletingPathExtension().lastPathComponent
        var names = [String]()
        let folder = try Engine.export(url, suffix: "-拆页", ext: "") { dir in
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            for index in 0..<doc.pageCount {
                guard let page = doc.page(at: index) else { continue }
                let single = PDFDocument()
                single.insert(page, at: 0)
                let name = String(format: "%@-%03d.pdf", base, index + 1)
                guard single.write(to: dir.appendingPathComponent(name)) else {
                    throw ConversionError.failed("写出失败：\(name)")
                }
                names.append(name)
            }
        }
        return names.map { folder.appendingPathComponent($0) }
    }
}

enum ToolRunner {
    @MainActor
    static func run(urls: [URL], tool: ToolKind) {
        guard let first = urls.first else { return }
        switch tool {
        case .trimMedia: return DispatchQueue.main.async { TrimEditor.present(url: first) }
        case .redactImage: return DispatchQueue.main.async { RedactEditor.present(url: first) }
        case .compressImage: return DispatchQueue.main.async { CompressionPanel.present(urls: urls) }
        case .cropImage: return CropEditor.present(url: first)
        default: break
        }

        DispatchQueue.global(qos: .userInitiated).async {
            var failures: [String] = []
            var outputs: [URL] = []
            var comparisons: [OutputComparison] = []
            if tool == .mergePDF {
                do {
                    guard urls.count > 1 else { throw ConversionError.failed("合并需要至少两个 PDF") }
                    outputs = [try mergePDF(urls: urls)]
                } catch { failures.append(error.localizedDescription) }
            } else {
                for url in urls {
                    do {
                        let produced = try apply(tool, to: url)
                        outputs += produced
                        comparisons += produced.map { OutputComparison(source: url, output: $0) }
                    }
                    catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
                }
            }
            let completed = outputs
            let pairs = comparisons
            let errors = failures
            DispatchQueue.main.async {
                if !completed.isEmpty || errors.isEmpty {
                    Feedback.success(tool == .qrText ? "二维码内容已复制" : "\(tool.title)完成", outputs: completed, comparisons: pairs)
                }
                if !errors.isEmpty { Feedback.failure(errors) }
            }
        }
    }

    private static func apply(_ tool: ToolKind, to url: URL) throws -> [URL] {
        switch tool {
        case .cropImage, .redactImage, .trimMedia, .compressImage:
            break   // 交互式
        case .qrText:
            let codes = try QRReader.read(url)
            guard !codes.isEmpty else {
                throw ConversionError.failed("这张图里没有二维码")
            }
            let text = codes.joined(separator: "\n")
            DispatchQueue.main.sync {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            return []
        case .splitPDF:
            return try splitPDF(url)
        case .mergePDF:
            break   // 多文件，走 run(urls:) 的特例

        case .resizeSmall:
            guard let size = Engine.imagePixelSize(url) else { throw ConversionError.failed("读不到图片尺寸") }
            let target = max(Int(Double(max(size.width, size.height)) * 0.5), 1)
            return [try sips(url, ["-Z", "\(target)"], suffix: "-小图")]
        case .rotateRight:
            return [try sips(url, ["-r", "90"], suffix: "-旋转")]
        case .stripMetadata:
            guard let format = FormatCatalog.images.first(where: {
                $0.ext == url.pathExtension.lowercased()
            }) ?? FormatCatalog.images.first(where: { $0.ext == "png" }) else {
                throw ConversionError.unsupported("不支持的图片格式")
            }
            return [try ConversionService.convert(source: url, format: format,
                                                   to: url.deletingLastPathComponent(),
                                                   stripMetadata: true) { _ in }]

        case .toPDF:
            guard let format = FormatCatalog.all.first(where: { $0.ext == "pdf" }) else {
                throw ConversionError.unsupported("没有 PDF 目标")
            }
            return [try ConversionService.convert(source: url, format: format,
                                                   to: url.deletingLastPathComponent()) { _ in }]
        case .zipArchive:
            return [try Engine.export(url, suffix: "", ext: "zip") { dest in
                try Engine.convertArchive(source: url, destination: dest) { _ in }
            }]
        }
        return []
    }

    private static func sips(_ url: URL, _ args: [String], suffix: String) throws -> URL {
        guard let sips = Shell.which("sips") else {
            throw ConversionError.toolMissing("系统缺少 sips")
        }
        return try Engine.export(url, suffix: suffix) { destination in
            let result = try Shell.run(sips, args + [url.path, "--out", destination.path])
            guard result.status == 0 else {
                throw ConversionError.failed("处理失败：\(result.stderr.suffix(160))")
            }
        }
    }
}

// MARK: - 文件动作

enum ActionRunner {
    @MainActor
    static func run(urls: [URL], action: ActionKind) {
        switch action {
        case .airDrop:
            guard let service = NSSharingService(named: .sendViaAirDrop) else {
                Feedback.alert("这台 Mac 不支持隔空投送", button: "好")
                return
            }
            service.perform(withItems: urls)

        case .copy:
            let board = NSPasteboard.general
            board.clearContents()
            board.writeObjects(urls as [NSURL])

        case .move:
            let downloads = FileManager.default
                .urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            var failures: [String] = []
            for url in urls {
                let preferred = downloads.appendingPathComponent(url.lastPathComponent)
                let destination = Engine.available(preferred)
                do { try FileManager.default.moveItem(at: url, to: destination) }
                catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
            if !failures.isEmpty { Feedback.failure(failures) } else { Feedback.success("已移动") }

        case .copyPath:
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)

        case .terminal:
            guard let first = urls.first else { return }
            let directory = first.deletingLastPathComponent()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", "Terminal", directory.path]
            try? process.run()

        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }
}
