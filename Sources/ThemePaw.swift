import SwiftUI

struct DropArtwork: View {
    let theme: FanTheme
    var active: Bool

    var body: some View {
        let pressed = active && !Palette.reduceMotion
        ZStack {
            if theme.isBeach {
                ZStack {
                    RadialGradient(colors: [Color(nsColor: NSColor(hex: 0x586C75)), .clear],
                                   center: .center, startRadius: 9, endRadius: 93.5)
                        .frame(width: 210, height: 192)
                    ForEach(0..<3) { index in
                        let radius = 51.0 + Double(index) * 27
                        TarBlobShape(seed: 31 + UInt64(index), body: 1, outlineOnly: true)
                            .stroke(AngularGradient(colors: [.clear, .white.opacity(0.32), .clear,
                                Color(nsColor: NSColor(hex: 0xC6AE88)).opacity(0.7), .clear, .white.opacity(0.21), .clear],
                                center: .center, angle: .degrees(26 * Double(index))), lineWidth: 0.8)
                            .frame(width: radius * 1.6, height: radius * 0.72)
                            .scaleEffect(pressed ? 1.32 : 0.94)
                            .opacity(pressed ? 0.52 : 0.83)
                            .offset(y: 20)
                            .animation(Palette.reduceMotion ? nil :
                                .easeOut(duration: active ? 0.45 : 0.16).delay(active ? 0.055 * Double(index) : 0), value: active)
                    }
                }.frame(width: 132, height: 118)
                BTHandprint(seed: 23, gravity: .degrees(-14))
                    .frame(width: 80, height: 121)
                    .rotationEffect(.degrees(-14))
                    .offset(y: -3)
                    .shadow(color: theme.ink.opacity(active ? 0.56 : 0), radius: 4)
                    .scaleEffect(pressed ? 0.95 : 1)
            } else {
                AppIconArt(theme: theme).card(0.151)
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
}

private extension FanTheme {
    var ink: Color { Color(nsColor: NSColor(hex: colors.brand.light)) }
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
