import SwiftUI

/// 图标包和窗口共用折面 F。色相旋转主要作用于折角处的彩色反光。
struct AppIconArt: View {
    let theme: FanTheme
    var artwork: NSImage? = Self.bundled
    private static let bundled = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap(NSImage.init(contentsOf:))

    private var tintAngle: Double {
        switch theme {
        case .forest: 0
        case .haze: 27
        case .aqua: 57
        case .mint: -27
        case .beach: -132
        }
    }

    var body: some View {
        if let artwork {
            Image(nsImage: artwork).resizable().interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .hueRotation(.degrees(tintAngle))
                .drawingGroup() // 让 AppKit 的窗口快照也保留主题色。
        } else {
            Image(systemName: "f.square.fill").resizable().scaledToFit()
        }
    }
}

/// 运行时图标跟随主题：系统弹窗、关于窗口里显示的 App 图标。
/// 森林绿就是 App 包里的图标，交还给系统；其他主题渲染一张对应配色的图。
/// （Forma 是菜单栏 App，不在程序坞里；访达里的图标来自 App 包，不随主题变。）
@MainActor
enum ThemedAppIcon {
    private static var cache: [FanTheme: NSImage] = [:]

    static func apply(_ theme: FanTheme) {
        guard theme != .forest else {
            NSApp.applicationIconImage = nil
            return
        }
        if let cached = cache[theme] {
            NSApp.applicationIconImage = cached
            return
        }
        let renderer = ImageRenderer(content: AppIconArt(theme: theme).frame(width: 512, height: 512))
        renderer.scale = 2
        guard let image = renderer.nsImage else { return }
        cache[theme] = image
        NSApp.applicationIconImage = image
    }
}
