import AppKit
import SwiftUI

extension NSPanel {
    /// 花瓣、进度和浮窗都不抢激活状态。浮窗保留阴影并参与常规窗口切换。
    convenience init(overlay size: NSSize, shadow: Bool = false, transient: Bool = true) {
        self.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                  backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = shadow
        level = .floating
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if transient { collectionBehavior.insert(.transient) }
        isReleasedWhenClosed = false
    }
}

/// 工具面板的显示、隐藏和文件选择。
@MainActor
final class PanelKit {
    static func choose(directory: Bool = false) -> [URL]? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directory
        panel.canChooseFiles = !directory
        panel.allowsMultipleSelection = !directory
        return panel.runModal() == .OK ? panel.urls : nil
    }

    private var current: NSWindow?

    func hide() { current?.orderOut(nil) }
    func close() { current?.close() }

    func show<Content: View>(_ title: String, width: CGFloat, height: CGFloat,
                             id: String? = nil, content: Content) {
        hide()
        let size = NSSize(width: width, height: height)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.titlebarAppearsTransparent = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: content.followsTheme())
        if let id { panel.identifier = NSUserInterfaceItemIdentifier(id) }
        present(panel, size: size)
    }

    /// 裁剪沿用普通标题栏，重复打开时复用原窗口。
    func showWindow<Content: View>(_ title: String, size: NSSize, content: Content) {
        let window = current ?? NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = title
        window.contentView = NSHostingView(rootView: content)
        present(window, size: size)
    }

    private func present(_ panel: NSWindow, size: NSSize) {
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.setContentSize(size)
        panel.center()
        current = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
}
