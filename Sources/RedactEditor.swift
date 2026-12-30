import AppKit
import SwiftUI

@MainActor
final class RedactModel: ImageEdit, ObservableObject {
    enum AnnotateMode { case redact, brush }

    /// 归一化矩形（0-1，原点左上）
    @Published var rects: [CGRect] = []
    @Published var draft: CGRect?
    @Published var mode: AnnotateMode = .redact
    @Published var strokes: [[CGPoint]] = []
    @Published var currentStroke: [CGPoint] = []

    var canUndo: Bool { mode == .brush ? !strokes.isEmpty : !rects.isEmpty }

    func undo() {
        guard canUndo else { return }
        if mode == .brush { strokes.removeLast() }
        else { rects.removeLast() }
    }

    func drag(from start: CGPoint, to end: CGPoint, in fitted: CGRect, ended: Bool) {
        switch mode {
        case .redact:
            let rect = EditorGeometry.normalized(from: start, to: end, in: fitted)
            draft = ended ? nil : rect
            if ended, rect.width > 0.01, rect.height > 0.01 { rects.append(rect) }
        case .brush:
            if currentStroke.isEmpty {
                currentStroke.append(EditorGeometry.normalizePoint(start, in: fitted))
            }
            let point = EditorGeometry.normalizePoint(end, in: fitted)
            if currentStroke.last != point { currentStroke.append(point) }
            if ended {
                if currentStroke.count > 1 { strokes.append(currentStroke) }
                currentStroke = []
            }
        }
    }

    func render() throws -> URL {
        try save("-涂黑") { cgImage in
            let width = cgImage.width, height = cgImage.height
            guard let context = CGContext(data: nil, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw ConversionError.failed("无法创建画布")
            }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

            context.setFillColor(NSColor.black.cgColor)
            for rect in rects {
                // 归一化坐标（左上原点）→ 位图坐标（左下原点）
                let x = rect.minX * CGFloat(width)
                let w = rect.width * CGFloat(width)
                let h = rect.height * CGFloat(height)
                let y = CGFloat(height) - rect.minY * CGFloat(height) - h
                context.fill(CGRect(x: x, y: y, width: w, height: h))
            }

            // 自由画笔：线宽按图片宽度取比例，保证在不同分辨率下观感一致
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(max(2, CGFloat(width) * 0.006))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for stroke in strokes where stroke.count > 1 {
                context.addLines(between: stroke.map {
                    CGPoint(x: $0.x * CGFloat(width), y: CGFloat(height) - $0.y * CGFloat(height))
                })
                context.strokePath()
            }

            guard let output = context.makeImage() else {
                throw ConversionError.failed("渲染失败")
            }
            return output
        }
    }
}

@MainActor
struct RedactEditor: View {
    private static let panel = PanelKit()
    @ObservedObject var model: RedactModel

    static func present(url: URL) {
        guard let image = NSImage(contentsOf: url) else { return Feedback.alert("读不到这张图片") }
        let model = RedactModel(url: url, image: image)
        panel.show("涂黑", width: 780, height: 600, content: Self(model: model))
    }

    var body: some View {
        VStack(spacing: 10) {
            EditorCanvas(image: model.image, minimumDistance: 1, drag: model.drag) { fitted, _ in
                ForEach(Array(model.rects.enumerated()), id: \.offset) { _, rect in
                    Rectangle()
                        .fill(Color.black)
                        .editorRegion(rect, in: fitted)
                }

                ForEach(Array(model.strokes.enumerated()), id: \.offset) { _, stroke in
                    strokePath(stroke, in: fitted)
                        .stroke(Color.black, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
                strokePath(model.currentStroke, in: fitted)
                    .stroke(Color.black.opacity(0.85),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))

                if let draft = model.draft {
                    Rectangle()
                        .fill(Color.black.opacity(0.75))
                        .overlay(Rectangle().strokeBorder(Palette.brand, lineWidth: 1.2))
                        .editorRegion(draft, in: fitted)
                }
            }

            HStack(spacing: 8) {
                Picker("", selection: $model.mode) {
                    Text("涂黑").tag(RedactModel.AnnotateMode.redact)
                    Text("画笔").tag(RedactModel.AnnotateMode.brush)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)

                Text(model.mode == .redact ? "拖出方框即可涂黑，可叠加多个" : "按住拖动即可画线")
                    .font(.system(size: Palette.TypeSize.caption))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("撤销") { model.undo() }
                    .disabled(!model.canUndo)
                Self.panel.editorButtons("保存", source: model.url, write: model.render)
            }
        }
        .padding(16)
        .frame(minWidth: 700, minHeight: 540)
        .tint(Palette.brand)
        .background(Palette.surface)
    }

    private func strokePath(_ points: [CGPoint], in rect: CGRect) -> Path {
        Path { path in
            path.addLines(points.map {
                CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height)
            })
        }
    }
}
