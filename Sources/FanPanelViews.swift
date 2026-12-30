import AppKit
import SwiftUI

// MARK: - 承接拖放的宿主视图

final class DropHostingView<Content: View>: NSHostingView<Content> {
    var onHoverPoint: ((NSPoint) -> Void)?
    // 每次呼出需重新接到 draggingEntered，旧拖动的结束通知不能落到新菜单。
    private var sequence: Int?
    var onDropFiles: (([URL], NSPoint) -> Void)? {
        didSet { sequence = nil }
    }
    var onDragEnterFiles: (([URL]) -> Void)?
    var onExit: (() -> Void)?
    var onClickPoint: ((NSPoint) -> Void)?

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func fileURLs(_ board: NSPasteboard) -> [URL] {
        (board.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
    }

    override func mouseUp(with event: NSEvent) {
        onClickPoint?(convert(event.locationInWindow, from: nil))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onDropFiles != nil else { return [] }
        sequence = sender.draggingSequenceNumber
        let urls = fileURLs(sender.draggingPasteboard)
        if !urls.isEmpty { onDragEnterFiles?(urls) }
        onHoverPoint?(convert(sender.draggingLocation, from: nil))
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sequence == sender.draggingSequenceNumber else { return [] }
        let local = convert(sender.draggingLocation, from: nil)
        onHoverPoint?(local)
        if !loggedUpdate {
            loggedUpdate = true
            DiagLog.write("draggingUpdated first at=(\(Int(local.x)),\(Int(local.y)))")
        }
        return .copy
    }

    private var loggedUpdate = false

    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard let sequence, sender == nil || sequence == sender?.draggingSequenceNumber else { return }
        self.sequence = nil
        onExit?()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) { draggingExited(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sequence == sender.draggingSequenceNumber, let onDropFiles else { return false }
        sequence = nil
        let urls = fileURLs(sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        onDropFiles(urls, convert(sender.draggingLocation, from: nil))
        return true
    }
}

final class FanPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

