import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import AVFoundation

/// 无 GUI 的转换自检：`Totori --selftest`
enum SelfTest {

    struct Case {
        let label: String
        let source: String        // fixture key
        let formatKey: String     // OutputFormat.ext
        let expectedExt: String
    }

    static func run() -> Int32 {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("totori-selftest-\(getpid())")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let outDir = root.appendingPathComponent("out")
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        print("== Totori 自检 ==")
        print("工作目录：\(root.path)")
        print("")

        var fixtures: [String: URL] = [:]
        var setupFailures: [String] = []

        // 1. 造样本
        let png = root.appendingPathComponent("sample.png")
        if makePNG(at: png) { fixtures["png"] = png } else { setupFailures.append("生成 sample.png") }

        for (key, fmt) in [("jpg", "jpeg"), ("heic", "heic"), ("tiff", "tiff")] {
            let target = root.appendingPathComponent("sample.\(key)")
            if let sips = Shell.which("sips"),
               let png = fixtures["png"],
               let r = try? Shell.run(sips, ["-s", "format", fmt, png.path, "--out", target.path]),
               r.status == 0, fm.fileExists(atPath: target.path) {
                fixtures[key] = target
            } else {
                setupFailures.append("生成 sample.\(key)（sips）")
            }
        }

        let txt = root.appendingPathComponent("sample.txt")
        try? "Totori自检\n第二行文本。\n".write(to: txt, atomically: true, encoding: .utf8)
        fixtures["txt"] = txt

        let svg = outDir.appendingPathComponent("sample.svg")
        try? """
        <svg xmlns="http://www.w3.org/2000/svg" width="160" height="100">
          <rect width="160" height="100" fill="#6fc3f2"/>
          <circle cx="80" cy="50" r="30" fill="#ffffff"/>
        </svg>
        """.write(to: svg, atomically: true, encoding: .utf8)
        fixtures["svg"] = svg

        let docx = root.appendingPathComponent("sample.docx")
        if let textutil = Shell.which("textutil"),
           let r = try? Shell.run(textutil, ["-convert", "docx", "-output", docx.path, txt.path]),
           r.status == 0, fm.fileExists(atPath: docx.path) {
            fixtures["docx"] = docx
        } else {
            setupFailures.append("生成 sample.docx（textutil）")
        }

        let mp4 = root.appendingPathComponent("sample.mp4")
        if let ffmpeg = Shell.which("ffmpeg"),
           let r = try? Shell.run(ffmpeg, [
               "-hide_banner", "-y",
               "-f", "lavfi", "-i", "testsrc=size=320x240:rate=15",
               "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
               "-t", "1", "-pix_fmt", "yuv420p", "-c:v", "h264_videotoolbox",
               "-c:a", "aac", "-shortest", mp4.path,
           ]), r.status == 0, fm.fileExists(atPath: mp4.path) {
            fixtures["mp4"] = mp4
        } else {
            setupFailures.append("生成 sample.mp4（ffmpeg）")
        }

        let zip = root.appendingPathComponent("sample.zip")
        if let ditto = Shell.which("ditto"),
           let png = fixtures["png"],
           let r = try? Shell.run(ditto, ["-c", "-k", "--keepParent", png.path, zip.path]),
           r.status == 0 {
            fixtures["zip"] = zip
        } else {
            setupFailures.append("生成 sample.zip（ditto）")
        }

        // 新增输入格式：用系统 ImageIO 从 sample.png 写出 PSD / EXR / TGA / JP2
        for (key, type) in [("psd", "com.adobe.photoshop-image"), ("exr", "com.ilm.openexr-image"),
                            ("tga", "com.truevision.tga-image"), ("jp2", "public.jpeg-2000")] {
            let target = root.appendingPathComponent("sample.\(key)")
            if let png = fixtures["png"], reencode(png, to: target, type: type) {
                fixtures[key] = target
            } else {
                setupFailures.append("生成 sample.\(key)（ImageIO）")
            }
        }

        let csv = root.appendingPathComponent("表格.csv")
        try? "名称,数量,备注\n苹果,3,\"红, 甜\"\n梨,5,脆\n".write(to: csv, atomically: true, encoding: .utf8)
        fixtures["csv"] = csv
        // 足够长的纯文本，排版后超过一页，用来测多页文档转逐页图片
        let longText = root.appendingPathComponent("长文.txt")
        try? (1...160).map { "第 \($0) 行：Totori 逐页图片自检。" }.joined(separator: "\n")
            .write(to: longText, atomically: true, encoding: .utf8)
        fixtures["longtxt"] = longText

        if let ffmpeg = Shell.which("ffmpeg"), let mp4 = fixtures["mp4"] {
            let ts = root.appendingPathComponent("sample.ts")
            if let r = try? Shell.run(ffmpeg, ["-hide_banner", "-y", "-i", mp4.path, "-c", "copy", "-f", "mpegts", ts.path]),
               r.status == 0, fm.fileExists(atPath: ts.path) {
                fixtures["ts"] = ts
            } else { setupFailures.append("生成 sample.ts（ffmpeg）") }
            let caf = root.appendingPathComponent("sample.caf")
            if let r = try? Shell.run(ffmpeg, ["-hide_banner", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
                                               "-c:a", "pcm_s16le", caf.path]),
               r.status == 0, fm.fileExists(atPath: caf.path) {
                fixtures["caf"] = caf
            } else { setupFailures.append("生成 sample.caf（ffmpeg）") }
        }

        // 第二、三组：动图 GIF（ffmpeg 生成，奇数宽高测偶数修正）、7z 与单个 .gz 压缩文件
        if let ffmpeg = Shell.which("ffmpeg") {
            let gif = root.appendingPathComponent("anim.gif")
            if let r = try? Shell.run(ffmpeg, ["-hide_banner", "-y", "-f", "lavfi", "-i", "testsrc=size=161x99:rate=10",
                                               "-t", "1", gif.path]),
               r.status == 0, fm.fileExists(atPath: gif.path) {
                fixtures["gif"] = gif
            } else { setupFailures.append("生成 anim.gif（ffmpeg）") }
        }
        if let bsdtar = Shell.which("bsdtar"), let gzip = Shell.which("gzip") {
            let tree = root.appendingPathComponent("tree")
            try? fm.createDirectory(at: tree.appendingPathComponent("sub"), withIntermediateDirectories: true)
            try? "hello".write(to: tree.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            try? "中文".write(to: tree.appendingPathComponent("sub/b.txt"), atomically: true, encoding: .utf8)
            let sevenZip = root.appendingPathComponent("pack.7z")
            let gz = root.appendingPathComponent("notes.txt.gz")
            if let r = try? Shell.run(bsdtar, ["--format", "7zip", "-cf", sevenZip.path, "-C", tree.path, "."]), r.status == 0 {
                fixtures["7z"] = sevenZip
            } else { setupFailures.append("生成 pack.7z（bsdtar）") }
            if let r = try? Shell.run(gzip, ["-c", tree.appendingPathComponent("a.txt").path], stdoutTo: gz), r.status == 0 {
                fixtures["gz"] = gz
            } else { setupFailures.append("生成 notes.txt.gz（gzip）") }
        }

        if !setupFailures.isEmpty {
            print("✕ 样本准备失败：")
            setupFailures.forEach { print("   - \($0)") }
            print("")
        }

        // 2. 用例
        var cases: [Case] = [
            .init(label: "PNG → WebP",   source: "png",  formatKey: "webp", expectedExt: "webp"),
            .init(label: "JPG → HEIC",   source: "jpg",  formatKey: "heic", expectedExt: "heic"),
            .init(label: "HEIC → JPG",   source: "heic", formatKey: "jpg",  expectedExt: "jpg"),
            .init(label: "JPG → PDF",    source: "jpg",  formatKey: "pdf",  expectedExt: "pdf"),
            .init(label: "TXT → PDF",    source: "txt",  formatKey: "pdf",  expectedExt: "pdf"),
            .init(label: "DOCX → PDF",   source: "docx", formatKey: "pdf",  expectedExt: "pdf"),
            .init(label: "MP4 → WebM",   source: "mp4",  formatKey: "webm", expectedExt: "webm"),
            .init(label: "MP4 → MP3",    source: "mp4",  formatKey: "mp3",  expectedExt: "mp3"),
            .init(label: "ZIP → ZIP",    source: "zip",  formatKey: "zip",  expectedExt: "zip"),
            .init(label: "SVG → PNG",    source: "svg",  formatKey: "png",  expectedExt: "png"),
            .init(label: "SVG → PDF",    source: "svg",  formatKey: "pdf",  expectedExt: "pdf"),
            .init(label: "TXT → MD",     source: "txt",  formatKey: "md",   expectedExt: "md"),
            .init(label: "JPG → BMP",    source: "jpg",  formatKey: "bmp",  expectedExt: "bmp"),
            .init(label: "MP4 → MKV",    source: "mp4",  formatKey: "mkv",  expectedExt: "mkv"),
            .init(label: "MP4 → WMV",    source: "mp4",  formatKey: "wmv",  expectedExt: "wmv"),
            .init(label: "MP4 → FLAC",   source: "mp4",  formatKey: "flac", expectedExt: "flac"),
            .init(label: "MP4 → AIFF",   source: "mp4",  formatKey: "aiff", expectedExt: "aiff"),
            .init(label: "PSD → PNG",    source: "psd",  formatKey: "png",  expectedExt: "png"),
            .init(label: "EXR → PNG",    source: "exr",  formatKey: "png",  expectedExt: "png"),
            .init(label: "TGA → JPG",    source: "tga",  formatKey: "jpg",  expectedExt: "jpg"),
            .init(label: "JP2 → PNG",    source: "jp2",  formatKey: "png",  expectedExt: "png"),
            .init(label: "CSV → Excel",  source: "csv",  formatKey: "xlsx", expectedExt: "xlsx"),
            .init(label: "CSV → ODS",    source: "csv",  formatKey: "ods",  expectedExt: "ods"),
            .init(label: "DOCX → PNG",   source: "docx", formatKey: "png",  expectedExt: "png"),
            .init(label: "TS → MP4",     source: "ts",   formatKey: "mp4",  expectedExt: "mp4"),
            .init(label: "CAF → MP3",    source: "caf",  formatKey: "mp3",  expectedExt: "mp3"),
        ]

        // 系统 ImageIO 不能编码 AVIF 时（如部分虚拟机），不应作为失败；也不会向用户提供该选项
        if FormatCatalog.canWriteImage("avif") {
            cases.append(.init(label: "JPG → AVIF", source: "jpg", formatKey: "avif", expectedExt: "avif"))
        } else {
            print("JPG → AVIF                     跳过    当前系统不能编码 AVIF")
        }

        var pass = 0
        var fail = 0
        var failures: [String] = []

        print("用例                            结果    输出")
        print("-------------------------------------------------------------")

        for item in cases {
            guard let source = fixtures[item.source] else {
                print("\(pad(item.label)) 跳过    缺少样本")
                continue
            }
            guard let format = FormatCatalog.all.first(where: { $0.ext == item.formatKey }) else {
                print("\(pad(item.label)) 跳过    未知格式")
                continue
            }

            let start = Date()
            do {
                let output = try Engine.convert(source: source, format: format, to: outDir) { _ in }
                let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let ok = output.pathExtension.lowercased() == item.expectedExt && size > 0
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                if ok {
                    pass += 1
                    print("\(pad(item.label)) ✓        \(output.lastPathComponent) (\(size) B, \(ms) ms)")
                } else {
                    fail += 1
                    failures.append("\(item.label)：输出不合预期（\(output.lastPathComponent), \(size) B）")
                    print("\(pad(item.label)) ✕        \(output.lastPathComponent) (\(size) B)")
                }
            } catch {
                fail += 1
                let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                failures.append("\(item.label)：\(message)")
                print("\(pad(item.label)) ✕        \(message)")
            }
        }

        // 3. 同名避让
        if let png = fixtures["png"],
           let webp = FormatCatalog.images.first(where: { $0.ext == "webp" }) {
            do {
                let first = try Engine.convert(source: png, format: webp, to: outDir) { _ in }
                let second = try Engine.convert(source: png, format: webp, to: outDir) { _ in }
                if first.lastPathComponent != second.lastPathComponent,
                   FileManager.default.fileExists(atPath: second.path) {
                    pass += 1
                    print("\(pad("同名避让")) ✓        \(second.lastPathComponent)")
                } else {
                    fail += 1
                    failures.append("同名避让：第二次输出覆盖了第一次")
                    print("\(pad("同名避让")) ✕        同名文件被覆盖")
                }
            } catch {
                fail += 1
                failures.append("同名避让：\(error)")
                print("\(pad("同名避让")) ✕        \(error)")
            }
        }

        // 4. 批量
        let batch = ["png", "jpg", "tiff"].compactMap { fixtures[$0] }
        if batch.count >= 2, let pngFmt = FormatCatalog.images.first(where: { $0.ext == "png" }) {
            var okCount = 0
            for source in batch {
                if let _ = try? Engine.convert(source: source, format: pngFmt, to: outDir, progress: { _ in }) {
                    okCount += 1
                }
            }
            if okCount == batch.count {
                pass += 1
                print("\(pad("批量转换")) ✓        \(okCount) 个文件")
            } else {
                fail += 1
                failures.append("批量转换：\(okCount)/\(batch.count) 成功")
                print("\(pad("批量转换")) ✕        \(okCount)/\(batch.count)")
            }
        }

        // 标注：涂黑 + 画笔都要能落盘
        if let png = fixtures["png"], let image = NSImage(contentsOf: png) {
            let ok: Bool = MainActor.assumeIsolated {
                let model = RedactModel(url: png, image: image)
                model.rects = [CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3)]
                model.strokes = [[CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.7, y: 0.55)]]
                guard let out = try? model.render() else { return false }
                return TrimExport.size(out) > 0
            }
            if ok { pass += 1 } else { fail += 1; failures.append("标注渲染失败") }
            print("\(pad("标注（涂黑+画笔）")) \(ok ? "✓" : "✕")")
        }

        // 修剪：截 0.3 秒，确认产物时长变短
        if let mp4 = fixtures["mp4"] {
            do {
                let original = TrimExport.duration(mp4)
                let trimmed = try TrimExport.run(url: mp4, start: 0.1, end: 0.4, isAudioOnly: false)
                let after = TrimExport.duration(trimmed)
                let ok = after > 0 && after < original
                if ok { pass += 1 } else { fail += 1; failures.append("修剪后时长没有变短") }
                print("\(pad("视频修剪")) \(ok ? "✓" : "✕")        \(String(format: "%.2f", original))s → \(String(format: "%.2f", after))s")
            } catch {
                fail += 1; failures.append("修剪失败：\(error)")
                print("\(pad("视频修剪")) ✕        \(error)")
            }
        }

        // 压缩预设：同一张图，最小体积档必须比原图小
        if let jpg = fixtures["jpg"] {
            let original = (try? FileManager.default.attributesOfItem(atPath: jpg.path)[.size] as? Int64) ?? 0
            let jpgFormat = FormatCatalog.all.first { $0.ext == "jpg" }
            if let jpgFormat {
                do {
                    let output = try Engine.convert(source: jpg, format: jpgFormat, to: outDir,
                                                    options: CompressionOptions.make(.smaller)) { _ in }
                    let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int64) ?? 0
                    let ok = size > 0 && size < original
                    if ok { pass += 1 } else { fail += 1; failures.append("压缩没有变小") }
                    print("\(pad("压缩（最小体积）")) \(ok ? "✓" : "✕")        \(original) → \(size) B")
                } catch {
                    fail += 1; failures.append("压缩失败：\(error)")
                }
            }
        }

        // 二维码：生成 → 识别 → 比对
        if let code = QRReader.makeCode("https://example.com/totori"), !code.size.equalTo(.zero) {
            let url = outDir.appendingPathComponent("qr-fixture.png")
            if let tiff = code.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: url)
                do {
                    let codes = try QRReader.read(url)
                    let ok = codes.first == "https://example.com/totori"
                    if ok { pass += 1 } else { fail += 1; failures.append("二维码识别结果不对：\(codes)") }
                    print("\(pad("二维码识别")) \(ok ? "✓" : "✕")        读到 \(codes.first ?? "-")")
                } catch {
                    fail += 1
                    failures.append("二维码识别失败：\(error)")
                }
            }
        }

        // PDF 合并 / 拆分
        if let txt = fixtures["txt"],
           let pdfFormat = FormatCatalog.all.first(where: { $0.ext == "pdf" }) {
            do {
                let a = try Engine.convert(source: txt, format: pdfFormat, to: outDir) { _ in }
                let b = try Engine.convert(source: txt, format: pdfFormat, to: outDir) { _ in }
                let merged = try ToolRunner.mergePDF(urls: [a, b])
                let mergedDoc = PDFDocument(url: merged)
                let mergedOK = (mergedDoc?.pageCount ?? 0) == 2
                if mergedOK { pass += 1 } else { fail += 1; failures.append("PDF 合并：页数不对") }
                print("\(pad("PDF 合并")) \(mergedOK ? "✓" : "✕")        共 \(mergedDoc?.pageCount ?? 0) 页")

                try ToolRunner.splitPDF(merged)
                let folder = merged.deletingLastPathComponent()
                    .appendingPathComponent("\(merged.deletingPathExtension().lastPathComponent)-拆页")
                let parts = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.count ?? 0
                let splitOK = parts == 2
                if splitOK { pass += 1 } else { fail += 1; failures.append("PDF 拆分：得到 \(parts) 份") }
                print("\(pad("PDF 拆分")) \(splitOK ? "✓" : "✕")        拆出 \(parts) 份")
            } catch {
                fail += 1
                failures.append("PDF 合并/拆分：\(error)")
                print("\(pad("PDF 合并/拆分")) ✕        \(error)")
            }
        }

        // 竖拍照片（EXIF 方向 6）转 WebP：输出必须是转正后的竖图
        if let sips = Shell.which("sips"),
           let webp = FormatCatalog.images.first(where: { $0.ext == "webp" }) {
            let rotated = root.appendingPathComponent("rotated.jpg")
            var detail = "无法生成方向样本"
            var ok = false
            if makeRotatedJPEG(at: rotated) {
                do {
                    let out = try Engine.convert(source: rotated, format: webp, to: outDir) { _ in }
                    let r = try Shell.run(sips, ["-g", "pixelWidth", "-g", "pixelHeight", out.path],
                                          captureOutput: true)
                    func value(_ key: String) -> Int? {
                        r.stdout.split(separator: "\n").first { $0.contains(key) }
                            .flatMap { Int($0.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "") }
                    }
                    let w = value("pixelWidth") ?? 0, h = value("pixelHeight") ?? 0
                    ok = w == 100 && h == 200
                    detail = "\(w)×\(h)（期望 100×200）"
                } catch { detail = "\(error)" }
            }
            if ok { pass += 1 } else { fail += 1; failures.append("WebP 方向：\(detail)") }
            print("\(pad("竖图 → WebP 方向")) \(ok ? "✓" : "✕")        \(detail)")
        }

        // AVIF/BMP/GIF/JP2 与 PNG/JPEG 走同一条管线：竖图方向正确、遵守清元数据与缩边、JP2 能写出
        do {
            let rotated = root.appendingPathComponent("rotated.jpg")
            var problems: [String] = []
            func displayed(_ url: URL) -> (Int, Int)? {
                guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let t = CGImageSourceCreateThumbnailAtIndex(s, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1000] as CFDictionary) else { return nil }
                return (t.width, t.height)
            }
            if makeRotatedJPEG(at: rotated) {
                for ext in ["avif", "bmp", "gif", "jp2"] where FormatCatalog.canWriteImage(ext) {
                    guard let format = FormatCatalog.images.first(where: { $0.ext == ext }) else { continue }
                    do {
                        let plain = try Engine.convert(source: rotated, format: format, to: outDir) { _ in }
                        if let size = displayed(plain), size != (100, 200) { problems.append("\(ext) 方向 \(size)") }
                        let stripped = try Engine.convert(source: rotated, format: format, to: outDir,
                                                          stripMetadata: true) { _ in }
                        if let size = displayed(stripped), size != (100, 200) { problems.append("\(ext) 清元数据后方向 \(size)") }
                        var small = CompressionOptions.none
                        small.maxSide = 50
                        let scaled = try Engine.convert(source: rotated, format: format, to: outDir,
                                                        options: small) { _ in }
                        if let size = displayed(scaled), max(size.0, size.1) > 50 { problems.append("\(ext) 未缩边 \(size)") }
                    } catch { problems.append("\(ext)：\((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
                }
            } else { problems.append("无法生成方向样本") }
            if problems.isEmpty { pass += 1 } else { fail += 1; failures.append("AVIF/BMP/GIF/JP2 选项：\(problems.joined(separator: "；"))") }
            print("\(pad("AVIF/BMP/GIF/JP2 选项")) \(problems.isEmpty ? "✓" : "✕")        \(problems.isEmpty ? "方向、清元数据、缩边均生效" : problems.joined(separator: "；"))")
        }

        // 视频码率按分辨率自适应：1080p30 与旧固定值（6M）接近，4K 更高、小分辨率更低，且不超过源码率
        do {
            let hd = Engine.adaptiveVideoBitrate(width: 1920, height: 1080, fps: 30, sourceBitsPerSecond: nil, bitsPerPixel: 0.1)
            let uhd = Engine.adaptiveVideoBitrate(width: 3840, height: 2160, fps: 30, sourceBitsPerSecond: nil, bitsPerPixel: 0.1)
            let sd = Engine.adaptiveVideoBitrate(width: 640, height: 480, fps: 30, sourceBitsPerSecond: nil, bitsPerPixel: 0.1)
            let capped = Engine.adaptiveVideoBitrate(width: 1920, height: 1080, fps: 30, sourceBitsPerSecond: 2_000_000, bitsPerPixel: 0.1)
            let floor = Engine.adaptiveVideoBitrate(width: 160, height: 120, fps: 15, sourceBitsPerSecond: nil, bitsPerPixel: 0.1)
            let parsed = Engine.parseProbe(json: """
                {"streams":[{"codec_type":"video","width":1280,"height":720,"r_frame_rate":"30000/1001","bit_rate":"3500000"}],
                 "format":{"duration":"12.5"}}
                """)
            let ok = (5_500_000...6_900_000).contains(hd) && uhd > 20_000_000 && sd < 1_500_000
                && capped == 2_000_000 && floor == 500_000
                && parsed.width == 1280 && parsed.height == 720 && parsed.duration == 12.5
                && parsed.videoBitsPerSecond == 3_500_000 && abs((parsed.fps ?? 0) - 29.97) < 0.01
            let detail = "1080p=\(hd / 1000)k 4K=\(uhd / 1000)k 480p=\(sd / 1000)k"
            if ok { pass += 1 } else { fail += 1; failures.append("视频码率自适应：\(detail) 封顶=\(capped) 下限=\(floor) 解析=\(parsed)") }
            print("\(pad("视频码率自适应")) \(ok ? "✓" : "✕")        \(detail)")
        }

        // 多音轨：mp4/mkv 输出保留全部音轨；无音轨的源也能转成视频
        if let ffmpeg = Shell.which("ffmpeg"), let ffprobe = Shell.which("ffprobe") {
            let twoAudio = root.appendingPathComponent("two-audio.mp4")
            let silent = root.appendingPathComponent("silent.mp4")
            func audioStreams(_ url: URL) -> Int {
                let r = try? Shell.run(ffprobe, ["-v", "error", "-select_streams", "a", "-show_entries",
                                                 "stream=index", "-of", "csv=p=0", url.path], captureOutput: true)
                return r?.stdout.split(separator: "\n").count ?? -1
            }
            var problems: [String] = []
            let made = (try? Shell.run(ffmpeg, [
                "-hide_banner", "-y",
                "-f", "lavfi", "-i", "testsrc=size=320x240:rate=15",
                "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
                "-f", "lavfi", "-i", "sine=frequency=880:duration=1",
                "-map", "0:v", "-map", "1:a", "-map", "2:a", "-t", "1", "-pix_fmt", "yuv420p",
                "-c:v", "h264_videotoolbox", "-c:a", "aac", twoAudio.path,
            ]).status == 0) ?? false
            let madeSilent = (try? Shell.run(ffmpeg, [
                "-hide_banner", "-y", "-f", "lavfi", "-i", "testsrc=size=320x240:rate=15", "-t", "1",
                "-pix_fmt", "yuv420p", "-c:v", "h264_videotoolbox", silent.path,
            ]).status == 0) ?? false
            if made && madeSilent && audioStreams(twoAudio) == 2 {
                for ext in ["mp4", "mov", "mkv", "webm"] {
                    guard let format = FormatCatalog.medias.first(where: { $0.ext == ext }) else { continue }
                    do {
                        let out = try Engine.convert(source: twoAudio, format: format, to: outDir) { _ in }
                        let count = audioStreams(out)
                        if count != 2 { problems.append("\(ext) 音轨 \(count)/2") }
                    } catch { problems.append("\(ext)：\((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
                }
                if let mp4 = FormatCatalog.medias.first(where: { $0.ext == "mp4" }) {
                    do { _ = try Engine.convert(source: silent, format: mp4, to: outDir) { _ in } }
                    catch { problems.append("无音轨源转 mp4：\((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
                }
            } else { problems.append("无法生成多音轨样本") }
            if problems.isEmpty { pass += 1 } else { fail += 1; failures.append("多音轨：\(problems.joined(separator: "；"))") }
            print("\(pad("多音轨保留")) \(problems.isEmpty ? "✓" : "✕")        \(problems.isEmpty ? "mp4/mov/mkv/webm 均保留 2 条音轨" : problems.joined(separator: "；"))")
        }

        // 复用的文档引擎配置被写坏（例如转换中途被取消）时，应自动改用干净配置并恢复
        if FileManager.default.isExecutableFile(atPath: "/Applications/LibreOffice.app/Contents/MacOS/soffice") || Shell.which("soffice") != nil, let docx = fixtures["docx"],
           let pdf = FormatCatalog.documents.first(where: { $0.ext == "pdf" }) {
            var detail = ""
            var ok = false
            do {
                _ = try Engine.convert(source: docx, format: pdf, to: outDir) { _ in }   // 确保配置已存在
                let settings = Engine.sharedProfile.appendingPathComponent("user/registrymodifications.xcu")
                try "damaged <<<".write(to: settings, atomically: true, encoding: .utf8)
                let recovered = try Engine.convert(source: docx, format: pdf, to: outDir) { _ in }
                let healed = try Engine.convert(source: docx, format: pdf, to: outDir) { _ in }
                ok = FileManager.default.fileExists(atPath: recovered.path)
                    && FileManager.default.fileExists(atPath: healed.path)
                detail = ok ? "损坏后转换成功，配置已重建" : "输出缺失"
            } catch { detail = "\((error as? LocalizedError)?.errorDescription ?? "\(error)")" }
            if ok { pass += 1 } else { fail += 1; failures.append("文档引擎配置损坏恢复：\(detail)") }
            print("\(pad("文档引擎配置损坏恢复")) \(ok ? "✓" : "✕")        \(detail)")
        }

        // 同批文档一次启动转换：命中暂存的文件不再单独启动；同名文件与被改动的文件走单独流程
        if FileManager.default.isExecutableFile(atPath: "/Applications/LibreOffice.app/Contents/MacOS/soffice")
            || Shell.which("soffice") != nil,
           let textutil = Shell.which("textutil"),
           let pdf = FormatCatalog.documents.first(where: { $0.ext == "pdf" }) {
            let batchRoot = root.appendingPathComponent("doc-batch")
            var detail = ""
            var ok = false
            do {
                var sources: [URL] = []
                for (folder, name) in [("a", "one"), ("a", "two"), ("a", "three"), ("b", "dup"), ("c", "dup")] {
                    let dir = batchRoot.appendingPathComponent(folder)
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    let text = dir.appendingPathComponent("\(name).txt")
                    try "批量文档 \(folder)/\(name)\n".write(to: text, atomically: true, encoding: .utf8)
                    let docx = dir.appendingPathComponent("\(name).docx")
                    _ = try Shell.run(textutil, ["-convert", "docx", "-output", docx.path, text.path])
                    sources.append(docx)
                }
                let target = batchRoot.appendingPathComponent("out")
                let before = DocumentPrefetch.hits
                ConversionService.prefetchDocuments(sources: sources, format: pdf, options: .none)
                var outputs: [URL] = []
                for source in sources {
                    outputs.append(try ConversionService.convert(source: source, format: pdf, to: target) { _ in })
                }
                let batchHits = DocumentPrefetch.hits - before
                ConversionService.clearPrefetchedDocuments()

                // 预转换之后源文件被改动：该文件的暂存结果必须作废
                let pair = Array(sources.prefix(2))
                let beforeStale = DocumentPrefetch.hits
                ConversionService.prefetchDocuments(sources: pair, format: pdf, options: .none)
                let text = pair[0].deletingPathExtension().appendingPathExtension("txt")
                try "改过的内容，长度也不同\n".write(to: text, atomically: true, encoding: .utf8)
                try fm.removeItem(at: pair[0])
                _ = try Shell.run(textutil, ["-convert", "docx", "-output", pair[0].path, text.path])
                for source in pair { _ = try ConversionService.convert(source: source, format: pdf, to: target) { _ in } }
                let staleHits = DocumentPrefetch.hits - beforeStale
                ConversionService.clearPrefetchedDocuments()

                let allExist = outputs.allSatisfy { Engine.fileSize($0) > 100 }
                ok = batchHits == 3 && allExist && staleHits == 1
                detail = "命中 \(batchHits)/3（同名 2 个单独转换），改动后命中 \(staleHits)/1，输出 \(outputs.count) 个"
            } catch { detail = "\((error as? LocalizedError)?.errorDescription ?? "\(error)")" }
            if ok { pass += 1 } else { fail += 1; failures.append("文档批量预转换：\(detail)") }
            print("\(pad("文档批量一次启动")) \(ok ? "✓" : "✕")        \(detail)")
        }

        // 没有扩展名 / 扩展名不对的文件：按文件头识别类型，并能真正转换
        do {
            let dir = root.appendingPathComponent("sniff")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var problems: [String] = []
            func stage(_ key: String, as name: String) -> URL? {
                guard let from = fixtures[key] else { return nil }
                let to = dir.appendingPathComponent(name)
                try? fm.removeItem(at: to)
                return (try? fm.copyItem(at: from, to: to)) != nil ? to : nil
            }
            let expectations: [(String, String, FileKind)] = [
                ("png", "无扩展名图片", .image), ("jpg", "照片.dat", .image),
                ("mp4", "无扩展名视频", .media), ("zip", "无扩展名压缩", .archive),
            ]
            for (key, name, kind) in expectations {
                guard let url = stage(key, as: name) else { continue }
                let got = FormatCatalog.kind(of: url)
                if got != kind { problems.append("\(name) 识别为 \(got.title)") }
            }
            if let url = stage("png", as: "无扩展名图片"), let jpg = FormatCatalog.images.first(where: { $0.ext == "jpg" }) {
                do { _ = try Engine.convert(source: url, format: jpg, to: outDir) { _ in } }
                catch { problems.append("无扩展名图片转换：\((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
            }
            if let url = stage("mp4", as: "无扩展名视频"), let mp3 = FormatCatalog.medias.first(where: { $0.ext == "mp3" }) {
                do { _ = try Engine.convert(source: url, format: mp3, to: outDir) { _ in } }
                catch { problems.append("无扩展名视频转换：\((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
            }
            if let url = stage("txt", as: "不认识的扩展名.xyz") {
                if FormatCatalog.kind(of: url) != .unknown { problems.append("纯文本不应被文件头误判") }
            }
            if problems.isEmpty { pass += 1 } else { fail += 1; failures.append("文件头识别：\(problems.joined(separator: "；"))") }
            print("\(pad("无扩展名文件识别")) \(problems.isEmpty ? "✓" : "✕")        \(problems.isEmpty ? "按文件头识别类型并成功转换" : problems.joined(separator: "；"))")
        }

        // 字幕：mkv 保留、mp4/mov 转 mov_text、webm 转 WebVTT；avi 不保留但不能因此失败
        if let ffmpeg = Shell.which("ffmpeg"), let ffprobe = Shell.which("ffprobe") {
            var problems: [String] = []
            let table: [(String, [String], [String])] = [
                ("mkv", ["subrip", "mov_text", "hdmv_pgs_subtitle"], ["copy", "srt", "copy"]),
                ("mp4", ["subrip", "hdmv_pgs_subtitle", "ass"], ["mov_text", "mov_text"]),
                ("webm", ["subrip", "dvd_subtitle"], ["webvtt"]),
                ("avi", ["subrip"], []),
            ]
            for (container, codecs, expected) in table {
                let args = Engine.subtitleArguments(container: container, codecs: codecs)
                let got = args.enumerated().filter { $0.offset % 4 == 3 }.map(\.element)
                if got != expected { problems.append("\(container) 字幕映射 \(got)") }
            }
            let srt = root.appendingPathComponent("sub.srt")
            let subbed = root.appendingPathComponent("subbed.mkv")
            try? "1\n00:00:00,000 --> 00:00:00,800\n字幕测试\n".write(to: srt, atomically: true, encoding: .utf8)
            let made = (try? Shell.run(ffmpeg, [
                "-hide_banner", "-y", "-f", "lavfi", "-i", "testsrc=size=320x240:rate=15", "-i", srt.path,
                "-t", "1", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-c:s", "srt", subbed.path,
            ]).status == 0) ?? false
            func subtitleStreams(_ url: URL) -> Int {
                let r = try? Shell.run(ffprobe, ["-v", "error", "-select_streams", "s", "-show_entries",
                                                 "stream=index", "-of", "csv=p=0", url.path], captureOutput: true)
                return r?.stdout.split(separator: "\n").count ?? -1
            }
            if made && subtitleStreams(subbed) == 1 {
                for (ext, want) in [("mkv", 1), ("mp4", 1), ("webm", 1), ("avi", 0)] {
                    guard let format = FormatCatalog.medias.first(where: { $0.ext == ext }) else { continue }
                    do {
                        let out = try Engine.convert(source: subbed, format: format, to: outDir) { _ in }
                        let count = subtitleStreams(out)
                        if count != want { problems.append("\(ext) 字幕轨 \(count)/\(want)") }
                    } catch { problems.append("\(ext)：\((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
                }
            } else { problems.append("无法生成字幕样本") }
            if problems.isEmpty { pass += 1 } else { fail += 1; failures.append("字幕轨：\(problems.joined(separator: "；"))") }
            print("\(pad("字幕轨保留")) \(problems.isEmpty ? "✓" : "✕")        \(problems.isEmpty ? "mkv / mp4 / webm 保留，avi 不保留且不失败" : problems.joined(separator: "；"))")
        }

        // 不同队列（图片 / 文档）同时写出同名 PDF：输出名必须各不相同，且全部成功
        if let png = fixtures["png"], let txt = fixtures["txt"],
           let pdf = FormatCatalog.documents.first(where: { $0.ext == "pdf" }),
           FileManager.default.isExecutableFile(atPath: "/Applications/LibreOffice.app/Contents/MacOS/soffice")
            || Shell.which("soffice") != nil {
            let dir = root.appendingPathComponent("race")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let lock = NSLock()
            var outputs: [URL] = []
            var errors: [String] = []
            let group = DispatchGroup()
            for _ in 0..<4 {
                for source in [png, txt] {
                    group.enter()
                    DispatchQueue.global().async {
                        do {
                            let url = try ConversionService.convert(source: source, format: pdf, to: dir) { _ in }
                            lock.lock(); outputs.append(url); lock.unlock()
                        } catch {
                            lock.lock(); errors.append("\(error)"); lock.unlock()
                        }
                        group.leave()
                    }
                }
            }
            group.wait()
            let distinct = Set(outputs.map(\.lastPathComponent)).count
            let onDisk = (try? fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pdf") }.count) ?? 0
            let ok = errors.isEmpty && outputs.count == 8 && distinct == 8 && onDisk == 8
            let detail = ok ? "8 个并发同名输出全部成功且互不覆盖" : "成功 \(outputs.count)，不同名 \(distinct)，磁盘 \(onDisk)，错误 \(errors.prefix(1))"
            if ok { pass += 1 } else { fail += 1; failures.append("并发同名输出：\(detail)") }
            print("\(pad("跨队列并发同名输出")) \(ok ? "✓" : "✕")        \(detail)")
        }

        // 偏好迁移：旧 xiaoju.* 键复制为 totori.*，不覆盖新值，只迁移一次
        do {
            let suite = "totori.selftest.prefs"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            defaults.set("glass-blue", forKey: "totori.theme")           // 新值已存在：不应被旧值覆盖
            let legacy: [String: Any] = [
                "xiaoju.theme": "forest", "xiaoju.shelfPinned": true,
                "xiaoju.favoriteFormats.image": ["png", "jpg"], "unrelated.key": 1,
            ]
            let first = PreferencesMigration.runIfNeeded(defaults: defaults, legacy: legacy)
            let second = PreferencesMigration.runIfNeeded(defaults: defaults, legacy: ["xiaoju.later": 1])
            let ok = first == 2 && second == 0
                && defaults.string(forKey: "totori.theme") == "glass-blue"
                && defaults.bool(forKey: "totori.shelfPinned")
                && (defaults.stringArray(forKey: "totori.favoriteFormats.image") ?? []) == ["png", "jpg"]
                && defaults.object(forKey: "totori.later") == nil
                && defaults.object(forKey: "unrelated.key") == nil
            defaults.removePersistentDomain(forName: suite)
            if ok { pass += 1 } else { fail += 1; failures.append("偏好迁移：首次迁移 \(first) 个键，再次 \(second)") }
            print("\(pad("偏好迁移")) \(ok ? "✓" : "✕")        xiaoju.* → totori.*，不覆盖、只迁移一次")
        }

        // 日志轮转：超过上限就转存为 .1，旧的转存被覆盖，未超限不动
        do {
            let log = root.appendingPathComponent("diag.log")
            let archive = log.appendingPathExtension("1")
            try? Data(repeating: 0x61, count: 2_000).write(to: log)
            DiagLog.rotateIfNeeded(log, limit: 5_000)
            let untouched = fm.fileExists(atPath: log.path) && !fm.fileExists(atPath: archive.path)
            try? Data(repeating: 0x62, count: 6_000).write(to: log)
            DiagLog.rotateIfNeeded(log, limit: 5_000)
            let rotated = !fm.fileExists(atPath: log.path)
                && ((try? Data(contentsOf: archive).count) ?? 0) == 6_000
            try? Data(repeating: 0x63, count: 7_000).write(to: log)
            DiagLog.rotateIfNeeded(log, limit: 5_000)
            let replaced = ((try? Data(contentsOf: archive).count) ?? 0) == 7_000
            let ok = untouched && rotated && replaced
            if ok { pass += 1 } else { fail += 1; failures.append("日志轮转：未超限=\(untouched) 转存=\(rotated) 覆盖旧转存=\(replaced)") }
            print("\(pad("日志轮转")) \(ok ? "✓" : "✕")        超限转存为 .1 并覆盖旧转存")
        }

        // 清除元数据时重绘像素，必须沿用原图色彩空间（如 Display P3），不能压成 DeviceRGB
        do {
            let p3 = root.appendingPathComponent("p3.png")
            var detail = "无法生成 P3 样本"
            var ok = false
            if makeP3PNG(at: p3), let png = FormatCatalog.images.first(where: { $0.ext == "png" }) {
                do {
                    let out = try Engine.convert(source: p3, format: png, to: outDir, stripMetadata: true) { _ in }
                    let space = CGImageSourceCreateWithURL(out as CFURL, nil)
                        .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.colorSpace
                    let name = (space?.name as String?) ?? "无"
                    ok = name == (CGColorSpace.displayP3 as String)
                    detail = "输出色彩空间：\(name)"
                } catch { detail = "\(error)" }
            }
            if ok { pass += 1 } else { fail += 1; failures.append("清元数据后色彩空间：\(detail)") }
            print("\(pad("清元数据保留色域")) \(ok ? "✓" : "✕")        \(detail)")
        }

        // 16 位图清除元数据后仍应是 16 位，不能被压成 8 位
        do {
            let deep = root.appendingPathComponent("deep16.png")
            var detail = "无法生成 16 位样本"
            var ok = false
            if makeDeepPNG(at: deep), let png = FormatCatalog.images.first(where: { $0.ext == "png" }) {
                do {
                    let out = try Engine.convert(source: deep, format: png, to: outDir, stripMetadata: true) { _ in }
                    let bits = CGImageSourceCreateWithURL(out as CFURL, nil)
                        .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.bitsPerComponent ?? 0
                    ok = bits == 16
                    detail = "输出位深：\(bits)-bit"
                } catch { detail = "\(error)" }
            }
            if ok { pass += 1 } else { fail += 1; failures.append("清元数据后位深：\(detail)") }
            print("\(pad("清元数据保留 16 位")) \(ok ? "✓" : "✕")        \(detail)")
        }

        // 长任务超时：无进展会被中止，持续有进展则不受总时长限制
        do {
            let began = Date()
            let stalled = try Shell.run("/bin/sleep", ["30"], idleTimeout: 1)
            let stalledElapsed = Date().timeIntervalSince(began)
            let ok = stalled.timedOut && stalledElapsed < 10
            if ok { pass += 1 } else { fail += 1; failures.append("无进展进程未在空闲超时内中止") }
            print("\(pad("无进展超时中止")) \(ok ? "✓" : "✕")        \(String(format: "%.1f", stalledElapsed))s")

            let busy = try Shell.run("/bin/sh", ["-c", "for i in 1 2 3 4; do echo tick; sleep 0.7; done"],
                                     idleTimeout: 1)
            let busyOK = !busy.timedOut && busy.status == 0
            if busyOK { pass += 1 } else { fail += 1; failures.append("持续有进展的进程被空闲超时误杀") }
            print("\(pad("持续进展不被误杀")) \(busyOK ? "✓" : "✕")        总耗时超过空闲阈值仍完成")
        } catch {
            fail += 1; failures.append("超时用例异常：\(error)")
            print("\(pad("空闲超时")) ✕        \(error)")
        }

        // 子进程输出：大输出不丢尾、多字节字符被分块切开仍可还原、无换行的最后一行不丢
        do {
            let big = try Shell.run("/usr/bin/seq", ["1", "300000"], captureOutput: true)
            let bigOK = big.stdout.split(separator: "\n").last == "300000"
            var lines: [String] = []
            let split = try Shell.run("/bin/sh",
                ["-c", "printf '\\344\\270'; sleep 0.3; printf '\\255\\n'; printf tail"], onStdoutLine: { lines.append($0) })
            let splitOK = lines == ["中", "tail"] && split.stdout == "中\ntail"
            let ok = bigOK && splitOK
            if ok { pass += 1 } else { fail += 1; failures.append("子进程输出：大输出=\(bigOK) 分块字符=\(splitOK) \(lines)") }
            print("\(pad("子进程输出完整性")) \(ok ? "✓" : "✕")        大输出尾行、分块中文、无换行末行")
        } catch {
            fail += 1; failures.append("子进程输出用例异常：\(error)")
            print("\(pad("子进程输出完整性")) ✕        \(error)")
        }

        // PDF 转图片与文字：多页出文件夹（每页一张、按页面尺寸 2 倍渲染），单页出一个文件，文字可提取
        do {
            let pdfDir = root.appendingPathComponent("pdf-pages")
            try? fm.createDirectory(at: pdfDir, withIntermediateDirectories: true)
            let multi = pdfDir.appendingPathComponent("三页.pdf")
            let single = pdfDir.appendingPathComponent("单页 v1.2.pdf")
            guard makeTextPDF(at: multi, pages: ["第一页 Alpha", "第二页 Beta", "第三页 Gamma"]),
                  makeTextPDF(at: single, pages: ["Only page"]),
                  let png = FormatCatalog.documents.first(where: { $0.ext == "png" }),
                  let jpg = FormatCatalog.documents.first(where: { $0.ext == "jpg" }),
                  let txt = FormatCatalog.documents.first(where: { $0.ext == "txt" }) else {
                throw ConversionError.failed("生成 PDF 样本失败")
            }
            let folder = try Engine.convert(source: multi, format: png, to: pdfDir) { _ in }
            let pages = (try? fm.contentsOfDirectory(atPath: folder.path).sorted()) ?? []
            let firstSize = pages.first.flatMap { imagePixelSize(folder.appendingPathComponent($0)) }
            let folderOK = folder.lastPathComponent == "三页 - PNG 页面"
                && pages == ["三页-1.png", "三页-2.png", "三页-3.png"]
                && firstSize == CGSize(width: 1190, height: 1684)
            // 同名再转一次：文件夹名按“名字 2”避让，不把名字里的点当扩展名
            let again = try Engine.convert(source: multi, format: png, to: pdfDir) { _ in }
            let againOK = again.lastPathComponent == "三页 - PNG 页面 2"
            let one = try Engine.convert(source: single, format: jpg, to: pdfDir) { _ in }
            let oneOK = one.lastPathComponent == "单页 v1.2.jpg" && imagePixelSize(one) != nil
            let text = try Engine.convert(source: multi, format: txt, to: pdfDir) { _ in }
            let content = (try? String(contentsOf: text, encoding: .utf8)) ?? ""
            let textOK = content.contains("第二页 Beta") && content.contains("Gamma")
            let ok = folderOK && againOK && oneOK && textOK
            if ok { pass += 1 } else {
                fail += 1
                failures.append("PDF 转图片/文字：文件夹=\(folderOK) \(pages) \(String(describing: firstSize)) 避让=\(againOK) 单页=\(oneOK) 文字=\(textOK)")
            }
            print("\(pad("PDF 逐页图片与文字")) \(ok ? "✓" : "✕")        3 页出文件夹、单页出文件、同名避让、文字提取")
        } catch {
            fail += 1; failures.append("PDF 转图片/文字用例异常：\(error)")
            print("\(pad("PDF 逐页图片与文字")) ✕        \(error)")
        }

        // 表格互转与多页文档逐页出图：CSV → Excel → CSV 内容不变（含中文和带逗号的引号字段）；
        // Excel → ODS → 演示文稿不可选；长文本排版成多页后转 PNG 得到文件夹
        if let csv = fixtures["csv"], let longText = fixtures["longtxt"],
           let xlsx = FormatCatalog.documents.first(where: { $0.ext == "xlsx" }),
           let csvFormat = FormatCatalog.documents.first(where: { $0.ext == "csv" }),
           let ods = FormatCatalog.documents.first(where: { $0.ext == "ods" }),
           let png = FormatCatalog.documents.first(where: { $0.ext == "png" }) {
            do {
                let sheetDir = root.appendingPathComponent("sheets")
                try? fm.createDirectory(at: sheetDir, withIntermediateDirectories: true)
                let book = try Engine.convert(source: csv, format: xlsx, to: sheetDir) { _ in }
                let back = try Engine.convert(source: book, format: csvFormat, to: sheetDir) { _ in }
                let original = try String(contentsOf: csv, encoding: .utf8)
                let roundTrip = (try? String(contentsOf: back, encoding: .utf8)) ?? ""
                let normalize: (String) -> String = { $0.replacingOccurrences(of: "\r\n", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines) }
                let csvOK = normalize(original) == normalize(roundTrip)
                let odsOut = try Engine.convert(source: book, format: ods, to: sheetDir) { _ in }
                let odsOK = odsOut.pathExtension == "ods" && Engine.fileSize(odsOut) > 0
                let folder = try Engine.convert(source: longText, format: png, to: sheetDir) { _ in }
                let pageCount = (try? fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }.count) ?? 0
                let pagesOK = folder.lastPathComponent == "长文 - PNG 页面" && pageCount >= 2
                let ok = csvOK && odsOK && pagesOK
                if ok { pass += 1 } else {
                    fail += 1
                    failures.append("表格互转/逐页图片：CSV 往返=\(csvOK) \(roundTrip.debugDescription) ODS=\(odsOK) 多页=\(pagesOK)（\(pageCount) 页）")
                }
                print("\(pad("表格互转与文档逐页出图")) \(ok ? "✓" : "✕")        CSV↔Excel 往返、Excel→ODS、长文本 \(pageCount) 页出文件夹")
            } catch {
                fail += 1; failures.append("表格互转/逐页图片用例异常：\(error)")
                print("\(pad("表格互转与文档逐页出图")) ✕        \(error)")
            }
        }

        // 新输入格式的识别：RAW/PSD 当图片、摄像机容器当视频、CAF 当纯音频；TypeScript 源码 .ts 不当视频
        do {
            let code = root.appendingPathComponent("index.ts")
            try? "export const answer = 42\n".write(to: code, atomically: true, encoding: .utf8)
            func kind(_ name: String) -> FileKind { FormatCatalog.kind(of: URL(fileURLWithPath: "/x/" + name)) }
            let checks: [(String, Bool)] = [
                ("DNG/CR3/NEF 是图片", kind("a.dng") == .image && kind("a.cr3") == .image && kind("a.nef") == .image),
                ("PSD/EXR/TGA/JP2 是图片", ["a.psd", "a.exr", "a.tga", "a.jp2"].allSatisfy { kind($0) == .image }),
                ("MTS/3GP/VOB 是视频", ["a.mts", "a.3gp", "a.vob"].allSatisfy { kind($0) == .media }),
                ("CAF 只给音频输出", !Set(FormatCatalog.outputs(for: URL(fileURLWithPath: "/x/a.caf")).map(\.ext)).contains("mp4")),
                ("TS 视频识别", fixtures["ts"].map { FormatCatalog.kind(of: $0) == .media } ?? true),
                ("TS 源码不当视频", FormatCatalog.kind(of: code) == .unknown),
            ]
            let bad = checks.filter { !$0.1 }.map(\.0)
            if bad.isEmpty { pass += 1 } else { fail += 1; failures.append("输入格式识别：\(bad.joined(separator: "、"))") }
            print("\(pad("新增输入格式识别")) \(bad.isEmpty ? "✓" : "✕")        \(checks.count) 条规则\(bad.isEmpty ? "" : "，失败：" + bad.joined(separator: "、"))")
        }

        // 第二、三组：动图转视频、HEVC/ProRes、视频封面、图标、SVG 直接渲染、压缩包解压与重新打包
        do {
            let dir = root.appendingPathComponent("group23")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            func format(_ kind: FileKind, _ ext: String) -> OutputFormat? {
                FormatCatalog.formats(for: kind).first { $0.ext == ext }
            }
            func videoCodec(_ url: URL) -> String {
                guard let ffprobe = Shell.which("ffprobe"),
                      let r = try? Shell.run(ffprobe, ["-v", "error", "-select_streams", "v:0", "-show_entries",
                                                       "stream=codec_name,width,height", "-of", "csv=p=0", url.path],
                                             captureOutput: true) else { return "" }
                return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var results: [(String, Bool)] = []
            if let gif = fixtures["gif"], let mp4 = format(.image, "mp4") {
                let out = try Engine.convert(source: gif, format: mp4, to: dir) { _ in }
                results.append(("GIF→MP4 偶数宽高", videoCodec(out) == "h264,160,98"))
            }
            if let clip = fixtures["mp4"], let hevc = format(.media, "hevc"), let prores = format(.media, "prores"),
               let cover = format(.media, "png") {
                let h = try Engine.convert(source: clip, format: hevc, to: dir) { _ in }
                results.append(("HEVC 写成 .mp4", h.pathExtension == "mp4" && videoCodec(h).hasPrefix("hevc,")))
                let p = try Engine.convert(source: clip, format: prores, to: dir) { _ in }
                results.append(("ProRes 写成 .mov", p.pathExtension == "mov" && videoCodec(p).hasPrefix("prores,")))
                let c = try Engine.convert(source: clip, format: cover, to: dir) { _ in }
                results.append(("视频封面 PNG", imagePixelSize(c) == CGSize(width: 320, height: 240)))
            }
            if let png = fixtures["png"], let ico = format(.image, "ico"), let icns = format(.image, "icns") {
                let i = try Engine.convert(source: png, format: ico, to: dir) { _ in }
                let n = try Engine.convert(source: png, format: icns, to: dir) { _ in }
                let icoCount = CGImageSourceCreateWithURL(i as CFURL, nil).map(CGImageSourceGetCount) ?? 0
                let icnsCount = CGImageSourceCreateWithURL(n as CFURL, nil).map(CGImageSourceGetCount) ?? 0
                results.append(("ICO 含 6 个尺寸", icoCount == Engine.icoSizes.count))
                results.append(("ICNS 含多个尺寸", icnsCount >= 5))
            }
            if let svg = fixtures["svg"], let png = format(.document, "png") {
                let out = try Engine.convert(source: svg, format: png, to: dir) { _ in }
                results.append(("SVG→PNG 2 倍且透明", imagePixelSize(out) == CGSize(width: 320, height: 200)))
            }
            if let sevenZip = fixtures["7z"], let gz = fixtures["gz"],
               let extract = format(.archive, "extract"), let repack = format(.archive, "repack") {
                let folder = try Engine.convert(source: sevenZip, format: extract, to: dir) { _ in }
                let nested = (try? String(contentsOf: folder.appendingPathComponent("sub/b.txt"), encoding: .utf8)) ?? ""
                results.append(("7z 解压出同名文件夹", folder.lastPathComponent == "pack" && nested == "中文"))
                let zip = try Engine.convert(source: sevenZip, format: repack, to: dir) { _ in }
                let listing = (try? Shell.run("/usr/bin/bsdtar", ["-tf", zip.path], captureOutput: true).stdout) ?? ""
                results.append(("7z 重新打包成 ZIP", zip.lastPathComponent == "pack.zip" && listing.contains("pack/sub/b.txt")))
                let single = try Engine.convert(source: gz, format: extract, to: dir) { _ in }
                let text = (try? String(contentsOf: single, encoding: .utf8)) ?? ""
                results.append(("单个 .gz 还原成文件", single.lastPathComponent == "notes.txt" && text == "hello"))
            }
            func exts(_ name: String, _ url: URL? = nil) -> Set<String> {
                Set(FormatCatalog.outputs(for: url ?? URL(fileURLWithPath: "/x/" + name)).map(\.ext))
            }
            results.append(("静态 GIF 不给视频", !exts("", fixtures["png"].map { _ in
                let still = dir.appendingPathComponent("still.gif")
                if let png = fixtures["png"] { _ = reencode(png, to: still, type: "com.compuserve.gif") }
                return still
            }).contains("mp4")))
            results.append(("音频不给 HEVC/封面", exts("a.mp3").isDisjoint(with: ["hevc", "prores", "png", "jpg"])))
            results.append(("ZIP 不重新打包成 ZIP", !exts("a.zip").contains("repack") && exts("a.zip").contains("tgz")))
            results.append(("tar.gz 不再转 tar.gz", !exts("a.tar.gz").contains("tgz") && exts("a.tar.gz").contains("repack")))
            let bad = results.filter { !$0.1 }.map(\.0)
            if bad.isEmpty { pass += 1 } else { fail += 1; failures.append("新增转换：\(bad.joined(separator: "、"))") }
            print("\(pad("动图/HEVC/图标/解压等")) \(bad.isEmpty ? "✓" : "✕")        \(results.count) 项\(bad.isEmpty ? "" : "，失败：" + bad.joined(separator: "、"))")
        } catch {
            fail += 1; failures.append("新增转换用例异常：\(error)")
            print("\(pad("动图/HEVC/图标/解压等")) ✕        \(error)")
        }

        // 输出格式按输入过滤：必然失败的组合不再提供，常规组合保持可选
        do {
            func exts(_ names: [String]) -> Set<String> {
                Set(FormatCatalog.formats(for: FormatCatalog.kind(of: URL(fileURLWithPath: "/x/" + names[0])),
                                          sources: names.map { URL(fileURLWithPath: "/x/" + $0) }).map(\.ext))
            }
            let checks: [(String, Bool)] = [
                ("pptx 转 PDF/HTML/ODP/逐页图片", exts(["a.pptx"]) == ["pdf", "html", "odp", "png", "jpg"]),
                ("xlsx 转 PDF/HTML/ODS/CSV/逐页图片", exts(["a.xlsx"]) == ["pdf", "html", "ods", "csv", "png", "jpg"]),
                ("pdf 可转 HTML/文本/PNG/JPEG", exts(["a.pdf"]) == ["html", "txt", "png", "jpg"]),
                ("docx 保留文字类格式与逐页图片", exts(["a.docx"]) == Set(FormatCatalog.documents.map(\.ext))
                    .subtracting(FormatCatalog.spreadsheetOutputExts).subtracting(FormatCatalog.presentationOutputExts)),
                ("csv 不含 epub/md，可存成 Excel", !exts(["a.csv"]).contains("epub") && exts(["a.csv"]).contains("docx")
                    && exts(["a.csv"]).contains("xlsx") && !exts(["a.csv"]).contains("csv") && !exts(["a.csv"]).contains("pptx")),
                ("mp3 不含视频/GIF", exts(["a.mp3"]).isDisjoint(with: ["mp4", "mov", "mkv", "webm", "avi", "wmv", "gif"])
                    && exts(["a.mp3"]).contains("flac")),
                ("mp4 保留全部音视频格式", exts(["a.mp4"]) == Set(FormatCatalog.medias.map(\.ext))),
                ("jpg 保留 JPEG 重新编码", exts(["a.jpg"]).contains("jpg")),
                ("不可写的格式不提供", exts(["a.jpg"]).contains("avif") == FormatCatalog.canWriteImage("avif")),
                ("多文件取交集", exts(["a.docx", "b.pdf"]) == ["html", "txt", "png", "jpg"]),
            ]
            let bad = checks.filter { !$0.1 }.map(\.0)
            if bad.isEmpty { pass += 1 } else { fail += 1; failures.append("输出格式过滤：\(bad.joined(separator: "、"))") }
            print("\(pad("输出格式按输入过滤")) \(bad.isEmpty ? "✓" : "✕")        \(checks.count) 条规则\(bad.isEmpty ? "" : "，失败：" + bad.joined(separator: "、"))")
        }

        print("-------------------------------------------------------------")
        print("通过 \(pass) 项，失败 \(fail) 项")
        if !failures.isEmpty {
            print("")
            print("失败明细：")
            failures.forEach { print("  - \($0)") }
        }
        print("")
        print(fail == 0 ? "结果：全部通过 ✅" : "结果：有失败项 ❌")
        return fail == 0 ? 0 : 1
    }

    /// 用 ImageIO 把一张图重新编码成指定类型（造 PSD/EXR/TGA/JP2 样本）
    static func reencode(_ source: URL, to target: URL, type: String) -> Bool {
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(input, 0, nil),
              let output = CGImageDestinationCreateWithURL(target as CFURL, type as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output)
    }

    /// 生成每页带一行文字的 A4 PDF，文字要能被 PDFKit 提取（用 Core Text 画真正的字形，不是图片）
    static func makeTextPDF(at url: URL, pages: [String]) -> Bool {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return false }
        for line in pages {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(string: line, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFang SC" as CFString, 24, nil),
            ])
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            context.endPDFPage()
        }
        context.closePDF()
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func imagePixelSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    private static func pad(_ text: String) -> String {
        var value = text
        // 中文字符按两个宽度估算，简化对齐
        var width = 0
        for scalar in text.unicodeScalars {
            width += scalar.value > 0x2E80 ? 2 : 1
        }
        while width < 30 { value += " "; width += 1 }
        return value
    }

    /// 200×100 像素、EXIF 方向 6 的 JPEG；正确显示应为 100×200 的竖图。
    private static func makeRotatedJPEG(at url: URL) -> Bool {
        guard let context = CGContext(
            data: nil, width: 200, height: 100,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
              ) else { return false }
        CGImageDestinationAddImage(destination, image,
                                   [kCGImagePropertyOrientation: 6] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// Display P3 色彩空间的 PNG，用来检查重绘后色域是否被压回 sRGB。
    private static func makeP3PNG(at url: URL) -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.setFillColor(CGColor(colorSpace: space, components: [0.0, 1.0, 0.2, 1.0])!)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil
              ) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    /// 16 位/通道的渐变 PNG，用来检查重绘是否把位深压成 8 位。
    private static func makeDeepPNG(at url: URL) -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 256, height: 16, bitsPerComponent: 16, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        for x in 0..<256 {
            context.setFillColor(CGColor(colorSpace: space, components: [CGFloat(x) / 255, 0.2, 0.6, 1])!)
            context.fill(CGRect(x: x, y: 0, width: 1, height: 16))
        }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    private static func makePNG(at url: URL) -> Bool {
        let width = 320, height = 240
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        context.setFillColor(CGColor(red: 0.98, green: 0.55, blue: 0.20, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        context.fill(CGRect(x: 40, y: 60, width: 240, height: 120))

        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil
              ) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
