import AppKit

extension Properties {
    static func editorGestures(_ url: URL, image: NSImage) {
        let bounds = CGRect(x: 5, y: 10, width: 100, height: 100)
        for side in [0, 1, 2, 100, 120] {
            let corner = CGPoint(x: 5 + side, y: 10 + side)
            for (start, end) in [(bounds.origin, corner), (corner, bounds.origin)] {
                let model = RedactModel(url: url, image: image)
                // 矩形两边均需超过 1%，画笔只需要两个不同的点。
                for mode in [RedactModel.AnnotateMode.redact, .brush] {
                    model.mode = mode
                    for ended in [false, false, true] {
                        model.drag(from: start, to: end, in: bounds, ended: ended)
                    }
                    precondition(model.draft == nil && model.currentStroke.isEmpty)
                }
                precondition(model.rects.count == (side > 1 ? 1 : 0))
                precondition(model.strokes.count == (side > 0 ? 1 : 0))
                if let stroke = model.strokes.first {
                    precondition(stroke.count == 2)
                    precondition(stroke.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
                }
                model.undo()
                precondition(!model.canUndo && model.strokes.isEmpty)
                model.mode = .redact
                precondition(model.canUndo == (side > 1))
                model.undo()
                precondition(!model.canUndo && model.rects.isEmpty)
            }
        }
    }
}
