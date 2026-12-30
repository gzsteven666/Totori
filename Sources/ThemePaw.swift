import SwiftUI

struct DropArtwork: View {
    let theme: FanTheme
    var active: Bool

    var body: some View {
        let pressed = active && !Palette.reduceMotion
        ZStack {
            if theme.isBeach {
                ZStack {
                    ForEach(0..<3) { index in
                        let radius = 51.0 + Double(index) * 27
                        TarBlobShape(seed: 31 + UInt64(index), body: 1, outlineOnly: true)
                            .stroke(AngularGradient(colors: [.clear, .white.opacity(0.32), .clear,
                                Color(nsColor: NSColor(hex: 0xC6AE88)).opacity(0.7), .clear, .white.opacity(0.21), .clear],
                                center: .center, angle: .degrees(26 * Double(index))), lineWidth: 0.8)
                            .frame(width: radius * 1.6, height: radius * 0.72)
                            .scaleEffect(pressed ? 1.32 : 0.94)
                            .opacity(active ? 0.65 : 0)
                            .offset(y: 20)
                            .animation(Palette.reduceMotion ? nil :
                                .easeOut(duration: active ? 0.45 : 0.16).delay(active ? 0.055 * Double(index) : 0), value: active)
                    }
                }.frame(width: 132, height: 118)
                BTHandprint()
                    .frame(width: 68, height: 138)
                    .offset(x: -4, y: -4)
                    .scaleEffect(pressed ? 0.95 : 1)
            } else {
                card(0.151)
                    .rotationEffect(.degrees(pressed ? -3 : -9))
                    .offset(x: -9, y: -3)
                    .shadow(color: theme.ink.opacity(0.20), radius: 10, y: 7)
                ThemePaw(theme: theme, grasped: active)
                    .frame(width: 67, height: 67)
                    .rotationEffect(.degrees(pressed ? -18 : -28))
                    .shadow(color: .black.opacity(0.22), radius: pressed ? 1 : 3, y: 2)
                    .offset(x: pressed ? 19 : 24, y: pressed ? 11 : 21)
            }
        }
        .frame(width: 132, height: 118)
        .animation(Palette.reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88), value: active)
    }

    private func card(_ s: CGFloat) -> some View {
        let w = 430 * s, h = 540 * s, fold = 108 * s
        let converted = Palette.brandTone.light(theme)
        let outline = CardLayer.paper(fold: fold, radius: 40 * s)
        return ZStack(alignment: .topLeading) {
            outline.fill(.white)
            // 下半已经转换成主题色，上缘是一道波浪：表示“正在变”
            CardLayer.converted
                .fill(LinearGradient(colors: [Palette.glassBottomTone.light(theme), converted, converted],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .clipShape(outline)
            // 上半是原内容：几行文字
            VStack(alignment: .leading, spacing: 34 * s) {
                ForEach([0.62, 0.78, 0.55], id: \.self) { fraction in
                    Capsule().fill(Color.black.opacity(0.16))
                        .frame(width: (w - 120 * s) * fraction, height: 26 * s)
                }
            }
            .padding(.leading, 60 * s).padding(.top, 92 * s)
            // 折角
            CardLayer.corner(fold)
                .fill(LinearGradient(colors: [Color.black.opacity(0.10), Color.black.opacity(0.22)],
                                     startPoint: .topTrailing, endPoint: .bottomLeading))
                .frame(width: w, height: h)
        }
        .frame(width: w, height: h)
        .compositingGroup()
        .shadow(color: .black.opacity(0.25), radius: 16 * s, y: 10 * s)
    }
}

/// 文件卡片的三层都在同一矩形内绘制。
private enum CardLayer: Shape {
    case paper(fold: CGFloat, radius: CGFloat)
    case corner(CGFloat)
    case converted

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch self {
        case .paper(let fold, let radius):
            path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
            path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        case .corner(let size):
            path.move(to: CGPoint(x: rect.maxX - size, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - size, y: rect.minY + size))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + size))
        case .converted:
            let y = rect.minY + rect.height * 0.5
            let amplitude = rect.height * 0.04
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addCurve(to: CGPoint(x: rect.maxX, y: y),
                          control1: CGPoint(x: rect.minX + rect.width * 0.33, y: y - amplitude * 2),
                          control2: CGPoint(x: rect.minX + rect.width * 0.66, y: y + amplitude * 2))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }
}

private extension FanTheme {
    var ink: Color { Palette.brandTone.light(self) }
}

struct ThemePaw: View {
    let theme: FanTheme
    var grasped = false

    var body: some View {
        if let open = PawAssets.open, let close = PawAssets.grasp {
            let pose = ZStack {
                Image(nsImage: open).resizable().interpolation(.high).opacity(grasped ? 0 : 1)
                Image(nsImage: close).resizable().interpolation(.high).opacity(grasped ? 1 : 0).blendMode(.plusLighter)
            }
            .compositingGroup()
            pose
                .aspectRatio(1, contentMode: .fit)
                .saturation(0.7)
                .overlay {
                    LinearGradient(colors: [.white, coat, coat.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .blendMode(.multiply)
                }
                .mask(pose)
                .compositingGroup()
                .contrast(1.35)
                .animation(Palette.reduceMotion ? nil : .easeOut(duration: 0.08), value: grasped)
        } else {
            Image(systemName: "tray.and.arrow.down").resizable().scaledToFit().foregroundStyle(theme.ink)
        }
    }

    private var coat: Color {
        let pigment: UInt32 = switch theme {
        case .forest: 0xB4A897
        case .haze: 0xE3EFF7
        case .aqua: 0x80899B
        case .mint: 0x9EB5AE
        case .beach: 0xC2A066
        }
        return Color(nsColor: NSColor(hex: pigment))
    }
}
