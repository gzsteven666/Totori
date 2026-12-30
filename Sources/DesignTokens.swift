import AppKit
import SwiftUI

extension FanTheme {
    /// 当前主题。直接读用户偏好：Palette 的动态颜色每次解析时都会取最新值。
    static var current: FanTheme {
        FanTheme(rawValue: UserDefaults.standard.string(forKey: "totori.theme") ?? "") ?? .forest
    }
}

/// 按用途定义一次颜色。浅深两套跟随外观，冥滩固定为深色。
struct ThemeColor {
    typealias Pair = (light: UInt32, dark: UInt32)
    let forest, haze, aqua, mint: Pair
    let beach: UInt32

    private func pair(_ theme: FanTheme) -> Pair {
        switch theme {
        case .forest: return forest
        case .haze: return haze
        case .aqua: return aqua
        case .mint: return mint
        case .beach: return (beach, beach)
        }
    }

    /// 图标和主题预览需要指定主题的浅色值，即使系统正在用深色外观。
    func light(_ theme: FanTheme) -> Color { Color(nsColor: NSColor(hex: pair(theme).light)) }
    var adaptive: Color { Palette.dynamic { pair(.current) } }
}

enum Palette {
    fileprivate static func dynamic(_ resolve: @escaping () -> ThemeColor.Pair) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let color = resolve()
            return NSColor(hex: isDark ? color.dark : color.light)
        })
    }

    static let canvas = ThemeColor(
        forest: (0xF0F5EC, 0x142019), haze: (0xF0F5F9, 0x131C24),
        aqua: (0xEFF3FA, 0x121A28), mint: (0xEEF7F3, 0x12211C), beach: 0x0D0E10).adaptive
    static let surface = ThemeColor(
        forest: (0xFBFCF8, 0x213126), haze: (0xFAFCFD, 0x1E2B36),
        aqua: (0xFAFBFE, 0x1C2638), mint: (0xF9FDFB, 0x1C3029), beach: 0x15171A).adaptive
    static let surfaceSecondary = ThemeColor(
        forest: (0xE7EFDF, 0x2B4030), haze: (0xE4EDF4, 0x293A48),
        aqua: (0xE2EAF6, 0x283650), mint: (0xDDEFE7, 0x27443A), beach: 0x1D2024).adaptive
    static let textPrimary = ThemeColor(
        forest: (0x283B2B, 0xEEF7E8), haze: (0x1F3445, 0xE9F3FA),
        aqua: (0x1B2A45, 0xE8EFFB), mint: (0x17372D, 0xE6F7F0), beach: 0xECE9E2).adaptive
    static let textSecondary = ThemeColor(
        forest: (0x5C735A, 0xB8CDAE), haze: (0x566F82, 0xB3C8D8),
        aqua: (0x52668A, 0xB1C4E6), mint: (0x4F7367, 0xAFD3C5), beach: 0xA19E96).adaptive
    static let line = ThemeColor(
        forest: (0xC7D7BF, 0x456144), haze: (0xC3D3E0, 0x3F5A70),
        aqua: (0xC2CFE6, 0x3C5280), mint: (0xBCD9CD, 0x3A6455), beach: 0x34383E).adaptive
    static let brandTone = ThemeColor(
        forest: (0x376D47, 0xAFD795), haze: (0x2F6F94, 0x9FD3F0),
        aqua: (0x1F5FBF, 0x8CBBFF), mint: (0x0D7A5A, 0x7FE3BE), beach: 0xC2A066)
    static let brand = brandTone.adaptive
    static let brandHover = ThemeColor(
        forest: (0x2D5A3A, 0xC7E8B0), haze: (0x255A78, 0xBFE3F7),
        aqua: (0x174C9A, 0xB3D2FF), mint: (0x0A6148, 0xA6EFD2), beach: 0xD8BE8C).adaptive
    static let brandSoft = ThemeColor(
        forest: (0xDFEFD4, 0x304D31), haze: (0xDCEEF8, 0x27465E),
        aqua: (0xDAE6FA, 0x233B63), mint: (0xD4F2E5, 0x1F4D3E), beach: 0x29251C).adaptive
    static let focus = ThemeColor(
        forest: (0x346C43, 0xCCE9B6), haze: (0x2F6F94, 0xBFE3F7),
        aqua: (0x1F5FBF, 0xB3D2FF), mint: (0x0D7A5A, 0xA6EFD2), beach: 0xD8BE8C).adaptive
    /// 浅深外观下都与强调色保持对比。
    static let onAccent = ThemeColor(
        forest: (0xFFFFFF, 0x152C1D), haze: (0xFFFFFF, 0x0F2A3D),
        aqua: (0xFFFFFF, 0x0E2447), mint: (0xFFFFFF, 0x0B2A20), beach: 0x111214).adaptive
    static let glassTopTone = ThemeColor(
        forest: (0xE5F3D8, 0x2F4A33), haze: (0xE1F1FA, 0x2B4558),
        aqua: (0xDCEBFF, 0x2A4268), mint: (0xD3F5E5, 0x285243), beach: 0x2A2C30)
    static let glassTop = glassTopTone.adaptive
    static let glassBottomTone = ThemeColor(
        forest: (0xB4D69D, 0x1C2E20), haze: (0xA9CDE3, 0x1B2D3B),
        aqua: (0xA3C4F2, 0x192640), mint: (0x9ADBBF, 0x173629), beach: 0x101113)
    static let glassBottom = glassBottomTone.adaptive

    /// 语义色不随主题变：成功、危险在任何主题下含义一致
    static let success           = dynamic { (0x2D6A4F, 0x8CCBA3) }
    static let danger            = dynamic { (0xB53832, 0xFFAAA2) }
    /// 部分成功、需要留意但不是失败的提示（如有文件没能导入）
    static let warning           = dynamic { (0x8A5A00, 0xF2C66D) }

    // MARK: 尺度

    enum Radius {
        static let control: CGFloat = 8
        static let card: CGFloat = 12
        static let window: CGFloat = 16
        static let popover: CGFloat = 14
        /// 按钮、预览缩略图、小块内容
        static let small: CGFloat = 7
        /// 列表行、较大的控件
        static let row: CGFloat = 10
        /// 空态拖放区这类大面板
        static let panel: CGFloat = 18
    }

    /// 字号只用这几档；最小 10pt，再小的文字在 Retina 屏上也很难读。
    enum TypeSize {
        static let title: CGFloat = 20
        static let body: CGFloat = 13
        static let label: CGFloat = 12
        static let caption: CGFloat = 11
        static let micro: CGFloat = 10
    }

    // MARK: 辅助功能

    /// 系统「降低透明度」打开时，材质退化为实色，保证可读性
    static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

/// 浮层通用底板：优先系统材质，降低透明度时退回实色
struct GlassSurface: View {
    var cornerRadius: CGFloat = Palette.Radius.popover
    var tintOpacity: Double = 0.14
    var strokeOpacity: Double = 0.55

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let opaque = Palette.reduceTransparency
        shape.fill(opaque ? AnyShapeStyle(Palette.surface) : AnyShapeStyle(.ultraThinMaterial))
            .overlay(shape.fill(Palette.brand.opacity(opaque ? 0 : tintOpacity)))
            .overlay(shape.strokeBorder(Color.white.opacity(strokeOpacity), lineWidth: 0.8))
    }
}

/// 两个姿态共用同一套毛发明暗，色泽由主题决定。
enum PawAssets {
    static let open: NSImage? = load("totori-paw-open")
    static let grasp: NSImage? = load("totori-paw-grasp")

    private static func load(_ name: String) -> NSImage? {
        guard let image = NSImage(named: name) else { return nil }
        image.isTemplate = false
        return image
    }
}

/// 与主窗口共用实际拖入图案，鼠标停留时显示接住文件的姿态。
struct ThemeSwatch: View {
    @AppStorage("totori.theme") private var theme: FanTheme = .forest
    @State private var holding = false

    var body: some View {
        VStack(spacing: 18) {
            DropArtwork(theme: theme, active: holding)
            Text(theme.title).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
            Text(holding ? "接收文件时的外观" : "将指针移入，预览接收文件的动作")
                .supportingText()
        }
        .frame(maxWidth: .infinity).frame(height: 276)
        .background(Palette.canvas, in: RoundedRectangle(cornerRadius: Palette.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Palette.Radius.panel)
            .strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
        .contentShape(Rectangle())
        .onHover { holding = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前主题，\(theme.title)")
    }
}

extension View {
    /// 说明、错误和元数据默认使用辅助文字的字号与色彩。
    func supportingText(size: CGFloat = Palette.TypeSize.caption, color: Color = Palette.textSecondary) -> some View {
        font(.system(size: size)).foregroundStyle(color)
    }

    func glassSurface(cornerRadius: CGFloat = Palette.Radius.popover,
                      tintOpacity: Double = 0.14,
                      strokeOpacity: Double = 0.55) -> some View {
        background(GlassSurface(cornerRadius: cornerRadius, tintOpacity: tintOpacity, strokeOpacity: strokeOpacity))
    }
}


/// 主题改变时让整棵视图树重建，Palette 里的动态颜色才会重新解析。
/// 需要跨主题保留的选择由窗口模型持有。
struct FollowsTheme: ViewModifier {
    @AppStorage("totori.theme") private var themeRaw: String = FanTheme.forest.rawValue

    func body(content: Content) -> some View {
        content.id(themeRaw)
    }
}

extension View {
    func followsTheme() -> some View { modifier(FollowsTheme()) }
}


/// 主题切换时的全局处理：运行时图标换成对应配色；冥滩主题固定用深色外观：它的色板只有深色一套，浅色外观下系统控件（下拉框、复选框）会是白底，和焦油黑界面不搭。
/// 其他主题恢复跟随系统。
@MainActor
enum ThemeAppearance {
    private static var observer: NSObjectProtocol?
    private static var lastTheme: FanTheme?

    static func start() {
        apply()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { apply() }
        }
    }

    static func apply() {
        if lastTheme != FanTheme.current {
            lastTheme = FanTheme.current
            ThemedAppIcon.apply(FanTheme.current)
        }
        let wanted: NSAppearance? = FanTheme.current.isBeach ? NSAppearance(named: .darkAqua) : nil
        guard NSApp.appearance?.name != wanted?.name else { return }
        NSApp.appearance = wanted
    }
}
