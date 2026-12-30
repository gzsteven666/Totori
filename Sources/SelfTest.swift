import AppKit
import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 无 GUI 的转换自检。用一份临时数据跑完各组，单个失败不阻断后续用例。
final class SelfTest {
    static let scratch = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOTORI_TEST_ROOT"]
        ?? NSTemporaryDirectory(), isDirectory: true).standardizedFileURL
    static let root = scratch.appendingPathComponent("totori-selftest-\(UUID())", isDirectory: true)

    private let fm = FileManager.default
    private let outDir = SelfTest.root.appendingPathComponent("out")
    private var fixtures: [String: URL] = [:]
    private var failures: [String] = []
    private var passed = 0

    static func run() -> Int32 { SelfTest().execute() }

    private func execute() -> Int32 {
        print("== Totori 自检 ==\n工作目录：\(Self.root.path)\n")
        do { try fm.createDirectory(at: outDir, withIntermediateDirectories: true) }
        catch { print(error.localizedDescription); return 1 }
        prepareFixtures()

        print("用例                            结果    输出")
        print("-------------------------------------------------------------")
        conversions()
        tools()
        orientation()
        bitrate()
        audioTracks()
        office()
        sniffing()
        subtitles()
        concurrentOutputs()
        preferencesAndLogs()
        colorAndDepth()
        subprocesses()
        pages()
        formats()

        print("-------------------------------------------------------------")
        print("通过 \(passed) 项，失败 \(failures.count) 项")
        if !failures.isEmpty {
            print("\n失败明细：")
            failures.forEach { print("  - \($0)") }
        }
        print(failures.isEmpty ? "\n结果：全部通过 ✅" : "\n结果：有失败项 ❌")
        return failures.isEmpty ? 0 : 1
    }

    private func check(_ label: String, _ run: () throws -> String) {
        let width = label.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 2 : 1) }
        let padded = label + String(repeating: " ", count: max(0, 30 - width))
        do {
            let detail = try run()
            passed += 1
            print("\(padded) ✓        \(detail)")
        } catch {
            failures.append("\(label)：\(error.localizedDescription)")
            print("\(padded) ✕        \(error.localizedDescription)")
        }
    }

    private func require(_ condition: Bool, _ reason: @autoclosure () -> String) throws {
        if !condition { throw ConversionError.failed(reason()) }
    }

    private func rules(_ checks: [(String, Bool)], unit: String = "条规则") throws -> String {
        let failed = checks.filter { !$0.1 }.map(\.0)
        try require(failed.isEmpty, failed.joined(separator: "、"))
        return "\(checks.count) \(unit)"
    }

    @discardableResult
    private func tool(_ name: String, _ arguments: [String], to file: URL? = nil) throws -> String {
        guard let executable = Shell.which(name) else { throw ConversionError.toolMissing("缺少 \(name)") }
        let result = try Shell.run(executable, arguments, stdoutTo: file, captureOutput: file == nil)
        try require(result.status == 0, "\(name) 退出码 \(result.status)：\(result.stderr.suffix(240))")
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func format(_ kind: FileKind, _ ext: String) throws -> OutputFormat {
        guard let value = FormatCatalog.formats(for: kind).first(where: { $0.ext == ext }) else {
            throw ConversionError.unsupported("\(kind.title)缺少输出格式 \(ext)")
        }
        return value
    }

    private func convert(_ input: URL, _ ext: String, in dir: URL? = nil, strip: Bool = false,
                         options: CompressionOptions = .none) throws -> URL {
        let target = try format(FormatCatalog.kind(of: input), ext)
        return try Engine.convert(source: input, format: target, to: dir ?? outDir,
                                  stripMetadata: strip, options: options) { _ in }
    }

    // MARK: - 样本

    private func fixture(_ key: String, _ name: String? = nil, _ make: (URL) throws -> Void) {
        let url = Self.root.appendingPathComponent(name ?? "sample.\(key)")
        do {
            try make(url)
            try require(Engine.fileSize(url) > 0, "未生成有效文件")
            fixtures[key] = url
        } catch {
            failures.append("生成 \(url.lastPathComponent)：\(error.localizedDescription)")
        }
    }

    private let video = ["-f", "lavfi", "-i", "testsrc=size=320x240:rate=15"]
    private let tone = ["-f", "lavfi", "-i", "sine=frequency=440:duration=1"]
    private let h264 = ["-t", "1", "-pix_fmt", "yuv420p", "-c:v", "h264_videotoolbox"]

    private func ffmpeg(_ output: URL, _ args: [String]) throws {
        try tool("ffmpeg", ["-hide_banner", "-y"] + args + [output.path])
    }

    private func prepareFixtures() {
        let png = Self.root.appendingPathComponent("sample.png")
        fixture("png") { url in
            try bitmap(url, width: 320, height: 240) { ctx in
                ctx.setFillColor(CGColor(red: 0.98, green: 0.55, blue: 0.2, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
                ctx.fill(CGRect(x: 40, y: 60, width: 240, height: 120))
            }
        }
        for (key, fmt) in [("jpg", "jpeg"), ("heic", "heic"), ("tiff", "tiff")] {
            fixture(key) { try tool("sips", ["-s", "format", fmt, png.path, "--out", $0.path]) }
        }
        for (key, type) in [("psd", "com.adobe.photoshop-image"), ("exr", "com.ilm.openexr-image"),
                            ("tga", "com.truevision.tga-image"), ("jp2", "public.jpeg-2000")] {
            fixture(key) { try write(image(png), to: $0, type: type) }
        }

        fixture("txt") { try "Totori自检\n第二行文本。\n".write(to: $0, atomically: true, encoding: .utf8) }
        fixture("docx") { try makeDocx(Self.root.appendingPathComponent("sample.txt"), to: $0) }
        fixture("svg", "out/sample.svg") { url in
            try """
            <svg xmlns="http://www.w3.org/2000/svg" width="160" height="100">
              <rect width="160" height="100" fill="#6fc3f2"/>
              <circle cx="80" cy="50" r="30" fill="#ffffff"/>
            </svg>
            """.write(to: url, atomically: true, encoding: .utf8)
        }
        fixture("csv", "表格.csv") { try "名称,数量,备注\n苹果,3,\"红, 甜\"\n梨,5,脆\n".write(to: $0, atomically: true, encoding: .utf8) }
        fixture("longtxt", "长文.txt") { url in
            try (1...160).map { "第 \($0) 行：Totori 逐页图片自检。" }.joined(separator: "\n")
                .write(to: url, atomically: true, encoding: .utf8)
        }
        fixture("mp4") { try ffmpeg($0, video + tone + h264 + ["-c:a", "aac", "-shortest"]) }
        if let mp4 = fixtures["mp4"] {
            fixture("ts") { try ffmpeg($0, ["-i", mp4.path, "-c", "copy", "-f", "mpegts"]) }
        }
        fixture("caf") { try ffmpeg($0, tone + ["-c:a", "pcm_s16le"]) }
        fixture("gif", "anim.gif") { try ffmpeg($0, ["-f", "lavfi", "-i", "testsrc=size=161x99:rate=10", "-t", "1"]) }
        fixture("zip") { try tool("ditto", ["-c", "-k", "--keepParent", png.path, $0.path]) }
        if Shell.which("bsdtar") != nil && Shell.which("gzip") != nil {
            let tree = Self.root.appendingPathComponent("tree")
            let text = tree.appendingPathComponent("a.txt")
            fixture("7z", "pack.7z") { url in
                try fm.createDirectory(at: tree.appendingPathComponent("sub"), withIntermediateDirectories: true)
                try "hello".write(to: text, atomically: true, encoding: .utf8)
                try "中文".write(to: tree.appendingPathComponent("sub/b.txt"), atomically: true, encoding: .utf8)
                try tool("bsdtar", ["--format", "7zip", "-cf", url.path, "-C", tree.path, "."])
            }
            fixture("gz", "notes.txt.gz") { try tool("gzip", ["-c", text.path], to: $0) }
        } else { print("7z / gzip                      跳过    缺少 bsdtar 或 gzip") }
        if !failures.isEmpty {
            print("✕ 样本准备失败：")
            failures.forEach { print("   - \($0)") }
        }
    }

    // MARK: - 常规转换和工具

    private func conversions() {
        var cases = [
            ("png", "webp"), ("jpg", "heic"), ("heic", "jpg"), ("jpg", "pdf"),
            ("txt", "pdf"), ("docx", "pdf"), ("mp4", "webm"), ("mp4", "mp3"),
            ("zip", "zip"), ("svg", "png"), ("svg", "pdf"), ("txt", "md"),
            ("jpg", "bmp"), ("mp4", "mkv"), ("mp4", "wmv"), ("mp4", "flac"),
            ("mp4", "aiff"), ("psd", "png"), ("exr", "png"), ("tga", "jpg"),
            ("jp2", "png"), ("csv", "xlsx"), ("csv", "ods"), ("docx", "png"),
            ("ts", "mp4"), ("caf", "mp3"),
        ]
        if FormatCatalog.canWriteImage("avif") { cases.append(("jpg", "avif")) }
        else { print("JPG → AVIF                     跳过    当前系统不能编码 AVIF") }

        let titles = ["webp": "WebP", "webm": "WebM", "xlsx": "Excel"]
        for (key, ext) in cases {
            let label = "\(key.uppercased()) → \(titles[ext] ?? ext.uppercased())"
            guard let source = fixtures[key] else { print("\(label) 跳过    缺少样本"); continue }
            check(label) {
                let start = Date()
                let output = try convert(source, ext)
                let size = Engine.fileSize(output)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                try require(output.pathExtension.lowercased() == ext && size > 0, "输出不合预期（\(output.lastPathComponent), \(size) B）")
                return "\(output.lastPathComponent) (\(size) B, \(ms) ms)"
            }
        }
        if let png = fixtures["png"] {
            check("同名避让") {
                let first = try convert(png, "webp")
                let second = try convert(png, "webp")
                try require(first.lastPathComponent != second.lastPathComponent && Engine.fileSize(first) > 0 && Engine.fileSize(second) > 0, "同名文件被覆盖")
                return second.lastPathComponent
            }
        }
        check("批量转换") {
            let batch = ["png", "jpg", "tiff"].compactMap { fixtures[$0] }
            let outputs = batch.compactMap { try? convert($0, "png") }
            try require(outputs.count == 3 && Set(outputs).count == 3, "\(outputs.count)/3 成功")
            return "\(outputs.count) 个文件"
        }
    }

    private func tools() {
        if let png = fixtures["png"] {
            check("标注（涂黑+画笔）") {
                guard let image = NSImage(contentsOf: png) else { throw ConversionError.failed("无法读取样本") }
                let out = try MainActor.assumeIsolated {
                    let model = RedactModel(url: png, image: image)
                    model.rects = [CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3)]
                    model.strokes = [[CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.7, y: 0.55)]]
                    return try model.render()
                }
                try require(Engine.fileSize(out) > 0, "标注渲染失败")
                return out.lastPathComponent
            }
        }
        if let mp4 = fixtures["mp4"] {
            check("视频修剪") {
                let original = TrimExport.duration(mp4)
                let trimmed = try TrimExport.run(url: mp4, start: 0.1, end: 0.4, isAudioOnly: false)
                let after = TrimExport.duration(trimmed)
                try require(after > 0 && after < original, "修剪后时长没有变短")
                return String(format: "%.2fs → %.2fs", original, after)
            }
        }
        if let jpg = fixtures["jpg"] {
            check("压缩（最小体积）") {
                let original = Engine.fileSize(jpg)
                let size = try Engine.fileSize(convert(jpg, "jpg", options: .make(.smaller)))
                try require(size > 0 && size < original, "压缩没有变小")
                return "\(original) → \(size) B"
            }
        }
        check("二维码识别") {
            let content = "https://example.com/totori"
            let url = outDir.appendingPathComponent("qr-fixture.png")
            guard let code = QRReader.makeCode(content), code.size != .zero,
                  let tiff = code.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            else { throw ConversionError.failed("无法生成二维码") }
            try png.write(to: url)
            let codes = try QRReader.read(url)
            try require(codes.first == content, "二维码识别结果不对：\(codes)")
            return "读到 \(content)"
        }
        guard let txt = fixtures["txt"] else { return }
        var document: URL?
        check("PDF 合并") {
            let merged = try ToolRunner.mergePDF(urls: [convert(txt, "pdf"), convert(txt, "pdf")])
            document = merged
            let count = PDFDocument(url: merged)?.pageCount ?? 0
            try require(count == 2, "页数不对：\(count)")
            return "共 \(count) 页"
        }
        if let merged = document {
            check("PDF 拆分") {
                try ToolRunner.splitPDF(merged)
                let folder = merged.deletingLastPathComponent()
                    .appendingPathComponent("\(merged.deletingPathExtension().lastPathComponent)-拆页")
                let parts = try fm.contentsOfDirectory(atPath: folder.path).count
                try require(parts == 2, "得到 \(parts) 份")
                return "拆出 \(parts) 份"
            }
        }
    }

    // MARK: - 方向、视频参数与轨道

    private func orientation() {
        let rotated = Self.root.appendingPathComponent("rotated.jpg")
        check("竖图 → WebP 方向") {
            try bitmap(rotated, width: 200, height: 100, orientation: 6) { ctx in
                ctx.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
            }
            let out = try convert(rotated, "webp")
            let info = try tool("sips", ["-g", "pixelWidth", "-g", "pixelHeight", out.path])
            func value(_ key: String) -> Int? {
                info.split(separator: "\n").first { $0.contains(key) }
                    .flatMap { Int($0.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "") }
            }
            try require(value("pixelWidth") == 100 && value("pixelHeight") == 200, info)
            return "100×200"
        }

        check("AVIF/BMP/GIF/JP2 选项") {
            func displayed(_ url: URL) throws -> (Int, Int) {
                guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let t = CGImageSourceCreateThumbnailAtIndex(s, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1000] as CFDictionary)
                else { throw ConversionError.failed("无法读取 \(url.lastPathComponent)") }
                return (t.width, t.height)
            }
            var small = CompressionOptions.none
            small.maxSide = 50
            for ext in ["avif", "bmp", "gif", "jp2"] where FormatCatalog.canWriteImage(ext) {
                for strip in [false, true] {
                    let size = try displayed(convert(rotated, ext, strip: strip))
                    try require(size == (100, 200), "\(ext) 清元数据=\(strip) 方向 \(size)")
                }
                let size = try displayed(convert(rotated, ext, options: small))
                try require(max(size.0, size.1) <= 50, "\(ext) 未缩边 \(size)")
            }
            return "方向、清元数据、缩边均生效"
        }
    }

    private func bitrate() {
        check("视频码率自适应") {
            func rate(_ width: Int, _ height: Int, fps: Double = 30, cap: Int? = nil) -> Int {
                Engine.adaptiveVideoBitrate(width: width, height: height, fps: fps, sourceBitsPerSecond: cap, bitsPerPixel: 0.1)
            }
            let hd = rate(1920, 1080), uhd = rate(3840, 2160), sd = rate(640, 480)
            let capped = rate(1920, 1080, cap: 2_000_000), floor = rate(160, 120, fps: 15)
            let parsed = Engine.parseProbe(json: """
                {"streams":[{"codec_type":"video","width":1280,"height":720,"r_frame_rate":"30000/1001","bit_rate":"3500000"}],
                 "format":{"duration":"12.5"}}
                """)
            let ok = (5_500_000...6_900_000).contains(hd) && uhd > 20_000_000 && sd < 1_500_000
                && capped == 2_000_000 && floor == 500_000
                && parsed.width == 1280 && parsed.height == 720 && parsed.duration == 12.5
                && parsed.videoBitsPerSecond == 3_500_000 && abs((parsed.fps ?? 0) - 29.97) < 0.01
            let detail = "1080p=\(hd / 1000)k 4K=\(uhd / 1000)k 480p=\(sd / 1000)k"
            try require(ok, "\(detail) 封顶=\(capped) 下限=\(floor) 解析=\(parsed)")
            return detail
        }
    }

    /// 直接读 ffprobe 的 CSV，与引擎的 JSON 解析、缓存相互独立。
    private func probe(_ url: URL, _ stream: String, _ fields: String = "index") throws -> String {
        try tool("ffprobe", ["-v", "error", "-select_streams", stream, "-show_entries",
                            "stream=\(fields)", "-of", "csv=p=0", url.path])
    }

    private func tracks(_ source: URL, _ type: String, _ count: Int, targets: [(String, Int)]) throws {
        func verify(_ url: URL, _ expected: Int) throws {
            let got = try probe(url, type).split(separator: "\n").count
            try require(got == expected, "\(url.lastPathComponent) \(type) 轨 \(got)/\(expected)")
        }
        try verify(source, count)
        for (ext, expected) in targets {
            try verify(convert(source, ext), expected)
        }
    }

    private func audioTracks() {
        check("多音轨保留") {
            let twoAudio = Self.root.appendingPathComponent("two-audio.mp4")
            let silent = Self.root.appendingPathComponent("silent.mp4")
            let second = ["-f", "lavfi", "-i", "sine=frequency=880:duration=1"]
            let maps = ["-map", "0:v", "-map", "1:a", "-map", "2:a"]
            try ffmpeg(twoAudio, video + tone + second + maps + h264 + ["-c:a", "aac"])
            try ffmpeg(silent, video + h264)
            try tracks(twoAudio, "a", 2, targets: [("mp4", 2), ("mov", 2), ("mkv", 2), ("webm", 2)])
            try tracks(silent, "a", 0, targets: [("mp4", 0)])
            return "mp4/mov/mkv/webm 均保留 2 条音轨，无音轨源转 mp4"
        }
    }

    private func subtitles() {
        check("字幕轨保留") {
            let table: [(String, [String], [String])] = [
                ("mkv", ["subrip", "mov_text", "hdmv_pgs_subtitle"], ["copy", "srt", "copy"]),
                ("mp4", ["subrip", "hdmv_pgs_subtitle", "ass"], ["mov_text", "mov_text"]),
                ("webm", ["subrip", "dvd_subtitle"], ["webvtt"]),
                ("avi", ["subrip"], []),
            ]
            for (container, codecs, expected) in table {
                let args = Engine.subtitleArguments(container: container, codecs: codecs)
                let got = args.enumerated().filter { $0.offset % 4 == 3 }.map(\.element)
                try require(got == expected, "\(container) 字幕映射 \(got)")
            }
            let srt = Self.root.appendingPathComponent("sub.srt")
            let subbed = Self.root.appendingPathComponent("subbed.mkv")
            try "1\n00:00:00,000 --> 00:00:00,800\n字幕测试\n".write(to: srt, atomically: true, encoding: .utf8)
            try ffmpeg(subbed, video + ["-i", srt.path, "-t", "1", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-c:s", "srt"])
            try tracks(subbed, "s", 1, targets: [("mkv", 1), ("mp4", 1), ("webm", 1), ("avi", 0)])
            return "mkv / mp4 / webm 保留，avi 不保留且不失败"
        }
    }

    // MARK: - 文档引擎和输出路径

    private func makeDocx(_ text: URL, to output: URL) throws {
        try tool("textutil", ["-convert", "docx", "-output", output.path, text.path])
    }

    private func office() {
        guard Engine.resolveSoffice() != nil else {
            print("文档配置恢复和批量预转换       跳过    没有可用的 LibreOffice")
            return
        }
        if let docx = fixtures["docx"] {
            check("文档引擎配置损坏恢复") {
                _ = try convert(docx, "pdf")
                let profile = Engine.sharedProfile
                try require(profile.deletingLastPathComponent().path == Self.root.path, "文档配置未隔离")
                let settings = profile.appendingPathComponent("user/registrymodifications.xcu")
                try "damaged <<<".write(to: settings, atomically: true, encoding: .utf8)
                let recovered = try convert(docx, "pdf")
                let healed = try convert(docx, "pdf")
                try require(Engine.fileSize(recovered) > 0 && Engine.fileSize(healed) > 0, "输出缺失")
                return "损坏后转换成功，配置已重建"
            }
        }

        check("文档批量一次启动") {
            let pdf = try format(.document, "pdf")
            let batchRoot = Self.root.appendingPathComponent("doc-batch")
            let names = ["a/one", "a/two", "a/three", "b/dup", "c/dup"]
            let sources = try names.map { name in
                let text = batchRoot.appendingPathComponent("\(name).txt")
                let docx = batchRoot.appendingPathComponent("\(name).docx")
                try fm.createDirectory(at: text.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "批量文档 \(name)\n".write(to: text, atomically: true, encoding: .utf8)
                try makeDocx(text, to: docx)
                return docx
            }
            func batch(_ inputs: [URL], to folder: String = "out", afterPrepare: () -> Void = {}) -> (outputs: [URL], hits: Int) {
                var prepared: DocumentPrefetch?
                let results = ConversionService.batch(inputs, format: pdf, options: .none, cancellation: ConversionCancellation(),
                    onPrepared: { prepared = $0; afterPrepare() }, directory: { _ in batchRoot.appendingPathComponent(folder) })
                return (results.compactMap(\.output), prepared?.hits ?? 0)
            }
            let pair = Array(sources.prefix(2))
            var nested = 0
            let all = batch(sources) { nested = batch(pair, to: "overlap").outputs.count }
            let text = pair[0].deletingPathExtension().appendingPathExtension("txt")
            try "改过的内容，长度也不同\n".write(to: text, atomically: true, encoding: .utf8)
            let changed = batch(pair) {
                try? fm.removeItem(at: pair[0])
                try? makeDocx(text, to: pair[0])
            }
            let detail = "嵌套批次 \(nested)/2，命中 \(all.hits)/3（同名 2 个单独转换），改动后命中 \(changed.hits)/1，输出 \(all.outputs.count) 个"
            try require(nested == 2 && all.hits == 3 && all.outputs.count == sources.count
                && all.outputs.allSatisfy { Engine.fileSize($0) > 100 } && changed.hits == 1 && changed.outputs.count == 2, detail)
            return detail
        }
    }

    private func sniffing() {
        check("无扩展名文件识别") {
            let dir = try directory("sniff")
            let cases: [(String, String, FileKind, String?)] = [
                ("png", "无扩展名图片", .image, "jpg"), ("jpg", "照片.dat", .image, nil),
                ("mp4", "无扩展名视频", .media, "mp3"), ("zip", "无扩展名压缩", .archive, nil),
                ("txt", "不认识的扩展名.xyz", .unknown, nil),
            ]
            for (key, name, kind, ext) in cases {
                guard let input = fixtures[key] else { throw ConversionError.failed("缺少 \(key) 样本") }
                let url = dir.appendingPathComponent(name)
                try fm.copyItem(at: input, to: url)
                let got = FormatCatalog.kind(of: url)
                try require(got == kind, "\(name) 识别为 \(got.title)")
                if let ext { _ = try convert(url, ext) }
            }
            return "按文件头识别类型并成功转换"
        }
    }

    private func concurrentOutputs() {
        guard Engine.resolveSoffice() != nil, let png = fixtures["png"], let txt = fixtures["txt"] else {
            print("跨队列并发同名输出             跳过    缺少 LibreOffice 或样本")
            return
        }
        check("跨队列并发同名输出") {
            let dir = try directory("race")
            let pdf = try format(.document, "pdf")
            let lock = NSLock()
            var results: [Result<URL, Error>] = []
            DispatchQueue.concurrentPerform(iterations: 8) { index in
                let source = index.isMultiple(of: 2) ? png : txt
                let result = Result { try ConversionService.convert(source: source, format: pdf, to: dir) { _ in } }
                lock.lock()
                results.append(result)
                lock.unlock()
            }
            let outputs = try results.map { try $0.get() }
            let distinct = Set(outputs.map(\.lastPathComponent)).count
            let onDisk = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pdf") }.count
            try require(outputs.count == 8 && distinct == 8 && onDisk == 8, "成功 \(outputs.count)，不同名 \(distinct)，磁盘 \(onDisk)")
            return "8 个并发同名输出全部成功且互不覆盖"
        }
    }

    private func preferencesAndLogs() {
        check("偏好迁移") {
            let suite = "totori.selftest.prefs.\(UUID())"
            guard let defaults = UserDefaults(suiteName: suite) else { throw ConversionError.failed("无法创建临时偏好") }
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set("glass-blue", forKey: "totori.theme")
            let legacy: [String: Any] = [
                "xiaoju.theme": "forest", "xiaoju.shelfPinned": true,
                "xiaoju.favoriteFormats.image": ["png", "jpg"], "unrelated.key": 1,
            ]
            let first = PreferencesMigration.runIfNeeded(defaults: defaults, legacy: legacy)
            let second = PreferencesMigration.runIfNeeded(defaults: defaults, legacy: ["xiaoju.later": 1])
            let ok = first == 2 && second == 0
                && defaults.string(forKey: "totori.theme") == "glass-blue"
                && defaults.bool(forKey: "totori.shelfPinned")
                && defaults.stringArray(forKey: "totori.favoriteFormats.image") == ["png", "jpg"]
                && defaults.object(forKey: "totori.later") == nil
                && defaults.object(forKey: "unrelated.key") == nil
            try require(ok, "首次迁移 \(first) 个键，再次 \(second)")
            return "xiaoju.* → totori.*，不覆盖、只迁移一次"
        }
        check("日志轮转") {
            let log = Self.root.appendingPathComponent("diag.log")
            let archive = log.appendingPathExtension("1")
            for (byte, count) in [(0x61, 2_000), (0x62, 6_000), (0x63, 7_000)] {
                let data = Data(repeating: UInt8(byte), count: count)
                try data.write(to: log)
                DiagLog.rotateIfNeeded(log, limit: 5_000)
                let (present, absent) = count > 5_000 ? (archive, log) : (log, archive)
                try require(try Data(contentsOf: present) == data && !fm.fileExists(atPath: absent.path), "\(count) 字节轮转错误")
            }
            return "超限转存为 .1 并覆盖旧转存"
        }
    }

    private func colorAndDepth() {
        check("清元数据保留色域") {
            let p3 = Self.root.appendingPathComponent("p3.png")
            guard let space = CGColorSpace(name: CGColorSpace.displayP3) else { throw ConversionError.failed("P3 不可用") }
            try bitmap(p3, width: 64, height: 64, space: space) { ctx in
                ctx.setFillColor(CGColor(colorSpace: space, components: [0, 1, 0.2, 1])!)
                ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            }
            let name = try image(convert(p3, "png", strip: true)).colorSpace?.name as String? ?? "无"
            try require(name == CGColorSpace.displayP3 as String, "输出色彩空间：\(name)")
            return "输出色彩空间：\(name)"
        }
        check("清元数据保留 16 位") {
            let deep = Self.root.appendingPathComponent("deep16.png")
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw ConversionError.failed("sRGB 不可用") }
            try bitmap(deep, width: 256, height: 16, bits: 16, space: space) { ctx in
                for x in 0..<256 {
                    ctx.setFillColor(CGColor(colorSpace: space, components: [CGFloat(x) / 255, 0.2, 0.6, 1])!)
                    ctx.fill(CGRect(x: x, y: 0, width: 1, height: 16))
                }
            }
            let bits = try image(convert(deep, "png", strip: true)).bitsPerComponent
            try require(bits == 16, "输出位深：\(bits)-bit")
            return "输出位深：\(bits)-bit"
        }
    }

    private func subprocesses() {
        check("无进展超时中止") {
            let began = Date()
            let stalled = try Shell.run("/bin/sleep", ["30"], idleTimeout: 1)
            let elapsed = Date().timeIntervalSince(began)
            try require(stalled.timedOut && elapsed < 10, "无进展进程未在空闲超时内中止")
            return String(format: "%.1fs", elapsed)
        }
        check("持续进展不被误杀") {
            let busy = try Shell.run("/bin/sh", ["-c", "for i in 1 2 3 4; do echo tick; sleep 0.7; done"], idleTimeout: 1)
            try require(!busy.timedOut && busy.status == 0, "持续有进展的进程被空闲超时误杀")
            return "总耗时超过空闲阈值仍完成"
        }
        check("子进程输出完整性") {
            let big = try Shell.run("/usr/bin/seq", ["1", "300000"], captureOutput: true)
            let bigOK = big.stdout.split(separator: "\n").last == "300000"
            var lines: [String] = []
            let split = try Shell.run("/bin/sh",
                ["-c", "printf '\\344\\270'; sleep 0.3; printf '\\255\\n'; printf tail"], onStdoutLine: { lines.append($0) })
            let splitOK = lines == ["中", "tail"] && split.stdout == "中\ntail"
            try require(bigOK && splitOK, "大输出=\(bigOK) 分块字符=\(splitOK) \(lines)")
            return "大输出尾行、分块中文、无换行末行"
        }
    }

    // MARK: - 页面与格式

    private func directory(_ name: String) throws -> URL {
        let url = Self.root.appendingPathComponent(name)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func pages() {
        check("PDF 逐页图片与文字") {
            let dir = try directory("pdf-pages")
            let multi = dir.appendingPathComponent("三页.pdf")
            let single = dir.appendingPathComponent("单页 v1.2.pdf")
            try require(Self.makeTextPDF(at: multi, pages: ["第一页 Alpha", "第二页 Beta", "第三页 Gamma"])
                && Self.makeTextPDF(at: single, pages: ["Only page"]), "生成 PDF 样本失败")
            let folder = try convert(multi, "png", in: dir)
            let pages = try fm.contentsOfDirectory(atPath: folder.path).sorted()
            let firstSize = pages.first.flatMap { Self.imagePixelSize(folder.appendingPathComponent($0)) }
            let folderOK = folder.lastPathComponent == "三页 - PNG 页面"
                && pages == ["三页-1.png", "三页-2.png", "三页-3.png"]
                && firstSize == CGSize(width: 1190, height: 1684)
            let again = try convert(multi, "png", in: dir)
            let againOK = again.lastPathComponent == "三页 - PNG 页面 2"
            let one = try convert(single, "jpg", in: dir)
            let oneOK = one.lastPathComponent == "单页 v1.2.jpg" && Self.imagePixelSize(one) != nil
            let content = try String(contentsOf: convert(multi, "txt", in: dir), encoding: .utf8)
            let textOK = content.contains("第二页 Beta") && content.contains("Gamma")
            try require(folderOK && againOK && oneOK && textOK,
                "文件夹=\(folderOK) \(pages) \(String(describing: firstSize)) 避让=\(againOK) 单页=\(oneOK) 文字=\(textOK)")
            return "3 页出文件夹、单页出文件、同名避让、文字提取"
        }
        guard let csv = fixtures["csv"], let longText = fixtures["longtxt"] else { return }
        check("表格互转与文档逐页出图") {
            let dir = try directory("sheets")
            let book = try convert(csv, "xlsx", in: dir)
            let back = try convert(book, "csv", in: dir)
            func normalized(_ url: URL) throws -> String {
                try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let roundTrip = try normalized(back)
            let csvOK = try normalized(csv) == roundTrip
            let ods = try convert(book, "ods", in: dir)
            let odsOK = ods.pathExtension == "ods" && Engine.fileSize(ods) > 0
            let folder = try convert(longText, "png", in: dir)
            let count = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }.count
            let pagesOK = folder.lastPathComponent == "长文 - PNG 页面" && count >= 2
            try require(csvOK && odsOK && pagesOK, "CSV 往返=\(csvOK) \(roundTrip.debugDescription) ODS=\(odsOK) 多页=\(pagesOK)（\(count) 页）")
            return "CSV↔Excel 往返、Excel→ODS、长文本 \(count) 页出文件夹"
        }
    }

    private func formats() {
        func file(_ name: String) -> URL { URL(fileURLWithPath: "/x/" + name) }
        func outputs(_ url: URL) -> Set<String> { Set(FormatCatalog.outputs(for: url).map(\.ext)) }
        check("新增输入格式识别") {
            let code = Self.root.appendingPathComponent("index.ts")
            try "export const answer = 42\n".write(to: code, atomically: true, encoding: .utf8)
            func kind(_ name: String) -> FileKind { FormatCatalog.kind(of: file(name)) }
            return try rules([
                ("DNG/CR3/NEF 是图片", ["a.dng", "a.cr3", "a.nef"].allSatisfy { kind($0) == .image }),
                ("PSD/EXR/TGA/JP2 是图片", ["a.psd", "a.exr", "a.tga", "a.jp2"].allSatisfy { kind($0) == .image }),
                ("MTS/3GP/VOB 是视频", ["a.mts", "a.3gp", "a.vob"].allSatisfy { kind($0) == .media }),
                ("CAF 只给音频输出", !outputs(file("a.caf")).contains("mp4")),
                ("TS 视频识别", fixtures["ts"].map { FormatCatalog.kind(of: $0) == .media } == true),
                ("TS 源码不当视频", FormatCatalog.kind(of: code) == .unknown),
            ])
        }
        check("动图/HEVC/图标/解压等") {
            let dir = try directory("group23")
            func output(_ key: String, _ ext: String) throws -> URL {
                guard let input = fixtures[key] else { throw ConversionError.failed("缺少 \(key) 样本") }
                return try convert(input, ext, in: dir)
            }
            func codec(_ url: URL) throws -> String { try probe(url, "v:0", "codec_name,width,height") }
            func count(_ url: URL) -> Int { CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 0 }
            let gif = try output("gif", "mp4")
            let hevc = try output("mp4", "hevc")
            let prores = try output("mp4", "prores")
            var results: [(String, Bool)] = try [
                ("GIF→MP4 偶数宽高", codec(gif) == "h264,160,98"),
                ("HEVC 写成 .mp4", hevc.pathExtension == "mp4" && codec(hevc).hasPrefix("hevc,")),
                ("ProRes 写成 .mov", prores.pathExtension == "mov" && codec(prores).hasPrefix("prores,")),
                ("视频封面 PNG", Self.imagePixelSize(output("mp4", "png")) == CGSize(width: 320, height: 240)),
                ("ICO 含 6 个尺寸", count(output("png", "ico")) == 6),
                ("ICNS 含多个尺寸", count(output("png", "icns")) >= 5),
                ("SVG→PNG 2 倍且透明", Self.imagePixelSize(output("svg", "png")) == CGSize(width: 320, height: 200)),
            ]
            if fixtures["7z"] != nil && fixtures["gz"] != nil {
                let folder = try output("7z", "extract")
                let nested = try String(contentsOf: folder.appendingPathComponent("sub/b.txt"), encoding: .utf8)
                let zip = try output("7z", "repack")
                let listing = try tool("bsdtar", ["-tf", zip.path])
                let single = try output("gz", "extract")
                let text = try String(contentsOf: single, encoding: .utf8)
                results += [
                    ("7z 解压出同名文件夹", folder.lastPathComponent == "pack" && nested == "中文"),
                    ("7z 重新打包成 ZIP", zip.lastPathComponent == "pack.zip" && listing.contains("pack/sub/b.txt")),
                    ("单个 .gz 还原成文件", single.lastPathComponent == "notes.txt" && text == "hello"),
                ]
            }
            let still = dir.appendingPathComponent("still.gif")
            guard let png = fixtures["png"] else { throw ConversionError.failed("缺少静态 GIF 源图") }
            try write(image(png), to: still, type: UTType.gif.identifier)
            let zip = outputs(file("a.zip")), tgz = outputs(file("a.tar.gz"))
            results += [
                ("静态 GIF 不给视频", !outputs(still).contains("mp4")),
                ("音频不给 HEVC/封面", outputs(file("a.mp3")).isDisjoint(with: ["hevc", "prores", "png", "jpg"])),
                ("ZIP 不重新打包成 ZIP", !zip.contains("repack") && zip.contains("tgz")),
                ("tar.gz 不再转 tar.gz", !tgz.contains("tgz") && tgz.contains("repack")),
            ]
            return try rules(results, unit: "项")
        }
        check("输出格式按输入过滤") {
            func exts(_ first: String, _ others: String...) -> Set<String> {
                let urls = ([first] + others).map(file)
                return Set(FormatCatalog.formats(for: FormatCatalog.kind(of: urls[0]), sources: urls).map(\.ext))
            }
            let csv = exts("a.csv"), mp3 = exts("a.mp3"), jpg = exts("a.jpg")
            return try rules([
                ("pptx 转 PDF/HTML/ODP/逐页图片", exts("a.pptx") == ["pdf", "html", "odp", "png", "jpg"]),
                ("xlsx 转 PDF/HTML/ODS/CSV/逐页图片", exts("a.xlsx") == ["pdf", "html", "ods", "csv", "png", "jpg"]),
                ("pdf 可转 HTML/文本/PNG/JPEG", exts("a.pdf") == ["html", "txt", "png", "jpg"]),
                ("docx 保留文字类格式与逐页图片", exts("a.docx") == Set(FormatCatalog.documents.map(\.ext))
                    .subtracting(FormatCatalog.spreadsheetOutputExts).subtracting(FormatCatalog.presentationOutputExts)),
                ("csv 不含 epub/md，可存成 Excel", csv.isDisjoint(with: ["epub", "md", "csv", "pptx"])
                    && csv.isSuperset(of: ["docx", "xlsx"])),
                ("mp3 不含视频/GIF", mp3.isDisjoint(with: ["mp4", "mov", "mkv", "webm", "avi", "wmv", "gif"])
                    && mp3.contains("flac")),
                ("mp4 保留全部音视频格式", exts("a.mp4") == Set(FormatCatalog.medias.map(\.ext))),
                ("jpg 保留 JPEG 重新编码", jpg.contains("jpg")),
                ("不可写的格式不提供", jpg.contains("avif") == FormatCatalog.canWriteImage("avif")),
                ("多文件取交集", exts("a.docx", "b.pdf") == ["html", "txt", "png", "jpg"]),
            ])
        }
    }

    // MARK: - 图片与 PDF 样本

    private func image(_ url: URL) throws -> CGImage {
        guard let input = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(input, 0, nil)
        else { throw ConversionError.failed("无法读取 \(url.lastPathComponent)") }
        return image
    }

    private func write(_ image: CGImage, to url: URL, type: String, orientation: Int? = nil) throws {
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)
        else { throw ConversionError.failed("无法写入 \(type)") }
        let properties = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        CGImageDestinationAddImage(output, image, properties)
        try require(CGImageDestinationFinalize(output), "写入 \(url.lastPathComponent) 失败")
    }

    private func bitmap(_ url: URL, width: Int, height: Int, bits: Int = 8, space: CGColorSpace = CGColorSpaceCreateDeviceRGB(),
                        orientation: Int? = nil, draw: (CGContext) -> Void) throws {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ConversionError.failed("创建位图失败") }
        draw(ctx)
        guard let image = ctx.makeImage() else { throw ConversionError.failed("绘制位图失败") }
        let type = url.pathExtension == "jpg" ? UTType.jpeg : .png
        try write(image, to: url, type: type.identifier, orientation: orientation)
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
}
