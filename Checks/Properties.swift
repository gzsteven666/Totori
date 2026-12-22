import AppKit
import ImageIO

/// 确定性生成输入，失败时报告可直接重放的参数。只写入本次创建的临时目录。
@MainActor
enum Properties {
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try catalog(root)
        media()
        remux()
        try batches(root)
        try streamOrder()
        try pages(root)
        documents(root)
        try edits(root)
        interaction()
        geometry()
        try spreadsheets(root)
        try files(root)
        try images(root)
        print("PASS properties")
    }

    static func catalog(_ root: URL) throws {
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
            let crop = CropModel(url: url, image: image)
            crop.selection = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            let redaction = RedactModel(url: url, image: image)
            redaction.rects = [crop.selection]
            let cropped = try crop.performCrop()
            let masked = try redaction.render()
            precondition(SelfTest.imagePixelSize(cropped) == CGSize(width: 50, height: 30))
            precondition(SelfTest.imagePixelSize(masked) == CGSize(width: 100, height: 60))
            let bitmap = NSBitmapImageRep(data: try Data(contentsOf: masked))!
            precondition(bitmap.colorAt(x: 50, y: 30)!.brightnessComponent < 0.1)
            precondition(bitmap.colorAt(x: 5, y: 5)!.brightnessComponent > 0.9)
            let unchanged = try Data(contentsOf: url)
            precondition(original == unchanged)
        }
        print("PASS image crop, redaction and source preservation")
    }

    static func remux() {
        for codec in ["h264","hevc","vp9"] {
            for audio in [[], ["aac"], ["aac","aac"], ["flac","opus"], ["unknown"]] {
                for ext in ["mp4","mov","mkv","webm","prores","hevc"] {
                    var info = Engine.MediaProbe()
                    info.inspected = true
                    info.videoCodec = codec
                    info.audio = audio
                    info.subtitles = ["subrip","ass"]
                    for preset in CompressionPreset.allCases {
                        precondition(!info.canRemux(from: "m4v", to: ext, options: .make(preset)))
                    }
                    let compatible = ext == "mkv" ? codec != "vp9" && !audio.contains("unknown")
                        : ["mp4","mov"].contains(ext) && codec == "h264" && audio.allSatisfy { $0 == "aac" }
                    precondition(info.canRemux(from: "m4v", to: ext, options: .none) == compatible)
                    precondition(!info.canRemux(from: ext, to: ext, options: .none))
                    precondition(info.matchesTracks(info, copied: true))
                    var saved = info
                    saved.subtitles.removeLast()
                    precondition(!info.matchesTracks(saved, copied: false))
                    saved = info
                    saved.audio.append("aac")
                    precondition(!info.matchesTracks(saved, copied: true))
                    saved = info
                    saved.width = 128
                    precondition(!info.matchesTracks(saved, copied: true))
                }
            }
        }
        print("PASS remux eligibility and missing tracks")
    }

    static func batches(_ root: URL) throws {
        let jpg = FormatCatalog.images.first { $0.ext == "jpg" }!
        let fm = FileManager.default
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
        let original = try inputs.map { try Data(contentsOf: $0) }
        let reference = try inputs.map { source in
            let out = try Engine.convert(source: source, format: jpg, to: root.appendingPathComponent("串行")) { _ in }
            return try Data(contentsOf: out)
        }
        for n in [1,2,3,4,5,9,13] {
            let token = ConversionCancellation()
            let urls = Array(inputs.prefix(n))
            var cursor = 0
            let results = ConversionService.batch(urls, format: jpg, options: .none, cancellation: token,
                start: { range in
                    precondition(range.lowerBound == cursor && (1...4).contains(range.count))
                    cursor = range.upperBound
                }, finish: { end, items in
                    precondition(end == cursor && items.allSatisfy(\.ok))
                })
            precondition(results.map(\.source) == urls && Set(results.compactMap(\.output)).count == n)
            for (i,item) in results.enumerated() {
                let data = try Data(contentsOf: item.output!)
                precondition(data == reference[i], "串并行输出不一致：\(n) / \(i)")
            }
        }
        let token = ConversionCancellation()
        let stopped = ConversionService.batch(inputs, format: jpg, options: .none, cancellation: token,
                                               finish: { _,_ in token.cancel() })
        let done = stopped.prefix(while: \.ok).count
        precondition((1...4).contains(done) && stopped.count == inputs.count && stopped.dropFirst(done).allSatisfy(\.cancelled))
        let compressed = ConversionService.batch(inputs, format: jpg, options: .make(.balanced),
                                                  cancellation: ConversionCancellation(), compress: true)
        precondition(compressed.allSatisfy { $0.keptOriginal || ($0.ok && $0.outputSummary?.isSmaller == true) })
        let current = try inputs.map { try Data(contentsOf: $0) }
        precondition(current == original)
        let duplicate = root.appendingPathComponent("另一个/图组-0.png")
        try fm.createDirectory(at: duplicate.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: inputs[1], to: duplicate)
        let collision = [inputs[0], duplicate]
        precondition(ConversionService.imageWidth(collision[...], format: jpg, cancellation: ConversionCancellation()) == 1)
        let dest = root.appendingPathComponent("同名")
        let pair = ConversionService.batch(collision, format: jpg, options: .none,
                                           cancellation: ConversionCancellation(), directory: { _ in dest })
        precondition(pair.compactMap { $0.output?.lastPathComponent } == ["图组-0.jpg","图组-0 2.jpg"])
        print("PASS batch ordering, cancellation, compression and collisions")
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
                    precondition(info.subtitles == subs.prefix(n).compactMap { $0["codec_name"] })
                }
            }
        }
        print("PASS probe stream order")
    }

    static func pages(_ root: URL) throws {
        let fm = FileManager.default
        for count in [1,2,3,4,10] {
            let source = root.appendingPathComponent("卷.一-\(count).pdf")
            precondition(SelfTest.makeTextPDF(at: source, pages: (1...count).map { "第\($0)页" }))
            for ext in ["jpg","png"] {
                let format = FormatCatalog.documents.first { $0.ext == ext }!
                var values = [Double]()
                let output = try Engine.convert(source: source, format: format, to: root) { values.append($0) }
                precondition(values == values.sorted() && values.last == 1, "\(count) \(values)")
                let images = count == 1 ? [output] : try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
                precondition(images.count == count)
                for (i,url) in images.sorted(by: { $0.path < $1.path }).enumerated() {
                    let suffix = String(format: "%0*d", String(count).count, i+1)
                    let base = source.deletingPathExtension().lastPathComponent
                    let expected = count == 1 ? base : base + "-" + suffix
                    precondition(url.lastPathComponent == expected + "." + ext)
                    precondition(SelfTest.imagePixelSize(url) == CGSize(width:1190, height:1684))
                }
                let cancel = ConversionCancellation()
                let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
                do {
                    _ = try Engine.convert(source: source, format: format, to: root, cancellation: cancel) { value in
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
        for format in FormatCatalog.medias {
            let args = Engine.streamMapping(for: format.ext)
            let multi = ["mp4","hevc","mov","prores","mkv","webm"].contains(format.ext)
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
        for pro in [false,true] {
            for sub in [false,true] {
                for scenario in 0..<9 {
                    var attempts = [[String]](), removed = 0, code = scenario
                    let encoder = pro ? "prores_videotoolbox" : "other"
                    let result = Engine.runMedia([encoder], proRes: pro, subtitles: sub ? ["sub"] : [],
                                                 tail: ["out"], cleanup: { removed += 1 }) { args in
                        attempts.append(args)
                        let state = code % 3
                        code /= 3
                        return Shell.Result(status: state == 0 ? 0 : 1, stdout: "", stderr: "", timedOut: state == 2)
                    }
                    let states = [scenario % 3, scenario / 3]
                    let limit = pro ? 2 : 1
                    let count = min(limit, (states.firstIndex { $0 != 1 } ?? 2) + 1)
                    precondition(attempts.count == count && removed == count - 1)
                    precondition(result.timedOut == (states[count - 1] == 2))
                    for (i,args) in attempts.enumerated() {
                        precondition(args.first == (pro && i > 0 ? "prores_ks" : encoder))
                        precondition(args.contains("sub") == sub)
                        precondition(args.last == "out")
                    }
                }
            }
        }
        for width in [1,640,1920,3840,Int.max] {
            for fps in [0.5,24,30,60,120,Double.nan] {
                for cap in [100_000,500_000,8_000_000,90_000_000] {
                    let rate = Engine.adaptiveVideoBitrate(width: width, height: 1080, fps: fps,
                                                           sourceBitsPerSecond: cap, bitsPerPixel: 0.1)
                    precondition((500_000...min(50_000_000,max(cap,500_000))).contains(rate))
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
                for title in ["Totori","设置",""] {
                    let matches = ShowMainWindowButton.matchesMainWindow(panel: panel, id: id, title: title)
                    precondition(matches == (!panel && (id == "main" || id == "main-42" || title == "Totori")))
                }
            }
        }
        let hud = ProgressCenter()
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
                    precondition(FanController.acceptsDrag(idle: idle, current: current, urls: urls) == (idle != current && n > 0))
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
            let slots = FavoritePreviewGeometry.slots(count: n, radius: radius, center: .zero)
            for i in 0..<n {
                for j in 0..<i {
                    let a = slots[i].center, b = slots[j].center
                    precondition(abs(a.x - b.x) + 1e-8 >= width * scale + 8 ||
                                 abs(a.y - b.y) + 1e-8 >= max(52,width * 0.6) * scale + 8)
                }
            }
        }
        print("PASS geometry")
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
        for base in ["中文 名","a.b","é"] {
            let url = root.appendingPathComponent(base + ".txt")
            for n in 1...8 {
                let target = Engine.destinationURL(for: url, ext: "png", in: root)
                let name = n == 1 ? base : "\(base) \(n)"
                precondition(target.lastPathComponent == name + ".png")
                precondition(OutputNaming.path(for: url, suffix: "", ext: "png") == target)
                try Data([UInt8(n)]).write(to: target, options: .withoutOverwriting)
            }
        }
        for length in [0,1,4095,65535,65536,131073] {
            let file = root.appendingPathComponent("pipe")
            let string = String(repeating: "a", count: length) + "界\n尾巴"
            try Data(string.utf8).write(to: file)
            let raw = try Shell.run("/bin/cat", [file.path], captureOutput: true)
            precondition(raw.status == 0 && raw.stdout == string)
            var lines = [String]()
            let result = try Shell.run("/bin/cat", [file.path], captureOutput: true, timeout: 10,
                                       onStdoutLine: { lines.append($0) })
            precondition(result.status == 0 && result.stdout == string)
            precondition(lines == string.components(separatedBy: "\n"))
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
        print("PASS naming and pipes")
    }

    static func images(_ root: URL) throws {
        let url = root.appendingPathComponent("input")
        for depth in [8,16] {
            for space in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
                let ctx = CGContext(data: nil, width: 48, height: 24, bitsPerComponent: depth, bytesPerRow: 0,
                                    space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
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
                    precondition(baked?.width == image.width, label)
                }
                let original = try Data(contentsOf: url)
                let output = try Engine.convert(source: url, format: FormatCatalog.images.first { $0.ext == "tiff" }!,
                                                to: root) { _ in }
                let after = try Data(contentsOf: url)
                precondition(original == after && CGImageSourceCreateWithURL(output as CFURL, nil) != nil)
            }
        }
        print("PASS images")
    }
}
