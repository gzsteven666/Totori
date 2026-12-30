import AppKit
import Quartz

extension ShelfCanvas {
    // MARK: 鼠标

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)

        if point.y > bounds.height - footerHeight {
            if canUndo, undoLinkRect.contains(point) { undo(); return }
            if compactRect.contains(point) { shelf?.toggleCompact(); return }
            return
        }

        if point.y < headerHeight {
            if point.x > closeRect.minX { shelf?.hide() }
            else if viewModeHitRect.contains(point) { toggleViewMode() }
            else if !files.isEmpty, pinHitRect.contains(point) { shelf?.togglePin() }
            else if canUndo, point.x > undoRect.minX, point.x <= undoRect.maxX { undo() }
            else if point.x > addRect.minX { shelf?.chooseFiles() }
            else { window?.performDrag(with: event) }
            return
        }

        if let title = headerTitle(at: point) {
            debugToggleCollapse(title)
            return
        }

        if let index = cellIndex(at: point) {
            selectFile(at: index, modifiers: event.modifierFlags, preserveGroup: true)
            dragOrigin = point
            startedDrag = false
            return
        }

        if !event.modifierFlags.contains(.command) { selection.removeAll() }
        rubberStart = point
        rubberRect = CGRect(origin: point, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if let start = rubberStart {
            rubberRect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                                width: abs(point.x - start.x), height: abs(point.y - start.y))
            relayout()
            selection = Set(cellFrames.filter { $0.value.intersects(rubberRect) }.keys)
            needsDisplay = true
            return
        }

        guard let origin = dragOrigin, !startedDrag else { return }
        guard hypot(point.x - origin.x, point.y - origin.y) > 4 else { return }
        startedDrag = true
        beginDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) { endPointerInteraction() }

    private func endPointerInteraction() {
        rubberStart = nil
        rubberRect = .zero
        dragOrigin = nil
        startedDrag = false
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        relayout()
        scrollY = min(max(0, scrollY - event.scrollingDeltaY), maxScroll)
        refreshVisibleThumbnails()
        needsDisplay = true
    }

    // MARK: 拖出

    func dragPreviewFrame(for frame: CGRect) -> CGRect {
        if viewMode == .list {
            return CGRect(x: frame.minX + 6, y: frame.midY - 19, width: 38, height: 38)
        }
        return CGRect(x: frame.midX - 23, y: frame.minY + 4, width: 46, height: 46)
    }

    func beginDrag(with event: NSEvent) {
        let indices = selectedIndices
        guard !indices.isEmpty else { return }
        isDragSourceActive = true
        draggedURLs = indices.map { files[$0] }
        relayout()
        let items = indices.map { index in
            let url = files[index]
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let frame = cellFrames[index] ?? CGRect(x: 0, y: 0, width: 46, height: 46)
            item.setDraggingFrame(dragPreviewFrame(for: frame), contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    /// 拖出会话结束（成功或取消）都清一次，避免下次按下还带着旧锚点
    func draggingSession(_ session: NSDraggingSession,
                         endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        // 落点仍在浮窗自己身上 = 拖回自身，不算交付
        // 用窗口命中而不是几何矩形：被其他窗口遮住时不会误判成「拖回自身」
        let hitWindow = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        let returned = hitWindow != 0 && hitWindow == window?.windowNumber
        finishDrag(urls: draggedURLs, operation: operation, returnedToShelf: returned)
    }

    /// 拖出结果处理：只有「真的交付出去」才把这批条目从暂存台移走。
    /// 取消/拒收（operation 为空）与拖回自身都保留；磁盘文件一概不动。
    func finishDrag(urls: [URL], operation: NSDragOperation, returnedToShelf: Bool) {
        defer {
            isDragSourceActive = false
            draggedURLs = []
            endPointerInteraction()
        }
        guard !urls.isEmpty, !operation.isEmpty, !returnedToShelf else { return }
        remove(urls, as: .delivered)
    }

    /// 拖拽期间不让 ⌘/⌥ 改变拖放语义（原版同样实现）
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    // MARK: 键盘 / 快览

    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
        switch event.keyCode {
        case 49:                          // space → 快速预览
            toggleQuickLook()
        case 51, 117:
            removeSelected()
        case 6 where command:
            undo()
        case 0 where command:
            selectAllFiles()
        case 53:
            selection.removeAll()
            needsDisplay = true
        case 123, 126:
            moveSelection(by: -1)
        case 124, 125:
            moveSelection(by: 1)
        default:
            super.keyDown(with: event)
        }
    }

    @objc func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else {
            guard !selectedURLs.isEmpty else { return }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let urls = selectedURLs
        guard urls.indices.contains(index) else { return nil }
        return urls[index] as NSURL
    }

    // MARK: 右键

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, key: String = "", enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.isEnabled = enabled
        }
        if let index = cellIndex(at: point) {
            if !selection.contains(index) { selection = [index]; needsDisplay = true }
            add("快速查看", #selector(toggleQuickLook))
            add("在访达中显示", #selector(menuReveal))
            add("从浮窗移除", #selector(removeSelected))
        }
        add("撤销移除", #selector(undo), key: "z", enabled: canUndo)
        add("清空", #selector(clear))
        return menu
    }

    @objc func menuReveal() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: 拖入

    override func resetCursorRects() {
        super.resetCursorRects()
        if !files.isEmpty {
            addCursorRect(pinHitRect, cursor: .pointingHand)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDragDestinationActive = true
        return .copy
    }

    /// 目标会话结束（含停在窗口内按 Esc）时解锁
    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDragDestinationActive = false
    }

    /// 外部文件拖进来又离开（未在浮窗放下）时解锁紧凑切换
    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        isDragDestinationActive = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragDestinationActive = false
        let urls = (sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        add(urls)
        return true
    }
}
