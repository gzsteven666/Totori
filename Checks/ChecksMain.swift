import AppKit
import SwiftUI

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

    func finish(success: String? = nil, failure: String? = nil) -> Int32 {
        if let title {
            let result = failed == 0 ? (success ?? "\(title) OK") + " ✅" : (failure ?? "\(failed) 项失败") + " ❌"
            print("结果：\(result)")
        } else {
            print("RESULT \(passed) passed, \(failed) failed")
        }
        return status
    }
}

extension CommandLine {
    static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        return arguments.dropFirst(index + 1).first
    }
}

/// 验收探针和开发期渲染入口（`--probe-*`、`--dump-*`、`--render-fan`、`--show-fan`、`--simulate-drag`）。
/// 只在带 `TOTORI_CHECKS` 的构建里编译；正式包里没有这些代码。
/// 构建方式见 README：`TOTORI_CHECKS=1 ./build.sh`。
func runChecksIfRequested() {
    MainActor.assumeIsolated { runChecks() }
}

@MainActor
private func runChecks() {
    let args = CommandLine.arguments
    func probe(_ flag: String, _ run: @MainActor () -> Int32) {
        if args.contains(flag) { exit(run()) }
    }
    // 需要事件循环的探针在 AppKit 就绪后执行，退出码来自主线程上的最终结果。
    func launch(_ flag: String, _ run: @escaping @MainActor () async -> Int32) {
        guard args.contains(flag) else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in exit(await run()) }
        app.run()
        exit(0)
    }

    if args.dropFirst().first == "--bench-batch" {
        BatchBench.run(Array(args.dropFirst(2)))
    }
    if args.contains("--properties") {
        do { try Properties.run() }
        catch { print("FAIL \(error)"); exit(1) }
        exit(0)
    }
    if args.contains("--bench-available") {
        benchmarkAvailableFormats()
        exit(0)
    }
    // 从仓库根目录运行 `--render-app-icon <目录>`，将母版适配到 macOS 图标网格。
    if let path = CommandLine.value(after: "--render-app-icon") {
        let directory = URL(fileURLWithPath: path)
        let set = directory.appendingPathComponent("AppIcon.iconset")
        try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        guard let source = NSImage(contentsOfFile: "Resources/Forma.png") else {
            print("找不到 Resources/Forma.png")
            exit(1)
        }
        func art(_ theme: FanTheme) -> some View {
            // 1024 画布的圆角底板约占 824 像素，和系统图标对齐。
            AppIconArt(theme: theme, artwork: source).scaleEffect(0.916)
        }
        var ok = true
        for (name, pixels) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
                               ("128x128", 128), ("128x128@2x", 256), ("256x256", 256),
                               ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
            let icon = art(.forest).frame(width: CGFloat(pixels), height: CGFloat(pixels))
            ok = ok && ProbeFixtures.render(icon, to: set.appendingPathComponent("icon_\(name).png"), scale: 1)
        }
        // 菜单栏模板使用单色轮廓，保留折痕和斜切笔画。按 20 × 18 点对齐。
        guard let mark = Path("4 5 m 6.8 1.5 l 7.2 1 8 1 q 17 1 l 14 4.5 l 4.5 4.5 l 8 7.5 l 14.5 7.5 l 12 10.5 l 8 10.5 l 8 14 l 4 17 l h") else { exit(1) }
        let template = mark.fill(.black).frame(width: 20, height: 18)
        for (file, scale) in [("menubar.png", 1.0), ("menubar@2x.png", 2.0)] {
            ok = ok && ProbeFixtures.render(template, to: directory.appendingPathComponent(file), scale: scale)
        }
        let sheet = HStack(spacing: 24) {
            ForEach(FanTheme.allCases) { theme in
                art(theme).frame(width: 256, height: 256)
            }
        }.padding(24).background(Color(white: 0.9))
        let themes = ProbeFixtures.render(sheet, to: directory.appendingPathComponent("themes.png"))
        exit(ok && themes ? 0 : 1)
    }

    // `--render-handprints <输出.png>`：把 6 个不同种子的 BT 手印放大画在深色底上，检查形状
    if let path = CommandLine.value(after: "--render-handprints") {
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
        exit(ProbeFixtures.render(grid, to: URL(fileURLWithPath: path)) ? 0 : 1)
    }

    // 从主窗口的预取入口开始计时，包含生成中间 PDF、渲染、写出和发布。
    if let i = args.firstIndex(of: "--bench-pages"), args.count > i + 3 {
        let directory = URL(fileURLWithPath: args[i + 1])
        let urls = args.dropFirst(i + 2).map { URL(fileURLWithPath: $0) }
        let format = FormatCatalog.documents.first { $0.ext == "png" }!
        let start = DispatchTime.now().uptimeNanoseconds
        var batch: DocumentPrefetch?
        let plan = ConversionPlan(format: format, directory: directory)
        let results = plan.batch(urls, onPrepared: { batch = $0 })
        guard results.allSatisfy(\.ok) else { print(results.compactMap(\.error)); exit(1) }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        print("hits=\(batch?.hits ?? 0)（\(String(format: "%.6f", elapsed)) 秒）")
        exit(0)
    }

    // `--convert <文件> <输出扩展名> <输出目录>`：开发时用真实文件试一次转换，走和主窗口相同的路径
    if let index = args.firstIndex(of: "--convert"), args.count > index + 3 {
        let source = URL(fileURLWithPath: args[index + 1])
        let ext = args[index + 2]
        let directory = URL(fileURLWithPath: args[index + 3])
        let kind = FormatCatalog.kind(of: source)
        guard let format = FormatCatalog.outputs(for: source).first(where: { $0.ext == ext }) else {
            print("不支持：\(source.lastPathComponent)（\(kind.title)）→ \(ext)；可选 \(FormatCatalog.outputs(for: source).map(\.ext))")
            exit(1)
        }
        var options = CompressionOptions.none
        if let size = CommandLine.value(after: "--max-side").flatMap(Int.init), (1...32768).contains(size) { options.maxSide = CGFloat(size) }
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            let output = try ConversionPlan(format: format, options: options,
                                            directory: directory, stripMetadata: args.contains("--strip")).write(source)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            print("完成：\(output.path)（\(String(format: "%.6f", elapsed)) 秒）")
            exit(0)
        } catch {
            print("失败：\((error as? LocalizedError)?.errorDescription ?? "\(error)")")
            exit(1)
        }
    }

    probe("--bench-fan", FanFrameBench.run)
    launch("--probe-menu-mode", FanDebug.menu)
    if args.contains("--probe-comparison-batch") {
        var result: Int32?
        Task { @MainActor in result = await ComparisonBatchProbe.run() }
        while result == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        exit(result!)
    }

    probe("--probe-recent-tasks", RecentTasksProbe.run)
    probe("--probe-favorite-preview", FavoritePreviewProbe.run)
    launch("--probe-conversion-impact", ConversionImpactProbe.run)
    probe("--probe-favorites", FavoriteFormatsProbe.run)
    probe("--probe-shelf-enhancements", ShelfEnhancementProbe.run)
    probe("--probe-output-summary", OutputSummaryProbe.run)
    launch("--probe-task-options", TaskOptionsProbe.run)
    probe("--probe-fan-safety", FanSafetyProbe.run)
    probe("--probe-interactions", InteractionProbe.run)
    probe("--probe-comparison-ui", ComparisonUIProbe.run)
    launch("--probe-shelf-ui", ShelfUIProbe.run)
    probe("--probe-workflow", WorkflowProbe.run)
    launch("--probe-iteration", IterationProbe.run)
    launch("--probe-acceptance") {
        FanDebug.acceptance(inputs: CommandLine.value(after: "--probe-acceptance") ?? ProbeFixtures.inputs.path)
    }
    launch("--probe-paw-tick", FanDebug.pawTick)
    launch("--probe-fan-level", FanDebug.level)
    launch("--probe-paw", FanDebug.paw)
    launch("--probe-theme", FanDebug.theme)
    probe("--probe-assets", FanDebug.assets)
    launch("--dump-main") {
        await FanDebug.mainWindow(outputPath: CommandLine.value(after: "--dump-main") ?? "/tmp/totori-main.png")
    }
    launch("--probe-shelf", FanDebug.shelf)
    launch("--probe-anim", FanDebug.animation)
    probe("--simulate-drag", FanDebug.simulate)
    launch("--dump-panel") {
        await FanDebug.capture(outputPath: CommandLine.value(after: "--dump-panel") ?? "/tmp/totori-panel.png")
    }
    launch("--render-fan") {
        FanDebug.render(outputPath: CommandLine.value(after: "--render-fan") ?? "/tmp/totori-fan.png")
    }
    launch("--show-fan", FanDebug.geometry)
}
