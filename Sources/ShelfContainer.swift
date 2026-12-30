import AppKit

/// 带悬停跟踪的容器；收起时只画一条细条
final class ShelfContainer: NSView {
    weak var shelf: FileShelf?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { shelf?.expand() }
    override func mouseExited(with event: NSEvent) { shelf?.scheduleCollapseAfterExit() }

    override func draw(_ dirtyRect: NSRect) {
        guard shelf?.isCollapsed == true else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                                xRadius: min(bounds.width, bounds.height) / 2,
                                yRadius: min(bounds.width, bounds.height) / 2)
        NSColor(Palette.brand).withAlphaComponent(0.6).setFill()
        path.fill()
    }
}
