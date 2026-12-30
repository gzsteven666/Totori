import AppKit

/// 文件浮窗：缩略图网格 + 按类型分组 + 橡皮筋多选 + 整组拖出 + 空格快览。
/// 对应原版 FloatingFilePanel / FloatingFileDragSourceView /
/// FloatingRubberBandSelectionView / FloatingQuickLookController / FloatingFileGroupModel。
@MainActor
final class FileShelf {
    static let shared = FileShelf()

    enum SnapEdge { case left, right, top, bottom }

    private var panel: ShelfPanel?
    private var canvas: ShelfCanvas? { panel?.shelfCanvas }
    private(set) var isVisible = false

    private(set) var isCollapsed = false
    /// 钉住后不再因鼠标移开或贴边而自动收起
    private(set) var isPinned = false { didSet { canvas?.needsDisplay = true } }
    private var snappedEdge: SnapEdge?
    private var moveWork: DispatchWorkItem?
    private var suppressSnapUntil = Date.distantPast
    private var collapseWork: DispatchWorkItem?

    static let regularHeight: CGFloat = 440
    static let compactHeight: CGFloat = 260
    private(set) var isCompact = UserDefaults.standard.bool(forKey: "totori.shelfCompact") {
        didSet { canvas?.needsDisplay = true }
    }
    private var expandedSize: NSSize {
        NSSize(width: 328, height: isCompact ? Self.compactHeight : Self.regularHeight)
    }
    private let snapTolerance: CGFloat = 28

    var files: [URL] { canvas?.files ?? [] }

    private init() { reloadPinFromDefaults() }

    /// 从偏好重读（启动时与自检都用它）
    func reloadPinFromDefaults() {
        isPinned = UserDefaults.standard.bool(forKey: "totori.shelfPinned")
    }
    var debugCanvas: ShelfCanvas? { canvas }

    func toggle() { isVisible ? hide() : show(activate: true) }

    func show(activate: Bool = false) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if isCollapsed { expand() }
        restoreFrame()
        canvas?.refreshMetadata()   // 打开时刷新一遍，文件可能已被外部修改
        collapseWork?.cancel()
        panel.orderFrontRegardless()
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
        isVisible = true
        // 刚打开时不要因为默认位置就吸附
        suppressSnapUntil = Date().addingTimeInterval(0.6)
    }

    // MARK: 位置记忆

    private static let originKey = "totori.shelfOrigin"

    private func bestScreen(for frame: NSRect) -> NSRect? {
        func overlap(_ area: NSRect) -> CGFloat {
            let intersection = area.intersection(frame)
            return intersection.isNull ? 0 : intersection.width * intersection.height
        }
        return NSScreen.screens.map(\.visibleFrame).max { overlap($0) < overlap($1) }
    }

    /// 保留仍在屏内的展开位置。原屏已移除时，夹回主屏可见区域。
    private func restoreFrame() {
        guard let panel, !isCollapsed else { return }
        let primary = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = expandedSize
        let origin = NSPoint(x: primary.minX + 64, y: primary.midY - size.height / 2)
        var frame = NSRect(origin: origin, size: size)
        if let saved = UserDefaults.standard.array(forKey: Self.originKey) as? [Double],
           saved.count == 2, saved.allSatisfy(\.isFinite) {
            frame.origin = NSPoint(x: saved[0], y: saved[1])
            if let screen = bestScreen(for: frame), screen.intersects(frame) {
                panel.setFrame(screen.contains(frame) ? frame : clamped(frame, in: screen), display: true)
                return
            }
        }
        panel.setFrame(clamped(frame, in: primary), display: true)
    }

    private func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(max(value, low), max(low, high))
    }

    private func clamped(_ frame: NSRect, in area: NSRect) -> NSRect {
        NSRect(x: clamp(frame.minX, area.minX + 8, area.maxX - frame.width - 8),
               y: clamp(frame.minY, area.minY + 8, area.maxY - frame.height - 8),
               width: frame.width, height: frame.height)
    }

    /// 只在展开状态记忆位置；收起边条不覆盖
    func rememberOrigin() {
        guard let panel, !isCollapsed else { return }
        UserDefaults.standard.set([Double(panel.frame.origin.x), Double(panel.frame.origin.y)],
                                  forKey: Self.originKey)
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
    }

    func chooseFiles() {
        // 浮窗是 nonactivatingPanel；显式激活后再开选择器，确保路径快捷键送到对话框。
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        if picker.runModal() == .OK { add(picker.urls) }
        // 添加或取消都回到发起操作的浮窗，避免下一次快捷键落到主窗口。
        if isVisible {
            panel?.makeKeyAndOrderFront(nil)
            if let canvas { panel?.makeFirstResponder(canvas) }
        }
    }

    // MARK: 钉住

    func togglePin() {
        isPinned.toggle()
        UserDefaults.standard.set(isPinned, forKey: "totori.shelfPinned")
        DiagLog.write("shelf pin=\(isPinned)")
    }

    // MARK: 贴边

    /// 拖动结束后判断是否靠近屏幕边缘
    private func scheduleSnapCheck() {
        moveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkSnap() }
        moveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    private func checkSnap() {
        guard !isPinned else { return }          // 钉住就不吸附
        guard Date() > suppressSnapUntil else { return }
        guard let panel, let screen = NSScreen.main, !isCollapsed else { return }
        let visible = screen.visibleFrame
        let frame = panel.frame
        if frame.minX - visible.minX <= snapTolerance {
            collapse(to: .left)
        } else if visible.maxX - frame.maxX <= snapTolerance {
            collapse(to: .right)
        } else if visible.maxY - frame.maxY <= snapTolerance {
            collapse(to: .top)
        } else if frame.minY - visible.minY <= snapTolerance {
            collapse(to: .bottom)
        } else {
            snappedEdge = nil
        }
    }

    func collapse(to edge: SnapEdge) { setCollapsed(true, at: edge) }

    func expand() {
        collapseWork?.cancel()
        if let snappedEdge { setCollapsed(false, at: snappedEdge) }
    }

    /// 沿贴边方向对齐，另一轴保持原中心并约束到可见区域。
    private func setCollapsed(_ collapsed: Bool, at edge: SnapEdge) {
        guard isCollapsed != collapsed, let panel, let visible = NSScreen.main?.visibleFrame else { return }
        let vertical = edge == .left || edge == .right
        let tab = vertical ? NSSize(width: 12, height: 140) : NSSize(width: 160, height: 12)
        let size = collapsed ? tab : expandedSize
        let inset: CGFloat = collapsed ? 0 : 8
        let x, y: CGFloat
        if vertical {
            let margin: CGFloat = collapsed ? 40 : 20
            x = edge == .left ? visible.minX + inset : visible.maxX - size.width - inset
            y = clamp(panel.frame.midY - size.height / 2, visible.minY + margin, visible.maxY - size.height - margin)
        } else {
            x = clamp(panel.frame.midX - size.width / 2, visible.minX + 20, visible.maxX - size.width - 20)
            y = edge == .bottom ? visible.minY + inset : visible.maxY - size.height - inset
        }
        snappedEdge = edge
        isCollapsed = collapsed
        canvas?.isHidden = collapsed
        panel.contentView?.needsDisplay = true
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true, animate: true)
    }

    func scheduleCollapseAfterExit() {
        collapseWork?.cancel()
        guard !isPinned, snappedEdge != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPinned, let edge = self.snappedEdge else { return }
            self.collapse(to: edge)
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    // 自检
    var debugCollapsed: Bool { isCollapsed }
    var debugPinned: Bool { isPinned }
    func debugTogglePin() { togglePin() }
    func debugSimulateExit() { scheduleCollapseAfterExit() }

    func add(_ urls: [URL]) {
        if panel == nil || !isVisible { show() }
        canvas?.add(urls)
    }

    var debugFrame: NSRect { panel?.frame ?? .zero }

    @discardableResult
    func toggleCompact() -> Bool {
        if let canvas, canvas.hasActiveDragSession { return false }
        isCompact.toggle()
        UserDefaults.standard.set(isCompact, forKey: "totori.shelfCompact")
        if let panel, !isCollapsed {
            let origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - expandedSize.height)
            let frame = NSRect(origin: origin, size: expandedSize)
            let area = bestScreen(for: frame) ?? NSScreen.main?.visibleFrame ?? .zero
            panel.setFrame(clamped(frame, in: area), display: true)
            rememberOrigin()
        }
        return true
    }
    func debugRestoreOrigin() { restoreFrame() }

    private func makePanel() -> ShelfPanel {
        let size = expandedSize
        let panel = ShelfPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Totori · 文件浮窗"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isMovableByWindowBackground = false   // 背景不再整块拖动，避免抢走文件拖出
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        let container = ShelfContainer(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.shelf = self

        let glass = NSVisualEffectView(frame: container.bounds)
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 18
        glass.layer?.masksToBounds = true
        glass.autoresizingMask = [.width, .height]
        container.addSubview(glass)

        let canvas = ShelfCanvas(frame: container.bounds)
        canvas.autoresizingMask = [.width, .height]
        canvas.shelf = self
        container.addSubview(canvas)
        panel.contentView = container
        panel.shelfCanvas = canvas
        panel.acceptsMouseMovedEvents = true

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreFrame() }
        }

        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleSnapCheck()
                self?.rememberOrigin()
            }
        }
        return panel
    }
}

