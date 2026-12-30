import AppKit
import SwiftUI

@MainActor
enum FanDebug {
    private static func delay(_ seconds: TimeInterval) async {
        await withCheckedContinuation { resume in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { resume.resume() }
        }
    }

    private static func samples(_ dir: URL, names: [String], bytes: Int = 0) -> [URL] {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return names.map { name in
            let url = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: Data(repeating: 0, count: bytes))
            }
            return url
        }
    }

    private static func fanSample(_ ext: String) -> URL {
        samples(ProbeFixtures.work, names: ["xj-fan-sample.\(ext)"])[0]
    }

    private static func capture(_ view: NSView?, to url: URL) -> Bool {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    private static func mediaModel() -> FanModel {
        let model = FanModel()
        let items = FormatCatalog.formats(for: .media).map { FanItem.format($0) }
        model.configure(mode: .convert, items: items, fileCount: 1)
        return model
    }

    /// `--show-fan`：无界面验证三种滚轮的几何与命中测试
    static func geometry() async -> Int32 {
        let samples = ["png", "mp4", "docx"].map(fanSample)
        var allOK = true
        print("== 滚轮自检 ==")
        for mode in FanMode.allCases {
            for (index, sample) in samples.enumerated() where index == 0 || mode == .convert {
                FanController.shared.showForDebug(mode: mode, urls: [sample])
                let model = FanController.shared.model
                let count = model.items.count
                let ok = model.items.indices.filter {
                    model.petalIndex(at: model.petalCenter($0)) == $0
                }.count
                allOK = allOK && (ok == count) && count > 0
                print(String(format: "  %-8@ %@ %-14@ 项=%d 命中=%d",
                             mode.title as NSString, mode.keyHint as NSString,
                             sample.lastPathComponent as NSString, count, ok))
                FanController.shared.hide()
            }
        }
        print(allOK ? "结果：三种滚轮几何 OK ✅" : "结果：几何失败 ❌")

        await delay(0.3)
        return allOK ? 0 : 1
    }

    // MARK: - 菜单呈现探针
    static func menu() -> Int32 {
        let expect = ProbeReport(title: "菜单呈现")
        // 两个独立窗口反复重开，只能各保留一个可见实例。
        let panels: [(String, () -> Void)] = [
            ("totori.recentTasks", RecentTasksWindow.present),
            ("totori.favorites", FavoriteFormatsWindow.present)
        ]
        for _ in 0..<2 {
            for (_, show) in panels { show() }
            for (id, _) in panels {
                let visible = NSApp.windows.filter { $0.identifier?.rawValue == id && $0.isVisible }
                expect(visible.count == 1 && visible.first?.contentView != nil, "重复打开面板 \(id)")
            }
        }
        for window in NSApp.windows where panels.contains(where: { $0.0 == window.identifier?.rawValue }) {
            window.close()
        }

        let dir = ProbeFixtures.work.appendingPathComponent("xj-menu")
        let file = samples(dir, names: ["菜单样本.png"], bytes: 2048)[0]

        let controller = FanController.shared
        controller.debugSuppressActions = true
        controller.showMenu(mode: .convert, urls: [file])

        // 菜单打开后通常没有按住鼠标：连续 tick 不能把它关掉
        for _ in 0..<5 {
            controller.tick(buttonDown: false, modifiers: [], at: NSEvent.mouseLocation)
        }
        expect(controller.debugVisible, "菜单模式不被无按键 tick 关闭")
        expect(controller.debugMenuMode, "仍处于菜单呈现")

        // 点选一次：执行一次后关闭，再次 tick 不再执行
        let before = controller.debugApplyCount
        controller.selectMenuItem(at: 0)
        let after = controller.debugApplyCount
        expect(after == before + 1, "点选执行一次（\(before) → \(after)）")
        expect(!controller.debugVisible, "执行后收起")
        controller.tick(buttonDown: false, modifiers: [], at: NSEvent.mouseLocation)
        expect(controller.debugApplyCount == after, "收起后不会再执行")

        controller.showMenu(mode: .convert, urls: [file])
        controller.debugHighlight(0)
        controller.debugKey(124)
        controller.tick(buttonDown: false, modifiers: [], at: NSEvent.mouseLocation)
        expect(controller.debugHighlighted == 1, "键盘选中不被静止指针轮询覆盖")
        let beforeReturn = controller.debugApplyCount
        controller.debugKey(36)
        expect(controller.debugApplyCount == beforeReturn + 1 && !controller.debugVisible, "回车执行一次并收起")
        controller.showMenu(mode: .convert, urls: [file])
        controller.debugKey(53)
        expect(!controller.debugVisible, "Esc 取消菜单滚轮")

        // 真实拖拽路径保持不变：按下 → 移动 → 松开执行一次
        controller.debugSuppressActions = true
        controller.debugPresentDrag(urls: [file])
        let beforeDrag = controller.debugApplyCount
        controller.tick(buttonDown: true, modifiers: .maskShift, at: NSEvent.mouseLocation)
        controller.debugHighlight(0)
        controller.tick(buttonDown: false, modifiers: [], at: NSEvent.mouseLocation)
        expect(controller.debugApplyCount == beforeDrag + 1, "真实拖拽松手执行一次")
        expect(!controller.debugVisible, "拖拽执行后收起")

        return expect.finish()
    }

    // MARK: - 验收探针
    static func acceptance(inputs: String) -> Int32 {
        let expect = ProbeReport(title: "验收自检")
        let dir = URL(fileURLWithPath: inputs)
        print("== 验收自检 ==")
        print("  样本目录：\(dir.path)")

        // 1. 修剪：三种音频容器 + 视频
        for name in ["09-音频样本.mp3", "10-音频样本.wav", "11-视频样本.webm", "07-视频样本.mp4"] {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else {
                print("  - 跳过 \(name)（样本不存在）"); continue
            }
            let audioOnly = ["mp3", "wav", "m4a", "flac", "aiff", "ogg", "opus"].contains(url.pathExtension.lowercased())
            do {
                let out = try TrimExport.run(url: url, start: 0.8, end: 1.8, isAudioOnly: audioOnly)
                let d = TrimExport.duration(out)
                expect(abs(d - 1.0) <= 0.25, "修剪 \(name) → \(String(format: "%.3f", d))s")
                try? FileManager.default.removeItem(at: out)
            } catch {
                expect(false, "修剪 \(name)：\(error)")
            }
        }

        // 2. 方向 6：清元数据后应变成 800×1200
        let oriented = dir.appendingPathComponent("08-方向6.jpg")
        if FileManager.default.fileExists(atPath: oriented.path),
           let png = FormatCatalog.all.first(where: { $0.ext == "png" }) {
            do {
                let out = try ConversionPlan(format: png, directory: SelfTest.scratch, stripMetadata: true).write(oriented)
                let size = NSImage(contentsOf: out)?.size ?? .zero
                expect(Int(size.width) == 800 && Int(size.height) == 1200,
                       "方向6 清元数据 → \(Int(size.width))×\(Int(size.height))")
                try? FileManager.default.removeItem(at: out)
            } catch {
                expect(false, "方向6 转换失败：\(error)")
            }
        }

        // 3. 删一条后计数与选择
        let model = AppModel()
        let a = dir.appendingPathComponent("01-森林样本.png")
        let b = dir.appendingPathComponent("02-带元数据.jpg")
        model.add(urls: [a, b])
        if let first = model.files.first {
            model.remove(first)
        }
        expect(model.files.count == 1, "删一项后计数 = \(model.files.count)")
        expect(model.selectedFormat != nil, "删一项后仍保留有效格式")
        expect(model.statusText.contains("1"), "状态文字反映计数：\(model.statusText)")

        // 4. 批内去重
        let d = AppModel()
        d.add(urls: [a, a])
        expect(d.files.count == 1, "同批重复导入只留一份（\(d.files.count)）")

        // 5. 混合 / 不支持 拒绝说明
        let mixed = AppModel()
        mixed.add(urls: [a, dir.appendingPathComponent("03-中文 空格.txt"),
                         dir.appendingPathComponent("05-不支持.xyz")])
        expect(mixed.files.count == 1, "混合批次只收同类型（\(mixed.files.count)）")
        expect(mixed.importNotice?.contains("类型与这一批不一致") == true, "给出类型不一致原因")
        expect(mixed.importNotice?.contains("不支持的类型") == true, "给出不支持类型原因")

        // 6. 归档：外层打包命名
        let tar = dir.appendingPathComponent("06-归档.tar")
        if FileManager.default.fileExists(atPath: tar.path),
           let zip = FormatCatalog.all.first(where: { $0.ext == "zip" }) {
            if let out = try? ConversionPlan(format: zip, directory: SelfTest.scratch).write(tar) {
                expect(out.lastPathComponent.hasSuffix(".tar.zip"),
                       "tar→zip 命名体现外层打包：\(out.lastPathComponent)")
                try? FileManager.default.removeItem(at: out)
            }
        }

        // 7. pin 持久化
        UserDefaults.standard.set(true, forKey: "totori.shelfPinned")
        FileShelf.shared.reloadPinFromDefaults()
        expect(FileShelf.shared.debugPinned, "pin 从偏好恢复")
        UserDefaults.standard.set(false, forKey: "totori.shelfPinned")
        FileShelf.shared.reloadPinFromDefaults()

        return expect.finish(success: "验收自检全过")
    }

    // MARK: - 持续轮询探针（复现真实拖动）
    static func pawTick() async -> Int32 {
        let expect = ProbeReport(title: "持续轮询")
        print("== 小手持续轮询自检（25ms tick，模拟真实拖动）==")
        let model = mediaModel()
        model.highlighted = 0

        // 关键：像 DragMonitor 那样每 25ms 喂一次指针，而不是赋值一次
        let point = CGPoint(x: model.center.x, y: model.center.y - 180)
        var ticks = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { _ in
            ticks += 1
            MainActor.assumeIsolated { _ = model.updatePointer(point) }
        }
        RunLoop.main.add(timer, forMode: .common)

        await delay(0.16)
        print("  0.16s 时 tick=\(ticks) phase=\(model.pawPhase)")
        expect(ticks >= 4, "轮询确实在持续触发（\(ticks) 次）")
        expect(model.pawPhase == .grasp, "持续轮询下仍能进入 grasp（不是卡在 reach）")

        await delay(0.30)
        print("  0.46s 时 tick=\(ticks) phase=\(model.pawPhase)")
        expect(model.pawPhase == .pull, "持续轮询下仍能进入 pull")

        // 换目标，持续轮询下也要重新走一轮
        model.highlighted = 3
        expect(model.pawPhase == .reach, "换目标后重新开始序列")
        await delay(0.16)
        expect(model.pawPhase == .grasp, "换目标后持续轮询仍可合拢")
        timer.invalidate()
        model.highlighted = nil
        model.updatePointer(model.center)
        expect(model.pawPhase == .idle, "回中心 → 收回")

        return expect.finish()
    }

    // MARK: - 层级探针
    static func level() -> Int32 {
        print("== 轮盘层级自检 ==")
        let dragLevel = Int(CGWindowLevelForKey(.draggingWindow))
        print("  系统拖影层 = \(dragLevel)")
        print("  轮盘层 = \(FanController.aboveDragLevel.rawValue)")
        let ok = Int(FanController.aboveDragLevel.rawValue) > dragLevel
        print(ok ? "结果：轮盘在文件拖影之上 ✅" : "结果：层级不够 ❌")
        return ok ? 0 : 1
    }

    // MARK: - 小手探针
    static func paw() async -> Int32 {
        let expect = ProbeReport(title: "小手")
        print("== 小手自检 ==")
        expect(PawAssets.open != nil, "张开素材可加载")
        expect(PawAssets.grasp != nil, "合拢素材可加载")

        let model = mediaModel()

        // 没有拖动 → 没有爪子
        expect(model.pointerAngle == nil && model.pawPhase == .idle, "静止时不出爪子")

        // 开始拖动（指针在上方，未对上花瓣）→ 一只爪子张开伸出
        model.updatePointer(CGPoint(x: model.center.x, y: model.center.y - 180))
        expect(model.pointerAngle != nil, "拖动开始 → 爪子出现")
        expect(model.pawPhase == .reach, "无目标时张开跟随")

        model.highlighted = 1
        expect(model.pawPhase == .reach, "对上花瓣 → 先探出（reach）")

        await delay(0.10)
        expect(model.pawPhase == .grasp, "约 60ms 后合拢（grasp）")

        await delay(0.18)
        expect(model.pawPhase == .pull, "约 200ms 后轻带（pull）")

        // 换目标：仍是同一只爪子，重新探出
        model.highlighted = 3
        expect(model.pawPhase == .reach, "换目标 → 重新探出")

        // 回中心死区：铺开取消 → 爪子整个收回
        model.highlighted = nil
        model.updatePointer(model.center)
        expect(model.pawPhase == .idle && model.pointerAngle == nil, "回中心 → 爪子收回")
        for i in 0..<32 {
            model.updatePointer(model.petalCenter(i % model.items.count))
            model.highlighted = i % model.items.count
        }
        model.updatePointer(model.center)
        await delay(0.26)
        expect(model.pawPhase == .idle && model.pointerAngle == nil, "快速切换目标后过期的合拢动作不能复活")

        // 36 个转角 × 两只手。检查真实 RGBA 输出，防止切回深色或丢掉指间留白。
        let correct = (0..<72).allSatisfy { n in
            guard let hand = HandprintCache.image(seed: UInt64(n + 3), mirrored: n >= 36,
                gravity: .degrees(Double((n % 36) * 10)), size: CGSize(width: 80, height: 120)),
                hand.width == 160, hand.height == 240,
                let bytes = hand.dataProvider?.data else { return false }
            let data = bytes as Data
            func area(_ y: Range<Int>) -> Int {
                y.reduce(0) { sum, row in
                    sum + stride(from: row * hand.bytesPerRow + 3, to: (row + 1) * hand.bytesPerRow, by: 4)
                        .filter { data[$0] > 128 }.count
                }
            }
            func alpha(_ x: Int, _ y: Int) -> UInt8 { data[y * hand.bytesPerRow + 4 * x + 3] }
            let fingers = (1..<hand.width).filter { alpha($0 - 1, 42) < 128 && alpha($0, 42) >= 128 }
            let palm = 91 * hand.bytesPerRow + 4 * (n >= 36 ? 60 : 99)
            return fingers.count == 4 && data[palm..<(palm + 4)].allSatisfy { $0 >= 230 }
                && area(28..<76) > area(196..<240) * 2
        }
        expect(correct, "72 种朝向的白色掌印保留四指间隙，掌根下方只有滴痕")
        if let hand = HandprintCache.image(seed: HandprintCache.referenceSeed, mirrored: false,
            gravity: .zero, size: CGSize(width: 68, height: 138)), hand.width == 136, hand.height == 276,
            let bytes = hand.dataProvider?.data {
            let data = bytes as Data
            func ink(_ x: Int, _ y: Int) -> Bool { data[y * hand.bytesPerRow + x * 4 + 3] >= 128 }
            let tails = (1..<hand.width).filter { !ink($0 - 1, 240) && ink($0, 240) }
            expect(ink(10, 120) && !ink(20, 120) && !ink(76, 141) && tails.count == 2,
                   "主窗口原尺寸保留断开的拇指、掌心裂隙和两条长滴痕")
        } else { expect(false, "主窗口手印可渲染") }

        return expect.finish()
    }

    // MARK: - 主题切换探针
    /// 通过真实的分段控件换色。曾经把整个设置页重新创建，切一次就跳回“操作”。
    static func theme() async -> Int32 {
        let restore = ProbeFixtures.snapshot(["totori.theme"])
        defer { restore() }
        let report = ProbeReport(title: "外观")
        let categories = SettingsPresentation.categories
        let themes = FanTheme.allCases
        let view = NSHostingView(rootView: SettingsView(window: SettingsWindow()).followsTheme())
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 640),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.contentView = view
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }

        func control(_ count: Int, in root: NSView) -> NSSegmentedControl? {
            if let item = root as? NSSegmentedControl, item.segmentCount == count { return item }
            for child in root.subviews {
                if let result = control(count, in: child) { return result }
            }
            return nil
        }
        func select(_ count: Int, _ index: Int) async -> Bool {
            view.layoutSubtreeIfNeeded()
            guard let item = control(count, in: view) else { return false }
            item.selectedSegment = index
            guard item.sendAction(item.action, to: item.target) else { return false }
            await delay(0.15)
            view.layoutSubtreeIfNeeded()
            return true
        }
        await delay(0.1)
        guard let tab = categories.firstIndex(of: .appearance), await select(categories.count, tab) else {
            print("FAIL 无法进入外观设置")
            return 1
        }
        var artwork = Set<Data>()
        for (index, theme) in themes.enumerated() {
            let changed = await select(themes.count, index)
            report(changed && FanTheme.current == theme && control(categories.count, in: view)?.selectedSegment == tab,
                   "切换到\(theme.title)后仍在外观页")
            for active in [false, true] {
                let image = ImageRenderer(content: DropArtwork(theme: theme, active: active).frame(width: 240, height: 200))
                if let bytes = image.cgImage?.dataProvider?.data { artwork.insert(bytes as Data) }
            }
        }
        report(artwork.count == themes.count * 2, "所有主题的静止和拖入图案各不相同")
        // 用 AppKit 窗口快照覆盖标题栏图标。单独的 ImageRenderer 可能遗漏色相失效。
        var icons = Set<Data>()
        for theme in themes {
            let icon = NSHostingView(rootView: AppIconArt(theme: theme).frame(width: 44, height: 44))
            panel.contentView = icon
            icon.layoutSubtreeIfNeeded()
            guard let rep = icon.bitmapImageRepForCachingDisplay(in: icon.bounds) else { continue }
            icon.cacheDisplay(in: icon.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) { icons.insert(data) }
        }
        report(icons.count == themes.count, "五套主题的 F 图标在实际窗口中各有不同的反光")
        return report.finish()
    }

    // MARK: - 资源探针
    static func assets() -> Int32 {
        let check = ProbeReport(title: "资源")
        print("== 资源自检 ==")
        let bundle = Bundle.main
        check(bundle.bundleIdentifier == "com.local.totori", "改名后沿用原应用标识和偏好域")
        check(AppIdentity.name == "Forma" && bundle.executableURL?.lastPathComponent == "Forma"
              && bundle.infoDictionary?["CFBundleName"] as? String == "Forma", "窗口、应用和可执行文件共用 Forma 名称")

        let menubar = NSImage(named: "menubar")
        check(menubar != nil, "菜单栏模板图可加载")
        if let menubar {
            menubar.size = NSSize(width: 20, height: 18)
            menubar.isTemplate = true
            check(menubar.isTemplate, "按模板渲染（20×18）")
            check(menubar.size == NSSize(width: 20, height: 18), "逻辑尺寸 = 20×18")
            check(menubar.representations.count >= 1, "位图表示数 = \(menubar.representations.count)")
        }

        let iconPath = Bundle.main.bundlePath + "/Contents/Resources/AppIcon.icns"
        check(NSImage(contentsOfFile: iconPath)?.isValid == true, "能解码 AppIcon.icns")
        let plistIcon = Bundle.main.infoDictionary?["CFBundleIconFile"] as? String
        check(plistIcon == "AppIcon", "Info.plist CFBundleIconFile = \(plistIcon ?? "nil")")

        return check.finish(failure: "资源异常")
    }

    // MARK: - 主窗口离屏渲染
    static func mainWindow(outputPath: String) async -> Int32 {

        let dir = SelfTest.scratch.appendingPathComponent("xj-main")
        // `--empty` 渲染空态（拖放区与中间的爪子圆）
        let names = CommandLine.arguments.contains("--empty") ? [] : ["旅行照片.heic", "封面设计.png", "参考图.jpg"]
        // 写一点内容，让体积显示不是 0
        let urls = samples(dir, names: names, bytes: 240_000)
        let model = AppModel()
        model.add(urls: urls)
        // 摆出三种典型状态：已完成（带体积对比）、转换中（带进度）、排队，用来核对行内布局。
        if urls.count >= 3 {
            let result = ConversionResult(
                source: urls[0], outcome: .converted(urls[0].deletingPathExtension().appendingPathExtension("png")),
                outputSummary: ConversionOutputSummary(sourceExtension: "heic", outputExtension: "png",
                                                       sourceBytes: 2_400_000, outputBytes: 5_100_000))
            model.jobs = [urls[0]: .finished(result), urls[1]: .running(0.45), urls[2]: .queued]
        }
        model.statusText = "已完成 3 个文件 · 原文件已保留"

        let window = ProbeFixtures.mainWindow(model, hidden: false)
        // 文件简介、缩略图是异步读取的，等一会儿再截图。
        await delay(1.5)
        window.contentView?.layoutSubtreeIfNeeded()
        return capture(window.contentView, to: URL(fileURLWithPath: outputPath)) ? 0 : 1
    }

    // MARK: - 浮窗探针
    static func shelf() async -> Int32 {
        let dir = SelfTest.scratch.appendingPathComponent("xj-shelf")
        let urls = samples(dir, names: ["报价单.pdf", "封面.png", "演示.pptx", "录音.m4a", "合同.docx"])
        FileShelf.shared.add(urls)
        FileShelf.shared.show()

        let expect = ProbeReport(title: "浮窗")
        await delay(0.5)
        guard let canvas = FileShelf.shared.debugCanvas else {
            print("浮窗没有画布")
            return 1
        }
        print("== 浮窗自检 ==")
        print("  文件数=\(FileShelf.shared.files.count) 分组=\(canvas.debugGroups)")
        print("  单元格=\(canvas.debugCellFrames)")
        print("  文件=\(FileShelf.shared.files.map(\.lastPathComponent))")

        let before = canvas.debugCellCount
        expect(canvas.window?.isMovableByWindowBackground == false, "浮窗禁止背景整块移动")
        expect(!canvas.mouseDownCanMoveWindow, "文件区不接管窗口移动")
        let transfer = ShelfCanvas(frame: canvas.bounds)
        transfer.add(urls)
        transfer.selection = [0, 1, 2]
        transfer.finishDrag(urls: Array(urls.prefix(2)), operation: [], returnedToShelf: false)
        expect(transfer.files == urls && transfer.debugPreviewCount == 3, "取消/拒收拖出保留暂存和选择")
        transfer.finishDrag(urls: Array(urls.prefix(2)), operation: .copy, returnedToShelf: true)
        expect(transfer.files == urls, "拖回浮窗不消费条目")
        let lateFile = dir.appendingPathComponent("拖动期间加入.txt")
        try? Data("late".utf8).write(to: lateFile)
        transfer.add([lateFile])
        transfer.finishDrag(urls: Array(urls.prefix(2)), operation: .copy, returnedToShelf: false)
        expect(transfer.files == Array(urls.dropFirst(2)) + [lateFile], "成功多选拖出仅移除本次条目，新加入项保留")
        expect(transfer.selection == [0] && transfer.debugPreviewCount == 1, "剩余选择按文件重映射")
        transfer.finishDrag(urls: Array(urls.prefix(2)), operation: .copy, returnedToShelf: false)
        expect(transfer.files.count == 4, "完成回调重复不会移除其他文件")
        expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "移除暂存条目不删除磁盘原件")
        canvas.debugToggleCollapse("文档")
        let after = canvas.debugCellCount
        canvas.debugToggleCollapse("文档")
        expect(after < before, "折叠分组：\(before) → \(after) 格")

        canvas.selection = [0, 2]
        expect(canvas.debugPreviewCount == 2, "快览项数跟随选中")

        // 截图核对回形针
        let screenshots = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOTORI_TEST_ROOT"] ?? "/tmp")
        let path = screenshots.appendingPathComponent("totori-shelf.png")
        if capture(FileShelf.shared.debugCanvas?.superview, to: path) { print("  截图 → \(path.path)") }

        // 贴边吸附
        print("  收起前: collapsed=\(FileShelf.shared.debugCollapsed) frame=\(FileShelf.shared.debugFrame)")
        FileShelf.shared.collapse(to: .left)
        print("  收起后立即: collapsed=\(FileShelf.shared.debugCollapsed) frame=\(FileShelf.shared.debugFrame)")
        await delay(0.35)
        let collapsedFrame = FileShelf.shared.debugFrame
        expect(FileShelf.shared.debugCollapsed, "贴左边缘 → 收起")
        expect(collapsedFrame.width <= 14, "收起后宽度=\(Int(collapsedFrame.width))")

        FileShelf.shared.expand()
        await delay(0.4)
        let expandedFrame = FileShelf.shared.debugFrame
        expect(!FileShelf.shared.debugCollapsed, "悬停/调用 → 展开")
        expect(expandedFrame.width > 200, "展开后宽度=\(Int(expandedFrame.width))")

        // 回形针：钉住 / 解除
        FileShelf.shared.debugTogglePin()
        expect(FileShelf.shared.debugPinned, "点回形针 → 钉住")
        FileShelf.shared.debugSimulateExit()
        // 截图核对钉住后的回形针
        _ = capture(FileShelf.shared.debugCanvas?.superview, to: screenshots.appendingPathComponent("totori-shelf-pinned.png"))
        await delay(0.7)
        expect(!FileShelf.shared.debugCollapsed, "钉住后鼠标移开不收起")

        FileShelf.shared.debugTogglePin()
        expect(!FileShelf.shared.debugPinned, "再点 → 解除钉住")
        FileShelf.shared.debugSimulateExit()
        await delay(0.7)
        expect(FileShelf.shared.debugCollapsed, "解除后移开会收起")
        FileShelf.shared.expand()

        return expect.finish()
    }

    // MARK: - 动画探针：读 presentation layer，确认动画真的在跑
    static func animation() async -> Int32 {
        let sample = fanSample("mp4")

        FanController.shared.presentForProbe(urls: [sample], mode: .tools)
        let start = Date()

        @MainActor func report(_ label: String) {
            let elapsed = Date().timeIntervalSince(start) * 1000
            guard let layer = FanController.shared.debugLayer else {
                print(String(format: "  %-14@ layer=nil", label as NSString)); return
            }
            let pres = layer.presentation()
            let scale = pres?.value(forKeyPath: "transform.scale") as? Double
            let opacity = pres?.opacity
            let bloom = FanController.shared.model.bloom
            print(String(format: "  %-8@ t=%4.0fms 面板scale=%@ opacity=%@  花瓣进度=%.2f",
                         label as NSString, elapsed,
                         (scale.map { String(format: "%.3f", $0) } ?? "nil") as NSString,
                         (opacity.map { String(format: "%.2f", $0) } ?? "nil") as NSString,
                         bloom))
        }

        print("== 动画探针 ==")
        report("t0")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { report("t80ms") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { report("t160ms") }
        await delay(0.40)
        report("t400ms")
        return 0
    }

    // MARK: - 状态机自检
    static func simulate() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let expect = ProbeReport(title: "状态机")
        let drag = SimulatedDrag(fanSample("mp4"))
        let c = drag.controller
        defer { drag.close() }
        let tools = KeyMap.primaryKey(for: .tools).flag
        func idle(_ flags: CGEventFlags = []) {
            drag.tick(flags, down: false)
            drag.begin()
        }
        let toolsKey = KeyMap.primaryKey(for: .tools).symbol
        let convertKey = KeyMap.primaryKey(for: .convert).symbol

        print("== 状态机自检 ==")

        // 1. 先按键，再按下鼠标并移动
        idle(tools)
        drag.tick(tools)
        drag.tick(tools, 20, 12)
        expect(c.debugVisible, "\(toolsKey) + 拖动 → 出轮")
        expect(c.debugMode == .tools, "\(toolsKey) 对应「文件工具」")
        // 入场动画现在延到下一轮 runloop 才挂，这里先跑一会儿队列
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        expect(c.debugAnimationKeys.contains("fan.entrance"),
               "入场动画已挂到图层（\(c.debugAnimationKeys)）")

        // 1b. 同一个滚轮可以绑多个键：⌘ 和 ⌥ 都要能开工具轮
        expect(KeyMap.matches(.tools, .maskCommand), "⌘ 也绑在工具轮上")
        expect(KeyMap.matches(.tools, .maskAlternate), "⌥ 也绑在工具轮上")
        expect(!KeyMap.matches(.convert, .maskCommand), "⌘ 不会误触发转换轮")

        // 2. 换键 → 换滚轮
        drag.tick(KeyMap.primaryKey(for: .convert).flag, 22, 14)
        expect(c.debugMode == .convert, "拖到一半切到 \(convertKey) → 换成「转换格式」")

        drag.tick(KeyMap.primaryKey(for: .actions).flag, 24, 16)
        expect(c.debugMode == .actions, "再切到 \(KeyMap.primaryKey(for: .actions).symbol) →「文件动作」")

        // 3. 松手收起
        idle()
        expect(!c.debugVisible, "松手 → 收起")

        // 4. 键按着但没拖：不该出轮
        idle(.maskShift)
        drag.tick(.maskShift)
        expect(!c.debugVisible, "只按键不移动 → 不出轮")

        // 5. 回归测试：拖放完成后，下一次光按不动也必须能收起
        drag.tick(tools)
        drag.tick(tools, 30)
        expect(c.debugVisible, "重新出轮")
        c.debugMarkDropped()                     // 相当于这次是拖放完成的
        idle()
        expect(!c.debugVisible, "拖放完成后再松手 → 仍然收起（回归）")

        // 7. 拖到很远：环不动，仍然按方向选中
        drag.tick(tools)
        drag.tick(tools, 40)
        expect(c.debugVisible, "重新出轮（用于测试约束）")
        drag.tick(tools, 500, 300)
        expect(c.debugWheelCenter == drag.base, "环完全没有移动")
        expect(c.debugHighlighted != nil, "拖到环外也按方向选中花瓣")
        drag.tick(tools)
        expect(c.debugHighlighted == nil, "回到中心 → 无选中")
        idle()
        expect(!c.debugVisible, "中心松手 → 取消并收起")

        // 9. 拖放事件丢失时的兜底：松手仍然要执行
        drag.tick(tools)
        drag.tick(tools, 40)
        drag.tick(tools, 0, 140)
        expect(c.debugHighlighted != nil, "悬停选中花瓣")
        let before = c.debugApplyCount
        idle()
        expect(c.debugApplyCount == before + 1, "没有收到 drop 也能执行（兜底）")

        // 首个按下只建立锚点，必须再移动一次才能覆盖距离判定。
        drag.tick(.maskShift)
        for (x, y) in [(3, 2), (6, 0), (-6, 0), (0, 6), (0, -6)] {
            drag.tick(.maskShift, CGFloat(x), CGFloat(y))
            expect(!c.debugVisible, "位移 (\(x), \(y)) 不超过 6pt 不出轮")
        }
        drag.tick(.maskShift, 6, 1)
        expect(c.debugVisible, "超过 6pt 开始新拖动")
        c.hide()

        // 11. 出轮后很快换键会重启花瓣时间轴；上一轮的 150ms 节流兜底不能把新动画直接跳到终态
        let model = c.model
        model.runBloom()
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        model.runBloom()
        RunLoop.main.run(until: Date().addingTimeInterval(0.045))
        expect(model.bloom < 1, "换键重启的入场动画不被上一轮兜底跳过（进度 \(String(format: "%.2f", model.bloom))）")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        expect(model.bloom == 1, "重启后的入场动画正常走完")

        return expect.finish()
    }

    // MARK: - 面板截屏自检
    static func capture(outputPath: String) async -> Int32 {
        let sample = fanSample("mp4")
        FanController.shared.showForDebug(mode: .convert, urls: [sample])
        // `--hold 秒数`：把轮盘留在屏幕上（鼠标处），用系统截图检查真实的玻璃效果。
        // 离屏 cacheDisplay 画不出系统玻璃和背后桌面的折射。
        if CommandLine.arguments.contains("--hold") {
            FanController.shared.model.highlighted = 0
            await delay(CommandLine.value(after: "--hold").flatMap(Double.init) ?? 15)
            return 0
        }
        await delay(0.4)
        let ok = FanController.shared.debugCapture(to: outputPath)
        return ok ? 0 : 1
    }

    // MARK: - 离屏渲染（无屏幕权限也能检查外观）
    static func render(outputPath: String) -> Int32 {
        let model = FanController.shared.model
        model.configure(mode: .convert,
                        items: FormatCatalog.formats(for: .media).map { .format($0) },
                        fileCount: 1)
        model.bloom = 1          // 离屏渲染没有 runloop 跑定时器，直接给终态
        model.highlighted = 0
        model.updatePointer(CGPoint(x: model.center.x, y: model.center.y - model.radius + 60))
        model.fileLabel = "MOV"
        model.pawPhase = .grasp  // 静态展示"抓住"这一帧
        model.debugPrintsElapsed = 2.6   // 冥滩：展示手印已经逼近了一段时间的样子
        // 冥滩：选中花瓣的涟漪/气泡时刻，可用 `--stir-time 秒` 指定
        model.debugStirringTime = CommandLine.value(after: "--stir-time").map { Double($0) } ?? 0.5
        let fan = FanView(model: model)
            .frame(width: model.canvas, height: model.canvas)
            .background(Color(white: 0.16))
        return ProbeFixtures.render(fan, to: URL(fileURLWithPath: outputPath)) ? 0 : 1
    }
}
