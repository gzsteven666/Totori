import Foundation
import ImageIO

/// 主窗口、滚轮和压缩任务共用的值快照。重试复用计划，取消令牌只属于一次执行。
///
/// 按引擎分三条串行队列：图片/压缩包、音视频（ffmpeg）、文档（LibreOffice）。
/// 同类批次排队，独立文件可以并发准备和校验，画面编码仍逐个执行。
/// 不同类任务互不等待，一个长视频不会再卡住后面的图片转换（见基准）。
/// 同名避让不再靠整体串行保证，而是在 `ConversionPlan.write` 发布输出时原子占用文件名。
struct ConversionPlan: Sendable {
    let format: OutputFormat
    var options: CompressionOptions = .none
    var directory: URL?
    var stripMetadata = false
    var compress = false

    private static let imageQueue = DispatchQueue(label: "totori.conversion-service.image", qos: .userInitiated)
    private static let mediaQueue = DispatchQueue(label: "totori.conversion-service.media", qos: .userInitiated)
    /// 文档队列也用于整批文档的预转换，保证同一时刻只有一个 LibreOffice 在工作。
    private static let queue = DispatchQueue(label: "totori.conversion-service.document", qos: .userInitiated)

    static func queue(for source: URL) -> DispatchQueue {
        switch FormatCatalog.kind(of: source) {
        case .media:    return mediaQueue
        case .document: return queue
        default:        return imageQueue
        }
    }

    func convert(_ source: URL) throws -> URL {
        let cancellation = ConversionCancellation.current
        try cancellation?.check()
        return try Self.queue(for: source).sync {
            try write(source, cancellation: cancellation)
        }
    }

    struct BatchResources {
        let documents: DocumentPrefetch?
        let images: Engine.Workspace?
        let encoder = NSLock()
    }

    /// 独立图片、纯音频和小视频分组处理。同名文件、大文件和动画串行。
    /// 已读取像素尺寸的单帧图只交给对应的编码器一次。nil 表示沿用普通读入路径。
    func group(_ urls: ArraySlice<URL>, cancellation: ConversionCancellation) -> [CGImageSource?] {
        guard urls.count > 1 else { return [nil] }
        let inputs: [String]
        var limit = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
        let video = format.kind == .media && Engine.embeddedSubtitleContainers.contains(format.outputExtension)
        if video {
            inputs = ["mp4","mov","m4v","mkv","webm"]
            limit = min(4, limit)
        } else if format.kind == .media && FormatCatalog.audioOutputExts.contains(format.ext) {
            inputs = ["wav","aif","aiff","flac","mp3"]
        } else if format.kind == .image && ["jpg","png","tiff","bmp","heic","webp"].contains(format.ext) {
            inputs = ["jpg","jpeg","png","heic"]
        } else { return [nil] }
        var prepared = [CGImageSource?]()
        var names = [(stem: String, parent: String?)]()
        // cwebp 有独立的像素缓冲，将同组总预算减半。单张仍不超过 1200 万像素。
        var remaining = format.ext == "webp" ? 24_000_000 : 48_000_000
        for url in urls.prefix(limit) {
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            // 已有 a.webp 时，a 与 a 2 都可能选中 a 2.webp。a 2 和 a 3 之间仍可并行。
            let parent = stem.lastIndex(of: " ").flatMap { space in
                (Int(stem[stem.index(after: space)...]) ?? 0) > 1 ? String(stem[..<space]) : nil
            }
            guard !cancellation.isCancelled, inputs.contains(url.pathExtension.lowercased()),
                  !names.contains(where: { $0.stem == stem || $0.stem == parent || $0.parent == stem }) else {
                break
            }
            if video, (Engine.byteCount(url.resolvingSymlinksInPath()) ?? .max) > 32 * 1024 * 1024 { break }
            names.append((stem, parent))
            if format.kind == .media { prepared.append(nil); continue }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) == 1,
                  let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, w <= min(remaining, 12_000_000) / h else { break }
            prepared.append(source)
            remaining -= w * h
        }
        return prepared.isEmpty ? [nil] : prepared
    }

    /// 调用者在后台队列执行。单组内并行编码，组间按顺序回报，取消后保留已发布的文件。
    @discardableResult
    func batch(_ urls: [URL], cancellation: ConversionCancellation = ConversionCancellation(),
               onPrepared: (DocumentPrefetch?) -> Void = { _ in },
               start: (Range<Int>) -> Void = { _ in },
               progress: @escaping (Int, Double, Double) -> Void = { _,_,_ in },
               finish: (Int, [ConversionResult]) -> Void = { _,_ in }) -> [ConversionResult] {
        let documents = format.kind == .document && !compress ? Self.queue.sync {
            DocumentPrefetch(sources: urls, format: format, options: options, cancellation: cancellation)
        } : nil
        // 首个输出目录中的批量图片共用隔离区。同批不同目录仍就地写入，避免跨卷发布。
        let images: Engine.Workspace?
        if format.kind == .image, urls.count > 1, !cancellation.isCancelled {
            images = try? Engine.Workspace(directory ?? urls[0].deletingLastPathComponent())
        } else { images = nil }
        let resources = BatchResources(documents: documents, images: images)
        defer { withExtendedLifetime(resources) {} }
        onPrepared(documents)
        var results: [ConversionResult] = []
        results.reserveCapacity(urls.count)
        while results.count < urls.count {
            let base = results.count
            if cancellation.isCancelled {
                let skipped = urls[base...].map { ConversionResult(source: $0, outcome: .cancelled, outputSummary: nil) }
                finish(urls.count, skipped)
                results += skipped
                break
            }
            let prepared = group(urls[base...], cancellation: cancellation)
            let width = prepared.count
            let range = base..<(base + width)
            start(range)
            let lock = NSLock()
            var fractions = Array(repeating: 0.0, count: range.count)
            let completed = Self.queue(for: urls[base]).sync {
                orderedMap(width) { offset in
                    let index = base + offset
                    let url = urls[index]
                    let outcome: ConversionResult.Outcome
                    var summary: ConversionOutputSummary?
                    do {
                        try cancellation.check()
                        let before = Engine.byteCount(url)
                        if compress && before == nil { throw ConversionError.failed("读不到文件大小：\(url.lastPathComponent)") }
                        let output = try write(url, cancellation: cancellation, batch: resources, preparedImage: prepared[offset]) { value in
                            lock.lock()
                            defer { lock.unlock() }
                            fractions[offset] = max(fractions[offset], min(1, value))
                            progress(index, fractions[offset], fractions.reduce(0,+) / Double(range.count))
                        }
                        if let before, let after = Engine.byteCount(output) {
                            summary = ConversionOutputSummary(sourceExtension: url.pathExtension,
                                outputExtension: output.pathExtension, sourceBytes: before, outputBytes: after)
                        } else if compress { throw ConversionError.failed("读不到压缩后文件大小") }
                        if compress, let summary, !summary.isSmaller {
                            try FileManager.default.removeItem(at: output)
                            outcome = .keptOriginal
                        } else { outcome = .converted(output) }
                    } catch is CancellationError { outcome = .cancelled }
                    catch { outcome = .failed(error.localizedDescription) }
                    return ConversionResult(source: url, outcome: outcome, outputSummary: summary)
                }
            }
            finish(range.upperBound, completed)
            results += completed
        }
        return results
    }

}

/// 独立文件和 PDF 页面共用同一套同步分组执行机制，调用方限定组宽。
func orderedMap<T>(_ count: Int, _ work: (Int) -> T) -> [T] {
    if count == 1 { return [work(0)] }
    let lock = NSLock()
    var slots = Array<T?>(repeating: nil, count: count)
    DispatchQueue.concurrentPerform(iterations: count) { i in
        let result = work(i)
        lock.lock()
        slots[i] = result
        lock.unlock()
    }
    return slots.map { $0! }
}
