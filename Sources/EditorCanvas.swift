import AppKit
import SwiftUI

extension PanelKit {
    @ViewBuilder
    func editorButtons(_ title: LocalizedStringKey, source: URL, separated: Bool = false,
                       write: @escaping () throws -> URL) -> some View {
        Button("取消", action: hide)
            .keyboardShortcut(.escape, modifiers: [])
        if separated { Spacer() }
        Button(title) { Feedback.save(source, dismiss: self.hide, write: write) }
            .keyboardShortcut(.return, modifiers: [])
            .buttonStyle(.borderedProminent)
    }
}

/// 编辑只写副本，原图保留给对比窗口。
@MainActor
class ImageEdit {
    let url: URL
    let image: NSImage

    init(url: URL, image: NSImage) {
        self.url = url
        self.image = image
    }

    func save(_ suffix: String, edit: (CGImage) throws -> CGImage) throws -> URL {
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ConversionError.failed("无法解码图片")
        }
        let result = try edit(bitmap)
        let destination = OutputNaming.path(for: url, suffix: suffix)
        try Engine.writeBitmap(result, to: destination)
        return destination
    }
}

extension View {
    func editorRegion(_ rect: CGRect, in fitted: CGRect) -> some View {
        frame(width: rect.width * fitted.width, height: rect.height * fitted.height)
            .position(x: fitted.minX + rect.midX * fitted.width, y: fitted.minY + rect.midY * fitted.height)
    }
}

/// 图片、选区和手势共享同一个拟合矩形。拖动的起点由 DragGesture 保持。
struct EditorCanvas<Overlay: View>: View {
    let image: NSImage
    let minimumDistance: CGFloat
    let drag: (_ from: CGPoint, _ to: CGPoint, _ fitted: CGRect, _ ended: Bool) -> Void
    @ViewBuilder let overlay: (CGRect, CGSize) -> Overlay

    var body: some View {
        GeometryReader { geo in
            let fitted = EditorGeometry.fittedRect(image.size, in: geo.size)
            ZStack(alignment: .topLeading) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: fitted.midX, y: fitted.midY)
                overlay(fitted, geo.size)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: minimumDistance)
                .onChanged { drag($0.startLocation, $0.location, fitted, false) }
                .onEnded { drag($0.startLocation, $0.location, fitted, true) })
        }
    }
}

/// 裁剪与涂黑共用的画布坐标变换。
enum EditorGeometry {
    static func fittedRect(_ imageSize: CGSize, in size: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(size.width / imageSize.width, size.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                      width: width, height: height)
    }

    static func normalizePoint(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return .zero }
        return CGPoint(x: max(0, min(1, (point.x - rect.minX) / rect.width)),
                       y: max(0, min(1, (point.y - rect.minY) / rect.height)))
    }

    static func normalized(from start: CGPoint, to end: CGPoint, in rect: CGRect,
                           minimum: CGFloat = 0, fallback: CGRect = .zero) -> CGRect {
        guard rect.width > 0, rect.height > 0 else { return fallback }
        let a = normalizePoint(start, in: rect)
        let b = normalizePoint(end, in: rect)
        let w = max(minimum, abs(a.x - b.x))
        let h = max(minimum, abs(a.y - b.y))
        return CGRect(x: min(a.x, b.x, 1 - w), y: min(a.y, b.y, 1 - h), width: w, height: h)
    }
}
