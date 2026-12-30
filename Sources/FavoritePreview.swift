import SwiftUI

enum FavoritePreviewMetrics {
    static let side: CGFloat = 300
    static let petalSize = CGSize(width: 80, height: 26)
    static let fontSize: CGFloat = 10.5
    static let badge: CGFloat = 12
    static let gap: CGFloat = 3
    static let padding: CGFloat = 5
}

/// 实际花瓣与预览共用从 12 点顺时针排列的圆周坐标和矩形间距。
enum PetalGeometry {
    static func point(index: Int, count: Int, radius: CGFloat, center: CGPoint) -> CGPoint {
        let angle = -Double.pi / 2 + Double(index) * 2 * .pi / Double(max(count, 1))
        return CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle)))
    }

    static func centers(count: Int, radius: CGFloat, center: CGPoint) -> [CGPoint] {
        (0..<max(0, count)).map { point(index: $0, count: count, radius: radius, center: center) }
    }

    /// 单位圆上任意两点，只需水平或垂直的一个间距足够分开矩形。
    static func minimumRadius(count: Int, width: CGFloat, height: CGFloat) -> CGFloat {
        guard count > 1 else { return 0 }
        let unit = centers(count: count, radius: 1, center: .zero)
        var radius: CGFloat = 40
        for (i, a) in unit.enumerated() {
            for b in unit.dropFirst(i + 1) {
                let dx = abs(a.x - b.x), dy = abs(a.y - b.y)
                let x = dx > 0.0001 ? (width + 8) / dx : .infinity
                let y = dy > 0.0001 ? (height + 8) / dy : .infinity
                radius = max(radius, min(x, y))
            }
        }
        return radius
    }

    /// 把预览限制在正方形内。最小比例沿用 55%，小空间优先维持横向边距。
    static func layout(count: Int, side: CGFloat,
                       basePetal: CGSize = FavoritePreviewMetrics.petalSize) -> (rects: [CGRect], scale: CGFloat) {
        let mid = side / 2
        var scale: CGFloat = 1
        while true {
            let w = basePetal.width * scale, h = basePetal.height * scale
            var radius = minimumRadius(count: count, width: w, height: h)
            if scale == 0.55 { radius = max(20, min(radius, mid - 8 - w / 2)) }
            if scale == 0.55 || radius <= mid - 8 - max(w, h) / 2 {
                let points = centers(count: count, radius: radius, center: CGPoint(x: mid, y: mid))
                return (points.map { CGRect(x: $0.x - w / 2, y: $0.y - h / 2, width: w, height: h) }, scale)
            }
            scale = max(0.55, scale - 0.02)
        }
    }
}

struct FavoritePreviewModel {
    let kind: FileKind
    let favorites: [OutputFormat]

    /// 常用少于该类型全部格式时，末尾追加“更多”
    var includesMore: Bool {
        favorites.count < FormatCatalog.formats(for: kind).count
    }

    var labels: [String] {
        favorites.map(\.name) + (includesMore ? ["更多"] : [])
    }

    var count: Int { favorites.count + (includesMore ? 1 : 0) }
}

/// 只读预览：无手势、无回调，不可能触发转换或文件操作。
struct FavoritePreviewView: View {
    let kind: FileKind
    let formats: [OutputFormat]

    private var model: FavoritePreviewModel { FavoritePreviewModel(kind: kind, favorites: formats) }

    var body: some View {
        let side = FavoritePreviewMetrics.side
        let layout = PetalGeometry.layout(count: model.count, side: side)

        return ZStack {
            Circle()
                .fill(Palette.brand.opacity(0.05))
                .frame(width: side - 14, height: side - 14)
            Circle()
                .strokeBorder(Palette.brand.opacity(0.14), lineWidth: 1)
                .frame(width: side - 14, height: side - 14)

            Text("预览")
                .font(.system(size: Palette.TypeSize.micro, weight: .medium))
                .foregroundStyle(Palette.textSecondary)

            ForEach(Array(layout.rects.enumerated()), id: \.offset) { index, rect in
                petal(index: index, size: rect.size).position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(width: side, height: side)
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("常用花瓣预览")
        .accessibilityIdentifier("favorites.preview")
    }

    private func petal(index: Int, size: CGSize) -> some View {
        let name = index < model.favorites.count ? model.favorites[index].name : "更多"
        let isMore = index >= model.favorites.count
        return HStack(spacing: FavoritePreviewMetrics.gap) {
            Text("\(index + 1)")
                .font(.system(size: Palette.TypeSize.micro, weight: .bold)).monospacedDigit()
                .foregroundStyle(Palette.onAccent)
                .frame(width: FavoritePreviewMetrics.badge, height: FavoritePreviewMetrics.badge)
                .background(Circle().fill(isMore ? Palette.textSecondary : Palette.brand))
            Text(name)
                .font(.system(size: FavoritePreviewMetrics.fontSize, weight: .medium))
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, FavoritePreviewMetrics.padding)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background(
            Capsule().fill(Palette.surface.opacity(0.92))
                .overlay(Capsule().strokeBorder(
                    (isMore ? Palette.textSecondary : Palette.brand).opacity(0.35), lineWidth: 0.8))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(index + 1) 个\(name)")
        .accessibilityIdentifier(isMore ? "favorites.preview.more" : "favorites.preview.petal.\(model.favorites[index].ext)")
    }
}
