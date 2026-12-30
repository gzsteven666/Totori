import AppKit
import SwiftUI

/// NSScrollView 保留触控板的横向/纵向滚动；归一化中心让两个不同尺寸的结果也能对齐检查。
enum ComparisonGeometry {
    /// 只有某个轴真的能滚动时，才从滚动位置回写该轴；否则保持原值。
    /// 重建视图/首帧布局时 viewport 与 imageRect 尚未成形，不能当作"滚到边上了"。
    static func afterScroll(viewport: CGRect, imageRect: CGRect,
                            canvasSize: CGSize, current: CGPoint) -> CGPoint {
        guard imageRect.width > 1, imageRect.height > 1,
              canvasSize.width > 1, canvasSize.height > 1 else { return current }

        var x = current.x
        var y = current.y
        if canvasSize.width > viewport.width + 0.5 {
            x = (viewport.midX - imageRect.minX) / imageRect.width
        }
        if canvasSize.height > viewport.height + 0.5 {
            y = (viewport.midY - imageRect.minY) / imageRect.height
        }
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    /// 由画布坐标换算分界比例（含 imageRect 原点/居中/滚动偏移）
    static func fraction(atX x: CGFloat, imageRect: CGRect) -> CGFloat {
        guard imageRect.width > 0 else { return 0.5 }
        return min(1, max(0, (x - imageRect.minX) / imageRect.width))
    }

    static func cutX(fraction: CGFloat, imageRect: CGRect) -> CGFloat {
        clipRects(fraction: fraction, imageRect: imageRect).right.minX
    }

    /// 左（原图）/ 右（结果）裁切矩形
    static func clipRects(fraction: CGFloat, imageRect: CGRect) -> (left: CGRect, right: CGRect) {
        let (left, right) = imageRect.divided(atDistance: imageRect.width * min(1, max(0, fraction)), from: .minXEdge)
        return (left, right)
    }
}

struct ComparisonImageScroll: NSViewRepresentable {
    var image: CGImage?
    var secondImage: CGImage?
    var originalSize: CGSize
    var scale: CGFloat
    var divider: CGFloat = 0.5
    var onDividerChange: ((CGFloat) -> Void)?
    @Binding var anchor: CGPoint

    func makeNSView(context: Context) -> ComparisonScrollContainer {
        ComparisonScrollContainer(frame: .zero)
    }

    func updateNSView(_ scroll: ComparisonScrollContainer, context: Context) {
        scroll.apply(self)
    }
}

/// 视口变化、用户滚动与程序化定位由同一滚动视图负责。
final class ComparisonScrollContainer: NSScrollView {
    let canvas = ComparisonCanvas()
    private var config: ComparisonImageScroll?
    private var previousViewport = CGSize.zero
    private var updating = false
    private var appliedOrigin: CGPoint?
    private var appliedSize = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        contentView.postsBoundsChangedNotifications = true
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        canvas.setAccessibilityLabel("图片预览")
        documentView = canvas
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll(_:)),
                                              name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        let wasUpdating = updating
        updating = true
        super.layout()
        updating = wasUpdating
        if contentSize != previousViewport, let config {
            previousViewport = contentSize
            apply(config)
        }
    }

    func apply(_ config: ComparisonImageScroll) {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        let viewport = contentSize
        let size = CGSize(width: max(1, config.originalSize.width * config.scale),
                          height: max(1, config.originalSize.height * config.scale))
        func image(_ bitmap: CGImage) -> NSImage {
            NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
        }
        if self.config?.image !== config.image { canvas.image = config.image.map(image) }
        if self.config?.secondImage !== config.secondImage { canvas.secondImage = config.secondImage.map(image) }
        self.config = config
        canvas.divider = config.divider
        canvas.onDividerFraction = config.onDividerChange
        canvas.drawnSize = size
        canvas.setFrameSize(NSSize(width: max(viewport.width, size.width), height: max(viewport.height, size.height)))
        canvas.needsDisplay = true
        window?.invalidateCursorRects(for: canvas)
        let center = CGPoint(x: canvas.imageRect.minX + config.anchor.x * size.width - viewport.width / 2,
                             y: canvas.imageRect.minY + config.anchor.y * size.height - viewport.height / 2)
        contentView.scroll(to: CGPoint(x: min(max(0, center.x), max(0, canvas.frame.width - viewport.width)),
                                       y: min(max(0, center.y), max(0, canvas.frame.height - viewport.height))))
        reflectScrolledClipView(contentView)
        appliedOrigin = contentView.bounds.origin
        appliedSize = canvas.frame.size
    }

    @objc private func didScroll(_ notification: Notification) {
        guard !updating, let config, canvas.frame.size == appliedSize,
              canvas.drawnSize.width > 1, canvas.drawnSize.height > 1 else { return }
        let viewport = contentView.bounds
        // 忽略程序化定位的异步回显，避免让两个窗格互相改写锚点。
        if let appliedOrigin, abs(viewport.minX - appliedOrigin.x) < 0.5,
           abs(viewport.minY - appliedOrigin.y) < 0.5 { return }
        appliedOrigin = viewport.origin
        let anchor = ComparisonGeometry.afterScroll(viewport: viewport, imageRect: canvas.imageRect,
                                                  canvasSize: appliedSize, current: config.anchor)
        if abs(anchor.x - config.anchor.x) + abs(anchor.y - config.anchor.y) > 0.0001 {
            config.anchor = anchor
        }
    }
}

final class ComparisonCanvas: NSView {
    var image: NSImage?
    var secondImage: NSImage?
    var drawnSize = CGSize(width: 1, height: 1)
    var divider: CGFloat = 0.5
    var onDividerFraction: ((CGFloat) -> Void)?
    private var draggingDivider = false
    override var isFlipped: Bool { true }
    var imageRect: CGRect {
        CGRect(x: (bounds.width - drawnSize.width) / 2, y: (bounds.height - drawnSize.height) / 2,
               width: drawnSize.width, height: drawnSize.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()

        let rect = imageRect.intersection(dirtyRect)
        if !rect.isEmpty { drawCheckerboard(rect) }

        func draw(_ image: NSImage?, clippedTo clip: CGRect? = nil) {
            NSGraphicsContext.saveGraphicsState()
            if let clip { NSBezierPath(rect: clip).addClip() }
            image?.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1,
                        respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            NSGraphicsContext.restoreGraphicsState()
        }

        guard let secondImage else { return draw(image) }
        // 左右分别裁切，结果透明处显示棋盘。
        let rects = ComparisonGeometry.clipRects(fraction: divider, imageRect: imageRect)
        draw(image, clippedTo: rects.left)
        draw(secondImage, clippedTo: rects.right)
        let cut = rects.right.minX
        NSColor(Palette.brand).setFill()
        NSRect(x: cut - 0.75, y: imageRect.minY, width: 1.5, height: imageRect.height).fill()
        NSBezierPath(ovalIn: CGRect(x: cut - 7, y: imageRect.midY - 7, width: 14, height: 14)).fill()
    }

    private func drawCheckerboard(_ rect: CGRect) {
        NSColor.controlBackgroundColor.setFill()
        rect.fill()
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        let step: CGFloat = 12
        let xStart = Int(floor(rect.minX / step)), xEnd = Int(ceil(rect.maxX / step))
        let yStart = Int(floor(rect.minY / step)), yEnd = Int(ceil(rect.maxY / step))
        for y in yStart..<yEnd {
            for x in xStart..<xEnd where (x + y) % 2 == 0 {
                CGRect(x: CGFloat(x) * step, y: CGFloat(y) * step, width: step, height: step)
                    .intersection(rect).fill()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let cut = ComparisonGeometry.cutX(fraction: divider, imageRect: imageRect)
        draggingDivider = abs(point.x - cut) <= 14 && imageRect.insetBy(dx: -2, dy: -2).contains(point)
        if draggingDivider { onDividerFraction?(ComparisonGeometry.fraction(atX: point.x, imageRect: imageRect)) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard draggingDivider else { return }
        let point = convert(event.locationInWindow, from: nil)
        onDividerFraction?(ComparisonGeometry.fraction(atX: point.x, imageRect: imageRect))
    }

    override func mouseUp(with event: NSEvent) {
        draggingDivider = false
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard secondImage != nil else { return }
        let cut = ComparisonGeometry.cutX(fraction: divider, imageRect: imageRect)
        addCursorRect(CGRect(x: cut - 10, y: imageRect.minY, width: 20, height: imageRect.height),
                      cursor: .resizeLeftRight)
    }
}
