import AppKit
import Quartz

extension ShelfCanvas {
    // MARK: 绘制

    /// 文件内容只在固定标题栏和底栏之间绘制，命中范围使用同一矩形。
    var contentViewport: NSRect {
        NSRect(x: 0, y: headerHeight, width: bounds.width,
               height: max(0, bounds.height - headerHeight - footerHeight))
    }

    override func draw(_ dirtyRect: NSRect) {
        relayout()
        // 底色比之前更实：系统材质本身偏灰，盖得太薄会和主窗口的浅绿底色不是一个色调
        NSColor(Palette.surface).withAlphaComponent(0.58).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 18, yRadius: 18).fill()
        NSColor(Palette.brand).withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 18, yRadius: 18).fill()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: contentViewport).addClip()
        drawSections(in: dirtyRect.intersection(contentViewport).insetBy(dx: -1, dy: -1))
        drawRubberBand()
        NSGraphicsContext.restoreGraphicsState()
        drawHeader()
        drawFooter()
    }

    // MARK: 标题栏控件

    var closeRect: CGRect { CGRect(x: bounds.width - 28, y: 0, width: 28, height: headerHeight) }
    var addRect: CGRect { closeRect.offsetBy(dx: -32, dy: 0) }
    var undoRect: CGRect { closeRect.offsetBy(dx: -64, dy: 0) }
    var pinHitRect: CGRect { pinRect.insetBy(dx: -3, dy: -3) }
    var viewModeHitRect: CGRect { viewModeRect.insetBy(dx: -3, dy: -3) }

    private var pinRect: CGRect { CGRect(x: bounds.width - 124, y: 6, width: 26, height: 20) }
    private var viewModeRect: CGRect { pinRect.offsetBy(dx: -32, dy: 0) }
    var helpRect: CGRect { CGRect(x: padding + 30, y: 6, width: 18, height: 20) }
    var pinLabel: String { isPinned ? "取消钉住" : "钉住文件浮窗" }
    var viewModeLabel: String { viewMode == .grid ? "切换为列表" : "切换为网格" }

    private func label(_ text: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .regular,
                       style: NSParagraphStyle = .default) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: style,
        ])
    }

    private func drawButton(_ rect: CGRect, symbol name: String, label: String, active: Bool = false) {
        let background = active ? NSColor(Palette.brand) : NSColor(Palette.surface)
        background.withAlphaComponent(active ? 0.85 : 0.75).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: label) else { return }
        let icon = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { bounds in
            symbol.draw(in: bounds)
            (active ? NSColor.white : NSColor(Palette.brand)).set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        icon.draw(in: NSRect(x: rect.midX - 6, y: rect.midY - 6, width: 12, height: 12))
    }

    private func drawFooter() {
        let base = selection.isEmpty ? "\(files.count) 个文件 · 空格预览" : "已选 \(selection.count) / \(files.count)"
        let color = NSColor(Palette.textSecondary)
        let rect = CGRect(x: padding, y: bounds.height - footerHeight + 5,
                          width: max(40, bounds.width - padding - 156), height: 12)
        label(notice ?? base, 9, notice == nil ? .tertiaryLabelColor : color).draw(in: rect)
        if canUndo {
            label("撤销", 9, NSColor(Palette.brand), weight: .semibold).draw(in: undoLinkRect.insetBy(dx: 8, dy: 4))
        }
        label(isCompact ? "展开" : "紧凑", 9, color).draw(in: compactRect.insetBy(dx: 16, dy: 4))
    }

    private func drawHeader() {
        let brand = NSColor(Palette.brand)
        label("浮窗", 11, NSColor(Palette.textPrimary), weight: .semibold).draw(at: NSPoint(x: padding, y: 9))
        label("＋", 15, brand, weight: .medium).draw(at: NSPoint(x: addRect.minX + 4, y: 6))
        label("?", 11, brand.withAlphaComponent(0.85), weight: .semibold)
            .draw(in: CGRect(x: helpRect.minX + 3, y: helpRect.minY + 2, width: helpRect.width, height: 16))
        drawButton(viewModeRect, symbol: viewMode == .grid ? "list.bullet" : "square.grid.2x2", label: viewModeLabel)
        drawButton(pinRect, symbol: isPinned ? "pin.fill" : "pin", label: pinLabel, active: isPinned)
        if canUndo {
            label("↶", 17, brand, weight: .semibold).draw(at: NSPoint(x: undoRect.minX + 5, y: 5))
        }
        let close = label("✕", 9, .secondaryLabelColor, weight: .bold)
        close.draw(at: NSPoint(x: bounds.width - padding - close.size().width, y: 10))
    }

    private func drawSections(in clip: CGRect) {
        guard !files.isEmpty else {
            let hint = label("把文件拖进来", 11, .tertiaryLabelColor)
            hint.draw(at: NSPoint(x: (bounds.width - hint.size().width) / 2, y: bounds.midY - 8))
            return
        }
        for section in sections {
            let arrow = collapsed.contains(section.title) ? "▸" : "▾"
            label("\(arrow) \(section.title) \(section.count)", 10, NSColor(Palette.textSecondary), weight: .medium)
                .draw(at: NSPoint(x: padding, y: section.frame.minY + 5))
            for index in section.indices {
                guard let frame = cellFrames[index], clip.intersects(frame) else { continue }
                drawCell(index: index, frame: frame)
            }
        }
    }

    private func drawCell(index: Int, frame: CGRect) {
        let url = files[index]
        let selected = selection.contains(index)
        let snapshot = snapshots[url.path]

        if selected {
            let path = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
            NSColor(Palette.brand).withAlphaComponent(0.20).setFill()
            path.fill()
            NSColor(Palette.brand).withAlphaComponent(0.68).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        let list = viewMode == .list
        let thumbnail = list ? dragPreviewFrame(for: frame)
            : CGRect(x: frame.minX + 5, y: frame.minY + 5, width: frame.width - 10, height: 62)
        drawThumbnail(url, in: thumbnail, radius: list ? 6 : 8)

        let style = NSMutableParagraphStyle()
        style.alignment = list ? .natural : .center
        style.lineBreakMode = .byTruncatingTail
        let x = list ? thumbnail.maxX + 9 : frame.minX + 3
        func line(_ top: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x, y: frame.minY + top, width: frame.maxX - x - (list ? 6 : 3), height: height)
        }
        let titleColor = NSColor(Palette.textPrimary).withAlphaComponent(selected ? 1 : (list ? 0.9 : 0.88))
        label(url.lastPathComponent, list ? 11.5 : 10.5, titleColor, weight: .semibold, style: style)
            .draw(in: list ? line(8, 16) : line(71, 24))
        guard let snapshot else { return }
        let (first, second) = summaryLines(snapshot)
        let color = NSColor(Palette.textSecondary)
        if list {
            label(first, 10, color, style: style).draw(in: line(26, 14))
            label(second, 10, color.withAlphaComponent(0.85), style: style).draw(in: line(41, 14))
        } else {
            let summary = [first, second].filter { !$0.isEmpty }.joined(separator: "\n")
            label(summary, 10, color, style: style).draw(in: line(96, 30))
        }
    }

    private func summaryLines(_ snapshot: FileMetadataSnapshot) -> (String, String) {
        func joined(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }
        let secondary = joined(snapshot.formatName, snapshot.sizeText)
        if snapshot.isVideo {
            if viewMode == .grid, let resolution = snapshot.resolutionText {
                return (resolution, joined(snapshot.durationText, snapshot.sizeText))
            }
            return (joined(snapshot.resolutionText, snapshot.durationText), secondary)
        }
        if snapshot.isImage { return (snapshot.resolutionText ?? "", secondary) }
        if let pages = snapshot.pageCount { return ("\(pages) 页", secondary) }
        return (snapshot.durationText ?? "", secondary)
    }

    func drawThumbnail(_ url: URL, in rect: CGRect, radius: CGFloat) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSColor(Palette.surface).withAlphaComponent(0.55).setFill()
        path.fill()

        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let thumbnail = thumbnails[url.path]?.image {
            let size = NSSize(width: thumbnail.width, height: thumbnail.height)
            var target = rect
            let scale = max(rect.width / size.width, rect.height / size.height)
            target.size = NSSize(width: size.width * scale, height: size.height * scale)
            target.origin = NSPoint(x: rect.midX - target.width / 2, y: rect.midY - target.height / 2)
            NSImage(cgImage: thumbnail, size: size).draw(in: target, from: .zero,
                                                         operation: .sourceOver, fraction: 1,
                                                         respectFlipped: true, hints: nil)
        } else {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            let side = min(rect.width, rect.height) * 0.62
            icon.size = NSSize(width: side, height: side)
            icon.draw(in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side),
                      from: .zero, operation: .sourceOver, fraction: 1.0,
                      respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    func drawRubberBand() {
        guard !rubberRect.isEmpty else { return }
        let path = NSBezierPath(rect: rubberRect)
        NSColor(Palette.brand).withAlphaComponent(0.12).setFill()
        path.fill()
        NSColor(Palette.brand).withAlphaComponent(0.8).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

}
