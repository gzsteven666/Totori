import AppKit
import SwiftUI

// MARK: - 控制器

@MainActor
final class FanController {
    /// 验证和展示使用同一份快照。读取中粘贴板若变化，等下一次轮询。
    static func dragSelection(idle: Int, changeCount: () -> Int, read: () -> [URL]) -> [URL]? {
        let current = changeCount()
        guard current != idle else { return nil }
        let urls = read()
        return !urls.isEmpty && changeCount() == current ? urls : nil
    }

    static let shared = FanController()

    let model = FanModel()

    private lazy var host = DropHostingView(rootView: FanView(model: model))
    private lazy var panel = makePanel()
    private let monitor = DragMonitor()
    private var localKeyMonitor: Any?
    private var dragAnchor: NSPoint?
    private var suppressUntilMouseUp = false
    private let dragBoard = NSPasteboard(name: .drag)
    private var idleDragChangeCount = NSPasteboard(name: .drag).changeCount

    /// 一次呼出拥有文件、轮心、键盘位置及常用格式快照。收起即结束这次呼出。
    private var presentation: Presentation?

    @MainActor
    private final class Presentation {
        let start = Date()
        let anchor: NSPoint
        let menu: Bool
        var urls: [URL]
        var keyboardPointer: NSPoint?
        private var favoriteSnapshot: [FileKind: [OutputFormat]] = [:]

        init(anchor: NSPoint, menu: Bool, urls: [URL]) {
            self.anchor = anchor
            self.menu = menu
            self.urls = urls
        }

        func items(for mode: FanMode) -> [FanItem] {
            switch mode {
            case .convert:
                guard let first = urls.first else { return [] }
                let kind = FormatCatalog.kind(of: first)
                let pinned = favoriteSnapshot[kind] ?? FavoriteFormats.formats(for: kind)
                favoriteSnapshot[kind] = pinned
                // 快照保存的是原始常用顺序；按本次文件能产出的格式过滤，避免出现必然失败的花瓣。
                let allowed = FormatCatalog.formats(for: kind, sources: urls)
                var shown = pinned.filter { allowed.contains($0) }
                if shown.isEmpty { shown = allowed }   // 常用格式都不适用时（如 PDF 只能转 HTML）直接列出可用项
                var result = shown.map { FanItem.format($0) }
                if shown.count < allowed.count { result.append(.moreFormats(kind)) }
                return result
            case .tools:
                let kind = urls.first.map { FormatCatalog.kind(of: $0) } ?? .unknown
                let ext = urls.first?.pathExtension.lowercased() ?? ""
                return ToolKind.allCases
                    .filter { $0.supports(kind: kind, firstExtension: ext,
                                          canMerge: !urls.isEmpty && urls.allSatisfy { $0.pathExtension.lowercased() == "pdf" }) }
                    .map { .tool($0) }
            case .actions:
                return ActionKind.allCases.map { .action($0) }
            }
        }
    }

    private init() {
        monitor.onTick = { [weak self] buttonDown, modifiers in
            self?.tick(buttonDown: buttonDown, modifiers: modifiers, at: NSEvent.mouseLocation)
        }
        monitor.onKey = { [weak self] code in
            self?.handleKey(code)
        }
    }

    // 自检用
    var debugVisible: Bool { presentation != nil }
    var debugMode: FanMode { model.mode }
    var debugMenuMode: Bool { presentation?.menu == true }
    var debugAnimationKeys: [String] { debugLayer?.animationKeys() ?? [] }
    var debugLayer: CALayer? { panel.contentView?.layer }
    var debugWheelCenter: NSPoint? { presentation?.anchor }
    var debugApplyCount = 0
    private(set) var debugMoreRequests = 0
    var debugSuppressActions = false
    var debugHighlighted: Int? { model.highlighted }
    func debugPopulate(_ urls: [URL]) { populate(urls: urls) }
    func debugHighlight(_ index: Int) { model.highlighted = index }
    func debugKey(_ code: UInt16) { handleKey(code) }
    func debugPresentDrag(urls: [URL]) { showForDebug(mode: .convert, urls: urls) }
    func debugMarkDropped() { host.onDropFiles?(presentation?.urls ?? [], model.center) }

    // MARK: 生命周期

    func prepare() { _ = panel }

    func startMonitoring() {
        _ = monitor.start()
        guard localKeyMonitor == nil else { return }
        // 全局键盘监听不接收本应用的事件；菜单打开的滚轮也要能导航和取消。
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, self.presentation?.menu == true,
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
                return self.handleKey(event.keyCode)
            }
            return handled ? nil : event
        }
    }
    func stopMonitoring() {
        monitor.stop()
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        localKeyMonitor = nil
    }

    // MARK: 核心状态机（每次 tick 只依赖状态查询，不做事件假设）

    func tick(buttonDown: Bool, modifiers: FanModifiers, at point: NSPoint) {
        if !buttonDown {
            idleDragChangeCount = dragBoard.changeCount
            suppressUntilMouseUp = false
            dragAnchor = nil
        }
        guard !suppressUntilMouseUp else { return }
        if let current = presentation {
            guard Date().timeIntervalSince(current.start) <= 20 else { return hide() }
            if !buttonDown {
                // 拖放事件可能丢失，用这次呼出的同一批文件兜底。
                guard current.menu else {
                    return finish(model.highlighted, urls: current.urls.isEmpty ? dragURLs() : current.urls)
                }
                if let origin = current.keyboardPointer, hypot(point.x - origin.x, point.y - origin.y) <= 2 { return }
                current.keyboardPointer = nil
            }
            updateHighlight(at: host.convert(panel.convertPoint(fromScreen: point), from: nil))
            if buttonDown, let mode = KeyMap.resolvedMode(for: modifiers), mode != model.mode {
                configure(current, mode: mode, filesChanged: false)
                scheduleEntrance(current, animatePanel: false)
            }
            return
        }

        guard buttonDown, let mode = KeyMap.resolvedMode(for: modifiers) else {
            dragAnchor = nil
            return
        }
        guard let anchor = dragAnchor else {
            dragAnchor = point
            return
        }
        // 旧粘贴板可能仍有上次拖动的文件。保留锚点，等来源应用写入新文件。
        guard hypot(point.x - anchor.x, point.y - anchor.y) > 6,
              let urls = Self.dragSelection(idle: idleDragChangeCount, changeCount: { dragBoard.changeCount },
                                            read: dragURLs) else { return }
        present(mode: mode, urls: urls, at: anchor)
    }

    func selectMenuItem(at index: Int) {
        guard presentation?.menu == true, model.items.indices.contains(index) else { return }
        finish(index)
    }

    /// 点击、回车、拖放与松手兜底只消费一次。先收起，再执行可能重入事件循环的动作。
    private func finish(_ index: Int?, urls: [URL]? = nil) {
        guard let current = presentation else { return }
        let item = index.flatMap { model.items.indices.contains($0) ? model.items[$0] : nil }
        let files = urls ?? current.urls
        hide()
        if let item { apply(item, urls: files) }
        else { DiagLog.write("cancel (落在中心/空隙)") }
    }

    @discardableResult
    private func handleKey(_ code: UInt16) -> Bool {
        guard let current = presentation else { return false }
        switch code {
        case 53:
            suppressUntilMouseUp = true
            hide()
        case 123...126:
            model.step(code == 123 || code == 126 ? -1 : 1)
            if current.menu { current.keyboardPointer = NSEvent.mouseLocation }
        case 36, 76:
            if let index = model.highlighted, model.items.indices.contains(index) {
                suppressUntilMouseUp = !current.menu
                finish(index)
            }
        default: return false
        }
        return true
    }

    private func dragURLs() -> [URL] {
        host.fileURLs(dragBoard).filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: 显示

    private func present(mode: FanMode, urls: [URL], at anchor: NSPoint, menu: Bool = false, animated: Bool = true) {
        let current = Presentation(anchor: anchor, menu: menu, urls: urls)
        // 拖入期间文件可稍后补齐，菜单与静态展示没有第二次机会。
        let items = current.items(for: mode)
        guard !items.isEmpty || (!menu && animated) else { return }
        presentation = current
        suppressUntilMouseUp = false
        host.onDropFiles = { [weak self, weak current] urls, point in
            guard let self, let current, self.presentation === current else { return }
            DiagLog.write("drop urls=\(urls.count) at=(\(Int(point.x)),\(Int(point.y)))")
            self.finish(self.model.petalIndex(at: point), urls: urls)
        }
        configure(current, mode: mode, items: items)
        panel.level = Self.aboveDragLevel
        if !animated { model.bloom = 1 }
        panel.orderFrontRegardless()
        if animated {
            panel.displayIfNeeded()
            scheduleEntrance(current, animatePanel: true)
        }
        DiagLog.write("present mode=\(mode) files=\(urls.count) items=\(items.count) at=(\(Int(anchor.x)),\(Int(anchor.y)))")
    }

    /// 文件变化和切轮共用布局。后者保留当前文件的元数据及图标。
    private func configure(_ current: Presentation, mode: FanMode, items: [FanItem]? = nil, filesChanged: Bool = true) {
        model.configure(mode: mode, items: items ?? current.items(for: mode), fileCount: current.urls.count)
        if filesChanged {
            model.loadImpactSources(current.urls)
            model.fileIcon = current.urls.first.map { NSWorkspace.shared.icon(forFile: $0.path) }
            model.fileLabel = current.urls.first?.pathExtension.uppercased() ?? ""
        }
        position(at: current.anchor)
    }

    private func populate(urls: [URL]) {
        guard let current = presentation else { return }
        current.urls = urls
        configure(current, mode: model.mode)
        DiagLog.write("populate files=\(urls.count) items=\(model.items.count)")
    }

    /// 上屏后再挂动画。上一轮的回调不能复活已收起的面板。
    private func scheduleEntrance(_ current: Presentation, animatePanel: Bool) {
        DispatchQueue.main.async { [weak self, weak current] in
            guard let self, let current, self.presentation === current else { return }
            self.model.runBloom()
            if animatePanel { self.animateEntrance() }
        }
    }

    private func animateEntrance() {
        guard let layer = panel.contentView?.layer else { return }
        layer.removeAllAnimations()

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.82
        scale.toValue = 1.0

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0

        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.32
        // 0.16 / 1.24 让收尾有一点过冲，就是那种"弹出来"的手感
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.24, 0.42, 1.0)
        group.fillMode = .backwards
        group.isRemovedOnCompletion = true

        NSAnimationContext.runAnimationGroup { context in
            context.duration = group.duration
            context.allowsImplicitAnimation = false
            layer.add(group, forKey: "fan.entrance")
        }

        DiagLog.write("entrance keys=\(layer.animationKeys() ?? [])")

        // 60ms 后回报渲染中的真实值，用来区分"没播"和"播了但看不出来"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak layer] in
            let pres = layer?.presentation()
            let scale = pres?.value(forKeyPath: "transform.scale") as? Double
            let opacity = pres?.opacity
            DiagLog.write(String(format: "entrance@60ms scale=%@ opacity=%@",
                                 (scale.map { String(format: "%.3f", $0) } ?? "nil") as NSString,
                                 (opacity.map { String(format: "%.2f", $0) } ?? "nil") as NSString))
        }
    }

    private func position(at point: NSPoint) {
        let size = model.canvas
        panel.contentView?.frame = NSRect(x: 0, y: 0, width: size, height: size)
        var origin = NSPoint(x: point.x - size / 2, y: point.y - size / 2)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size)
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: size, height: size)), display: false)
    }

    /// 系统拖影所在的层级；+1 让轮盘（含爪子）压在文件拖影之上
    static let aboveDragLevel = NSWindow.Level(
        rawValue: Int(CGWindowLevelForKey(.draggingWindow)) + 1
    )

    private func makePanel() -> FanPanel {
        let panel = FanPanel(
            contentRect: NSRect(x: 0, y: 0, width: model.canvas, height: model.canvas),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.ignoresMouseEvents = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none

        // 没有底盘：容器完全透明，只显示花瓣、中心说明和小手
        let container = NSView(frame: NSRect(x: 0, y: 0, width: model.canvas, height: model.canvas))

        container.wantsLayer = true
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        host.onHoverPoint = { [weak self] point in self?.updateHighlight(at: point) }
        host.onExit = { [weak self] in self?.model.highlighted = nil }
        host.onClickPoint = { [weak self] point in
            guard let self, let index = self.model.petalIndex(at: point) else { return }
            self.selectMenuItem(at: index)
        }
        host.onDragEnterFiles = { [weak self] urls in self?.populate(urls: urls) }
        // 缩放动画要从中心长出来，NSView 的 backing layer 默认锚点在左下
        host.wantsLayer = true
        if let layer = host.layer {
            let bounds = host.bounds
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        container.addSubview(host)
        panel.contentView = container
        return panel
    }

    private func updateHighlight(at local: NSPoint) {
        guard presentation != nil else { return }
        let index = model.updatePointer(local)
        if index != model.highlighted {
            model.highlighted = index
            if let index, model.items.indices.contains(index) {
                DiagLog.write("hover #\(index) \(model.items[index].title) at=(\(Int(local.x)),\(Int(local.y)))")
            }
        }
    }

    func hide() {
        dragAnchor = nil
        guard presentation != nil else { return }
        presentation = nil
        host.onDropFiles = nil
        model.dismiss()
        panel.level = .floating
        panel.orderOut(nil)
    }

    // MARK: 执行

    private func apply(_ item: FanItem, urls: [URL]) {
        DiagLog.write("apply \(item.title) urls=\(urls.count) first=\(urls.first?.lastPathComponent ?? "-")")
        debugApplyCount += 1
        if case .moreFormats = item { debugMoreRequests += 1 }
        if debugSuppressActions { return }
        guard !urls.isEmpty else {
            DiagLog.write("apply 被跳过：没有文件")
            return
        }
        switch item {
        case .format(let format):
            ConversionRunner.run(urls: urls, format: format)

        case .tool(let tool):
            ToolRunner.run(urls: urls, tool: tool)

        case .action(let action):
            ActionRunner.run(urls: urls, action: action)
        case .moreFormats:
            // 先让当前松手/菜单事件完成并收起花瓣，再显示选择器；此处不执行转换。
            DispatchQueue.main.async { MoreFormatsWindow.shared.present(urls: urls) }
        }
    }

    // MARK: 菜单栏

    /// 菜单栏入口：等用户点选，不随「没有按住鼠标」立刻取消
    func showAtMouse(mode: FanMode = .convert) {
        let urls = selectedFinderFiles()
        guard !urls.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "没有选中文件"
            alert.informativeText = "先在访达里选中文件，再从菜单栏打开滚轮。"
            alert.runModal()
            return
        }
        showMenu(mode: mode, urls: urls)
    }

    func showMenu(mode: FanMode, urls: [URL]) {
        present(mode: mode, urls: urls, at: NSEvent.mouseLocation, menu: true)
    }

    func presentForProbe(urls: [URL], mode: FanMode) {
        present(mode: mode, urls: urls, at: NSPoint(x: 600, y: 400))
    }

    /// 自检用：把面板内容截成 PNG（不需要屏幕录制权限）
    @discardableResult
    func debugCapture(to path: String) -> Bool {
        guard let view = panel.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        try? data.write(to: URL(fileURLWithPath: path))
        print("panel frame=\(panel.frame)")
        print("content bounds=\(view.bounds)")
        print("model canvas=\(model.canvas) items=\(model.items.count)")
        return true
    }

    /// 自检用：换了花瓣后按新尺寸重新摆放窗口
    func debugRelayout() { position(at: NSEvent.mouseLocation) }

    func showForDebug(mode: FanMode, urls: [URL]) {
        present(mode: mode, urls: urls, at: NSEvent.mouseLocation, animated: false)
    }

    private func selectedFinderFiles() -> [URL] {
        let script = """
        tell application "Finder" to try
            set sel to selection as alias list
            set out to ""
            repeat with f in sel
                set out to out & (POSIX path of f) & linefeed
            end repeat
            return out
        end try
        """
        guard let apple = NSAppleScript(source: script) else { return [] }
        var error: NSDictionary?
        let result = apple.executeAndReturnError(&error)
        guard error == nil, let text = result.stringValue else { return [] }
        return text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    }
}
