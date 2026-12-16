#!/usr/bin/env python3
"""Local KT recordings for macOS."""
import argparse
from datetime import datetime
import math
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile

BASE = Path(__file__).resolve().parent
LIB = Path(os.environ.get("KT_DIR", "~/Music/KT")).expanduser().resolve()
CAPTURE = BASE / "bin/kt-capture"
ASR = BASE / "bin/kt-asr"
MODEL = BASE / "models/ggml-dragonfly-q5_0.bin"
VAD = BASE / "models/ggml-silero-v6.2.0.bin"
MEMO_SYNC_APP = Path.home() / "Applications/KT Memo Sync.app"
FFMPEG = ["ffmpeg", "-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe"]


class Error(Exception):
    pass


def stamp(seconds):
    h, remainder = divmod(int(seconds), 3600)
    return f"{h:02}:{remainder // 60:02}:{remainder % 60:02}"


def srt_time(cs):
    return f"{stamp(cs // 100)},{cs % 100:02}0"


def position(value):
    if not re.fullmatch(r"(?:\d+:){0,2}\d+(?:\.\d+)?", value):
        raise argparse.ArgumentTypeError("Use seconds, MM:SS or HH:MM:SS")
    parts = [float(n) for n in value.split(":")]
    if any(n >= 60 for n in parts[1:]) or not math.isfinite(parts[0]):
        raise argparse.ArgumentTypeError("Invalid time")
    return sum(n * 60**i for i, n in enumerate(reversed(parts)))


def duration(path):
    p = subprocess.run(["ffprobe", "-v", "error", "-protocol_whitelist", "file",
                        "-show_entries", "format=duration", "-of", "csv=p=0", path],
                       capture_output=True, text=True)
    try:
        seconds = float(p.stdout)
        return seconds if math.isfinite(seconds) and seconds > 0 else 0
    except ValueError:
        return 0


def session(title):
    slug = re.sub(r"[^\w.-]+", "-", title.strip(), flags=re.UNICODE).strip("-.")[:55] or "KT"
    LIB.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = datetime.now().strftime("%Y-%m-%d_%H-%M-%S") + "_" + slug
    folder = LIB / name
    suffix = 1
    while True:
        try:
            folder.mkdir(mode=0o700)
            return folder
        except FileExistsError:
            suffix += 1
            folder = LIB / f"{name}-{suffix}"


def title_of(audio):
    return audio.stem if audio.parent == LIB else audio.parent.name


def transcript_name(audio, lang):
    prefix = f"{audio.name}." if audio.parent == LIB else ""
    return f"{prefix}transcript.{lang}.txt"


def recordings():
    paths = []
    if LIB.exists():
        for folder in LIB.iterdir():
            if folder.is_symlink() or folder.name.startswith("."):
                continue
            if folder.is_file() and folder.suffix.lower() == ".m4a" and folder.stat().st_size:
                paths.append(folder)
                continue
            if not folder.is_dir():
                continue
            for name in ("audio.m4a", "capture.caf"):
                path = folder / name
                if path.is_file() and path.stat().st_size > 0:
                    paths.append(path)
                    break
    return sorted(paths, key=lambda p: p.stat().st_mtime_ns, reverse=True)


def resolve(target):
    files = recordings()
    if target == "latest":
        target = "1"
    if target.isdecimal() and 1 <= int(target) <= len(files):
        return files[int(target) - 1]
    if not target.isdecimal():
        matches = [p for p in files if target.casefold() in title_of(p).casefold()]
        if len(matches) == 1:
            return matches[0]
        if len(matches) > 1:
            raise Error("Several recordings match. Use the number from 'kt list'.")
    if not files:
        raise Error("No recordings yet. Start with 'kt record \"My KT\"'.")
    raise Error("Recording not found. Use 'kt list' to see recording numbers.")


def latest_text(audio):
    candidates = (audio.parent / transcript_name(audio, lang) for lang in ("auto", "te", "hi", "en"))
    return max((p for p in candidates if p.is_file()), key=lambda p: p.stat().st_mtime_ns, default=None)


def encode(source, folder):
    audio = folder / "audio.m4a"
    temp = folder / ".encoding.m4a"
    # Preserve capture.caf if conversion is interrupted or storage runs out.
    subprocess.run(FFMPEG + ["-n", "-i", source, "-map", "0:a:0", "-vn", "-map_metadata", "-1",
                            "-af", "aformat=channel_layouts=mono,dynaudnorm=f=250:g=19:m=6:b=1",
                            "-ar", "32000", "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart", temp],
                   check=True)
    if not duration(temp):
        raise Error("No playable audio was encoded.")
    temp.replace(audio)
    print(f"Saved  {audio}", flush=True)
    return audio


def record(args):
    if not CAPTURE.is_file():
        raise Error("Recording helper missing. Run install.sh again.")
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        raise Error("FFmpeg is missing. Run 'brew install ffmpeg'.")
    folder = session(args.title)
    raw = folder / "capture.caf"
    print(f"Session  {folder}", flush=True)
    if args.source != "mic":
        print("Includes all Mac audio. Use headphones to reduce echo and silence notifications.", flush=True)
    # An interactive Ctrl+C reaches both the terminal and capture helper. Let
    # the helper drain the last buffers before beginning conversion.
    proc = subprocess.Popen([CAPTURE, args.source, raw, str(args.duration)])
    old = signal.signal(signal.SIGINT, lambda *_: proc.send_signal(signal.SIGINT))
    try:
        status = proc.wait()
    finally:
        signal.signal(signal.SIGINT, old)
    if status:
        if raw.exists() and raw.stat().st_size > 4096:
            raise Error(f"Recording stopped early. Partial audio is at {raw}")
        if raw.exists():
            raw.unlink()
        folder.rmdir()
        raise Error("Capture failed. Check 'kt doctor' and macOS Privacy & Security settings.")
    try:
        audio = encode(raw, folder)
    except (Exception, KeyboardInterrupt):
        print(f"Unconverted audio is at {raw}", file=sys.stderr)
        raise
    raw.unlink()
    if not args.no_transcribe:
        transcribe(audio, args)


def decode(audio, args, txt, srt):
    """Stream FFmpeg into one model process. Flush each passage to disk."""
    cmd = FFMPEG + ["-i", audio, "-map", "0:a:0", "-ac", "1", "-ar", "16000", "-f", "f32le", "-"]
    engine = [ASR, MODEL, VAD, args.lang, args.prompt]
    total = stamp(duration(audio))
    count = 0
    with subprocess.Popen(cmd, stdout=subprocess.PIPE) as ff:
        try:
            with subprocess.Popen(engine, stdin=ff.stdout, stdout=subprocess.PIPE,
                                  text=True, encoding="utf-8", errors="replace") as asr:
                ff.stdout.close()
                try:
                    for line in asr.stdout:
                        start, end, text = line.rstrip("\n").split("\t", 2)
                        start, end = int(start), int(end)
                        text = text.strip()
                        if not text:
                            continue
                        count += 1
                        print(f"[{stamp(start // 100)}] {text}", file=txt, flush=True)
                        print(f"{count}\n{srt_time(start)} --> {srt_time(end)}\n{text}\n", file=srt, flush=True)
                        if sys.stderr.isatty():
                            print(f"\rTranscribed through {stamp(end // 100)} / {total}", end="", file=sys.stderr, flush=True)
                    if asr.wait():
                        raise Error("Speech engine failed. Try KT_CPU=1 kt transcribe to run on the CPU.")
                finally:
                    if asr.poll() is None:
                        asr.terminate()
            if ff.wait():
                raise Error("FFmpeg could not decode the recording.")
        finally:
            if ff.poll() is None:
                ff.terminate()
            if sys.stderr.isatty():
                print(file=sys.stderr)
    if not count:
        raise Error("No speech detected. Check the audio with 'kt play'. The recording is preserved.")


def transcribe(audio, args):
    if not all(p.is_file() for p in [ASR, MODEL, VAD]):
        raise Error("Missing local model or speech engine. Run install.sh again.")
    print(f"Transcribing locally with Dragonfly ({args.lang})  {audio.name}", flush=True)
    with tempfile.TemporaryDirectory(dir=audio.parent, prefix=".asr-") as work:
        text = Path(work) / transcript_name(audio, args.lang)
        subs = text.with_suffix(".srt")
        with text.open("w", encoding="utf-8") as txt, subs.open("w", encoding="utf-8") as srt:
            decode(audio, args, txt, srt)
        for path in (subs, text):
            path.replace(audio.parent / path.name)
    print(f"Text   {audio.parent / text.name}\nSRT    {audio.parent / subs.name}")


def doctor():
    print(f"Recordings             {LIB}")
    ok = True
    for name, item in [("FFmpeg", shutil.which("ffmpeg")), ("FFprobe", shutil.which("ffprobe")),
                       ("Playback", shutil.which("ffplay")), ("Recorder", CAPTURE),
                       ("Speech engine", ASR), ("Dragonfly", MODEL), ("Silero", VAD)]:
        found = item and Path(item).is_file()
        ok = ok and bool(found)
        print(f"{name:23}{'ready' if found else 'missing'}")
    sys.stdout.flush()
    if CAPTURE.exists() and subprocess.run([CAPTURE, "--status"]).returncode:
        ok = False
    print("Mac audio permission   requested on first use of --both or --system")
    if not ok:
        raise Error("Check the items above before recording.")


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(prog="kt", description="Record, transcribe and replay KTs locally.",
        epilog='Example  kt record "Login API" --both --lang te')
    commands = parser.add_subparsers(dest="cmd", metavar="command")
    rec = commands.add_parser("record", help="record until Enter or Ctrl+C, then transcribe")
    rec.add_argument("title", nargs="?", default="KT")
    check = commands.add_parser("check", help="check audio levels for five seconds without saving")
    for p in (rec, check):
        source = p.add_mutually_exclusive_group()
        for name, help_text in [("mic", "default microphone only (default)"), ("both", "microphone and all Mac audio"),
                                ("system", "all Mac audio only")]:
            source.add_argument("--" + name, dest="source", action="store_const", const=name, help=help_text)
        p.set_defaults(source="mic")
    rec.add_argument("--duration", type=position, help="stop after seconds, MM:SS, or HH:MM:SS")
    rec.add_argument("--no-transcribe", action="store_true", help="save audio only")
    tr = commands.add_parser("transcribe", help="transcribe a recording or import a local audio/video file")
    for p in [rec, tr]:
        p.add_argument("-l", "--lang", choices=["auto", "te", "hi", "en"], default="auto",
                       help="main language, including mixed English (default: auto per passage)")
        p.add_argument("--prompt", default="", help="spelling hints, e.g. 'SQLite, Redis, GraphQL'")
    play = commands.add_parser("play", help="play a recording (default latest)")
    play.add_argument("--from", dest="start", type=position, default=0, help="start at seconds, MM:SS, or HH:MM:SS")
    play.add_argument("--speed", type=float, default=1, help="playback speed from 0.5 to 2")
    read = commands.add_parser("read", help="print the most recent transcript for a recording")
    for p in [play, read, tr]:
        p.add_argument("target", nargs="?", default="latest",
                       help="number from 'kt list', unique title fragment or latest" +
                            (", or a local file to import" if p is tr else ""))
    commands.add_parser("list", help="list recordings, newest first")
    commands.add_parser("memos", help="set up, change or stop automatic copies from Apple Voice Memos")
    commands.add_parser("doctor", help="check local tools and microphone status without recording")
    args = parser.parse_args()
    if not args.cmd:
        parser.print_help()
    elif args.cmd == "doctor":
        doctor()
    elif args.cmd == "memos":
        if not MEMO_SYNC_APP.is_dir():
            raise Error("KT Memo Sync is missing. Run install.sh again.")
        subprocess.run(["open", MEMO_SYNC_APP], check=True)
    elif args.cmd == "check":
        if args.source != "system":
            print("Speak into the microphone.", flush=True)
        if args.source != "mic":
            print("Play sound on the Mac during this check.", flush=True)
        sys.exit(subprocess.call([CAPTURE, args.source, "--check", "5"]))
    elif args.cmd == "record":
        if args.duration == 0:
            raise Error("Duration must be positive.")
        args.duration = args.duration or 0
        record(args)
    elif args.cmd == "list":
        print(LIB)
        files = recordings()
        if not files:
            print("No recordings yet.")
        for index, audio in enumerate(files, 1):
            status = "transcript" if latest_text(audio) else "audio"
            print(f"{index:3}  {stamp(duration(audio))}  {status:10}  {title_of(audio)}")
    elif args.cmd == "transcribe":
        source = Path(args.target).expanduser()
        if source.is_file():
            source = source.resolve()
            if source.parent == LIB and source.suffix.lower() == ".m4a":
                audio = source
            elif source.parent.parent == LIB and source.name in ("audio.m4a", "capture.caf"):
                audio = source
            else:
                audio = encode(source, session(source.stem))
        else:
            audio = resolve(args.target)
        transcribe(audio, args)
    elif args.cmd == "read":
        text = latest_text(resolve(args.target))
        if not text:
            raise Error("No transcript saved yet. Run 'kt transcribe' for this recording.")
        print(text.read_text(encoding="utf-8"), end="")
    elif args.cmd == "play":
        audio = resolve(args.target)
        if not 0.5 <= args.speed <= 2:
            raise Error("Use --speed between 0.5 and 2.")
        if args.start >= duration(audio):
            raise Error("Start time is past the end of this recording.")
        print(f"Playing  {title_of(audio)}  from {stamp(args.start)}  ·  Ctrl+C to stop", flush=True)
        subprocess.run(["ffplay", "-nodisp", "-autoexit", "-loglevel", "error", "-ss", str(args.start),
                        "-af", f"atempo={args.speed}", str(audio)], check=True)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
    except (Error, OSError, subprocess.CalledProcessError) as exc:
        sys.exit(f"kt: {exc}")
