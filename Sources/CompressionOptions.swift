import AppKit
import SwiftUI

/// 压缩档位。原版的三条文案：
///  "Much smaller files with more visible quality loss."
///  "Smaller files with less quality loss."
///  "Better visual quality with moderate file-size savings."
enum CompressionPreset: String, CaseIterable, Identifiable {
    case smaller, balanced, quality

    var id: String { rawValue }

    private var label: (title: String, detail: String, symbol: String) {
        switch self {
        case .smaller: return ("最小体积", "更偏向减小体积，结果以实际编码为准", "arrow.down.right.and.arrow.up.left")
        case .balanced: return ("均衡", "兼顾画质与体积", "equal.circle")
        case .quality: return ("最好画质", "优先保留画质，可能没有体积收益", "sparkles")
        }
    }

    var title: String { label.title }
    var detail: String { label.detail }
    var symbol: String { label.symbol }

    fileprivate var encoding: (jpeg: Double, maxSide: CGFloat?, crf: Int, bitrate: String) {
        switch self {
        case .smaller: return (0.50, 1600, 30, "2M")
        case .balanced: return (0.76, 2560, 25, "4M")
        case .quality: return (0.90, nil, 19, "8M")
        }
    }
}

struct CompressionOptions {
    let preset: CompressionPreset?
    var maxSide: CGFloat?
    var spreadsheetPDFLayout: SpreadsheetPDFLayout = .original
    var jpegQuality: Double { preset?.encoding.jpeg ?? 0.92 }
    var videoCRF: Int { preset?.encoding.crf ?? 22 }
    var videoBitrate: String? { preset?.encoding.bitrate }

    static let none = CompressionOptions(preset: nil)

    /// 普通转换只选质量，只有压缩工具自动限制图片长边。
    static func fromDefaults(overriding preset: CompressionPreset? = nil) -> CompressionOptions {
        let selected = preset ?? CompressionPreset(rawValue: UserDefaults.standard.string(forKey: "totori.convertQuality") ?? "")
        return CompressionOptions(preset: selected)
    }

    static func make(_ preset: CompressionPreset) -> CompressionOptions {
        CompressionOptions(preset: preset, maxSide: preset.encoding.maxSide)
    }
}

// MARK: - 选项面板

@MainActor
enum CompressionPanel {
    private static let panel = PanelKit()

    static func present(urls: [URL]) {
        guard let first = urls.first else { return }
        guard let format = FormatCatalog.compressionFormat(for: first) else {
            return Feedback.alert("这种格式不支持压缩")
        }
        let content = CompressionPanelView(format: format, onStart: { preset in
            panel.hide()
            ConversionRunner.shared.run(urls: urls, plan: .init(format: format, options: .make(preset), compress: true))
        }, onCancel: panel.hide)
        panel.show("压缩 \(urls.count) 个文件", width: 420, height: 400, content: content)
    }
}

extension CompressionPreset {
    /// 只描述「当前实现里哪些参数真的生效」，不给没有测量依据的体积预估。
    /// 分支依据 Engine.convertImage / convertMedia 的实际实现：
    ///  - JPEG/HEIC/WebP/PNG/TIFF 会走 downscaled(maxSide:)，smaller=1600 / balanced=2560 / quality=不限；PNG/TIFF 另不使用质量参数
    ///  - AVIF/JP2 走 sips 的 quality，不改尺寸
    ///  - WebP 走 cwebp（质量参数；尺寸上限随档位）
    ///  - BMP/GIF 无质量参数
    ///  - MP4/MOV 用档位码率，MKV 用 CRF，其余容器固定参数
    func guidance(for format: OutputFormat) -> String {
        let ext = format.ext.lowercased()
        let options = CompressionOptions.make(self)
        let quality = Int(options.jpegQuality * 100)
        let side = options.maxSide.map { "长边最多 \(Int($0)) px" } ?? "保持原尺寸"

        switch format.kind {
        case .image:
            switch ext {
            case "jpg", "jpeg", "heic", "webp":
                return "按所选画质重新编码：质量 \(quality)、\(side)。\n实际体积取决于画面内容，完成后显示节省量。"
            case "png":
                return "保持 PNG 格式，\(side)。PNG 不使用有损画质参数；缩小尺寸会减少像素。\n实际体积取决于内容，完成后显示节省量。"
            case "tiff", "tif":
                return "保持 TIFF 格式，\(side)。\n实际体积取决于像素与编码结果，完成后显示节省量。"
            case "avif", "jp2":
                return "按所选画质重新编码：质量 \(quality)，不改尺寸。\n实际体积取决于画面内容，完成后显示节省量。"
            case "bmp":
                return "BMP 是未压缩位图，不使用画质参数，体积基本由尺寸决定；\n想变小请改转 JPEG / WebP / PNG。"
            case "gif":
                return "GIF 使用 256 色调色板，不使用画质参数；\n想变小请改转 WebP。"
            default:
                return "该格式不使用画质参数；体积取决于内容。"
            }
        case .media:
            switch ext {
            case "mp4", "mov":
                return "按所选画质重新编码：视频码率 \(encoding.bitrate)，音频重新编码。\n实际体积取决于时长与画面，完成后显示节省量。"
            case "mkv":
                return "按所选画质重新编码：视频使用画质参数（CRF），音频重新编码。\n实际体积取决于时长与画面，完成后显示节省量。"
            default:
                return "该容器使用固定编码参数，档位不改变码率；\n体积取决于时长与画面内容。"
            }
        case .document:
            return "文档按目标格式重新生成，画质档位不适用；体积取决于内容。"
        case .archive:
            return "归档按外层打包写出，画质档位不适用。"
        case .unknown:
            return "无法识别文件类型。"
        }
    }
}

struct CompressionPanelView: View {
    let format: OutputFormat
    @State private var selected = CompressionPreset(rawValue: UserDefaults.standard.string(forKey: "totori.compressPreset") ?? "") ?? .balanced
    var onStart: (CompressionPreset) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(CompressionPreset.allCases) { preset in
                Button {
                    selected = preset
                    UserDefaults.standard.set(preset.rawValue, forKey: "totori.compressPreset")
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: preset.symbol)
                            .font(.system(size: Palette.TypeSize.body, weight: .medium))
                            .foregroundStyle(Palette.brand)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(preset.title)
                                .font(.system(size: Palette.TypeSize.body, weight: .semibold))
                                .foregroundStyle(Palette.textPrimary)
                            Text(preset.detail)
                                .font(.system(size: Palette.TypeSize.micro))
                                .foregroundStyle(Palette.textSecondary)
                        }
                        Spacer()
                        if selected == preset {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Palette.brand)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: Palette.Radius.card, style: .continuous)
                            .fill(selected == preset
                                  ? Palette.brand.opacity(0.20)
                                  : Palette.surfaceSecondary)
                            .overlay(
                                RoundedRectangle(cornerRadius: Palette.Radius.card, style: .continuous)
                                    .strokeBorder(selected == preset
                                                  ? Palette.brand.opacity(0.75)
                                                  : Color.clear, lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            Text(selected.guidance(for: format))
                .font(.system(size: Palette.TypeSize.micro))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            HStack {
                Button("取消") { onCancel() }
                    .keyboardShortcut(.escape, modifiers: [])
                Spacer()
                Button("开始压缩") { onStart(selected) }
                    .keyboardShortcut(.return, modifiers: [])
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 380, height: 320)
        .tint(Palette.brand)
        .background(Palette.surface)
    }
}
