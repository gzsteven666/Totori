"""Run with two SwiftPM Release binaries and 10-minute MKV fixtures (see docs)."""
import argparse
import json
from pathlib import Path
import re
import runpy
from subprocess import check_output, run
from tempfile import TemporaryDirectory

bench = runpy.run_path(str(Path(__file__).with_name("bench-long.py")))
tracks = bench["tracks"]


def fixtures(root):
    bench["generate"](root, images=False)

    def ff(*args):
        run(["ffmpeg", "-v", "error", "-nostdin", *args], cwd=root, check=True)

    ff("-i", "scene.mp4", "-c:v", "libx265", "-preset", "fast", "-crf", "23",
       "-x265-params", "log-level=error", "hevc.mp4")
    ff("-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=24:duration=10",
       "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "5", "-b:v", "3M", "-row-mt", "1", "scene.mkv")
    for scene, loops, output in [("hevc.mp4", "49", "hevc.mkv"), ("scene.mkv", "59", "transcode.mkv")]:
        ff("-stream_loop", loops, "-i", scene, "-i", "long.mp4", "-map", "0:v", "-map", "1:a",
           "-map", "1:s", "-c", "copy", "-c:s", "srt", output)
    ff("-i", "long.mp4", "-map", "0", "-c", "copy", "-c:s", "srt", "encode.mkv")
    channels = "|".join(f"0.12*sin(2*PI*{f}*t)" for f in (440, 554, 659, 80, 330, 220))
    ff("-i", "transcode.mkv", "-f", "lavfi", "-i", f"aevalsrc={channels}:s=48000:d=600:c=5.1",
       "-map", "0:v", "-map", "1:a", "-map", "0:a:1", "-map", "0:s", "-c", "copy", "-c:a:0", "flac",
       "-sample_fmt:a:0", "s16", "-metadata:s:a:0", "language=eng", "surround.mkv")
    # A recording with a 5.1 original, alternate AAC tracks and one PCM track.
    ff("-i", "transcode.mkv", "-i", "surround.mkv", "-map", "0:v", "-map", "1:a:0",
       *(["-map", "0:a"] * 4), "-map", "0:s", "-c", "copy", "-c:a:4", "pcm_s16le",
       "-metadata:s:a:4", "language=deu", "-disposition:s:1", "forced", "multitrack.mkv")
    return [root / name for name in ("hevc.mkv", "transcode.mkv", "surround.mkv", "encode.mkv", "multitrack.mkv")]


def video(path):
    info = check_output(["ffprobe", "-v", "error", "-count_packets", "-select_streams", "v:0",
                         "-show_entries", "stream=codec_name,nb_read_packets", "-of", "json", path])
    stream = json.loads(info)["streams"][0]
    return stream["codec_name"], int(stream["nb_read_packets"])


def presentation_times(path):
    data = check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                         "packet=pts_time", "-of", "csv=p=0", path])
    return sorted(float(line) for line in data.splitlines())


def mixed_audio(source, binary):
    """Exercise each MKV passthrough codec together, separately from timed samples."""
    encoders = ["aac", "ac3", "eac3", "libmp3lame", "flac", "libopus", "alac"]
    with TemporaryDirectory() as temp:
        src = Path(temp) / "mixed.mkv"
        out = Path(temp) / "out"
        run(["ffmpeg", "-v", "error", "-nostdin", "-i", source, "-t", "6", "-map", "0:v",
             *(["-map", "0:a:1"] * len(encoders)), "-map", "0:s", "-c", "copy",
             *[arg for i, codec in enumerate(encoders) for arg in (f"-c:a:{i}", codec)], src], check=True)
        check_output([binary, "--convert", src, "mkv", out], timeout=120)
        compare_tracks(tracks(src, len(encoders)), tracks(out / src.name, len(encoders)))


def compare_tracks(original, converted):
    streams, hashes, subs = original
    layout, saved, subtitles = converted
    if layout != streams or subtitles != subs or saved.splitlines()[1:] != hashes.splitlines()[1:]:
        raise ValueError("track layout, audio content or subtitles changed")
    if saved.splitlines()[0] == hashes.splitlines()[0]:
        raise ValueError("video payload was copied")


def audio_layout(path):
    data = check_output(["ffprobe", "-v", "error", "-show_entries",
                         "stream=codec_type,codec_name:stream_disposition=default,forced", "-of", "json", path])
    return [s for s in json.loads(data)["streams"] if s["codec_type"] in ("audio", "subtitle")]


def compare(source, binaries, rounds):
    codec, frames = video(source)
    layout = audio_layout(source)
    audio = sum(s["codec_type"] == "audio" for s in layout)
    if audio < 2 or len(layout) != audio + 2:
        raise ValueError("need at least two audio and exactly two subtitle streams")
    original = tracks(source, audio)
    original_pts = presentation_times(source)
    if codec not in ("hevc", "vp9", "h264") or frames != 14400:
        raise ValueError((codec, frames))
    times = [[], []]
    for n in range(rounds):
        with TemporaryDirectory() as root:
            paths = [Path(root) / str(i) / source.name for i in range(2)]
            for i in (n % 2, 1 - n % 2):
                log = check_output([binaries[i], "--convert", source, "mkv", paths[i].parent],
                                   text=True, timeout=900)
                times[i].append(float(re.search(r"（([0-9.]+) 秒）", log)[1]))
                print(codec, n, i, times[i][-1], flush=True)
            old, new = [tracks(p, audio) for p in paths]
            if layout != audio_layout(paths[1]):
                raise ValueError("audio/subtitle codec, default or forced disposition changed")
            actual = [video(p) for p in paths]
            if actual != [("h264", frames)] * 2:
                raise ValueError(f"expected two H.264 outputs with {frames} packets, got {actual}")
            old_pts, new_pts = map(presentation_times, paths)
            if new_pts != original_pts or len(set(new_pts)) != frames:
                raise ValueError("output timestamps diverged from the source or collided")
            old_error = max(abs(a - b) for a, b in zip(original_pts, old_pts))
            compare_tracks(original, new)
            if old[1].splitlines()[0] != new[1].splitlines()[0]:
                raise ValueError("different encoded video payloads")
        print("verified", frames, "video packets,", audio, "audio tracks, 2 subtitles, errors=0", flush=True)
    bench["summarize"](times, file=source.name, source=codec, target="h264", packets=frames, seconds=times,
                       audio=audio, sha256=new[1].decode().splitlines(), subtitles_equal=True, video_equal=True,
                       unique_pts=True, pts_equal_to_source=True, pts_equal_to_baseline=old_pts == new_pts,
                       baseline_max_time_error_ms=round(1000 * old_error, 6))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("sources", type=Path, nargs="*")
    parser.add_argument("--rounds", type=int, default=5)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    with TemporaryDirectory() as temp:
        sources = args.sources or fixtures(Path(temp))
        if not args.sources:
            mixed_audio(Path(temp) / "surround.mkv", args.after.resolve())
        for source in sources:
            compare(source.resolve(), [args.before.resolve(), args.after.resolve()], args.rounds)
