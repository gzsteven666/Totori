import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

/// 涂黑 / 打码：拖出方框，覆盖成纯色。对应原版 Annotate Photo 的涂黑部分：
///  "Draw a rectangle over the area to hide."
@MainActor
final class RedactEditor {
    static let shared = RedactEditor()

    private var panel: NSPanel?

    func present(url: URL) {
        guard let image = NSImage(contentsOf: url) else {
            let alert = NSAlert()
            alert.messageText = "读不到这张图片"
            alert.runModal()
            return
        }

        let model = RedactModel(url: url, image: image)
        let content = RedactEditorView(
            model: model,
            onSave: { [weak self] in self?.save(model) },
            onCancel: { [weak self] in self?.panel?.orderOut(nil) }
        )
        panel?.orderOut(nil)
        let panel = PanelKit.make(title: "涂黑", size: NSSize(width: 780, height: 600), content: content)
        self.panel = panel
        PanelKit.present(panel)
    }

    private func save(_ model: RedactModel) {
        do {
            let output = try model.render()
            panel?.orderOut(nil)
            Feedback.success("已保存", outputs: [output], comparisons: [OutputComparison(source: model.url, output: output)])
        } catch {
            let alert = NSAlert()
            alert.messageText = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            alert.runModal()
        }
    }
}

@MainActor
final class RedactModel: ObservableObject {
    enum AnnotateMode { case redact, brush }

    let url: URL
    let image: NSImage
    /// 归一化矩形（0-1，原点左上）
    @Published var rects: [CGRect] = []
    @Published var draft: CGRect?
    @Published var mode: AnnotateMode = .redact
    @Published var strokes: [[CGPoint]] = []
    @Published var currentStroke: [CGPoint] = []

    init(url: URL, image: NSImage) {
        self.url = url
        self.image = image
    }

    var canUndo: Bool { mode == .brush ? !strokes.isEmpty : !rects.isEmpty }

    func undo() {
        if mode == .brush {
            if !strokes.isEmpty { strokes.removeLast() }
        } else if !rects.isEmpty {
            rects.removeLast()
        }
    }

    func render() throws -> URL {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ConversionError.failed("无法解码图片")
        }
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
        if !strokes.isEmpty {
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(max(2, CGFloat(width) * 0.006))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for stroke in strokes where stroke.count > 1 {
                context.beginPath()
                for (index, point) in stroke.enumerated() {
                    let pt = CGPoint(x: point.x * CGFloat(width),
                                     y: CGFloat(height) - point.y * CGFloat(height))
                    if index == 0 { context.move(to: pt) } else { context.addLine(to: pt) }
                }
                context.strokePath()
            }
        }

        guard let output = context.makeImage() else {
            throw ConversionError.failed("渲染失败")
        }

        let destination = OutputNaming.path(for: url, suffix: "-涂黑")
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext) ?? .png
        guard let dest = CGImageDestinationCreateWithURL(destination as CFURL,
                                                        type.identifier as CFString, 1, nil) else {
            throw ConversionError.failed("无法写出图片")
        }
        CGImageDestinationAddImage(dest, output, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ConversionError.failed("写出失败")
        }
        return destination
    }
}

struct RedactEditorView: View {
    @ObservedObject var model: RedactModel
    var onSave: () -> Void
    var onCancel: () -> Void

    @State private var dragStart: CGPoint?

    @AppStorage("totori.theme") private var themeRaw: String = FanTheme.forest.rawValue
    private var theme: FanTheme { FanTheme(rawValue: themeRaw) ?? .forest }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                let fitted = EditorGeometry.fittedRect(model.image.size, in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(nsImage: model.image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)

                    ForEach(Array(model.rects.enumerated()), id: \.offset) { _, rect in
                        Rectangle()
                            .fill(Color.black)
                            .frame(width: rect.width * fitted.width, height: rect.height * fitted.height)
                            .position(x: fitted.minX + (rect.midX) * fitted.width,
                                      y: fitted.minY + (rect.midY) * fitted.height)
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
                            .frame(width: draft.width * fitted.width, height: draft.height * fitted.height)
                            .position(x: fitted.minX + draft.midX * fitted.width,
                                      y: fitted.minY + draft.midY * fitted.height)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            if model.mode == .redact {
                                let start = dragStart ?? value.startLocation
                                dragStart = start
                                model.draft = EditorGeometry.normalized(from: start, to: value.location, in: fitted)
                            } else {
                                if model.currentStroke.isEmpty {
                                    model.currentStroke.append(EditorGeometry.normalizePoint(value.startLocation, in: fitted))
                                }
                                let point = EditorGeometry.normalizePoint(value.location, in: fitted)
                                if model.currentStroke.last != point { model.currentStroke.append(point) }
                            }
                        }
                        .onEnded { value in
                            if model.mode == .redact {
                                let start = dragStart ?? value.startLocation
                                dragStart = nil
                                let rect = EditorGeometry.normalized(from: start, to: value.location, in: fitted)
                                model.draft = nil
                                if rect.width > 0.01 && rect.height > 0.01 {
                                    model.rects.append(rect)
                                }
                            } else {
                                if model.currentStroke.isEmpty {
                                    model.currentStroke.append(EditorGeometry.normalizePoint(value.startLocation, in: fitted))
                                }
                                let end = EditorGeometry.normalizePoint(value.location, in: fitted)
                                if model.currentStroke.last != end { model.currentStroke.append(end) }
                                if model.currentStroke.count > 1 {
                                    model.strokes.append(model.currentStroke)
                                }
                                model.currentStroke = []
                            }
                        }
                )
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
                Button("取消") { onCancel() }
                    .keyboardShortcut(.escape, modifiers: [])
                Button("保存") { onSave() }
                    .keyboardShortcut(.return, modifiers: [])
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(minWidth: 700, minHeight: 540)
        .tint(Palette.brand)
        .background(Palette.surface)
    }

    private func strokePath(_ points: [CGPoint], in rect: CGRect) -> Path {
        var path = Path()
        for (index, point) in points.enumerated() {
            let pt = CGPoint(x: rect.minX + point.x * rect.width,
                             y: rect.minY + point.y * rect.height)
            if index == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }
}
