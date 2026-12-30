import AppKit
import SwiftUI
import AVFoundation
import os

/// 与界面解耦的导出实现，方便自检直接调用
enum TrimExport {
    /// 精确修剪：始终重编码（流拷贝只能切在关键帧上）
    static func run(url: URL, start: Double, end: Double, isAudioOnly: Bool) throws -> URL {
        let wanted = end - start
        guard wanted > 0.1 else { throw ConversionError.failed("区间太短") }
        guard let ffmpeg = Shell.which("ffmpeg") else { throw ConversionError.toolMissing("需要 ffmpeg") }

        let ext = url.pathExtension.lowercased()

        let durationText = String(format: "%.3f", wanted)
        let container = ext == "m4v" ? "mp4" : ext
        let multi = !isAudioOnly && Engine.multiTrackContainers.contains(container)
        let probe = multi || ext == "wma" ? try Engine.probeMedia(url, timeout: 30) : nil
        let seek = ["-ss", String(format: "%.3f", start + (probe?.wmaPreroll ?? 0))]
        let info = multi ? probe : nil
        let subtitles = try info?.subtitleMapping(container) ?? Engine.SubtitlePlan()
        var input = ["-i", url.path]
        if let info, info.videoCodec == "av1", info.useHardwareDecode(for: container) {
            input = ["-hwaccel", "auto"] + input
        }
        var timing = ["-t", durationText]
        var output = [String]()
        if let info {
            output += Engine.streamMapping(for: container) + subtitles.embedded
            if !info.subtitles.isEmpty {
                // 只裁字幕包的时间，不改正文。去掉片段前已结束的字幕，求余下事件与片段的交集。
                let filter = #"noise=amount=0:drop=lte(pts+duration\,0),setts=pts=max(0\,PTS):dts=max(0\,DTS)"#
                    + #":duration=max(0\,min(PTS+DURATION\,\#(durationText)/TB)-max(0\,PTS))"#
                timing += ["-bsf:s", filter]
            }
        }
        output += subtitles.files.isEmpty ? timing : ["-t", durationText]
        if isAudioOnly {
            output += ["-vn"] + Engine.audioArguments(for: ext, trimming: true, audio: probe?.audio ?? [])
        } else {
            output += Engine.videoArguments(for: ext, trimming: true, audio: info?.audio ?? [])
        }
        let failure = "导出失败：\(ext.uppercased()) 容器无法用当前编码器写出"

        return try Engine.export(url, suffix: "-截取", companions: subtitles.suffixes) { destination in
            func encode(_ source: [String], outputSeek: [String] = []) throws -> Double {
                let result = try Engine.encode(ffmpeg, ["-nostdin", "-y"] + source + outputSeek + output,
                                               to: destination, duration: wanted, subtitles: subtitles,
                                               timing: outputSeek + timing)
                guard result.status == 0 else {
                    let reason = result.stderr.isEmpty ? "ffmpeg 退出码 \(result.status)" : String(result.stderr.suffix(240))
                    throw ConversionError.failed("\(failure)（\(reason)）")
                }
                guard let info else { return duration(destination) }
                let saved = try Engine.probeMedia(destination, timeout: 30)
                guard info.matchesTracks(saved, copied: Engine.CopyPlan(), subtitles: subtitles) else {
                    throw ConversionError.failed("修剪后轨道不完整，已停止导出")
                }
                return saved.duration
            }

            var actual = try encode(seek + input)
            // 长 GOP 的输入定位有偏差时，用输出定位重试一次。
            if abs(actual - wanted) > 0.12 {
                try? FileManager.default.removeItem(at: destination)
                actual = try encode(input, outputSeek: seek)
            }
            guard Engine.fileSize(destination) > 1024 else { throw ConversionError.failed(failure) }
            guard actual > 0.05 else {
                throw ConversionError.failed("导出结果无法读取时长（\(ext.uppercased())）")
            }
            guard abs(actual - wanted) <= 0.25 else {
                throw ConversionError.failed(String(format: "修剪精度不足：请求 %.2fs，实际 %.2fs", wanted, actual))
            }
        }
    }

    /// WebM/MKV/AVI 这类容器 AVFoundation 读不出时长，优先用 ffprobe
    static func duration(_ url: URL) -> Double {
        if let seconds = try? Engine.probeMedia(url, timeout: 30).duration, seconds.isFinite, seconds > 0 {
            return seconds
        }
        let value = OSAllocatedUnfairLock(initialState: 0.0)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let seconds = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
            value.withLock { $0 = seconds.isFinite ? seconds : 0 }
            done.signal()
        }
        guard done.wait(timeout: .now() + 30) == .success else { return 0 }
        return value.withLock { $0 }
    }
}

@MainActor
final class TrimModel: ObservableObject {
    let url: URL
    @Published var duration: Double = 0
    @Published var start: Double = 0
    @Published var end: Double = 0
    @Published var thumbnails: [NSImage] = []
    @Published var loadError: String?

    init(url: URL) { self.url = url }

    var isAudioOnly: Bool {
        let ext = url.pathExtension.lowercased()
        return FormatCatalog.audioOutputExts.contains(ext) || ext == "aif" || ext == "aac"
    }

    var selectedDuration: Double { max(0, end - start) }

    func load() {
        let asset = AVURLAsset(url: url)
        Task {
            let nativeDuration = (try? await asset.load(.duration).seconds) ?? 0
            let source = url
            let seconds = nativeDuration.isFinite && nativeDuration > 0
                ? nativeDuration : await Task.detached { TrimExport.duration(source) }.value
            guard seconds.isFinite, seconds > 0.1 else {
                loadError = "无法读取媒体时长，文件可能损坏或格式不受支持。"
                return
            }
            duration = seconds
            start = 0
            end = seconds
            if !isAudioOnly, nativeDuration > 0 { await loadThumbnails(asset) }
        }
    }

    private func loadThumbnails(_ asset: AVAsset) async {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 200, height: 200)
        var images: [NSImage] = []
        let count = 6
        for index in 0..<count {
            let ratio = (Double(index) + 0.5) / Double(count)
            let time = CMTime(seconds: duration * ratio, preferredTimescale: 600)
            if let cg = try? await generator.image(at: time).image {
                images.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            }
        }
        thumbnails = images
    }

    func export() throws -> URL {
        try TrimExport.run(url: url, start: start, end: end, isAudioOnly: isAudioOnly)
    }
}

@MainActor
struct TrimEditor: View {
    private static let panel = PanelKit()
    @ObservedObject var model: TrimModel

    static func present(url: URL) {
        let model = TrimModel(url: url)
        model.load()
        panel.show("修剪 \(url.lastPathComponent)", width: 640, height: 460, content: Self(model: model))
    }

    var body: some View {
        VStack(spacing: 14) {
            if let error = model.loadError {
                Text(error).foregroundStyle(Palette.textPrimary)
                Button("关闭", action: Self.panel.hide)
            } else if model.duration == 0 {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                filmstrip

                VStack(spacing: 8) {
                    slider(title: "起点", value: Binding(
                        get: { model.start },
                        set: { model.start = min($0, model.end - 0.1) }
                    ))
                    slider(title: "终点", value: Binding(
                        get: { model.end },
                        set: { model.end = max($0, model.start + 0.1) }
                    ))
                }

                Text("已选 \(time(model.selectedDuration)) / 总长 \(time(model.duration))")
                    .font(.system(size: Palette.TypeSize.caption))
                    .foregroundStyle(Palette.textPrimary.opacity(0.65))

                Spacer()

                HStack {
                    Self.panel.editorButtons("截取这一段", source: model.url, separated: true, write: model.export)
                }
            }
        }
        .padding(16)
        .frame(width: 640, height: 460)
        .tint(Palette.brand)
        .background(Palette.surface)
    }

    private var filmstrip: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let startX = CGFloat(model.start / max(model.duration, 0.1)) * width
            let endX = CGFloat(model.end / max(model.duration, 0.1)) * width

            ZStack(alignment: .leading) {
                if model.thumbnails.isEmpty {
                    RoundedRectangle(cornerRadius: Palette.Radius.row)
                        .fill(Palette.brand.opacity(0.18))
                        .overlay(
                            Text(model.isAudioOnly ? "音频" : "无预览")
                                .font(.system(size: Palette.TypeSize.caption))
                                .foregroundStyle(Palette.textPrimary.opacity(0.5))
                        )
                } else {
                    HStack(spacing: 2) {
                        ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, image in
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: (width - CGFloat(model.thumbnails.count - 1) * 2)
                                       / CGFloat(max(model.thumbnails.count, 1)))
                                .clipped()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Palette.Radius.row, style: .continuous))
                }

                // 未选中区域压暗
                Rectangle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: max(0, startX))
                Rectangle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: max(0, width - endX))
                    .offset(x: endX)

                // 选区边框
                Rectangle()
                    .strokeBorder(Palette.brand, lineWidth: 2)
                    .frame(width: max(2, endX - startX))
                    .offset(x: startX)
            }
        }
        .frame(height: 130)
    }

    private func slider(title: String, value: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: Palette.TypeSize.micro))
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .leading)
            Slider(value: value, in: 0...max(model.duration, 0.1))
            Text(time(value.wrappedValue))
                .font(.system(size: Palette.TypeSize.micro, design: .monospaced))
                .foregroundStyle(Palette.textPrimary.opacity(0.7))
                .frame(width: 72, alignment: .trailing)
        }
    }

    private func time(_ seconds: Double) -> String {
        let value = max(0, seconds)
        return String(format: "%d:%05.2f", Int(value) / 60, value.truncatingRemainder(dividingBy: 60))
    }
}
