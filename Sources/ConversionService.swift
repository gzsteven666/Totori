import Foundation
import ImageIO

/// 主窗口与滚轮共用的转换出口。
///
/// 按引擎分三条串行队列：图片/压缩包、音视频（ffmpeg）、文档（LibreOffice）。
/// 同类批次排队，批内只对独立的单帧图片和纯音频开放有限并发。
/// 不同类任务互不等待，一个长视频不会再卡住后面的图片转换（见基准）。
/// 同名避让不再靠整体串行保证，而是在 `Engine.convert` 发布输出时原子占用文件名。
enum ConversionService {
    private static let imageQueue = DispatchQueue(label: "totori.conversion-service.image", qos: .userInitiated)
    private static let mediaQueue = DispatchQueue(label: "totori.conversion-service.media", qos: .userInitiated)
    /// 文档队列也用于整批文档的预转换，保证同一时刻只有一个 LibreOffice 在工作。
    private static let queue = DispatchQueue(label: "totori.conversion-service.document", qos: .userInitiated)

    private static func queue(for source: URL) -> DispatchQueue {
        switch FormatCatalog.kind(of: source) {
        case .media:    return mediaQueue
        case .document: return queue
        default:        return imageQueue
        }
    }

    static func convert(source: URL, format: OutputFormat, to directory: URL,
                        stripMetadata: Bool = false,
                        options: CompressionOptions = .none,
                        cancellation: ConversionCancellation? = nil,
                        progress: @escaping (Double) -> Void) throws -> URL {
        try cancellation?.check()
        return try queue(for: source).sync {
            // 等待队列时也可能已取消，不能在取得执行权后继续写出。
            try cancellation?.check()
            return try Engine.convert(source: source, format: format, to: directory,
                               stripMetadata: stripMetadata, options: options,
                               cancellation: cancellation, progress: progress)
        }
    }

    /// 单帧图片和独立音频按小组并行。同名、超大图片、视频和动画串行处理。
    static func groupWidth(_ urls: ArraySlice<URL>, format: OutputFormat, cancellation: ConversionCancellation) -> Int {
        let audio = format.kind == .media && FormatCatalog.audioOutputExts.contains(format.ext)
        guard urls.count > 1, audio || (format.kind == .image &&
                ["jpg","png","tiff","bmp","heic","webp"].contains(format.ext)) else { return 1 }
        let inputs = audio ? ["wav","aif","aiff","flac","mp3"] : ["jpg","jpeg","png","heic"]
        var names = [(stem: String, parent: String?)]()
        // cwebp 有独立的像素缓冲，将同组总预算减半。单张仍不超过 1200 万像素。
        var remaining = format.ext == "webp" ? 24_000_000 : 48_000_000
        let limit = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
        for (i, url) in urls.prefix(limit).enumerated() {
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            // 已有 a.webp 时，a 与 a 2 都可能选中 a 2.webp。a 2 和 a 3 之间仍可并行。
            let parent = stem.lastIndex(of: " ").flatMap { space in
                (Int(stem[stem.index(after: space)...]) ?? 0) > 1 ? String(stem[..<space]) : nil
            }
            guard !cancellation.isCancelled, inputs.contains(url.pathExtension.lowercased()),
                  !names.contains(where: { $0.stem == stem || $0.stem == parent || $0.parent == stem }) else {
                return max(1, i)
            }
            names.append((stem, parent))
            if audio { continue }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) == 1,
                  let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, w <= min(remaining, 12_000_000) / h else { return max(1, i) }
            remaining -= w * h
        }
        return min(limit, urls.count)
    }

    /// 图片和 PDF 页面共用同一套同步分组执行机制，调用方限定组宽。
    static func orderedMap<T>(_ count: Int, _ work: (Int) -> T) -> [T] {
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

    /// 调用者在后台队列执行。单组内并行编码，组间按顺序回报，取消后保留已发布的文件。
    @discardableResult
    static func batch(_ urls: [URL], format: OutputFormat, options: CompressionOptions,
                      cancellation: ConversionCancellation, strip: Bool = false, compress: Bool = false,
                      onPrepared: (DocumentPrefetch?) -> Void = { _ in },
                      directory: URL? = nil,
                      start: (Range<Int>) -> Void = { _ in },
                      progress: @escaping (Int, Double, Double) -> Void = { _,_,_ in },
                      finish: (Int, [ConversionResult]) -> Void = { _,_ in }) -> [ConversionResult] {
        let documents = format.kind == .document && !compress ? queue.sync {
            DocumentPrefetch(sources: urls, format: format, options: options, cancellation: cancellation)
        } : nil
        // 首个输出目录中的批量图片共用隔离区。同批不同目录仍就地写入，避免跨卷发布。
        let images: Engine.Workspace?
        if format.kind == .image, urls.count > 1, !cancellation.isCancelled {
            images = try? Engine.Workspace(directory ?? urls[0].deletingLastPathComponent())
        } else { images = nil }
        defer { withExtendedLifetime((documents, images)) {} }
        onPrepared(documents)
        var results: [ConversionResult] = []
        while results.count < urls.count {
            let base = results.count
            if cancellation.isCancelled {
                let skipped = urls[base...].map { ConversionResult(source: $0, outcome: .cancelled, outputSummary: nil) }
                finish(urls.count, skipped)
                results += skipped
                break
            }
            let width = groupWidth(urls[base...], format: format, cancellation: cancellation)
            let range = base..<(base + width)
            start(range)
            let lock = NSLock()
            var fractions = Array(repeating: 0.0, count: range.count)
            let completed = queue(for: urls[base]).sync {
                orderedMap(width) { offset in
                    let index = base + offset
                    let url = urls[index]
                    let outcome: ConversionResult.Outcome
                    var summary: ConversionOutputSummary?
                    do {
                        try cancellation.check()
                        let before = byteCount(url)
                        if compress && before == nil { throw ConversionError.failed("读不到文件大小：\(url.lastPathComponent)") }
                        let output = try Engine.convert(source: url, format: format,
                            to: directory ?? url.deletingLastPathComponent(), stripMetadata: strip,
                            options: options, cancellation: cancellation, images: images, preparedDocument: documents?.take(url)) { value in
                            lock.lock()
                            defer { lock.unlock() }
                            fractions[offset] = max(fractions[offset], min(1, value))
                            progress(index, fractions[offset], fractions.reduce(0,+) / Double(range.count))
                        }
                        if let before, let after = byteCount(output) {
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

    private static func byteCount(_ url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }
}
