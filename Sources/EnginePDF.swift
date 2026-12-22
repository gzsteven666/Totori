import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import AppKit

extension Engine {
    // MARK: PDF → 图片 / 纯文本

    /// 多页文档逐页图片所在文件夹的名字，如“报告 - PNG 页面”
    static func pageFolderName(for source: URL, ext: String) -> String {
        "\(source.deletingPathExtension().lastPathComponent) - \(ext == "jpg" ? "JPEG" : ext.uppercased()) 页面"
    }

    /// 渲染倍率：2 倍即 144 dpi，A4 约 1190×1684 像素，屏幕查看与一般打印都够清晰。
    /// 超大页面（海报、工程图）把最长边限制在 8000 像素，避免一页就占用上百 MB 内存。
    static let pdfRenderScale: CGFloat = 2
    static let pdfMaxPixels: CGFloat = 8000

    /// 任意文档转逐页图片：PDF 直接渲染；其他文档先用 LibreOffice 转成临时 PDF（沿用 Excel 排版选项），再渲染。
    /// - Returns: 单页时是写好的图片 `file`；多页时是装着各页图片的 `folder`。
    static func convertToPageImages(source: URL, ext: String, file: URL, folder: URL,
                                    pageBaseName: String, layout: SpreadsheetPDFLayout,
                                    progress: @escaping (Double) -> Void) throws -> URL {
        // SVG 用系统直接画，不必启动 LibreOffice，也保留透明背景（PNG）
        let inputExt = FormatCatalog.effectiveExtension(of: source)
        if inputExt == "svg", (try? renderSVG(source, ext: ext, to: file)) == true {
            progress(1)
            return file
        }
        var pdf = source
        var render = progress
        if inputExt != "pdf" {
            pdf = folder.deletingLastPathComponent().appendingPathComponent("render-\(UUID().uuidString).pdf")
            // 转 PDF 占前六成进度，渲染占后四成
            try convertDocument(source: source, ext: "pdf", destination: pdf, layout: layout) { progress($0 * 0.6) }
            render = { progress(0.6 + $0 * 0.4) }
        }
        defer { if pdf != source { try? FileManager.default.removeItem(at: pdf) } }
        render(0.05)
        guard let document = CGPDFDocument(pdf as CFURL) else {
            throw ConversionError.failed("无法打开这个 PDF，文件可能已损坏")
        }
        if document.isEncrypted, !document.isUnlocked, !document.unlockWithPassword("") {
            throw ConversionError.failed("这个 PDF 有密码保护，无法转换")
        }
        let count = document.numberOfPages
        guard count > 0 else { throw ConversionError.failed("这个 PDF 没有页面") }

        let isFolder = count > 1
        let destination = isFolder ? folder : file
        if isFolder {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        }
        let digits = String(count).count
        // 只在调用线程读取 PDF。独立的位图可并行编码，进度和错误仍按页序交付。
        let token = ConversionCancellation.current
        var batch: [(CGImage, URL)] = []
        for number in 1...count {
            try token?.check()
            guard let page = document.page(at: number), let image = renderPDFPage(page) else {
                throw ConversionError.failed("第 \(number) 页渲染失败")
            }
            let name = String(format: "%0*d", digits, number)
            let target = isFolder ? destination.appendingPathComponent("\(pageBaseName)-\(name).\(ext)") : destination
            batch.append((image, target))
            // 最多三页；遇到大页面立即提交，避免同时保留多张海报。
            if number < count && batch.count < 3 && image.bytesPerRow * image.height <= 16 * 1024 * 1024 { continue }
            let jobs = batch
            let lock = NSLock()
            var errors = [Int: Error]()
            DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
                do {
                    try token?.check()
                    try writeBitmap(jobs[i].0, to: jobs[i].1, jpegQuality: 0.9)
                } catch {
                    lock.lock()
                    errors[i] = error
                    lock.unlock()
                }
            }
            for i in jobs.indices {
                try token?.check()
                if let error = errors[i] { throw error }
                render(0.05 + 0.95 * (Double(number - jobs.count + i + 1) / Double(count)))
            }
            batch.removeAll(keepingCapacity: true)
        }
        return destination
    }

    /// 按页面的裁切框和旋转角度渲染一页，白底（PDF 页面本来就是白纸，透明底在看图软件里会变成黑底或棋盘格）。
    static func renderPDFPage(_ page: CGPDFPage) -> CGImage? {
        let box = page.getBoxRect(.cropBox)
        let rotated = page.rotationAngle % 180 != 0
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        guard let (context, scale) = pageContext(size, opaque: true) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        // getDrawingTransform 会把裁切框按页面自带的旋转角度摆正，放进目标矩形
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                     rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private static func pageContext(_ size: CGSize, opaque: Bool) -> (CGContext, CGFloat)? {
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(pdfRenderScale, pdfMaxPixels / max(size.width, size.height))
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if opaque {
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (context, scale)
    }

    /// SVG 按自身尺寸的 2 倍渲染；系统读不了这个 SVG 时返回 false，调用方改走 LibreOffice。
    /// PNG 保留透明背景，JPEG 没有透明通道，铺白底。
    static func renderSVG(_ source: URL, ext: String, to target: URL) throws -> Bool {
        guard let image = NSImage(contentsOf: source), image.size.width > 0, image.size.height > 0 else { return false }
        guard let (context, _) = pageContext(image.size, opaque: ext == "jpg") else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: context.width, height: context.height))
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = context.makeImage() else { return false }
        try writeBitmap(rendered, to: target, jpegQuality: 0.9)
        return true
    }

    /// 只取文字，页与页之间空一行；扫描件这类没有文字层的 PDF 给出明确提示，而不是写出空文件。
    static func extractPDFText(source: URL, destination: URL) throws {
        guard let document = PDFDocument(url: source) else {
            throw ConversionError.failed("无法打开这个 PDF，文件可能已损坏")
        }
        if document.isLocked, !document.unlock(withPassword: "") {
            throw ConversionError.failed("这个 PDF 有密码保护，无法转换")
        }
        var pages: [String] = []
        for index in 0..<document.pageCount {
            try ConversionCancellation.current?.check()
            pages.append(document.page(at: index)?.string ?? "")
        }
        let text = pages.joined(separator: "\n\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConversionError.failed("这个 PDF 没有可提取的文字（可能是扫描件或纯图片）")
        }
        try text.write(to: destination, atomically: true, encoding: .utf8)
    }
}
