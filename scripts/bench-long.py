"""Compare Release checks builds. Use only a new temporary directory for outputs."""
import argparse
import filecmp
import hashlib
import json
from pathlib import Path
import re
from statistics import median
from subprocess import check_output, run
from tempfile import TemporaryDirectory


def generate(root, *, images=True, icons=False):
    def ff(*args):
        run(["ffmpeg", "-v", "error", "-nostdin", *args], check=True, cwd=root)

    ff("-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=24:duration=12",
       "-c:v", "libx264", "-preset", "veryfast", "-crf", "19", "-pix_fmt", "yuv420p", "-g", "48", "scene.mp4")
    for lang in ("eng", "jpn"):
        (root / f"{lang}.srt").write_text(
            f"1\n00:00:01,000 --> 00:00:04,500\n{lang} start\n\n"
            f"2\n00:05:00,000 --> 00:05:05,000\n{lang} middle\n\n"
            f"3\n00:09:55,000 --> 00:09:59,500\n{lang} end\n")
    ff("-stream_loop", "49", "-i", "scene.mp4",
       "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=600",
       "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000:duration=600",
       "-i", "eng.srt", "-i", "jpn.srt", "-map", "0:v", "-map", "1:a", "-map", "2:a",
       "-map", "3:s", "-map", "4:s", "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=jpn",
       "-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=jpn",
       "-c:v", "copy", "-c:a", "aac", "-b:a", "160k", "-c:s", "mov_text", "long.mp4")
    if not images:
        return
    if icons:
        (root / "icons").mkdir()
        ff("-f", "lavfi", "-i", "testsrc2=size=144x96:rate=30:duration=100", "-threads", "4", "icons/%04d.png")
        # Numeric extensions exercise file signature detection and ordered same-name publication.
        (root / "same").mkdir()
        for i in range(1, 301):
            (root / "same" / f"旅行照片.{i:04}").hardlink_to(root / "icons" / f"{i:04}.png")
    for name in ("small", "hd"):
        (root / name).mkdir()
    ff("-f", "lavfi", "-i", "testsrc2=size=640x420:rate=24:duration=25", "-threads", "4", "small/%04d.png")
    ff("-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=24:duration=5", "-q:v", "2", "hd/%04d.jpg")


def audio_fixtures(root):
    # Two independent 48 kHz channels with different phase sweeps. Each segment is distinct.
    test = "aevalsrc=0.3*sin(2*PI*(130+t/3)*t)|0.2*sin(2*PI*(220+t/5)*t):s=48000:d=480"
    for folder, step, codec in (("wav", 2, "pcm_s16le"), ("flac", 8, "flac")):
        (root / folder).mkdir()
        # Explicit cut points avoid a header-only FLAC at exactly t=480 on FFmpeg 9.
        cuts = ",".join(map(str, range(step, 480, step)))
        block = ["-frame_size", "4000"] if folder == "flac" else []
        run(["ffmpeg", "-v", "error", "-nostdin", "-f", "lavfi", "-i", test, "-af", "asetnsamples=n=960:p=0",
             "-sample_fmt", "s16", "-c:a", codec, *block, "-f", "segment", "-segment_times", cuts, "-reset_timestamps", "1",
             f"{folder}/%04d.{folder}"], cwd=root, check=True)


def decoded_audio(folder):
    # Read every segment in name order, without materializing a second raw recording.
    with TemporaryDirectory() as temp:
        listing = Path(temp) / "segments.txt"
        lines = []
        for f in sorted(folder.iterdir()):
            path = str(f.resolve()).replace("'", "'\\''")
            lines.append(f"file '{path}'\n")
        listing.write_text("".join(lines))
        return check_output(["ffmpeg", "-v", "error", "-xerror", "-nostdin", "-f", "concat", "-safe", "0",
                             "-i", listing, "-map", "0:a:0", "-c:a", "pcm_s16le", "-f", "hash", "-"],
                            text=True).strip()


def tracks(path, audio=2):
    data = json.loads(check_output(["ffprobe", "-v", "error", "-show_entries",
                                    "stream=codec_type,width,height,channels,channel_layout,sample_rate:stream_tags=language",
                                    "-of", "json", path]))
    streams = [(s["codec_type"], s.get("width"), s.get("height"), s.get("channels"),
                s.get("channel_layout"), s.get("sample_rate"), s.get("tags", {}).get("language", "und"))
               for s in data["streams"]]
    if len(streams) != audio + 3:
        raise ValueError(streams)
    def extract(*args):
        return check_output(["ffmpeg", "-v", "error", "-xerror", "-i", path, *args, "-"])
    hashes = extract("-map", "0:v", "-map", "0:a", "-c", "copy", "-f", "streamhash")
    subs = [extract("-map", f"0:s:{i}", "-f", "srt") for i in range(2)]
    if len(hashes.splitlines()) != audio + 1 or not all(subs):
        raise ValueError("missing stream data")
    return streams, hashes, subs


def summarize(times, **details):
    # Fail fast on errors. Only complete, verified pairs get a summary.
    medians = list(map(median, times))
    print(json.dumps(dict(**details, errors=0, rounds=len(times[0]), median=medians,
                          ranges=[[min(t), max(t)] for t in times], speedup=medians[0]/medians[1])), flush=True)


def compare(binaries, root, name, ext, count, rounds):
    times = [[], []]
    video = name == "long.mp4"
    source = root / name
    pcm = decoded_audio(source) if (name, ext) in (("wav", "flac"), ("flac", "wav")) else None
    if video:
        expected = tracks(source)
    for n in range(rounds):
        with TemporaryDirectory() as temp:
            out = [Path(temp) / str(i) for i in range(2)]
            for i in (n % 2, 1 - n % 2):
                if name == "same":
                    out[i].mkdir()
                    (out[i] / "旅行照片 3.jpg").write_bytes(b"locked")
                flag = "--convert" if video else "--bench-batch"
                log = check_output([binaries[i], flag, source, ext, out[i]], text=True, timeout=600)
                value = re.search(r"（([0-9.]+) 秒）" if video else r"ms=([0-9.]+)", log)[1]
                if name == "same":
                    guard = out[i] / "旅行照片 3.jpg"
                    if guard.read_bytes() != b"locked":
                        raise ValueError("overwritten output")
                    guard.unlink()
                times[i].append(float(value) * (1000 if video else 1))
            if video:
                if tracks(out[1] / "long.mkv") != expected:
                    raise ValueError("media stream, language, subtitle text or timing changed")
            else:
                files = sorted(p.name for p in out[0].iterdir())
                if (len(files) != count or files != sorted(p.name for p in out[1].iterdir())
                        or any(not f.endswith("." + ext) or not (out[1]/f).stat().st_size for f in files)):
                    raise ValueError("missing output")
                if not all(filecmp.cmp(out[0]/f, out[1]/f, shallow=False) for f in files):
                    raise ValueError("different file bytes")
                if pcm and decoded_audio(out[1]) != pcm:
                    raise ValueError("decoded PCM changed")
            if n == 0 and not video:
                digest = hashlib.sha256()
                for f in files:
                    digest.update(f.encode())
                    digest.update(hashlib.sha256((out[1] / f).read_bytes()).digest())
            print(name, ext, n + 1, times[0][-1], times[1][-1], "files=", count, "errors=0", flush=True)
    summarize(times, case=name, target=ext, count=count, ms=times,
              sha256=expected[1].decode().splitlines() if video else digest.hexdigest(),
              **({"pcm_sha256": pcm} if pcm else {}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--audio-only", action="store_true", help="benchmark actual WAV/FLAC/MP3 conversions only")
    parser.add_argument("--icons", action="store_true", help="include 3,000 thumbnail-sized PNGs and 300 same-name JPEG outputs")
    parser.add_argument("--webp", action="store_true", help="also check 600 PNG and 120 JPEG inputs to WebP")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    binaries = [args.before.resolve(), args.after.resolve()]
    with TemporaryDirectory() as temp:
        root = Path(temp)
        if args.audio_only:
            audio_fixtures(root)
            for name, ext, count in (("wav", "flac", 240), ("flac", "wav", 60), ("wav", "mp3", 240)):
                compare(binaries, root, name, ext, count, args.rounds)
            raise SystemExit(0)
        generate(root, icons=args.icons)
        if args.icons:
            compare(binaries, root, "icons", "jpg", 3000, args.rounds)
            compare(binaries, root, "same", "jpg", 300, args.rounds)
        compare(binaries, root, "long.mp4", "mkv", 1, args.rounds)
        compare(binaries, root, "small", "jpg", 600, args.rounds)
        compare(binaries, root, "hd", "png", 120, args.rounds)
        if args.webp:
            compare(binaries, root, "small", "webp", 600, args.rounds)
            compare(binaries, root, "hd", "webp", 120, args.rounds)
