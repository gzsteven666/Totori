import AppKit
import SwiftUI
import ImageIO

/// 所有同步、异步探针按实例计数，保留原有的两种输出格式。
final class ProbeReport {
    private let title: String?
    private(set) var passed = 0
    private(set) var failed = 0
    var status: Int32 { failed == 0 ? 0 : 1 }

    init(title: String? = nil) { self.title = title }

    func callAsFunction(_ ok: Bool, _ label: String) {
        if ok { passed += 1 } else { failed += 1 }
        let mark = title == nil ? (ok ? "PASS" : "FAIL") : (ok ? "  ✓" : "  ✕")
        print("\(mark) \(label)")
    }

    func finish() -> Int32 {
        if let title {
            print(failed == 0 ? "结果：\(title) OK ✅" : "结果：\(failed) 项失败 ❌")
        } else {
            print("RESULT \(passed) passed, \(failed) failed")
        }
        return status
    }
}

/// 验收探针和开发期渲染入口（`--probe-*`、`--dump-*`、`--render-fan`、`--show-fan`、`--simulate-drag`）。
/// 只在带 `TOTORI_CHECKS` 的构建里编译；正式包里没有这些代码。
/// 构建方式见 README：`TOTORI_CHECKS=1 ./build.sh`。
func runChecksIfRequested() {
    func probe(_ flag: String, _ run: @MainActor () -> Int32) {
        if CommandLine.arguments.contains(flag) { exit(MainActor.assumeIsolated { run() }) }
    }

    if CommandLine.arguments.dropFirst().first == "--bench-batch" {
        MainActor.assumeIsolated { BatchBench.run(Array(CommandLine.arguments.dropFirst(2))) }
    }
    if CommandLine.arguments.contains("--properties") {
        do { try MainActor.assumeIsolated { try Properties.run() } }
        catch { print("FAIL \(error)"); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.contains("--bench-available") {
        MainActor.assumeIsolated { benchmarkAvailableFormats() }
        exit(0)
    }
    // `--render-app-icon <目录>`：按 macOS 图标规格输出 AppIcon.iconset（森林绿），
    // 再用 `iconutil -c icns` 打包；同时输出 themes.png，五个主题的图标并排预览
    if let index = CommandLine.arguments.firstIndex(of: "--render-app-icon"), CommandLine.arguments.count > index + 1 {
        let directory = URL(fileURLWithPath: CommandLine.arguments[index + 1])
        let ok: Bool = MainActor.assumeIsolated {
            @MainActor func write(_ view: some View, pixels: Int, to url: URL) -> Bool {
                let renderer = ImageRenderer(content: view.frame(width: CGFloat(pixels), height: CGFloat(pixels)))
                renderer.scale = 1
                guard let image = renderer.cgImage,
                      let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
                else { return false }
                CGImageDestinationAddImage(dest, image, nil)
                return CGImageDestinationFinalize(dest)
            }
            let set = directory.appendingPathComponent("AppIcon.iconset")
            try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
            var ok = true
            for (name, pixels) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
                                   ("128x128", 128), ("128x128@2x", 256), ("256x256", 256),
                                   ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
                // 32 像素及以下用简化版：小尺寸只留卡片和爪子
                let art = AppIconArt(theme: .forest, simplified: pixels <= 32)
                ok = ok && write(art, pixels: pixels, to: set.appendingPathComponent("icon_\(name).png"))
            }
            let sheet = HStack(spacing: 24) {
                ForEach(FanTheme.allCases) { theme in AppIconArt(theme: theme).frame(width: 256, height: 256) }
            }.padding(24).background(Color(white: 0.9))
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            if let image = renderer.cgImage,
               let dest = CGImageDestinationCreateWithURL(directory.appendingPathComponent("themes.png") as CFURL,
                                                          "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, image, nil)
                ok = ok && CGImageDestinationFinalize(dest)
            }
            return ok
        }
        exit(ok ? 0 : 1)
    }

    // `--render-handprints <输出.png>`：把 6 个不同种子的 BT 手印放大画在深色底上，检查形状
    if let index = CommandLine.arguments.firstIndex(of: "--render-handprints"), CommandLine.arguments.count > index + 1 {
        let path = CommandLine.arguments[index + 1]
        let ok: Bool = MainActor.assumeIsolated {
            let grid = HStack(spacing: 30) {
                // 左右手交替；最后两个转了方向，用来检查滴痕是否仍朝下
                ForEach(1...6, id: \.self) { seed in
                    let angle = Angle.degrees(seed >= 5 ? (seed == 5 ? 60 : -90) : 0)
                    BTHandprint(seed: UInt64(seed) &+ 11, mirrored: seed % 2 == 0, gravity: angle)
                        .frame(width: 124, height: 200)
                        .rotationEffect(angle)
                }
            }
            .padding(30)
            .background(Color(red: 0.25, green: 0.26, blue: 0.28))
            let renderer = ImageRenderer(content: grid)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
            else { return false }
            CGImageDestinationAddImage(dest, image, nil)
            return CGImageDestinationFinalize(dest)
        }
        exit(ok ? 0 : 1)
    }

    // 从主窗口的预取入口开始计时，包含生成中间 PDF、渲染、写出和发布。
    if let i = CommandLine.arguments.firstIndex(of: "--bench-pages"), CommandLine.arguments.count > i + 3 {
        let directory = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        let urls = CommandLine.arguments.dropFirst(i + 2).map { URL(fileURLWithPath: $0) }
        let format = FormatCatalog.documents.first { $0.ext == "png" }!
        let start = DispatchTime.now().uptimeNanoseconds
        var batch: DocumentPrefetch?
        let results = ConversionService.batch(urls, format: format, options: .none, cancellation: ConversionCancellation(),
                                              onPrepared: { batch = $0 }, directory: { _ in directory })
        guard results.allSatisfy(\.ok) else { print(results.compactMap(\.error)); exit(1) }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        print("hits=\(batch?.hits ?? 0)（\(String(format: "%.6f", elapsed)) 秒）")
        exit(0)
    }

    // `--convert <文件> <输出扩展名> <输出目录>`：开发时用真实文件试一次转换，走和主窗口相同的路径
    if let index = CommandLine.arguments.firstIndex(of: "--convert"), CommandLine.arguments.count > index + 3 {
        let source = URL(fileURLWithPath: CommandLine.arguments[index + 1])
        let ext = CommandLine.arguments[index + 2]
        let directory = URL(fileURLWithPath: CommandLine.arguments[index + 3])
        let kind = FormatCatalog.kind(of: source)
        guard let format = FormatCatalog.outputs(for: source).first(where: { $0.ext == ext }) else {
            print("不支持：\(source.lastPathComponent)（\(kind.title)）→ \(ext)；可选 \(FormatCatalog.outputs(for: source).map(\.ext))")
            exit(1)
        }
        var options = CompressionOptions.none
        if let i = CommandLine.arguments.firstIndex(of: "--max-side"), i + 1 < CommandLine.arguments.count,
           let size = Int(CommandLine.arguments[i + 1]), (1...32768).contains(size) { options.maxSide = CGFloat(size) }
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            let output = try Engine.convert(source: source, format: format, to: directory,
                                            stripMetadata: CommandLine.arguments.contains("--strip"),
                                            options: options) { _ in }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            print("完成：\(output.path)（\(String(format: "%.6f", elapsed)) 秒）")
            exit(0)
        } catch {
            print("失败：\((error as? LocalizedError)?.errorDescription ?? "\(error)")")
            exit(1)
        }
    }

    probe("--bench-fan", FanFrameBench.run)
    probe("--probe-menu-mode", MenuModeProbe.run)
    if CommandLine.arguments.contains("--probe-comparison-batch") {
        var result: Int32?
        Task { @MainActor in result = await ComparisonBatchProbe.run() }
        while result == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        exit(result!)
    }

    probe("--probe-recent-tasks", RecentTasksProbe.run)
    probe("--probe-favorite-preview", FavoritePreviewProbe.run)
    probe("--probe-conversion-impact", ConversionImpactProbe.run)
    probe("--probe-favorites", FavoriteFormatsProbe.run)
    probe("--probe-shelf-enhancements", ShelfEnhancementProbe.run)
    probe("--probe-output-summary", OutputSummaryProbe.run)
    probe("--probe-task-options", TaskOptionsProbe.run)
    probe("--probe-fan-safety", FanSafetyProbe.run)
    probe("--probe-interactions", InteractionProbe.run)
    probe("--probe-comparison-ui", ComparisonUIProbe.run)
    probe("--probe-shelf-ui", ShelfUIProbe.run)
    probe("--probe-workflow", WorkflowProbe.run)
    probe("--probe-iteration", IterationProbe.run)
    if let index = CommandLine.arguments.firstIndex(of: "--probe-acceptance") {
        let inputs = CommandLine.arguments.count > index + 1
            ? CommandLine.arguments[index + 1]
            : ProbeFixtures.inputs.path
        exit(MainActor.assumeIsolated { AcceptanceProbe.run(inputs: inputs) })
    }

    probe("--probe-paw-tick", PawTickProbe.run)
    probe("--probe-fan-level", FanLevelProbe.run)
    probe("--probe-paw", PawProbe.run)
    probe("--probe-theme", ThemeProbe.run)
    probe("--probe-assets", AssetProbe.run)
    if let index = CommandLine.arguments.firstIndex(of: "--dump-main") {
        let path = CommandLine.arguments.count > index + 1
            ? CommandLine.arguments[index + 1] : "/tmp/totori-main.png"
        exit(MainActor.assumeIsolated { MainWindowRender.run(outputPath: path) })
    }

    probe("--probe-shelf", ShelfProbe.run)
    probe("--probe-anim", FanAnimProbe.run)
    probe("--simulate-drag", FanSimulation.run)
    if let index = CommandLine.arguments.firstIndex(of: "--dump-panel") {
        let path = CommandLine.arguments.count > index + 1
            ? CommandLine.arguments[index + 1]
            : "/tmp/totori-panel.png"
        exit(MainActor.assumeIsolated { FanCapture.run(outputPath: path) })
    }

    if let index = CommandLine.arguments.firstIndex(of: "--render-fan") {
        let path = CommandLine.arguments.count > index + 1
            ? CommandLine.arguments[index + 1]
            : "/tmp/totori-fan.png"
        exit(MainActor.assumeIsolated { FanRender.run(outputPath: path) })
    }

    if CommandLine.arguments.contains("--show-fan") {
        exit(FanDebug.run())
    }
}
