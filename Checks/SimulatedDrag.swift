import AppKit

/// 两组手势回归各自使用一块临时拖放板，不改正在操作的 Finder 拖放内容。
@MainActor
struct SimulatedDrag {
    let base = NSPoint(x: 600, y: 400)
    private let board = NSPasteboard.withUniqueName()
    private let file: URL
    let controller: FanController

    init(_ file: URL) {
        self.file = file
        controller = FanController(dragBoard: board)
        controller.debugSuppressActions = true
    }

    func begin(text: Bool = false) {
        board.clearContents()
        if text { board.setString("plain text", forType: .string) }
        else { board.writeObjects([file as NSURL]) }
    }

    func tick(_ flags: CGEventFlags = [], _ dx: CGFloat = 0, _ dy: CGFloat = 0, down: Bool = true) {
        controller.tick(buttonDown: down, modifiers: flags, at: NSPoint(x: base.x + dx, y: base.y + dy))
    }

    func close() {
        controller.hide()
        board.releaseGlobally()
    }
}
