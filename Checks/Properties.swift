import AppKit
import ImageIO
import UniformTypeIdentifiers

/// 确定性生成输入，失败时报告可直接重放的参数。只写入本次创建的临时目录。
@MainActor
enum Properties {
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        precondition(CancellationProperties.verify())
        try PublicationProperties.verify(root)
        try ServiceProperties.verify(root)
        try catalog(root)
        media()
        remux()
        toolsAndQuality()
        try batches(root, ext: "jpg")
        try batches(root, ext: "webp")
        try audioBatches(root)
        try streamOrder()
        try pages(root)
        documents(root)
        try edits(root)
        try trimTracks(root)
        interaction()
        geometry()
        try spreadsheets(root)
        try files(root)
        try images(root)
        print("PASS properties")
    }

    static func catalog(_ root: URL) throws {
        let all = FormatCatalog.all
        precondition(Set(all.map(\.id)).count == all.count)
        for kind in FileKind.allCases {
            precondition(FormatCatalog.formats(for: kind).allSatisfy { $0.kind == kind })
        }
        for (name, id) in [("a.JPEG","image.jpg"), ("a.jPg","image.jpg"), ("a.TiF","image.tiff"),
                           ("a.TIFF","image.tiff"), ("a.mp4","media.mp4"), ("a.webm","media.webm")] {
            let selected = FormatCatalog.compressionFormat(for: root.appendingPathComponent(name))
            precondition(selected?.id == id)
        }
        for (ext, type) in [("JPEG", UTType.jpeg), ("TiF", UTType.tiff)] {
            let url = root.appendingPathComponent("压缩别名." + ext)
            ProbeFixtures.writeImage(url, type: type, width: 2048, height: 1024, orientation: nil)
            let original = try ProbeFixtures.digest(url)
            let plan = ConversionPlan(format: FormatCatalog.compressionFormat(for: url)!, options: .make(.smaller), compress: true)
            let result = plan.batch([url])[0]
            guard try original == ProbeFixtures.digest(url) else { throw ConversionError.failed("压缩改写源文件") }
            if let output = result.output {
                precondition(output.pathExtension == plan.format.ext && Engine.fileSize(output) < Engine.fileSize(url))
                precondition(Engine.imagePixelSize(output) == CGSize(width: 1600, height: 800))
            } else { precondition(result.outcome == .keptOriginal) }
        }
        let model = AppModel()
        let names = ["a.jpg","b.PNG","c.gif","d.pdf","e.docx","f.xlsx","g.ODS","h.odp","i.ppt",
                     "j.csv","k.svg","l.mp3","m.mov","n.zip","o.gz","p.tar.gz","q.tgz","r.ts","s","t.gif"]
        let urls = names.map { root.appendingPathComponent($0) }
        try Data("not a gif".utf8).write(to: urls.last!)
        for i in 6...7 {
            try Data([80,75,3,4]).write(to: urls[i])
            precondition(FormatCatalog.kind(of: urls[i]) == .document)
            precondition(!FormatCatalog.outputs(for: urls[i]).contains { $0.ext == urls[i].pathExtension.lowercased() })
        }
        for kind in FileKind.allCases {
            let all = FormatCatalog.formats(for: kind)
            precondition(Set(all.map(\.id)).count == all.count)
            precondition(FormatCatalog.formats(for: kind, sources: []) == all)
            for a in urls {
                for b in urls {
                    let batch = [a,b,a]
                    let sets = batch.filter { FormatCatalog.kind(of: $0) == kind }.map { FormatCatalog.outputs(for: $0) }
                    let expected = all.filter { f in sets.allSatisfy { $0.contains(f) } }
                    precondition(FormatCatalog.formats(for: kind, sources: batch) == expected, "\(kind) \(batch)")
                    precondition(FormatCatalog.formats(for: kind, sources: [b,a]) == expected)
                }
            }
        }
        for url in urls {
            model.files = [InputFile.make(url)]
            precondition(model.availableFormats == FormatCatalog.outputs(for: url))
            model.files.append(InputFile.make(url))
            precondition(model.availableFormats == FormatCatalog.outputs(for: url))
            model.files.removeAll()
            precondition(model.availableFormats.isEmpty)
        }
        for ext in ["jpg","png","avif","jp2","webp","bmp","gif"] {
            precondition(FormatCatalog.outputs(for: urls[0]).contains { $0.ext == ext } == FormatCatalog.canWriteImage(ext))
        }
        let audio = ["mp3", "m4a", "wav", "flac", "aiff", "ogg", "opus", "wma"]
        for ext in FormatCatalog.audioExts {
            let src = root.appendingPathComponent("录音.\(ext)")
            precondition(FormatCatalog.outputs(for: src).map(\.ext) == audio)
        }
        for format in FormatCatalog.medias {
            precondition((FanItem.symbol(for: format) == "music.note") == audio.contains(format.ext))
        }
        let header = urls[18]
        for (magic, ext) in [("%PDF","pdf"),("GIF8","gif"),("fLaC","flac"),("OggS","ogg")] {
            for length in 0...35 {
                try Data((magic + String(repeating: "x", count: length)).utf8).write(to: header)
                precondition(FormatCatalog.effectiveExtension(of: header) == ext)
            }
        }
        for n in [0,1,188,189,376] {
            for position in [0,188,189] {
                var bytes = Data(repeating: 0, count: n)
                if n > 0 { bytes[0] = 71 }
                if n > position { bytes[position] = 71 }
                try bytes.write(to: urls[17])
                precondition(FormatCatalog.looksLikeMPEGTS(urls[17]) == (n >= 189 && position == 188))
            }
        }
        // 同一路径内容换掉后，不能沿用上一轮的帧数。改变第二个文件也必须使缓存失效。
        model.files = [InputFile.make(urls[0])]
        let still = model.availableFormats
        model.files.append(InputFile.make(urls[2]))
        precondition(model.availableFormats == still)
        model.files.removeFirst()
        precondition(model.availableFormats.contains { $0.ext == "mp4" })
        try Data("invalid".utf8).write(to: urls[2])
        precondition(model.availableFormats == still)
        model.files = [InputFile.make(urls[4])]
        precondition(model.availableFormats.contains { $0.ext == "docx" })
        model.files.append(InputFile.make(urls[5]))
        precondition(!model.availableFormats.contains { $0.ext == "docx" })
        print("PASS catalog")
    }

    static func documents(_ root: URL) {
        let names = ["one.docx","two.odt","three.pdf","four.svg","five.xlsx","a/六.docx","b/六.odt","img.jpg"]
        let urls = names.map { root.appendingPathComponent($0) }
        for format in ["png","jpg","pdf","txt"] {
            for layout in SpreadsheetPDFLayout.allCases {
                for order in [urls, Array(urls.reversed())] {
                    let (intermediate, plan) = DocumentPrefetch.plan(sources: order, ext: format, layout: layout)
                    let toPages = ["png","jpg"].contains(format)
                    precondition(intermediate == (toPages ? "pdf" : format))
                    let unique = order.filter { ["one","two","five"].contains($0.deletingPathExtension().lastPathComponent) }
                    var expected = unique
                    if layout == .fitWidth && intermediate == "pdf" { expected.removeAll { $0.pathExtension == "xlsx" } }
                    if format == "pdf" { expected = order.filter { expected.contains($0) || $0.pathExtension == "pdf" } }
                    precondition(plan == expected, "\(format) \(layout) \(plan)")
                }
            }
        }
        print("PASS batch exclusions and layout")
    }

    static func edits(_ root: URL) throws {
        for ext in ["png","jpg","tiff"] {
            let url = root.appendingPathComponent("编辑.原件." + ext)
            let ctx = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
            try Engine.writeBitmap(ctx.makeImage()!, to: url)
            let original = try Data(contentsOf: url)
            let image = NSImage(contentsOf: url)!
            editorGestures(url, image: image)
            let crop = CropModel(url: url, image: image)
            crop.selection = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            let redaction = RedactModel(url: url, image: image)
            redaction.rects = [crop.selection]
            let cropped = try crop.performCrop()
            let masked = try redaction.render()
            precondition(Engine.imagePixelSize(cropped) == CGSize(width: 50, height: 30))
            precondition(Engine.imagePixelSize(masked) == CGSize(width: 100, height: 60))
            let bitmap = NSBitmapImageRep(data: try Data(contentsOf: masked))!
            precondition(bitmap.colorAt(x: 50, y: 30)!.brightnessComponent < 0.1)
            precondition(bitmap.colorAt(x: 5, y: 5)!.brightnessComponent > 0.9)
            let unchanged = try Data(contentsOf: url)
            precondition(original == unchanged)
        }
        print("PASS image crop, redaction and source preservation")
    }

    // 非空片段、跨左/右边界、整个片段没有字幕事件。独立读取产物，不用待测解析器自验。
    static func trimTracks(_ root: URL) throws {
        guard let ffmpeg = Shell.which("ffmpeg"), let probe = Shell.which("ffprobe") else {
            print("SKIP trim tracks (ffmpeg/ffprobe unavailable)")
            return
        }
        let caption = root.appendingPathComponent("trim.srt")
        try "1\n00:00:01,000 --> 00:00:03,000\n双语字幕\n".write(to: caption, atomically: true, encoding: .utf8)
        let input = root.appendingPathComponent("双轨.mkv")
        let make = try Shell.run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=160x96:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440", "-f", "lavfi", "-i", "sine=frequency=770",
            "-i", caption.path, "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s", "-map", "3:s",
            "-t", "5", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le", "-c:s", "srt",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=jpn",
            "-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=jpn",
            "-disposition:a", "0", "-disposition:s:0", "0", "-disposition:s:1", "forced", input.path])
        guard make.status == 0 else { throw ConversionError.failed(make.stderr) }
        let original = try Data(contentsOf: input)
        let mkv = FormatCatalog.medias.first { $0.ext == "mkv" }!
        func verifyTracks(_ file: URL) throws {
            let result = try Shell.run(probe, ["-v","error","-show_entries",
                "stream=codec_type:stream_disposition=default,forced:stream_tags=language",
                "-of","csv=p=0",file.path], captureOutput: true)
            let rows = result.stdout.split(separator: "\n").filter { !$0.hasPrefix("video") }
            guard rows == ["audio,0,0,eng","audio,0,0,jpn","subtitle,0,0,eng","subtitle,0,1,jpn"] else {
                throw ConversionError.failed("轨道、语言或默认及强制标记改变 \(rows)")
            }
        }
        try verifyTracks(input)
        // 同批的短片独立探测，画面逐个编码。结果严格跟随输入顺序。
        let fm = FileManager.default
        let destination = root.appendingPathComponent("视频批量")
        let plan = ConversionPlan(format: mkv, directory: destination)
        let sources = try (0..<5).map { i in
            let file = root.appendingPathComponent("短片-\(i).mkv")
            try fm.copyItem(at: input, to: file)
            return file
        }
        func width(_ urls: [URL]) -> Int {
            plan.group(urls[...], cancellation: ConversionCancellation()).count
        }
        precondition(width(sources) == min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2)))
        let numbered = root.appendingPathComponent("短片-0 2.mov")
        try fm.copyItem(at: input, to: numbered)
        precondition(width([numbered,sources[0]]) == 1 && width([sources[0],numbered]) == 1)
        let tooLarge = root.appendingPathComponent("长片.mkv")
        try Data().write(to: tooLarge)
        let handle = try FileHandle(forWritingTo: tooLarge)
        try handle.truncate(atOffset: 32 * 1024 * 1024 + 1)
        try handle.close()
        precondition(width([tooLarge,sources[1]]) == 1 && width([sources[1],tooLarge]) == 1)
        let linked = root.appendingPathComponent("指向长片.mkv")
        try fm.createSymbolicLink(at: linked, withDestinationURL: tooLarge)
        precondition(width([sources[0],linked]) == 1)
        let token = ConversionCancellation()
        let interrupted = plan.batch(sources, cancellation: token, progress: { _,_,_ in token.cancel() })
        precondition(interrupted.allSatisfy { $0.outcome == .cancelled })
        let left = try fm.contentsOfDirectory(atPath: destination.path)
        precondition(left.isEmpty)
        let batch = plan.batch(sources)
        precondition(batch.map(\.source) == sources && batch.allSatisfy(\.ok))
        for (src, result) in zip(sources, batch) {
            guard let out = result.output, src.lastPathComponent == out.lastPathComponent else {
                throw ConversionError.failed("视频批次文件顺序改变")
            }
            try verifyTracks(out)
        }
        print("PASS video preparation, ordering, cancellation and track preservation")
        // 旧容器的两条音轨与两条同名外挂字幕。仅第二个文件重名也必须给全组换名。
        let surround = root.appendingPathComponent("多声道.mkv")
        let mix = try Shell.run(ffmpeg, ["-v","error","-i",input.path,"-map","0","-c","copy",
            "-c:a:0","pcm_s16le","-ac:a:0","6",surround.path])
        guard mix.status == 0 else { throw ConversionError.failed(mix.stderr) }
        let occupied = root.appendingPathComponent("多声道.2.jpn.srt")
        try Data([99]).write(to: occupied)
        for (index, ext) in ["avi","wmv"].enumerated() {
            let target = FormatCatalog.medias.first { $0.ext == ext }!
            let result = ConversionPlan(format: target, directory: root).batch([surround])[0]
            guard let file = result.output else { throw ConversionError.failed(result.error ?? "旧容器导出失败") }
            guard file.lastPathComponent == "多声道 \(index + 2).\(ext)", try Data(contentsOf: occupied) == Data([99]) else {
                throw ConversionError.failed("外挂字幕与视频没有共同避让同名文件")
            }
            let audio = try Shell.run(probe, ["-v","error","-select_streams","a","-show_entries",
                "stream=channels","-of","csv=p=0",file.path], captureOutput: true)
            precondition(audio.stdout.split(separator: "\n") == ["6","1"])
            var total = Engine.fileSize(file)
            for suffix in ["1.eng.srt","2.jpn.srt"] {
                let sidecar = file.deletingPathExtension().appendingPathExtension(suffix)
                total += Engine.fileSize(sidecar)
                let text = try String(contentsOf: sidecar, encoding: .utf8)
                precondition(text.contains("双语字幕") && text.contains("00:00:01,000 --> 00:00:03,000"))
            }
            precondition(result.outputSummary?.outputBytes == total)
        }
        // 压缩后体积变大时只留原件，复用已有字幕名也不能遗留一组新字幕。
        let small = root.appendingPathComponent("压缩.mkv")
        let compact = try Shell.run(ffmpeg, ["-v","error","-i",input.path,"-map","0","-c","copy",
            "-c:a","aac","-b:a","32k",small.path])
        guard compact.status == 0 else { throw ConversionError.failed(compact.stderr) }
        for ext in ["avi","wmv"] {
            let dir = root.appendingPathComponent("压缩目录-" + ext)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let reserved = dir.appendingPathComponent("压缩.1.eng.srt")
            try Data([31]).write(to: reserved)
            let target = FormatCatalog.medias.first { $0.ext == ext }!
            let result = ConversionPlan(format: target, options: .make(.balanced), directory: dir, compress: true).batch([small])[0]
            let files = try fm.contentsOfDirectory(atPath: dir.path)
            guard result.outcome == .keptOriginal, result.outputSummary?.isSmaller == false,
                  files == [reserved.lastPathComponent], try Data(contentsOf: reserved) == Data([31]) else {
                throw ConversionError.failed("压缩未减小体积时遗留文件 \(ext) \(files)")
            }
        }
        func timestamps(_ file: URL) throws -> [Int] {
            let data = try Shell.run(probe, ["-v", "error", "-select_streams", "v:0", "-show_entries",
                "packet=pts", "-of", "csv=p=0", file.path], captureOutput: true)
            return data.stdout.split(separator: "\n").compactMap { Int($0) }.sorted()
        }
        // 两类时钟漂移。大幅偏移会丢帧，小幅偏移只改变呈现时间，数帧无法发现。
        for step in ["N", "floor(N/20)"] {
            let drift = root.appendingPathComponent("时钟偏差.mkv")
            let shift = try Shell.run(ffmpeg, ["-v", "error", "-y", "-i", input.path, "-map", "0", "-c", "copy",
                "-disposition:a", "+0", "-disposition:s", "+0",
                "-bsf:v", "setts=pts=PTS-\(step):dts=DTS-\(step)", drift.path])
            guard shift.status == 0 else { throw ConversionError.failed(shift.stderr) }
            let output = try ConversionPlan(format: mkv, directory: root).write(drift)
            let expected = try timestamps(drift), saved = try timestamps(output)
            guard expected.count == 120, expected == saved else {
                throw ConversionError.failed("重编码视频帧时间不同 \(step) \(expected.count) → \(saved.count)")
            }
            try verifyTracks(output)
            guard step == "N" else { continue }
            for ext in ["avi", "wmv", "webm"] {
                let target = FormatCatalog.medias.first { $0.ext == ext }!
                let file = try ConversionPlan(format: target, directory: root).write(drift)
                // AVI 以空包表示间隔，必须比较解码后的帧，不能只看容器帧数。
                let decoded = try Shell.run(probe, ["-v","error","-select_streams","V:0","-show_entries",
                    "frame=pts_time","-of","csv=p=0",file.path], captureOutput: true)
                let times = decoded.stdout.split(separator: "\n").compactMap { Double($0.prefix { $0 != "," }) }
                guard decoded.status == 0, times.count == expected.count,
                      zip(times,expected).allSatisfy({ abs($0 * 1000 - Double($1)) <= 1.01 }) else {
                    throw ConversionError.failed("\(ext) 重编码后帧时间改变")
                }
            }
        }
        // 首尾短音都落在一个 WMA 帧内，仅核对轨道数检测不到首帧被吞。
        let pulse = root.appendingPathComponent("短音.mkv")
        let tone = #"aevalsrc=0.6*sin(2*PI*530*t)*(between(t\,0.002\,0.010)+between(t\,0.98\,0.999)):s=48000:d=1"#
        let signal = try Shell.run(ffmpeg, ["-v","error","-f","lavfi","-i","testsrc2=s=160x96:r=24:d=1",
            "-f","lavfi","-i",tone,"-c:v","libx264","-c:a","pcm_s16le",pulse.path])
        guard signal.status == 0 else { throw ConversionError.failed(signal.stderr) }
        for ext in ["wmv","wma"] {
            let target = FormatCatalog.medias.first { $0.ext == ext }!
            let file = try ConversionPlan(format: target, directory: root).write(pulse)
            let pcm = root.appendingPathComponent(ext + ".raw")
            let decode = try Shell.run(ffmpeg, ["-v","error","-i",file.path,"-map","0:a:0","-f","s16le",pcm.path])
            guard decode.status == 0 else { throw ConversionError.failed(decode.stderr) }
            let bytes = try Data(contentsOf: pcm)
            let ok = bytes.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                return samples.count >= 48000 && [96..<480, 47040..<47952].allSatisfy {
                    samples[$0].contains { abs(Int($0)) > 2000 }
                }
            }
            guard ok else { throw ConversionError.failed("\(ext) 片头或片尾短音丢失") }
        }
        func digest(_ source: URL) throws -> String {
            let result = try Shell.run(ffmpeg, ["-v","error","-i",source.path,"-map","0:V:0",
                "-c:v","copy","-f","hash","-"], captureOutput: true)
            guard result.status == 0, result.stdout.contains("SHA256=") else { throw ConversionError.failed(result.stderr) }
            return result.stdout
        }
        // 24fps 含空帧，或单帧仅隔 1ms。x264 的码率分配须与原编码器一致，显示时间须与源文件一致。
        for (frames, filter) in [
            (96, #"select=not(eq(mod(n\,5)\,2))"#),
            (120, #"settb=1/1000,setpts=if(eq(N\,60)\,PREV_OUTPTS+1\,PTS)"#)
        ] {
            let gap = root.appendingPathComponent("不连续-\(frames).mkv")
            let makeGap = try Shell.run(ffmpeg, ["-v","error","-i",input.path,"-map","0","-c","copy",
                "-vf", filter, "-enc_time_base:v","1/1000", "-fps_mode:v","passthrough", "-c:v","libx264",
                "-disposition:a","+0", "-disposition:s","+0",gap.path])
            guard makeGap.status == 0 else { throw ConversionError.failed(makeGap.stderr) }
            let output = try ConversionPlan(format: mkv, directory: root).write(gap)
            let baseline = root.appendingPathComponent("参考-\(frames).mkv")
            let encode = try Shell.run(ffmpeg, ["-v","error","-i",gap.path,"-map","0:V:0","-c:v","libx264",
                "-preset","veryfast","-crf","22",baseline.path])
            guard encode.status == 0 else { throw ConversionError.failed(encode.stderr) }
            let sourceTimes = try timestamps(gap)
            guard sourceTimes.count == frames, try sourceTimes == timestamps(output), try digest(baseline) == digest(output) else {
                throw ConversionError.failed("非连续时间戳或 H.264 视频内容改变 \(frames)")
            }
            try verifyTracks(output)
        }
        // NTSC 的第 12 / 15 帧在 500.5 ms。带空帧的时间轴允许源文件向上或向下取整。
        for ticks in [24, 30] {
            for bias in ["0.499", "0.5"] {
                let clip = root.appendingPathComponent("取整-\(ticks)-\(bias).mkv")
                let filter = #"settb=1/1000,setpts=floor(N*1001/\#(ticks)+\#(bias)),select=not(eq(mod(n\,7)\,2))"#
                let sample = try Shell.run(ffmpeg, ["-v","error","-f","lavfi","-i",
                    "testsrc2=s=160x96:r=\(ticks * 1000)/1001:d=2", "-i",input.path,
                    "-map","0:v","-map","1:a","-map","1:s","-c","copy","-c:v","libx264","-vf",filter,
                    "-fps_mode:v","passthrough","-enc_time_base:v","1/1000",
                    "-disposition:a","+0","-disposition:s","+0",clip.path])
                guard sample.status == 0 else { throw ConversionError.failed(sample.stderr) }
                let output = try ConversionPlan(format: mkv, directory: root).write(clip)
                let times = try timestamps(clip)
                guard times.contains(bias == "0.5" ? 501 : 500), try timestamps(output) == times else {
                    throw ConversionError.failed("半毫秒取整改变了帧时间 \(ticks) \(bias)")
                }
                try verifyTracks(output)
            }
        }
        for start in [0.25, 1.5, 2.5, 3.5] {
            let out = try TrimExport.run(url: input, start: start, end: start + 1.25, isAudioOnly: false)
            try verifyTracks(out)
            for i in 0...1 {
                let time = try Shell.run(probe, ["-v","error","-select_streams","s:\(i)","-show_entries",
                    "packet=pts_time,duration_time","-of","csv=p=0",out.path], captureOutput: true)
                let got = time.stdout.split { $0 == "," || $0 == "\n" }.compactMap { Double($0) }
                let t = max(0, 1 - start), length = min(1.25, 3 - start) - t
                guard time.status == 0, length <= 0 ? got.isEmpty :
                    (got.count == 2 && abs(got[0] - t) < 0.05 && abs(got[1] - length) < 0.05) else {
                    throw ConversionError.failed("字幕时间 start=\(start) track=\(i) actual=\(got)")
                }
            }
        }
        guard try Data(contentsOf: input) == original else { throw ConversionError.failed("源片被改动") }
        print("PASS trim tracks")
    }

    static func remux() {
        let groups = [[], ["aac"], ["aac","aac"], ["flac","opus"], ["flac","aac"], ["aac","unknown"],
                      ["unknown"], ["flac","pcm_s16le","aac"], ["opus","unknown","pcm_s24be","aac"]]
        for codec in ["h264","hevc","vp9"] {
            for audio in groups {
                for ext in ["mp4","mov","mkv","webm","prores","hevc"] {
                    var info = Engine.MediaProbe()
                    info.inspected = true
                    info.videoCodec = codec
                    info.audio = audio.map { Engine.AudioTrack(codec: $0) }
                    info.subtitles = ["subrip","ass"].map { Engine.SubtitleTrack(codec: $0) }
                    let aac = audio.allSatisfy { $0 == "aac" }
                    let compatible = ext == "mkv" ? codec != "vp9" && audio.allSatisfy { ["flac","opus","aac"].contains($0) }
                        : ["mp4","mov"].contains(ext) && codec == "h264" && aac
                    for source in ["m4v", "mp4", "mov", "mkv", "webm"] {
                        let plan = info.copyPlan(from: source, to: ext, options: .none)
                        precondition(plan.video == (source != "webm" && compatible && source != ext))
                        for (i, track) in audio.enumerated() {
                            let keep = ext == "mkv" ? track != "unknown"
                                : source != "webm" && ["mp4","mov","hevc"].contains(ext) && track == "aac"
                            precondition(plan.audio.contains(i) == keep)
                            var changed = info
                            changed.audio[i].codec = "different"
                            precondition(info.matchesTracks(changed, copied: plan) != keep)
                        }
                    }
                    precondition(info.copyPlan(from: "avi", to: ext, options: .none) == Engine.CopyPlan())
                    for preset in CompressionPreset.allCases {
                        precondition(info.copyPlan(from: "m4v", to: ext, options: .make(preset)) == Engine.CopyPlan())
                    }
                    let all = Engine.CopyPlan(video: true, audio: IndexSet(audio.indices))
                    precondition(info.matchesTracks(info, copied: all))
                    var saved = info
                    saved.subtitles.removeLast()
                    precondition(!info.matchesTracks(saved, copied: Engine.CopyPlan()))
                    saved = info
                    saved.audio.append(Engine.AudioTrack(codec: "aac"))
                    precondition(!info.matchesTracks(saved, copied: all))
                    saved = info
                    saved.width = 128
                    precondition(!info.matchesTracks(saved, copied: all))
                }
            }
        }
        for duration in [0.0, 59.99, 60, 600] {
            for pixels in ["yuv420p", "yuv420p10le", "yuv444p"] {
                for order in ["progressive", "tt", "unknown"] {
                    var info = Engine.parseProbe(json: """
                    {"format":{"duration":"\(duration)"},"streams":[{"codec_type":"video",
                    "codec_name":"hevc","pix_fmt":"\(pixels)","field_order":"\(order)"}]}
                    """)
                    let supported = pixels == "yuv420p" && order == "progressive"
                    precondition(!info.useHardwareDecode(for: "mov"))
                    precondition(info.useHardwareDecode(for: "mkv") == (duration >= 60 && supported))
                    info.videoCodec = "av1"
                    for output in FormatCatalog.medias {
                        let needsVideo = !FormatCatalog.audioOutputExts.contains(output.ext)
                        precondition(info.useHardwareDecode(for: output.ext) == (supported && needsVideo))
                    }
                    info.videoCodec = "vp9"
                    for (width, height, eligible) in [(1280,720,false), (1920,1080,false), (1920,2160,false),
                                                       (3840,1080,false), (3840,2160,true), (4096,2160,true)] {
                        info.width = width
                        info.height = height
                        precondition(!info.useHardwareDecode(for: "mov"))
                        precondition(info.useHardwareDecode(for: "mkv") == (duration >= 60 && supported && eligible))
                    }
                }
            }
        }
        var hd = Engine.MediaProbe()
        hd.videoCodec = "h264"
        hd.pixelFormat = "yuv420p"
        hd.duration = 60
        hd.progressive = true
        for height in [720, 1079, 1080, 2160] {
            hd.height = height
            precondition(hd.useHardwareDecode(for: "mkv") == (height >= 1080))
        }
        print("PASS remux eligibility, decoder limits and missing tracks")
    }

    static func toolsAndQuality() {
        let items = ToolKind.allCases.map(FanItem.tool) + ActionKind.allCases.map(FanItem.action)
        precondition(Set(items.map(\.id)).count == items.count)
        precondition(items.allSatisfy { !$0.title.isEmpty && !$0.hint.isEmpty && !$0.symbol.isEmpty })
        for kind in FileKind.allCases {
            for ext in ["pdf","png",""] {
                for count in 1...3 {
                    for menu in [false,true] {
                        let pdf = ext == "pdf"
                        let merge = pdf && (!menu || count > 1)
                        var expected: Set<ToolKind> = [.zipArchive]
                        if kind == .image {
                            expected.formUnion([.cropImage, .redactImage, .rotateRight, .stripMetadata,
                                                .compressImage, .resizeSmall, .qrText, .toPDF])
                        }
                        if kind == .media { expected.insert(.trimMedia) }
                        if kind == .document { expected.insert(.toPDF) }
                        if pdf { expected.insert(.splitPDF) }
                        if merge { expected.insert(.mergePDF) }
                        let tools = ToolKind.allCases.filter { $0.supports(kind: kind, firstExtension: ext, canMerge: merge) }
                        precondition(Set(tools) == expected)
                    }
                }
            }
        }
        let presets: [(CompressionPreset, Double, CGFloat?, Int, String)] = [
            (.smaller, 0.50, 1600, 30, "2M"), (.balanced, 0.76, 2560, 25, "4M"), (.quality, 0.90, nil, 19, "8M")
        ]
        precondition(presets.count == CompressionPreset.allCases.count)
        for (preset, jpeg, side, crf, rate) in presets {
            let task = CompressionOptions.fromDefaults(overriding: preset)
            let compressed = CompressionOptions.make(preset)
            precondition(compressed.maxSide == side && compressed.jpegQuality == jpeg)
            precondition(compressed.videoCRF == crf && compressed.videoBitrate == rate)
            precondition(task.maxSide == nil && task.preset == preset)
            precondition(task.videoCRF == compressed.videoCRF && task.jpegQuality == compressed.jpegQuality)
            for format in FormatCatalog.all { precondition(!preset.guidance(for: format).isEmpty) }
        }
        print("PASS tools and quality")
    }

    static func batches(_ root: URL, ext: String) throws {
        let format = FormatCatalog.images.first { $0.ext == ext }!
        let plan = ConversionPlan(format: format)
        let fm = FileManager.default
        let root = root.appendingPathComponent(ext)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let ctx = CGContext(data: nil, width: 128, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var inputs = [URL]()
        for i in 0..<13 {
            let url = root.appendingPathComponent("图组-\(i).png")
            ctx.setFillColor(CGColor(gray: CGFloat(i) / 13, alpha: 1))
            ctx.fill(CGRect(x: 0,y: 0,width: 128,height: 80))
            try Engine.writeBitmap(ctx.makeImage()!, to: url)
            inputs.append(url)
        }
        if ext == "webp" {
            let width = plan.group(inputs[...], cancellation: ConversionCancellation()).count
            if ProcessInfo.processInfo.activeProcessorCount >= 4 && width < 2 {
                throw ConversionError.failed("小图未能分组输出 WebP")
            }
            guard Shell.which("cwebp") != nil else { print("SKIP WebP encoding (cwebp unavailable)"); return }
        }
        let original = try inputs.map { try Data(contentsOf: $0) }
        let reference = try inputs.map { source in
            let out = try ConversionPlan(format: format, directory: root.appendingPathComponent("串行")).write(source)
            return try Data(contentsOf: out)
        }
        for n in [1,2,3,4,5,9,13] {
            let token = ConversionCancellation()
            let urls = Array(inputs.prefix(n))
            var cursor = 0
            var previous = 0.0
            let results = plan.batch(urls, cancellation: token,
                start: { range in
                    precondition(range.lowerBound == cursor && (1...8).contains(range.count))
                    cursor = range.upperBound
                    previous = 0
                }, progress: { i, value, fraction in
                    precondition(i < cursor && (0...1).contains(value) && (previous...1).contains(fraction))
                    previous = fraction
                }, finish: { end, items in
                    precondition(end == cursor && previous == 1 && items.allSatisfy(\.ok))
                })
            precondition(results.map(\.source) == urls && Set(results.compactMap(\.output)).count == n)
            for (i,item) in results.enumerated() {
                let data = try Data(contentsOf: item.output!)
                precondition(data == reference[i], "串并行输出不一致：\(n) / \(i)")
            }
        }
        let token = ConversionCancellation()
        let stopped = plan.batch(inputs, cancellation: token, finish: { _,_ in token.cancel() })
        let done = stopped.prefix(while: \.ok).count
        precondition((1...8).contains(done) && stopped.count == inputs.count && stopped.dropFirst(done).allSatisfy { $0.outcome == .cancelled })
        let cancel = ConversionCancellation()
        let interruptedDir = root.appendingPathComponent("组内取消")
        try fm.createDirectory(at: interruptedDir, withIntermediateDirectories: false)
        let interruptible = ConversionPlan(format: format, directory: interruptedDir)
        let interrupted = interruptible.batch(inputs, cancellation: cancel, progress: { _, value, _ in
                if value == 1 { cancel.cancel() }
            })
        let leftover = try fm.contentsOfDirectory(atPath: interruptedDir.path)
        guard leftover.isEmpty else { throw ConversionError.failed("取消后残留文件 \(leftover)") }
        precondition(interrupted.count == inputs.count && interrupted.allSatisfy { $0.outcome == .cancelled && $0.output == nil })
        let compressed = ConversionPlan(format: format, options: .make(.balanced), compress: true).batch(inputs)
        precondition(compressed.allSatisfy {
            if $0.outcome == .keptOriginal { return $0.output == nil && $0.outputSummary?.isSmaller == false }
            return $0.ok && $0.outputSummary?.isSmaller == true
        })
        let current = try inputs.map { try Data(contentsOf: $0) }
        precondition(current == original)
        // 常规输入和需要临时输入链接的无后缀图片都应完整清理。
        let broken = root.appendingPathComponent("损坏.png")
        try Data("broken".utf8).write(to: broken, options: .withoutOverwriting)
        let noExtension = root.appendingPathComponent("原图")
        try fm.copyItem(at: inputs[0], to: noExtension)
        let mixed = interruptible.batch([broken, noExtension, inputs[1]])
        precondition(mixed[0].error != nil && mixed.compactMap(\.output).count == 2)
        let saved = try mixed.compactMap(\.output).map { try Data(contentsOf: $0) }
        let names = try fm.contentsOfDirectory(atPath: interruptedDir.path).sorted()
        precondition(saved == Array(reference.prefix(2)) && names == ["原图.\(ext)", "图组-1.\(ext)"].sorted())
        let duplicate = root.appendingPathComponent("另一个/图组-0.png")
        try fm.createDirectory(at: duplicate.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: inputs[1], to: duplicate)
        let collision = [inputs[0], duplicate]
        precondition(plan.group(collision[...], cancellation: ConversionCancellation()).count == 1)
        let dest = root.appendingPathComponent("同名")
        let pair = ConversionPlan(format: format, directory: dest).batch(collision)
        precondition(pair.compactMap { $0.output?.lastPathComponent } == ["图组-0.\(ext)","图组-0 2.\(ext)"])
        // “原名”避让已有文件时会占用“原名 2”，两种顺序都要让先来的文件先选名。
        for n in [2, 3, 10] {
            let numbered = root.appendingPathComponent("图组-0 \(n).png")
            try fm.copyItem(at: inputs[n], to: numbered)
            for order in [[inputs[0], numbered], [numbered, inputs[0]]] {
                guard plan.group(order[...], cancellation: ConversionCancellation()).count == 1 else {
                    throw ConversionError.failed("带编号的文件可能抢占同组输出名 \(order.map(\.lastPathComponent))")
                }
            }
        }
        print("PASS \(ext) batch ordering, progress, cancellation, compression and collisions")
    }

    static func audioBatches(_ root: URL) throws {
        guard let ffmpeg = Shell.which("ffmpeg") else { print("SKIP audio batches (ffmpeg unavailable)"); return }
        let dir = root.appendingPathComponent("音频")
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        let format = FormatCatalog.medias.first { $0.ext == "flac" }!
        let inputs = try (0..<9).map { i in
            let file = dir.appendingPathComponent("片段-\(i)." + ["WAV", "aiff", "aif"][i % 3])
            let tone = try Shell.run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i",
                "sine=frequency=\(321 + i * 60):duration=0.2:sample_rate=48000", "-ac", "2", file.path])
            guard tone.status == 0 else { throw ConversionError.failed(tone.stderr) }
            return file
        }
        let plan = ConversionPlan(format: format)
        func width(_ group: [URL]) -> Int {
            plan.group(group[...], cancellation: ConversionCancellation()).count
        }
        let numbered = dir.appendingPathComponent("片段-0 2.wav")
        let video = dir.appendingPathComponent("电影.mkv")
        precondition(width(inputs) == min(8, max(1, ProcessInfo.processInfo.activeProcessorCount - 2)))
        for other in [inputs[0], numbered, video] {
            precondition(width([inputs[0], other]) == 1 && width([other, inputs[0]]) == 1)
        }
        let broken = dir.appendingPathComponent("损坏.wav")
        try Data([1,2,3]).write(to: broken)
        var group = inputs
        group.insert(broken, at: 2)
        let output = dir.appendingPathComponent("批量")
        let audioPlan = ConversionPlan(format: format, directory: output)
        let results = audioPlan.batch(group)
        precondition(results.map(\.source) == group && results[2].error != nil)
        for item in results where item.source != broken {
            let reference = try ConversionPlan(format: format, directory: dir).write(item.source)
            let expected = try Data(contentsOf: reference)
            guard let file = item.output, try Data(contentsOf: file) == expected else {
                throw ConversionError.failed("音频串并行不一致 " + item.source.lastPathComponent)
            }
        }
        let original = try fm.contentsOfDirectory(atPath: output.path).sorted()
        for immediate in [false, true] {
            let token = ConversionCancellation()
            if immediate { token.cancel() }
            let results = audioPlan.batch(inputs, cancellation: token, progress: { _, _, _ in token.cancel() })
            precondition(results.count == inputs.count && results.allSatisfy { $0.outcome == .cancelled })
            let remaining = try fm.contentsOfDirectory(atPath: output.path).sorted()
            precondition(original == remaining)
        }
        print("PASS PCM batch identity, mixed failure, scheduling and cancellation")
    }

    static func streamOrder() throws {
        let video: [String: Any] = ["codec_type":"video", "width":1920, "height":1080]
        let audio = ["codec_type":"audio", "codec_name":"aac"]
        let subs = ["ass","subrip","webvtt"].map { ["codec_type":"subtitle", "codec_name":$0] }
        for flag in ["attached_pic","timed_thumbnails","still_image"] {
            let cover: [String: Any] = ["codec_type":"video", "width":24, "disposition":[flag:1]]
            for n in 0...subs.count {
                for i in 0...n {
                    var streams: [[String:Any]] = Array(subs.prefix(n))
                    streams.insert(audio, at: i)
                    streams.insert(cover, at: i)
                    streams.append(video)
                    let data = try JSONSerialization.data(withJSONObject: ["streams":streams])
                    let info = Engine.parseProbe(json: String(decoding: data, as: UTF8.self))
                    precondition(info.width == 1920 && info.height == 1080)
                    precondition(info.subtitles.map(\.codec) == subs.prefix(n).compactMap { $0["codec_name"] })
                }
            }
        }
        let codecs = ["ass","webvtt","mov_text","hdmv_pgs_subtitle","dvd_subtitle","unknown"]
        for tag in ["eng", "en", "und", "../", "a.b", " 中", "eng/../../a", ""] {
            let tracks = codecs.map { ["codec_type":"subtitle", "codec_name":$0, "tags":["language":tag]] as [String:Any] }
            let raw = try JSONSerialization.data(withJSONObject: ["streams":tracks])
            let info = Engine.parseProbe(json: String(decoding: raw, as: UTF8.self))
            for ext in ["avi","wmv"] {
                let prefix = tag == "eng" || tag == "en" ? tag + "." : ""
                let plan = try info.subtitleMapping(ext)
                let types = ["ass","vtt","srt","sup","mks","mks"]
                precondition(plan.suffixes == types.indices.map { "\($0 + 1).\(prefix)\(types[$0])" })
                precondition(plan.files.map(\.codec) == ["copy","copy","srt","copy","copy","copy"])
                var saved = info
                saved.subtitles = []
                let copy = Engine.CopyPlan()
                precondition(info.matchesTracks(saved, copied: copy, subtitles: plan))
            }
        }
        for ext in ["avi","wmv"] {
            for channels in [1,2,6,8] {
                for (fmt, pcm) in [("s16","pcm_s16le"),("fltp","pcm_f32le"),("s32","pcm_s24le"),("dbl","pcm_f64le")] {
                    let track = Engine.parseProbe(json: """
                    {"streams":[{"codec_type":"audio","channels":\(channels),"sample_rate":"48000","sample_fmt":"\(fmt)","bits_per_raw_sample":"24"}]}
                    """)
                    let args = Engine.videoArguments(for: ext, audio: track.audio)
                    precondition(args.contains(pcm) == (channels > 2))
                    var damaged = track
                    damaged.audio[0].channels = channels == 1 ? 2 : 1
                    precondition(!track.matchesTracks(damaged, copied: Engine.CopyPlan()))
                }
            }
        }
        for rate in [0,8000,11025,16000,22050,24000,32000,44100,48000,96000] {
            let track = Engine.AudioTrack(codec: "pcm", channels: 2, rate: rate)
            let supported = (8000...48000).contains(rate)
            for ext in ["avi","wmv"] {
                let args = Engine.videoArguments(for: ext, audio: [track])
                precondition(args.contains(track.pcm) != supported)
                precondition(args.contains("-filter:a:0") == (ext == "wmv" && supported))
            }
            if supported {
                let delay = (Double(2 * track.wmaFrameSamples) * 1000 / Double(rate)).rounded() / 1000
                var info = Engine.MediaProbe(startTime: -delay, audio: [track])
                precondition(info.wmaPreroll == 0)
                info.audio[0].codec = "wmav2"
                precondition(info.wmaPreroll == delay)
                info.startTime -= 0.005
                precondition(info.wmaPreroll == 0)
            }
            let standalone = Engine.audioArguments(for: "wma", trimming: true, audio: [track])
            precondition(standalone.contains(track.wmaPadding) == supported)
        }
        print("PASS probe stream order and legacy track plans")
    }

    static func pages(_ root: URL) throws {
        let fm = FileManager.default
        for count in [1,2,3,4,10] {
            let source = root.appendingPathComponent("卷.一-\(count).pdf")
            precondition(SelfTest.makeTextPDF(at: source, pages: (1...count).map { "第\($0)页" }))
            for ext in ["jpg","png"] {
                let format = FormatCatalog.documents.first { $0.ext == ext }!
                var values = [Double]()
                let output = try ConversionPlan(format: format, directory: root).write(source) { values.append($0) }
                precondition(values == values.sorted() && values.last == 1, "\(count) \(values)")
                let images = count == 1 ? [output] : try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
                precondition(images.count == count)
                for (i,url) in images.sorted(by: { $0.path < $1.path }).enumerated() {
                    let suffix = String(format: "%0*d", String(count).count, i+1)
                    let base = source.deletingPathExtension().lastPathComponent
                    let expected = count == 1 ? base : base + "-" + suffix
                    precondition(url.lastPathComponent == expected + "." + ext)
                    precondition(Engine.imagePixelSize(url) == CGSize(width:1190, height:1684))
                }
                let cancel = ConversionCancellation()
                let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
                do {
                    _ = try ConversionPlan(format: format, directory: root).write(source, cancellation: cancel) { value in
                        if value > 0.05 { cancel.cancel() }
                    }
                    preconditionFailure("cancelled pages published")
                } catch is CancellationError {}
                let after = try fm.contentsOfDirectory(atPath: root.path).sorted()
                precondition(before == after)
            }
        }
        print("PASS PDF page naming, progress and cancellation")
    }

    static func media() {
        for fraction in ["24","24000/1001","30","30000/1001","50","60"] {
            let rate = Engine.FrameRate(fraction)!
            let aligned = (0..<60).map { (Double($0) * rate.seconds * 1000 / rate.frames).rounded() / 1000 }
            let offset = aligned.map { $0 + 0.317 }
            var early = aligned
            early[20] = early[19] + 0.001
            for ext in ["mp4", "mov", "avi", "wmv"] {
                let regular = Engine.frameTiming(aligned, rate: rate, container: ext)
                precondition(regular.arguments == ["-fps_mode:v","passthrough"] && !regular.irregular)
                for variant in [offset,early] {
                    let args = Engine.frameTiming(variant, rate: rate, container: ext).arguments
                    precondition(args.contains(ext == "avi" || ext == "wmv" ? "1/1000" : "demux"))
                    precondition(args.contains("-vf") == (ext == "avi" && variant == offset))
                }
            }
        }
        for format in FormatCatalog.medias {
            let args = Engine.streamMapping(for: format.ext)
            let multi = ["mp4","hevc","mov","prores","mkv","webm","avi","wmv"].contains(format.ext)
            precondition(args.contains("0:a?") == multi)
            if ["jpg","png"].contains(format.ext) { precondition(args == ["-map","0:V:0"]) }
        }
        for cover in [true,false] {
            for message in ["matches no streams","does not contain any stream"] {
                for n in [0,399,400,401,4096,32000] {
                    let text = Engine.mediaError(message + String(repeating: "长", count: n), isCover: cover)
                    precondition(text.contains(cover ? "视频画面" : "音轨"))
                }
            }
        }
        // 每轮结果取成功、失败或超时，穷举硬件和软件重试。
        for (encoder, decode) in [("prores_videotoolbox", false), ("prores_videotoolbox", true),
                                  ("libx264", true), ("other", false)] {
            for sub in [false,true] {
                for scenario in 0..<9 {
                    var attempts = [[String]](), removed = 0, code = scenario
                    let hw = decode ? ["-hwaccel", "auto"] : []
                    let tail = ["-map", "0:a?", "-c:a", "copy"] + (sub ? ["-map", "0:s:0"] : []) + ["out"]
                    let input = hw + ["-i", "/tmp/auto", "-c:v", encoder] + tail
                    let result = Engine.runMedia(input, cleanup: { removed += 1 }) { args in
                        attempts.append(args)
                        let state = code % 3
                        code /= 3
                        return Shell.Result(status: state == 0 ? 0 : 1, stdout: "", stderr: "", timedOut: state == 2)
                    }
                    let states = [scenario % 3, scenario / 3]
                    let limit = encoder == "other" ? 1 : 2
                    let count = min(limit, (states.firstIndex { $0 != 1 } ?? 2) + 1)
                    precondition(attempts.count == count && removed == count - 1)
                    precondition(result.timedOut == (states[count - 1] == 2))
                    precondition(attempts.first == input)
                    if count == 2 {
                        let software = encoder == "libx264" ? encoder : "prores_ks"
                        let decoder = encoder == "libx264" ? [] : hw
                        precondition(attempts.last == decoder + ["-i", "/tmp/auto", "-c:v", software] + tail)
                    }
                }
            }
        }
        for width in [1,640,1920,3840,Int.max] {
            for fps in [0.5,24,30,60,120,Double.nan] {
                for cap in [100_000,500_000,8_000_000,90_000_000] {
                    let rate = Engine.adaptiveVideoBitrate(width: width, height: 1080, fps: fps,
                                                           sourceBitsPerSecond: cap, bitsPerPixel: 0.1)
                    let vfr = Engine.adaptiveVideoBitrate(width: width, height: 1080, fps: fps,
                                                         sourceBitsPerSecond: cap, bitsPerPixel: 0.1, irregular: true)
                    precondition(rate >= 500_000 && (rate...min(50_000_000,max(cap,500_000))).contains(vfr))
                }
            }
        }
        let codecs = ["ass","mov_text","dvd_subtitle","webvtt"]
        for container in ["mp4","mov","mkv","webm","avi"] {
            for a in codecs {
                for b in codecs {
                    let tracks = [a,b,a]
                    let args = Engine.subtitleArguments(container: container, codecs: tracks)
                    let indices = tracks.indices.filter { container == "mkv" || (container != "avi" && tracks[$0] != "dvd_subtitle") }
                    precondition(args.count == indices.count * 4)
                    for (i,j) in indices.enumerated() {
                        let mkv = tracks[j] == "mov_text" ? "srt" : "copy"
                        let target = container == "webm" ? "webvtt" : "mov_text"
                        let codec = container == "mkv" ? mkv : (tracks[j] == target ? "copy" : target)
                        precondition(Array(args[i*4..<i*4+4]) == ["-map","0:s:\(j)","-c:s:\(i)",codec])
                    }
                }
            }
        }
        print("PASS media")
    }

    static func interaction() {
        for panel in [true,false] {
            for id in [nil,"main","main-42","other"] {
                for title in ["Forma", "Totori", "设置", ""] {
                    let matches = ShowMainWindowButton.matchesMainWindow(panel: panel, id: id, title: title)
                    precondition(matches == (!panel && (id == "main" || id == "main-42" || title == "Forma")))
                }
            }
        }
        let hud = ConversionRunner()
        let first = ConversionCancellation(), second = ConversionCancellation()
        hud.begin(title: "甲", files: 1, cancellation: first)
        hud.cancel()
        hud.cancel()
        hud.nextGroup(0..<1)
        precondition(first.isCancelled && hud.isCancelling && hud.detail.contains("取消"))
        hud.finish(message: "结束")
        hud.begin(title: "乙", files: 12, cancellation: second)
        hud.nextGroup(4..<8)
        precondition(!second.isCancelled && !hud.isCancelling && hud.detail == "第 5–8 / 12 个")
        hud.finish(message: "完成")
        hud.cancel()
        precondition(!second.isCancelled && hud.detail == "完成")
        let timers = (0..<3).map { _ in Timer(timeInterval: 1, repeats: false) { _ in } }
        for visible in [false,true] {
            hud.visible = visible
            for i in 0...100 {
                hud.fraction = Double(i) / 100
                precondition(hud.animatesHandprints == (visible && i != 100))
                for a in timers.indices {
                    for b in timers.indices {
                        let finish = FanModel.shouldFinishBloom(current: timers[a], scheduled: timers[b], progress: hud.fraction)
                        precondition(finish == (a == b && i < 12))
                    }
                }
            }
        }
        for idle in -2...2 {
            for current in -2...2 {
                for n in 0...3 {
                    let urls = Array(repeating: URL(fileURLWithPath: "/tmp/example"), count: n)
                    for end in [current, current + 1] {
                        var reads = 0
                        let result = FanController.dragSelection(idle: idle, changeCount: { reads == 0 ? current : end }) {
                            reads += 1
                            return urls
                        }
                        precondition(reads == (idle == current ? 0 : 1))
                        precondition(result == (idle != current && current == end && n > 0 ? urls : nil))
                    }
                }
            }
        }
        print("PASS interaction")
    }

    static func geometry() {
        let rect = CGRect(x: 10, y: 20, width: 100, height: 50)
        let coords: [CGFloat] = [-20,10,20,69.5,70,109.5,110,150]
        let points = coords.flatMap { x in coords.map { CGPoint(x: x, y: $0) } }
        for minimum: CGFloat in [0,0.02] {
            for a in points {
                for b in points {
                    let box = EditorGeometry.normalized(from: a, to: b, in: rect, minimum: minimum)
                    precondition(box == EditorGeometry.normalized(from: b, to: a, in: rect, minimum: minimum))
                    precondition(box.minX >= 0 && box.minY >= 0 && box.maxX <= 1 && box.maxY <= 1)
                    precondition(box.width >= minimum && box.height >= minimum)
                }
            }
        }
        for n in 2...24 {
            let radius = FanModel.radiusFor(items: n)
            let width: CGFloat = n <= 8 ? 110 : (n <= 11 ? 100 : 88)
            let scale = (1 + FanModel.hoverScale(forCount: n)) / 2
            let slots = PetalGeometry.centers(count: n, radius: radius, center: .zero)
            for i in 0..<n {
                for j in 0..<i {
                    let a = slots[i], b = slots[j]
                    precondition(abs(a.x - b.x) + 1e-8 >= width * scale + 8 ||
                                 abs(a.y - b.y) + 1e-8 >= max(52,width * 0.6) * scale + 8)
                }
            }
        }
        // 先对上目标再越过它，换角度时文件和标签仍不能盖住放大后的文字框。
        let model = FanModel()
        for n in 1...24 {
            model.configure(mode: .convert, items: Array(repeating: .moreFormats(.media), count: n), fileCount: 1)
            let scale = FanModel.hoverScale(forCount: n), c = model.center
            let w = model.petalWidth * scale, h = model.petalHeight * scale
            let petals = (0..<n).map { i in
                let p = model.petalCenter(i)
                return CGRect(x: p.x - w/2, y: p.y - h/2, width: w, height: h)
            }
            for i in 0..<n { precondition(model.petalIndex(at: model.petalCenter(i)) == i) }
            for radius in [0, model.radius * 0.5, model.radius, model.radius * 2] {
                for i in 0..<72 {
                    let point = PetalGeometry.point(index: i, count: 72, radius: radius, center: c)
                    let hit = model.updatePointer(point)
                    precondition(hit == model.petalIndex(at: point) && (radius == 0) == (hit == nil))
                    let label = model.captionFrame
                    precondition(label.width >= 90 && !petals.contains(where: label.intersects), "caption \(n)")
                    guard let pointer = model.pointer else { continue }
                    let p = model.previewPoint(at: pointer.point)
                    let card = CGRect(x: p.x - 28, y: p.y - 28, width: 56, height: 56)
                    precondition(!label.intersects(card) && !petals.contains(where: card.intersects), "card \(n) \(i)")
                }
            }
        }
        print("PASS geometry including 6912 preview positions")
    }

    static func spreadsheets(_ root: URL) throws {
        for rows in [1,6,160] {
            let book = try DocumentPDFProbe.makeWorkbook(in: root, rows: rows)
            let bytes = try Data(contentsOf: book)
            let folder = root.appendingPathComponent("layout-\(rows)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let copy = try SpreadsheetPDFLayout.fitWidthCopy(of: book, in: folder)
            let original = try Data(contentsOf: book)
            precondition(bytes == original)
            let xml = try Shell.run("/usr/bin/unzip", ["-p",copy.path,"xl/worksheets/sheet1.xml"], captureOutput: true)
            precondition(xml.status == 0 && xml.stdout.contains("中文字体测试\(rows)"))
            for attr in ["fitToWidth=\"1\"", "fitToHeight=\"0\"", "orientation=\"landscape\"", "fitToPage=\"1\""] {
                precondition(xml.stdout.contains(attr), attr)
            }
        }
        print("PASS spreadsheets")
    }

    static func files(_ root: URL) throws {
        for n in 0...8 {
            let values: [Int?] = orderedMap(n) { $0.isMultiple(of: 3) ? nil : $0 }
            precondition(values == (0..<n).map { $0.isMultiple(of: 3) ? nil : $0 })
        }
        let fm = FileManager.default
        let original = root.appendingPathComponent("stamp.bin")
        let replacement = root.appendingPathComponent("replacement.bin")
        for (i, url) in [original, replacement].enumerated() {
            try Data([UInt8(i)]).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 123456789)], ofItemAtPath: url.path)
        }
        let first = FileMetadataKey(original)
        try fm.removeItem(at: original)
        try fm.moveItem(at: replacement, to: original)
        let second = FileMetadataKey(original)
        precondition(first.modified == second.modified && first.byteCount == second.byteCount && first != second)
        // 直接在原 inode 写相同长度的内容，再把修改时间改回之前的值。
        let writer = try FileHandle(forWritingTo: original)
        try writer.write(contentsOf: Data([7]))
        try writer.close()
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 123456789)], ofItemAtPath: original.path)
        let edited = FileMetadataKey(original)
        guard second.inode == edited.inode, second.modified == edited.modified,
              second.byteCount == edited.byteCount, second != edited else {
            throw ConversionError.failed("等长原位改写且保留修改时间时仍会使用旧缓存")
        }
        for rotation in [-90, 0, 90, 180] {
            let info = Engine.parseProbe(json: """
                {"streams":[{"codec_type":"video","disposition":{"attached_pic":1}},
                 {"codec_type":"video","width":1920,"tags":{"rotate":"42"},"side_data_list":[{"rotation":\(rotation)}]},
                 {"codec_type":"audio","duration":"22.5"},{"codec_type":"audio","duration":8}]}
                """)
            precondition(info.width == 1920 && info.rotation == Double(rotation) && info.streamDuration == 22.5)
        }
        for stem in ["", ".", ".."] {
            for suffix in [".tar.gz", ".tgz", ".tar.xz"] {
                let source = root.appendingPathComponent(stem + suffix)
                guard !["", ".", ".."].contains(Engine.archiveBaseName(source)) else {
                    throw ConversionError.failed("归档的输出名指向工作目录或上级目录 \(source.lastPathComponent)")
                }
            }
        }
        // 同一目录里的目录名、没有扩展名的文件、多点文件名及中间空号。
        for (name, stem, suffix, folder) in [
            ("中文 名.png","中文 名",".png",false), ("a.b.png","a.b",".png",false),
            ("é.png","é",".png",false), ("plans.tar.gz","plans.tar",".gz",false),
            ("pages.v2","pages.v2","",true), ("notes","notes","",false)
        ] {
            let preferred = root.appendingPathComponent(name, isDirectory: folder)
            for n in [1,2,3,4,5,6,7,8,4] {
                let expected = (n == 1 ? stem : "\(stem) \(n)") + suffix
                let file = root.appendingPathComponent("pending", isDirectory: folder)
                if folder { try fm.createDirectory(at: file, withIntermediateDirectories: false) }
                else { try Data([UInt8(n)]).write(to: file, options: .withoutOverwriting) }
                if !suffix.isEmpty {
                    let tool = Engine.available(preferred)
                    precondition(tool.lastPathComponent == expected)
                }
                let target = try Engine.publish(file, as: preferred)
                precondition(target.lastPathComponent == expected, "\(target.lastPathComponent) ≠ \(expected)")
                if n == 8 { try fm.removeItem(at: root.appendingPathComponent(stem + " 4" + suffix)) }
            }
        }
        // 视频、任一字幕、断链或同名目录占用名字时，整组一起跳号。
        let suffixes = ["1.eng.srt", "2.zho.ass"]
        for mask in 0..<8 {
            let dir = root.appendingPathComponent("成组 \(mask)")
            let stage = try Engine.Workspace(dir)
            let base = "片段.v2"
            let movie = stage.root.appendingPathComponent(base + ".avi")
            let files = ["avi"] + suffixes
            for (i, ext) in files.enumerated() {
                try Data([UInt8(i)]).write(to: stage.root.appendingPathComponent(base + "." + ext))
                if mask & (1 << i) != 0 {
                    let other = dir.appendingPathComponent(base + "." + ext)
                    if i == 0 { try Data([9]).write(to: other) }
                    if i == 1 { try fm.createSymbolicLink(atPath: other.path, withDestinationPath: "missing") }
                    if i == 2 { try fm.createDirectory(at: other, withIntermediateDirectories: false) }
                }
            }
            let result = try stage.finish(movie, companions: suffixes)
            let wanted = mask == 0 ? base : base + " 2"
            precondition(result.lastPathComponent == wanted + ".avi")
            for (i, ext) in files.enumerated() {
                let bytes = try Data(contentsOf: dir.appendingPathComponent(wanted + "." + ext))
                precondition(bytes == Data([UInt8(i)]))
                let old = dir.appendingPathComponent(base + "." + ext)
                if mask != 0 { precondition((Engine.byteCount(old) != nil) == (mask & (1 << i) != 0)) }
            }
            let first = stage.root.appendingPathComponent(base + "." + suffixes[0])
            try Data([7]).write(to: first)
            let missing = try? stage.finish(movie, companions: suffixes)
            let restored = try Data(contentsOf: first)
            precondition(missing == nil && restored == Data([7]))
        }
        // 启动失败的进程没有子进程关闭管道。反复失败不能耗尽文件描述符。
        func openFiles() -> Int {
            (3..<min(getdtablesize(), 1024)).filter { fcntl($0, F_GETFD) != -1 }.count
        }
        let before = openFiles()
        for i in 0..<16 {
            let missing = root.appendingPathComponent("absent-\(i)").path
            let result = autoreleasepool { try? Shell.run(missing, [], captureOutput: true) }
            precondition(result == nil)
        }
        let extra = openFiles() - before
        guard extra < 4 else { throw ConversionError.failed("启动失败后多了 \(extra) 个文件描述符") }
        // 早退可能在写入期间关闭读端。SIGPIPE 不能终止主进程，写不完也不能视为成功。
        let large = Data(repeating: 0x46, count: 2_000_000)
        let early = try Shell.run("/usr/bin/true", [], stdin: large)
        precondition(early.status != 0)
        for length in [0,1,4095,65535,65536,131073] {
            let file = root.appendingPathComponent("pipe")
            let string = String(repeating: "a", count: length) + "界\n尾巴"
            try Data(string.utf8).write(to: file)
            let echo = try Shell.run("/bin/cat", [], stdin: Data(string.utf8), captureOutput: true)
            precondition(echo.status == 0 && echo.stdout == string)
            let raw = try Shell.run("/bin/cat", [file.path], captureOutput: true)
            precondition(raw.status == 0 && raw.stdout == string)
            var lines = [String]()
            let result = try Shell.run("/bin/cat", [file.path], captureOutput: true, timeout: 10,
                                       onStdoutLine: { lines.append($0) })
            precondition(result.status == 0 && result.stdout == string)
            precondition(lines == string.components(separatedBy: "\n"))
            var streamed: [String] = []
            let stream = try Shell.run("/bin/cat", [file.path], captureOutput: false,
                                       onStdoutLine: { streamed.append($0) })
            precondition(stream.status == 0 && stream.stdout.isEmpty && streamed == lines)
        }
        for n in [32000,64000,70000] {
            let file = root.appendingPathComponent("stderr")
            try Data((String(repeating: "界", count: n) + "END").utf8).write(to: file)
            let result = try Shell.run("/bin/sh", ["-c", "cat \"$1\" >&2", "test", file.path])
            precondition(result.status == 0 && result.stderr.hasSuffix("END"))
        }
        for count in [6,8] {
            for progressing in [true,false] {
                let loop = "for i in $(seq 1 \(count)); do echo tick; sleep 0.2; done"
                let job = try Shell.run("/bin/sh", ["-c", loop], timeout: 6, idleTimeout: 1,
                                        isProgress: { _ in progressing })
                precondition(job.timedOut != progressing && (!progressing || job.status == 0))
            }
        }
        // 刷新空闲计时不能延长硬截止时间。子进程使用有限循环，计时器失效也能自行退出。
        let busy = try Shell.run("/bin/sh", ["-c", "for i in 1 2 3 4 5 6 7 8; do echo go; sleep 0.1; done"],
                                 timeout: 0.3, idleTimeout: 2, isProgress: { _ in true })
        precondition(busy.timedOut && busy.status != 0)
        print("PASS naming and pipes")
    }

    static func images(_ root: URL) throws {
        let url = root.appendingPathComponent("input")
        // 六个不对称的灰阶区块，所有像素都参与校验，避免纯色图片掩盖镜像或翻转错误。
        func raster(_ image: CGImage) -> [UInt8] {
            let w = image.width, h = image.height
            let canvas = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return Array(UnsafeBufferPointer(start: canvas.data!.assumingMemoryBound(to: UInt8.self), count: w * h))
        }
        let webp = FormatCatalog.images.first { $0.ext == "webp" && Shell.which("cwebp") != nil }
        for depth in [8,16] {
            for space in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
                let ctx = CGContext(data: nil, width: 48, height: 24, bitsPerComponent: depth, bytesPerRow: 0,
                                    space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                for i in 0..<6 {
                    ctx.setFillColor(CGColor(gray: CGFloat(i + 1) / 7, alpha: 1))
                    ctx.fill(CGRect(x: i % 3 * 16, y: i / 3 * 12, width: 16, height: 12))
                }
                let originalPixels = raster(ctx.makeImage()!)
                precondition(Set(originalPixels).count >= 6)
                for orientation in 1...8 {
                    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil)!
                    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
                    precondition(CGImageDestinationFinalize(dest))
                    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
                    let image = Engine.flattenedImage(source)!
                    let label = "\(depth) \(space) EXIF=\(orientation)"
                    precondition(image.width == (orientation >= 5 ? 24 : 48), label)
                    precondition(image.bitsPerComponent == depth && image.colorSpace?.name == space, label)
                    let baked = Engine.orientationBaked(source) ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
                    func compare(_ result: CGImage?, _ kind: String, lossy: Bool = false) throws {
                        guard let result, result.width == image.width, result.height == image.height else {
                            throw ConversionError.failed("\(label) \(kind) 尺寸错误")
                        }
                        let pixels = raster(result)
                        for y in 0..<24 {
                            for x in 0..<48 {
                                if lossy && (x % 16 != 8 || y % 12 != 6) { continue }
                                let u = [2,3,7,8].contains(orientation) ? 47 - x : x
                                let v = [3,4,6,7].contains(orientation) ? 23 - y : y
                                let offset = orientation >= 5 ? u * 24 + v : v * 48 + u
                                let error = abs(Int(pixels[offset]) - Int(originalPixels[y * 48 + x]))
                                guard error <= (lossy ? 10 : 2) else {
                                    throw ConversionError.failed("\(label) \(kind) 像素 \(x),\(y) 误差 \(error)")
                                }
                            }
                        }
                    }
                    try compare(image, "清元数据")
                    try compare(baked, "方向校正")
                    if let webp, depth == 8, space == CGColorSpace.sRGB {
                        let output = try ConversionPlan(format: webp, directory: root).write(url)
                        let source = CGImageSourceCreateWithURL(output as CFURL, nil)
                        try compare(source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }, "WebP", lossy: true)
                    }
                }
                let original = try Data(contentsOf: url)
                let output = try ConversionPlan(format: FormatCatalog.images.first { $0.ext == "tiff" }!,
                                                directory: root).write(url)
                let after = try Data(contentsOf: url)
                precondition(original == after && CGImageSourceCreateWithURL(output as CFURL, nil) != nil)
            }
        }
        if let webp { try webPPipe(root, webp) }
        print("PASS images")
    }

    /// 对照旧的 ImageIO → PNG → cwebp 路径，逐字节检查色彩、行尾和 EXIF。
    static func webPPipe(_ root: URL, _ format: OutputFormat) throws {
        let png = root.appendingPathComponent("reference.png")
        let ref = root.appendingPathComponent("reference.webp")
        let plan = ConversionPlan(format: format, directory: root)
        let quality = String(Int(plan.options.jpegQuality * 100))
        for (width, height) in [(1, 1), (13, 7), (127, 80), (1920, 51)] {
            for space in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
                let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                for y in 0..<height {
                    ctx.setFillColor(red: CGFloat(y % 4)/3, green: 0.17, blue: CGFloat(y % 5)/4, alpha: 1)
                    ctx.fill(CGRect(x: y % width, y: y, width: width, height: 1))
                }
                for orientation in [1, 6] {
                    let jpeg = root.appendingPathComponent("photo-\(width)-\(orientation).jpg")
                    let dest = CGImageDestinationCreateWithURL(jpeg as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
                    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
                    precondition(CGImageDestinationFinalize(dest))
                    let source = CGImageSourceCreateWithURL(jpeg as CFURL, nil)!
                    let original = try Data(contentsOf: jpeg)
                    let count = Engine.webPPixels(source)?.count
                    if space == CGColorSpace.sRGB {
                        precondition(count == width * height * 3 + "P6\n\(width) \(height)\n255\n".utf8.count)
                    } else { precondition(count == nil) }
                    let image = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil)!
                    if let baked = Engine.orientationBaked(source) { CGImageDestinationAddImage(image, baked, nil) }
                    else { CGImageDestinationAddImageFromSource(image, source, 0, nil) }
                    precondition(CGImageDestinationFinalize(image))
                    let reference = try Shell.run(Shell.which("cwebp")!, ["-quiet", "-q", quality, "-mt", "-o", ref.path, png.path])
                    let output = try plan.write(jpeg)
                    let after = try Data(contentsOf: jpeg)
                    precondition(original == after && reference.status == 0)
                    precondition(FileManager.default.contentsEqual(atPath: ref.path, andPath: output.path),
                                 "WebP \(space) \(width)×\(height) orientation=\(orientation)")
                }
            }
        }
        print("PASS WebP JPEG RGB pipe and PNG fallback")
    }
}
