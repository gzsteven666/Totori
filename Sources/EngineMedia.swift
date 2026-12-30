import Foundation
import ImageIO
import AVFAudio

extension Engine {
    // MARK: 音视频

    /// ffmpeg 连续这么多秒没有推进输出时间，就判定卡死并中止。
    static let mediaStallTimeout: TimeInterval = 120
    static let sourceTiming = ["-fps_mode:v", "passthrough", "-enc_time_base:v", "demux"]

    func convertMedia(encoder: NSLock?) throws -> [String] {
        guard let ffmpeg = Shell.which("ffmpeg") else {
            throw ConversionError.toolMissing("需要 ffmpeg（brew install ffmpeg）")
        }

        let ext = source.pathExtension.lowercased()
        // PCM 音频直接从文件头读时长和采样率，异常时回退到 ffprobe。
        let info: MediaProbe
        if FormatCatalog.audioOutputExts.contains(format.ext), ["wav", "aif", "aiff"].contains(ext),
           let file = try? AVAudioFile(forReading: source), file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM,
           file.length > 0, file.fileFormat.sampleRate > 0 {
            let rate = file.fileFormat.sampleRate
            info = MediaProbe(duration: Double(file.length) / rate, audio: [AudioTrack(codec: ext, rate: Int(exactly: rate) ?? 0)])
        } else { info = try Self.probeMedia(source) }
        let container = format.outputExtension
        let multi = Self.multiTrackContainers.contains(container)
        let subtitles = multi ? try info.subtitleMapping(container) : SubtitlePlan()
        let duration = info.duration
        progress(0.02)

        let copy = info.copyPlan(from: ext, to: format.ext, options: options)
        let clock = multi && !copy.video && info.videoCodec != nil ? try videoTiming(info) : nil
        var args = ["-hide_banner", "-nostdin", "-y"]
        if !copy.video && info.useHardwareDecode(for: format.ext) { args += ["-hwaccel", "auto"] }
        if info.wmaPreroll > 0 { args += ["-ss", String(info.wmaPreroll)] }
        args += ["-i", source.path]
        args += Self.streamMapping(for: format.ext)

        // GIF 动图转视频：H.264/HEVC/VP9 要求宽高为偶数、4:2:0 采样；透明处会变成黑底
        if ext == "gif", Self.embeddedSubtitleContainers.contains(container) {
            args += ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p"]
        }

        switch format.ext {
        case "mp4", "mov", "hevc", "mkv":
            let mov = format.ext == "mov"
            let irregular = clock?.irregular == true
            if copy.video {
                args += ["-c:v", "copy"]
            } else if container == "mkv" {
                args += Self.videoArguments(for: "mkv", crf: options.videoCRF - (irregular ? 1 : 0))
            } else {
                let hevc = format.ext == "hevc"
                let rate = Self.videoBitrate(options, probe: info, bitsPerPixel: hevc ? 0.06 : (mov ? 0.13 : 0.1),
                                             fallback: hevc ? "4M" : (mov ? "8M" : "6M"), irregular: irregular)
                args += hevc ? ["-c:v", "hevc_videotoolbox", "-tag:v", "hvc1"] : ["-c:v", "h264_videotoolbox"]
                args += ["-b:v", rate]
            }
            for i in info.audio.indices {
                args += copy.audio.contains(i) ? ["-c:a:\(i)", "copy"]
                    : ["-c:a:\(i)", "aac", "-b:a:\(i)", mov ? "192k" : "160k"]
            }
            if container != "mkv" { args += ["-movflags", "+faststart"] }
        case "prores":
            // ProRes 422（profile 2），音频用无损 PCM，方便剪辑软件直接用
            args += ["-c:v", "prores_videotoolbox", "-profile:v", "2", "-c:a", "pcm_s16le"]
        case "png", "jpg":
            // thumbnail 从开头 60 帧里挑最有代表性的一帧，避开黑屏片头。
            // 随包的精简版 ffmpeg 没有 PNG 编码器，所以先存一张 RGB 无损 TIFF（ImageIO 读不了 ffmpeg 默认的 YCbCr TIFF），再转成目标格式。
            args += ["-vf", "thumbnail=n=60", "-frames:v", "1", "-update", "1", "-c:v", "tiff", "-pix_fmt", "rgb24"]
        case "avi", "wmv", "webm":
            args += Self.videoArguments(for: format.ext, audio: info.audio)
        case "gif":
            args += ["-vf", "fps=12,scale=480:-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse",
                     "-loop", "0"]
        case let ext where FormatCatalog.audioOutputExts.contains(ext):
            args += ["-vn"] + Self.audioArguments(for: format.ext, trimming: false, audio: info.audio)
        default:
            throw ConversionError.unsupported("暂不支持输出为 \(format.name)")
        }

        if let clock { args += clock.arguments }
        let isCover = ["png", "jpg"].contains(format.ext)
        let frame = destination.deletingLastPathComponent().appendingPathComponent("frame-\(UUID().uuidString).tiff")
        let output = isCover ? frame : destination
        defer { if isCover { try? FileManager.default.removeItem(at: frame) } }
        // 并发探测、流复制与校验。批内只让一个 FFmpeg 重编码画面，避免争抢硬件会话。
        let gate = multi && !copy.video ? encoder : nil
        let result = try Self.runMedia(args + subtitles.embedded, cleanup: { try? FileManager.default.removeItem(at: output) }) {
            gate?.lock()
            defer { gate?.unlock() }
            try ConversionCancellation.current?.check()
            return try Self.encode(ffmpeg, $0, to: output, duration: duration,
                                   preserveTiming: clock != nil, subtitles: subtitles, progress: progress)
        }
        guard result.status == 0, FileManager.default.fileExists(atPath: output.path) else {
            throw ConversionError.failed(Self.mediaError(result.stderr, isCover: isCover))
        }
        if multi {
            let saved = try Self.probeMedia(output)
            guard info.matchesTracks(saved, copied: copy, subtitles: subtitles) else {
                throw ConversionError.failed("输出轨道校验失败，未发布文件。请尝试 MKV 或检查源文件")
            }
        }
        if isCover { try Self.writeCoverFrame(frame, to: destination) }
        progress(1.0)
        return subtitles.suffixes
    }

    /// 仅凭帧率无法排除时钟漂移。重编码时只读视频包时间戳，不解码。
    /// 含 B 帧时解码顺序与呈现顺序不同，需按呈现时间排序。
    private func videoTiming(_ info: MediaProbe) throws -> (arguments: [String], irregular: Bool) {
        if format.ext == "prores" || ext == "webm" { return (Self.sourceTiming, false) }
        guard let rate = info.frameRate, let probe = Shell.which("ffprobe") else { return (Self.preciseTiming(ext), false) }
        let origin = info.startTime + info.wmaPreroll
        var times: [Double] = []
        let result = try Shell.run(probe, ["-v", "error", "-select_streams", "V:0", "-show_entries",
            "packet=pts_time", "-of", "csv=p=0", source.path], captureOutput: false,
            idleTimeout: Self.mediaStallTimeout, onStdoutLine: { line in
                if let t = Double(line.prefix { $0 != "," }), t.isFinite { times.append(t - origin) }
            })
        guard result.status == 0, !result.timedOut else { return (Self.preciseTiming(ext), false) }
        return Self.frameTiming(times.sorted(), rate: rate, container: ext)
    }

    // MPEG-4 Part 2 不接受 1/90000 等时基。AVI 和 ASF 对非均匀帧距使用毫秒刻度。
    private static func preciseTiming(_ container: String) -> [String] {
        externalSubtitleContainers.contains(container) ? ["-fps_mode:v", "passthrough", "-enc_time_base:v", "1/1000"] : sourceTiming
    }

    static func frameTiming(_ times: [Double], rate: FrameRate, container: String) -> (arguments: [String], irregular: Bool) {
        let precise = preciseTiming(container)
        guard times.count > 1 else { return (precise, false) }
        let fps = rate.fps
        // AVI 总从零显示第一帧。源视频晚于声音起播时，用一帧黑场占住空白，保留原图像的时间。
        if container == "avi", times[0] > max(0.05, 1 / fps) {
            return (precise + ["-vf", "tpad=start=1,setpts='if(N,PTS-round(1/FR/TB),0)'"], false)
        }
        let pairs = zip(times, times.dropFirst())
        // 持续的时钟漂移，或某一帧提前但随后回到原帧格。只固定 x264 的码率分配，
        // 时间戳仍用输入时间基直通。24 fps 在毫秒时间基下的间隔是 41/42 ms。
        let regular = pairs.allSatisfy { abs(($1 - $0) - 1 / fps) <= min(0.0021, 0.1 / fps) }
        let span = (times[times.count - 1] - times[0]) * fps
        if container == "mkv", regular || (abs(span - Double(times.count - 1)) < 0.5 && times.enumerated().allSatisfy({
            abs(($0.element - times[0]) * fps - Double($0.offset)) < 1.05
        })) {
            return (precise + ["-x264-params", "force-cfr=1"], false)
        }
        // 存在空帧且正好落在帧网格上时，保留原编码时间基和可变时长的码率控制。
        // 500.5 ms 只能回写成 501，单看绝对误差会把源时间 500 也判为安全。
        let aligned = times.allSatisfy { time in
            let tick = (time * fps).rounded() * rate.seconds * 1000 / rate.frames
            return tick.rounded() == (time * 1000).rounded()
        }
        // AVI 的首帧从 0 开始。若只是整段有相同偏移，保留原生帧率和设备兼容性。
        let aviGrid = container == "avi" && times.allSatisfy {
            let t = ($0 - times[0]) * fps
            return abs(t.rounded() - t) <= 0.00101 * fps
        }
        if (aligned || aviGrid) && pairs.allSatisfy({ $1 - $0 > 0.5 / fps }) {
            return (["-fps_mode:v", "passthrough"], false)
        }
        // 偏离帧网格时直通源时间。帧距会影响码率分配，为这类输入保留额外质量预算。
        return (precise, true)
    }

    /// 转码和修剪共用空闲超时，处理中的长视频没有固定时限。
    static func encode(_ ffmpeg: String, _ args: [String], to output: URL, duration: Double,
                       preserveTiming: Bool = false, subtitles: SubtitlePlan = SubtitlePlan(), timing: [String] = [],
                       progress: @escaping (Double) -> Void = { _ in }) throws -> Shell.Result {
        var command = args + ["-progress", "pipe:1", "-nostats", output.path]
        // 同一次解复用，输出选项按文件生效。字幕沿用与主视频相同的输出定位和裁剪区间。
        for (i, file) in subtitles.files.enumerated() {
            command += ["-map", "0:s:\(i)", "-c:s", file.codec] + timing
            if file.suffix.hasSuffix("mks") { command += ["-f", "matroska"] }
            command.append(output.deletingPathExtension().appendingPathExtension(file.suffix).path)
        }
        var last: Int64?
        var adjusted = false
        let result = try Shell.run(ffmpeg, command, captureOutput: false, idleTimeout: mediaStallTimeout,
                                   isProgress: { line in
            let pair = line.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, let value = Int64(pair[1]) else { return false }
            if pair[0] == "drop_frames" || pair[0] == "dup_frames" {
                if value > 0 { adjusted = true }
                return false
            }
            guard pair[0] == "out_time_us", value != last else { return false }
            last = value
            if duration > 0 { progress(min(0.99, max(0.02, Double(value) / (duration * 1_000_000)))) }
            return true
        })
        if result.timedOut {
            throw ConversionError.failed("转码已 \(Int(mediaStallTimeout)) 秒没有进展，疑似卡住，已中止")
        }
        if result.status == 0 {
            for file in subtitles.files {
                let url = output.deletingPathExtension().appendingPathExtension(file.suffix)
                guard fileSize(url) > 0 else { throw ConversionError.failed("字幕未写出，请改用 MKV") }
            }
        }
        if preserveTiming && adjusted && result.status == 0 {
            throw ConversionError.failed("无法保留原视频帧时间，已停止导出")
        }
        return result
    }

    /// 按输出容器挑编码器：以前一律 H264/AAC 再套 .mp3/.wav/.webm，产物是空文件
    static func videoArguments(for ext: String, trimming: Bool = false, crf: Int = 22, audio: [AudioTrack] = []) -> [String] {
        switch ext {
        case "webm":
            return ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1",
                    "-c:a", "libopus", "-b:a", "128k"]
        case "avi", "wmv":
            let avi = ext == "avi"
            var args = avi ? ["-c:v", "mpeg4", "-qscale:v", "4"] : ["-c:v", "wmv2", "-b:v", trimming ? "3M" : "4M"]
            args += ["-avoid_negative_ts", "disabled"]
            for (i, track) in audio.enumerated() {
                // 防止 MP3 下混、重采样或 WMA2 拒绝环绕声及高采样率。
                let supported = avi ? [8000,11025,12000,16000,22050,24000,32000,44100,48000].contains(track.rate)
                                    : (8000...48000).contains(track.rate)
                if track.channels > 2 || !supported {
                    args += ["-c:a:\(i)", track.pcm]
                    continue
                }
                args += ["-c:a:\(i)", avi ? "libmp3lame" : "wmav2", "-b:a:\(i)", !avi && trimming ? "160k" : "192k"]
                if !avi { args += ["-filter:a:\(i)", track.wmaPadding] }
            }
            return args
        default:
            let video = ["-c:v", "libx264", "-preset", "veryfast", "-crf", "\(crf)"]
            return video + (trimming ? ["-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart"] : [])
        }
    }

    static let externalSubtitleContainers: Set<String> = ["avi", "wmv"]
    static let embeddedSubtitleContainers: Set<String> = ["mp4", "mov", "mkv", "webm"]
    static let multiTrackContainers = externalSubtitleContainers.union(embeddedSubtitleContainers)

    static func streamMapping(for ext: String) -> [String] {
        switch ext {
        case "mp4", "hevc", "mov", "prores", "mkv", "webm", "avi", "wmv":
            // 保留输入标志。省略 disposition 时 FFmpeg 会给没有默认轨的多轨文件自动指定第一轨。
            return ["-map", "0:V:0?", "-map", "0:a?", "-disposition:a", "+0", "-disposition:s", "+0"]
        case "png", "jpg":
            return ["-map", "0:V:0"]
        default:
            return []   // gif 与纯音频输出沿用 ffmpeg 的默认选流
        }
    }

    /// 硬件失败最多重试一次。只改编解码器，保留映射、字幕和输出参数。
    static func runMedia(_ arguments: [String], cleanup: () -> Void,
                         run: ([String]) throws -> Shell.Result) rethrows -> Shell.Result {
        let result = try run(arguments)
        guard result.status != 0, !result.timedOut else { return result }
        var fallback = arguments
        if let i = fallback.firstIndex(of: "prores_videotoolbox") {
            fallback[i] = "prores_ks"    // AV1 仍需要解码器。
        } else if let i = fallback.firstIndex(of: "-hwaccel") {
            fallback.removeSubrange(i...(i + 1))
        } else { return result }
        cleanup()
        return try run(fallback)
    }

    static func mediaError(_ stderr: String, isCover: Bool) -> String {
        let tail = stderr.suffix(400)
        // 在完整 stderr 里找：ffmpeg 会在这句之后再打印带长临时路径的错误，截取的末尾常常只剩半句
        if stderr.contains("does not contain any stream") || stderr.contains("matches no streams") {
            // 截封面时找不到的是画面（-map 0:V:0），不是音轨
            return isCover ? "源文件没有视频画面，无法截取封面" : "源文件没有音轨，无法提取音频"
        }
        return "转码失败：\(tail)"
    }

    /// 把 ffmpeg 截出的 TIFF 帧存成 PNG / JPEG（质量 0.92）
    private static func writeCoverFrame(_ frame: URL, to destination: URL) throws {
        guard let input = CGImageSourceCreateWithURL(frame as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(input, 0, nil) else {
            throw ConversionError.failed("截取封面失败")
        }
        try writeBitmap(image, to: destination, jpegQuality: 0.92)
    }

    static func audioArguments(for ext: String, trimming: Bool, audio: [AudioTrack] = []) -> [String] {
        switch ext {
        case "mp3": return ["-c:a", "libmp3lame", "-b:a", "192k"]
        case "wav": return ["-c:a", "pcm_s16le"]
        case "aiff", "aif": return ["-c:a", "pcm_s16be"]
        case "flac": return ["-c:a", "flac"] + (trimming ? [] : ["-compression_level", "5"])
        case "ogg" where trimming: return ["-c:a", "libvorbis", "-q:a", "5"]
        case "ogg", "opus": return ["-c:a", "libopus", "-b:a", "128k"]
        case "wma":
            let codec = ["-c:a", "wmav2", "-b:a", "192k"]
            // 单音频输出沿用自动选轨，只有所有候选轨采样率一致才可共用同一补偿。
            guard let track = audio.first, (8000...48000).contains(track.rate),
                  audio.allSatisfy({ $0.rate == track.rate }) else { return codec }
            return codec + ["-af", track.wmaPadding, "-avoid_negative_ts", "disabled"]
        default: return ["-c:a", "aac", "-b:a", "192k"]
        }
    }

    struct CopyPlan: Equatable {
        var video = false
        var audio = IndexSet()
    }

    /// 保留原始分数，避免 24000/1001 等帧率在半毫秒处被两次浮点除法舍到另一侧。
    struct FrameRate: Equatable {
        let frames, seconds: Double
        var fps: Double { frames / seconds }

        init?(_ value: String) {
            let parts = value.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count <= 2, let n = Double(parts[0]), n.isFinite, n > 0,
                  let d = Double(parts.count == 1 ? "1" : parts[1]), d.isFinite, d > 0, (n/d).isFinite else { return nil }
            frames = n
            seconds = d
        }
    }

    struct AudioTrack: Equatable {
        var codec: String
        var channels = 0
        var rate = 0
        var pcm = "pcm_s32le"

        // WMA2 解码会舍弃首帧。首尾各垫一帧静音，时间向前移一帧。
        var wmaFrameSamples: Int { rate <= 16000 ? 512 : (rate <= 22050 ? 1024 : 2048) }
        var wmaPadding: String {
            let n = wmaFrameSamples
            return "adelay=\(n)S:all=1,asetpts=PTS-\(n)/SR/TB,apad=pad_len=\(n)"
        }
    }

    struct SubtitleTrack: Equatable {
        let codec: String
        var language = ""
    }

    struct SubtitlePlan {
        var embedded = [String]()
        var files = [(suffix: String, codec: String)]()
        var suffixes: [String] { files.map(\.suffix) }
    }

    /// ffprobe 读到的源文件信息；读不到的字段保持 nil / 0，调用方各自回退。
    struct MediaProbe: Equatable {
        var duration: Double = 0
        var startTime: Double = 0
        var streamDuration: Double?
        var rotation: Double = 0
        var width: Int?
        var height: Int?
        var frameRate: FrameRate?
        var fps: Double? { frameRate?.fps }
        var videoBitsPerSecond: Int?
        var inspected = false
        var videoCodec: String?
        var pixelFormat: String?
        var progressive = false
        var audio: [AudioTrack] = []
        var subtitles: [SubtitleTrack] = []

        // ASF 把 WMA2 的预热包计入起始时间。再次转换或裁剪时以首个可播放样本为零点。
        var wmaPreroll: Double {
            guard startTime < 0, audio.contains(where: {
                $0.codec == "wmav2" && $0.rate > 0 && abs(startTime + Double(2 * $0.wmaFrameSamples) / Double($0.rate)) <= 0.001
            }) else { return 0 }
            return -startTime
        }

        func subtitleMapping(_ container: String) throws -> SubtitlePlan {
            guard inspected else { throw ConversionError.failed("无法检查源文件轨道，请检查 ffprobe 或源文件") }
            if Engine.externalSubtitleContainers.contains(container) {
                var plan = SubtitlePlan()
                for (i, track) in subtitles.enumerated() {
                    let ext: String
                    switch track.codec {
                    case "subrip", "srt", "mov_text", "text": ext = "srt"
                    case "ass", "ssa": ext = "ass"
                    case "webvtt": ext = "vtt"
                    case "hdmv_pgs_subtitle": ext = "sup"
                    default: ext = "mks"  // 位图等字幕用 Matroska 单轨文件保存，无法封装时中止。
                    }
                    let language = track.language.isEmpty ? "" : track.language + "."
                    let suffix = subtitles.count == 1 ? ext : "\(i + 1).\(language)\(ext)"
                    let codec = ["mov_text", "text"].contains(track.codec) ? "srt" : "copy"
                    plan.files.append((suffix, codec))
                }
                return plan
            }
            let args = Engine.subtitleArguments(container: container, codecs: subtitles.map(\.codec))
            guard args.count == subtitles.count * 4 else {
                throw ConversionError.unsupported("目标容器无法保留全部字幕，请改用 MKV")
            }
            return SubtitlePlan(embedded: args)
        }

        func copyPlan(from source: String, to ext: String, options: CompressionOptions) -> CopyPlan {
            let mkv = ext == "mkv"
            let movie = ["mp4", "mov", "m4v", "mkv"].contains(source)
            guard inspected, options.preset == nil, movie || (mkv && source == "webm"),
                  ["mp4", "mov", "hevc", "mkv"].contains(ext) else { return CopyPlan() }
            func compatible(_ track: AudioTrack) -> Bool {
                let codec = track.codec
                return codec == "aac" || (mkv && ["ac3","eac3","mp3","flac","opus","alac"].contains(codec))
            }
            // 换封装维持原条件。重编码画面时逐轨选音频，避免一条不兼容音轨触发整组转码。
            let video = movie && source != ext && ext != "hevc" && audio.allSatisfy(compatible)
                && (videoCodec == "h264" || (mkv && videoCodec == "hevc"))
            let pcm = ["pcm_u8", "pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le", "pcm_f64le",
                       "pcm_s16be", "pcm_s24be", "pcm_s32be"]
            let indices = audio.indices.filter { compatible(audio[$0]) || (mkv && pcm.contains(audio[$0].codec)) }
            return CopyPlan(video: video, audio: IndexSet(indices))
        }

        func useHardwareDecode(for ext: String) -> Bool {
            guard pixelFormat == "yuv420p", progressive else { return false }
            // 随包的 AV1 解码器需要系统支持，短片和封面也一样。提取音频不解码画面。
            if videoCodec == "av1" { return !FormatCatalog.audioOutputExts.contains(ext) }
            guard ext == "mkv", duration >= 60 else { return false }
            if videoCodec == "vp9" { return height == 2160 && (width == 3840 || width == 4096) }
            return videoCodec == "hevc" || (videoCodec == "h264" && (height ?? 0) >= 1080)
        }

        func matchesTracks(_ saved: MediaProbe, copied: CopyPlan, subtitles plan: SubtitlePlan = SubtitlePlan()) -> Bool {
            guard saved.inspected, saved.audio.count == audio.count,
                  saved.subtitles.count + plan.files.count == subtitles.count,
                  (videoCodec == nil) == (saved.videoCodec == nil) else { return false }
            for (i, track) in audio.enumerated() {
                if track.channels > 0 && saved.audio[i].channels != track.channels { return false }
                if copied.audio.contains(i) && saved.audio[i].codec != track.codec { return false }
            }
            return !copied.video || (saved.videoCodec == videoCodec && saved.width == width && saved.height == height)
        }
    }

    static func probeMedia(_ url: URL, timeout: TimeInterval = 0) throws -> MediaProbe {
        guard let ffprobe = Shell.which("ffprobe") else { return MediaProbe() }
        do {
            let result = try Shell.run(ffprobe, [
                "-v", "error",
                "-show_entries", "stream=codec_type,codec_name,pix_fmt,field_order,width,height,r_frame_rate,bit_rate,duration," +
                    "channels,sample_rate,sample_fmt,bits_per_raw_sample:stream_tags=rotate,language:stream_side_data=rotation:" +
                    "stream_disposition=attached_pic,timed_thumbnails,still_image:format=duration,start_time",
                "-of", "json", url.path,
            ], captureOutput: true, timeout: timeout)
            guard result.status == 0 else { return MediaProbe() }
            return parseProbe(json: result.stdout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return MediaProbe()
        }
    }

    /// 解析 ffprobe 的 JSON；独立成纯函数便于自检。
    static func parseProbe(json: String) -> MediaProbe {
        var probe = MediaProbe()
        guard let root = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else {
            return probe
        }
        func number(_ raw: Any?) -> Double? {
            (raw as? NSNumber)?.doubleValue ?? (raw as? String).flatMap(Double.init)
        }
        let format = root["format"] as? [String: Any]
        probe.duration = number(format?["duration"]) ?? 0
        if let start = number(format?["start_time"]), start.isFinite { probe.startTime = start }
        guard let streams = root["streams"] as? [[String: Any]], !streams.isEmpty else { return probe }
        probe.streamDuration = streams.compactMap { number($0["duration"]) }
            .filter { $0.isFinite && $0 > 0 && $0 < Double(Int.max / 2) }.max()
        probe.inspected = true
        for stream in streams {
            let codec = stream["codec_name"] as? String ?? "unknown"
            switch stream["codec_type"] as? String {
            case "audio":
                let pcm: String
                switch stream["sample_fmt"] as? String {
                case "u8", "u8p", "s16", "s16p": pcm = "pcm_s16le"
                case "flt", "fltp": pcm = "pcm_f32le"
                case "dbl", "dblp": pcm = "pcm_f64le"
                default: pcm = number(stream["bits_per_raw_sample"]) == 24 ? "pcm_s24le" : "pcm_s32le"
                }
                probe.audio.append(AudioTrack(codec: codec, channels: stream["channels"] as? Int ?? 0,
                                              rate: (stream["sample_rate"] as? String).flatMap(Int.init) ?? 0, pcm: pcm))
            case "subtitle":
                // 未知字幕也占一个序号，防止后续 0:s:N 映射错位。语言标签只允许短 ASCII 代码进入路径。
                let language = (stream["tags"] as? [String: Any])?["language"] as? String ?? ""
                let safe = (2...3).contains(language.utf8.count) && language.utf8.allSatisfy { (97...122).contains($0) }
                probe.subtitles.append(SubtitleTrack(codec: codec, language: safe && language != "und" ? language : ""))
            default: break
            }
        }
        // 与 ffmpeg 的 V:0 选流一致，忽略唱片封面和缩略图。
        if let stream = streams.first(where: { stream in
            guard stream["codec_type"] as? String == "video" else { return false }
            let flags = stream["disposition"] as? [String: Int] ?? [:]
            return ["attached_pic", "timed_thumbnails", "still_image"].allSatisfy { (flags[$0] ?? 0) == 0 }
        }) {
            probe.videoCodec = stream["codec_name"] as? String ?? "unknown"
            let tags = stream["tags"] as? [String: Any]
            let sideData = stream["side_data_list"] as? [[String: Any]] ?? []
            probe.rotation = sideData.compactMap { number($0["rotation"]) }.first ?? number(tags?["rotate"]) ?? 0
            probe.pixelFormat = stream["pix_fmt"] as? String
            probe.progressive = stream["field_order"] as? String == "progressive"
            probe.width = stream["width"] as? Int
            probe.height = stream["height"] as? Int
            probe.frameRate = (stream["r_frame_rate"] as? String).flatMap(FrameRate.init)
            if let text = stream["bit_rate"] as? String, let value = Int(text), value > 0 {
                probe.videoBitsPerSecond = value
            }
        }
        return probe
    }

    /// 各容器能保留的字幕：MKV 几乎全部可原样复制（mov_text 转 SRT）；
    /// MP4 / MOV 只能放 mov_text，文字字幕转换后保留、图片字幕（PGS、DVD）无法放入时由调用方拒绝；
    /// WebM 只能放 WebVTT；AVI / WMV 由 subtitleMapping 另存。`codecs` 按源文件字幕流的顺序给出。
    static func subtitleArguments(container: String, codecs: [String]) -> [String] {
        let text: Set<String> = ["subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text"]
        var result: [String] = []
        var output = 0
        for (index, codec) in codecs.enumerated() {
            let target: String?
            switch container {
            case "mkv":
                target = (codec == "mov_text" || codec == "text") ? "srt" : "copy"
            case "mp4", "mov":
                target = codec == "mov_text" ? "copy" : (text.contains(codec) ? "mov_text" : nil)
            case "webm":
                target = codec == "webvtt" ? "copy" : (text.contains(codec) ? "webvtt" : nil)
            default:
                target = nil
            }
            guard let target else { continue }
            result += ["-map", "0:s:\(index)", "-c:s:\(output)", target]
            output += 1
        }
        return result
    }

    /// 按分辨率与帧率估算视频码率：`bitsPerPixel` 取自旧的固定值（1080p30 约 6M），
    /// 这样 1080p 的结果基本不变，4K 不再偏低、480p 不再虚胖。
    /// 先按源视频自身码率封顶，再限制在 0.5–50 Mbps。
    static func adaptiveVideoBitrate(width: Int, height: Int, fps: Double?,
                                     sourceBitsPerSecond: Int?, bitsPerPixel: Double, irregular: Bool = false) -> Int {
        let rate = min(max(fps.flatMap { $0.isFinite ? $0 : nil } ?? 30, 1), 60)
        var bits = Double(width) * Double(height) * rate * bitsPerPixel
        if irregular { bits = max(bits, 500_000) * 1.05 }
        if let source = sourceBitsPerSecond { bits = min(bits, Double(source)) }
        return Int(min(max(bits, 500_000), 50_000_000))
    }

    static func videoBitrate(_ options: CompressionOptions, probe: MediaProbe,
                                     bitsPerPixel: Double, fallback: String, irregular: Bool = false) -> String {
        // 用户明确选了档位就按档位；否则按源视频规格自适应
        if let rate = options.videoBitrate { return rate }
        guard let w = probe.width, let h = probe.height, w > 0, h > 0 else { return fallback }
        let bits = adaptiveVideoBitrate(width: w, height: h, fps: probe.fps,
                                        sourceBitsPerSecond: probe.videoBitsPerSecond,
                                        bitsPerPixel: bitsPerPixel, irregular: irregular)
        return "\(bits / 1000)k"
    }

}
