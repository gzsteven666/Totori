import AppKit
import SwiftUI

@MainActor
final class CropModel: ImageEdit, ObservableObject {
    /// 归一化选择框（0-1，原点左上）
    @Published var selection = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

    var pixelSize: CGSize {
        guard let rep = image.representations.first else { return image.size }
        return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    var cropPixels: CGSize {
        CGSize(width: (pixelSize.width * selection.width).rounded(),
               height: (pixelSize.height * selection.height).rounded())
    }

    struct Aspect {
        let title: String
        let ratio: CGFloat?

        static let allCases = [
            Aspect(title: "自由", ratio: nil), Aspect(title: "1:1", ratio: 1),
            Aspect(title: "4:3", ratio: 4 / 3), Aspect(title: "16:9", ratio: 16 / 9),
            Aspect(title: "9:16", ratio: 9 / 16),
        ]
    }

    /// 按比例把选区收成居中矩形
    func applyAspect(_ aspect: Aspect) {
        guard let ratio = aspect.ratio else { return }
        let imageRatio = pixelSize.width / max(pixelSize.height, 1)
        let width = min(0.8, 0.8 * ratio / imageRatio)
        let height = min(0.8, 0.8 * imageRatio / ratio)
        selection = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
    }

    /// 直接指定输出像素尺寸，保持选区中心不动
    func applyPixelSize(width: CGFloat, height: CGFloat) {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return }
        let w = min(1, max(0.02, width / pixelSize.width))
        let h = min(1, max(0.02, height / pixelSize.height))
        let cx = selection.midX, cy = selection.midY
        selection = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func performCrop() throws -> URL {
        try save("-裁剪") { cgImage in
            let width = CGFloat(cgImage.width)
            let height = CGFloat(cgImage.height)
            let rect = CGRect(
                x: (selection.minX * width).rounded(),
                y: (selection.minY * height).rounded(),
                width: max(1, (selection.width * width).rounded()),
                height: max(1, (selection.height * height).rounded())
            )
            guard let cropped = cgImage.cropping(to: rect) else {
                throw ConversionError.failed("裁剪失败")
            }
            return cropped
        }
    }
}

@MainActor
struct CropEditor: View {
    private static let panel = PanelKit()
    @ObservedObject var model: CropModel
    @AppStorage("totori.theme") private var themeRaw = FanTheme.forest.rawValue

    static func present(url: URL) {
        guard let image = NSImage(contentsOf: url) else {
            return Feedback.alert("读不到这张图片：\(url.lastPathComponent)")
        }
        let model = CropModel(url: url, image: image)
        panel.showWindow("裁剪", size: NSSize(width: 720, height: 560), content: Self(model: model))
    }

    var body: some View {
        VStack(spacing: 12) {
            Text(model.url.lastPathComponent)
                .font(.system(size: Palette.TypeSize.label, weight: .medium))
                .foregroundStyle(.secondary)

            EditorCanvas(image: model.image, minimumDistance: 2, drag: { start, end, fitted, ended in
                if !ended {
                    model.selection = EditorGeometry.normalized(from: start, to: end, in: fitted,
                                                                 minimum: 0.02, fallback: model.selection)
                }
            }) { fitted, size in
                Rectangle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: size.width, height: size.height)
                    .mask(
                        ZStack {
                            Rectangle().fill(.white)
                            Rectangle().fill(.black)
                                .editorRegion(model.selection, in: fitted)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                    )
                    .allowsHitTesting(false)

                Rectangle()
                    .strokeBorder(Palette.brand, lineWidth: 1.5)
                    .editorRegion(model.selection, in: fitted)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 8) {
                ForEach(CropModel.Aspect.allCases, id: \.title) { aspect in
                    Button(aspect.title) { model.applyAspect(aspect) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Spacer()
                dimension("宽", \.width)
                dimension("高", \.height)
            }

            HStack(spacing: 10) {
                Text("选区 \(Int(model.cropPixels.width)) × \(Int(model.cropPixels.height)) px")
                    .font(.system(size: Palette.TypeSize.caption))
                    .foregroundStyle(.secondary)
                Spacer()
                Self.panel.editorButtons("裁剪", source: model.url, write: model.performCrop)
            }
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 500)
        .tint(Palette.brand)
        .background(Palette.surface)
    }

    @ViewBuilder
    private func dimension(_ label: String, _ key: WritableKeyPath<CGSize, CGFloat>) -> some View {
        Text(label).font(.system(size: Palette.TypeSize.micro)).foregroundStyle(.secondary)
        TextField("", value: Binding(
            get: { Int(model.cropPixels[keyPath: key]) },
            set: { value in
                var size = model.cropPixels
                size[keyPath: key] = CGFloat(value)
                model.applyPixelSize(width: size.width, height: size.height)
            }
        ), format: .number)
        .frame(width: 64)
        .textFieldStyle(.roundedBorder)
    }
}
