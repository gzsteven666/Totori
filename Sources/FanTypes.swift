import SwiftUI

// MARK: - 外观

enum FanTheme: String, CaseIterable, Identifiable {
    case forest // 森林凝胶 · 嫩叶绿（当前默认）
    case haze   // 晨雾蓝 · 30% 天蓝 + 70% 透明
    case aqua   // 玻璃蓝
    case mint   // 玻璃绿
    case beach  // 冥滩 · 焦油黑 + 开罗尔金，固定深色，带 BT 手印

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forest: return "森林绿"
        case .haze: return "晨雾蓝"
        case .aqua: return "玻璃蓝"
        case .mint: return "玻璃绿"
        case .beach: return "冥滩"
        }
    }

    var tint: Color {
        switch self {
        case .forest: return Palette.brand
        case .haze: return Color(red: 0.38, green: 0.74, blue: 0.95)
        case .aqua: return Color(red: 0.24, green: 0.60, blue: 1.00)
        case .mint: return Color(red: 0.16, green: 0.86, blue: 0.62)
        case .beach: return Palette.brand
        }
    }

    /// 玻璃体渐变（品牌玻璃材质），与用于文字/选中的 tint 分开
    var glassTop: Color {
        switch self {
        case .forest: return Palette.glassTop
        case .haze: return Color(red: 0.85, green: 0.96, blue: 1.00)
        case .aqua: return Color(red: 0.55, green: 0.86, blue: 1.00)
        case .mint: return Color(red: 0.58, green: 0.98, blue: 0.72)
        case .beach: return Palette.glassTop
        }
    }

    var glassBottom: Color {
        switch self {
        case .forest: return Palette.glassBottom
        case .haze: return Color(red: 0.56, green: 0.80, blue: 0.88)
        case .aqua: return Color(red: 0.24, green: 0.60, blue: 1.00)
        case .mint: return Color(red: 0.16, green: 0.86, blue: 0.62)
        case .beach: return Palette.glassBottom
        }
    }

    /// 浅色玻璃上用的文字色
    var ink: Color {
        switch self {
        case .forest: return Palette.textPrimary
        case .haze: return Color(red: 0.06, green: 0.26, blue: 0.40)
        case .aqua: return Color(red: 0.05, green: 0.18, blue: 0.34)
        case .mint: return Color(red: 0.04, green: 0.26, blue: 0.20)
        case .beach: return Palette.textPrimary
        }
    }

    /// 选中花瓣的实心填充（强调色到悬停色）与其上的前景，所有主题共用，和主窗口按钮同一套取色。
    var hotTop: Color { Palette.brand }
    var hotBottom: Color { Palette.brandHover }
    var hotInk: Color { Palette.onAccent }

    /// 冥滩主题固定深色外观，并显示 BT 手印
    var isBeach: Bool { self == .beach }
}

// MARK: - 三种滚轮

enum FanMode: String, CaseIterable, Identifiable {
    case convert, tools, actions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .convert: return "转换格式"
        case .tools:   return "文件工具"
        case .actions: return "文件动作"
        }
    }

    var keyHint: String {
        KeyMap.effectiveKey(for: self)?.symbol ?? "—"
    }
}

/// 同一个工具或动作的标题、说明和图标由一个分支定义。
fileprivate typealias FanLabel = (title: String, hint: String, symbol: String)

enum ToolKind: String, CaseIterable, Identifiable {
    case cropImage, redactImage, compressImage, rotateRight, resizeSmall, stripMetadata, toPDF, mergePDF, splitPDF, zipArchive, qrText, trimMedia

    var id: String { rawValue }

    fileprivate var label: FanLabel {
        switch self {
        case .cropImage: return ("裁剪", "拖框选取", "crop")
        case .redactImage: return ("标注", "涂黑 / 画笔", "rectangle.fill")
        case .compressImage: return ("压缩图片", "画质换体积", "arrow.down.right.and.arrow.up.left")
        case .rotateRight: return ("右转 90°", "顺时针", "rotate.right")
        case .stripMetadata: return ("去元数据", "抹掉 EXIF", "eye.slash")
        case .mergePDF: return ("合并 PDF", "多份并一份", "doc.on.doc.fill")
        case .splitPDF: return ("拆分 PDF", "一页一个", "scissors")
        case .toPDF: return ("转成 PDF", "单页 PDF", "doc.richtext")
        case .zipArchive: return ("打包 ZIP", "压缩包", "archivebox")
        case .qrText: return ("识别二维码", "读内容并复制", "qrcode.viewfinder")
        case .trimMedia: return ("修剪", "选区间截取", "scissors")
        case .resizeSmall: return ("缩到一半", "边长 50%", "arrow.down.left.and.arrow.up.right")
        }
    }
    var title: String { label.title }

    /// 花瓣允许先选单个 PDF，菜单要求至少两个，执行时始终检查数量。
    func supports(kind: FileKind, firstExtension: String, canMerge: @autoclosure () -> Bool) -> Bool {
        switch self {
        case .cropImage, .redactImage, .compressImage, .rotateRight, .resizeSmall, .stripMetadata, .qrText:
            return kind == .image
        case .trimMedia: return kind == .media
        case .toPDF: return kind == .image || kind == .document
        case .splitPDF: return firstExtension == "pdf"
        case .mergePDF: return canMerge()
        case .zipArchive: return true
        }
    }
}

enum ActionKind: String, CaseIterable, Identifiable {
    case airDrop, copy, move, copyPath, terminal, reveal

    var id: String { rawValue }

    fileprivate var label: FanLabel {
        switch self {
        case .airDrop: return ("隔空投送", "发到附近设备", "antenna.radiowaves.left.and.right")
        case .copy: return ("拷贝", "到剪贴板", "doc.on.doc")
        case .move: return ("移动", "到下载文件夹", "folder")
        case .copyPath: return ("拷贝路径", "POSIX 路径", "link")
        case .terminal: return ("终端", "打开所在目录", "terminal")
        case .reveal: return ("在访达", "显示位置", "magnifyingglass")
        }
    }
}

/// 滚轮上的一项
enum FanItem: Identifiable, Hashable {
    case format(OutputFormat)
    case tool(ToolKind)
    case action(ActionKind)
    case moreFormats(FileKind)

    var id: String {
        switch self {
        case .format(let f): return "f.\(f.id)"
        case .tool(let t):   return "t.\(t.id)"
        case .action(let a): return "a.\(a.id)"
        case .moreFormats(let kind): return "more.\(kind.rawValue)"
        }
    }

    static func symbol(for format: OutputFormat) -> String {
        switch format.ext {
        case "mp4", "mov", "mkv", "webm", "avi", "wmv", "m4v":
            return "film"
        case "gif":
            return "rectangle.stack.badge.play"
        case "mp3", "m4a", "wav", "flac", "aiff", "ogg", "opus", "wma":
            return "music.note"
        case "png", "jpg", "heic", "tiff", "webp":
            return "photo"
        case "pdf":
            return "doc.richtext"
        case "html":
            return "globe"
        case "txt", "rtf", "docx", "odt":
            return "doc.text"
        case "zip":
            return "archivebox"
        default:
            return "arrow.triangle.2.circlepath"
        }
    }

    private var label: FanLabel {
        switch self {
        case .format(let f): return (f.name, f.hint, Self.symbol(for: f))
        case .tool(let t): return t.label
        case .action(let a): return a.label
        case .moreFormats: return ("更多", "松手后选择其他格式", "ellipsis.circle")
        }
    }

    var title: String { label.title }
    var hint: String { label.hint }
    var symbol: String { label.symbol }
}
