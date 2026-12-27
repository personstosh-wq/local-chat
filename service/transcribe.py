#!/usr/bin/env python3
"""Turn a recording into text with OpenAI's Whisper model, entirely on this laptop.

usage:
  python transcribe.py <sound or video file> [--out transcript.txt] [--language en] [--cpu]
  python transcribe.py --download        one time, needs the internet: fetch the model (about 1.6 GB)

Transcribing makes no connection at all: the library is told to work offline, and the recording
is only read, never changed. Local Chat runs this for you when you attach a recording; it can
also be run by hand.

Where things live (outside the synced folder, because they are large):
  C:\\Users\\<you>\\.whisper\\lib      the faster-whisper library and the graphics-card libraries
  C:\\Users\\<you>\\.whisper\\models   the model

Prints one JSON object per line so another program can follow along:
  {"info": {...}}   length of the recording, language, graphics card or processor
  {"seg": [start seconds, end seconds, "text"]}   once per sentence or so
  {"done": {...}}   or   {"error": "what went wrong"}
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

HOME = Path(os.environ.get("WHISPER_HOME") or Path.home() / ".whisper")
LIB, MODELS = HOME / "lib", HOME / "models"
MODEL = "large-v3-turbo"   # OpenAI's fast large model


def say(**obj) -> None:
    print(json.dumps(obj), flush=True)


def clock(seconds: float) -> str:
    s = int(seconds)
    return f"{s // 3600}:{s % 3600 // 60:02d}:{s % 60:02d}" if s >= 3600 else f"{s // 60}:{s % 60:02d}"


def setup(offline: bool) -> None:
    if not (LIB / "faster_whisper").is_dir():
        raise RuntimeError(f"Whisper is not installed (nothing in {LIB})")
    sys.path.insert(0, str(LIB))
    for d in (LIB / "nvidia" / "cublas" / "bin", LIB / "nvidia" / "cudnn" / "bin"):  # graphics-card libraries
        if d.is_dir():
            os.add_dll_directory(str(d))
            os.environ["PATH"] = str(d) + os.pathsep + os.environ.get("PATH", "")
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
    os.environ["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
    if offline:
        os.environ["HF_HUB_OFFLINE"] = "1"


def load(device: str, offline: bool):
    from faster_whisper import WhisperModel
    kind = "float16" if device == "cuda" else "int8"
    return WhisperModel(MODEL, device=device, compute_type=kind, download_root=str(MODELS), local_files_only=offline)


def read_sound(path: Path):
    """The sound track of a recording or video as Whisper wants it: one channel, 16,000 samples a second.
    Done here rather than by the Whisper library, whose own reader does not work with the current decoder."""
    import av
    import numpy as np
    chunks = []
    with av.open(str(path)) as box:
        track = next((s for s in box.streams if s.type == "audio"), None)
        if track is None:
            raise RuntimeError("there is no sound track in this file")
        shaper = av.AudioResampler(format="s16", layout="mono", rate=16000)
        for frame in box.decode(track):
            chunks.extend(f.to_ndarray().reshape(-1) for f in shaper.resample(frame))
        chunks.extend(f.to_ndarray().reshape(-1) for f in shaper.resample(None))  # what is left inside the resampler
    if not chunks:
        raise RuntimeError("no sound could be read from this file")
    return np.concatenate(chunks).astype(np.float32) / 32768.0


FRAME = 800          # a twentieth of a second at 16,000 samples a second
SILENT = 3e-4        # below this level (about -70 dB) a twentieth of a second counts as silence
MIN_SOUND = 0.2      # a line needs at least this many seconds of actual sound behind it


def sound_map(sound):
    """Running count of non-silent twentieths of a second, for asking how much sound lies between two times."""
    import numpy as np
    n = len(sound) // FRAME
    if n == 0:
        return np.zeros(1, dtype=np.int64)
    level = np.sqrt(np.mean(np.square(sound[:n * FRAME].reshape(n, FRAME)), axis=1))
    return np.concatenate(([0], np.cumsum(level > SILENT)))


def seconds_of_sound(counts, start: float, end: float) -> float:
    last = len(counts) - 1
    a = min(last, max(0, int(start * 16000 / FRAME)))
    b = min(last, max(a, int(end * 16000 / FRAME) + 1))
    return float(counts[b] - counts[a]) * FRAME / 16000


def run(sound, device: str, language: str | None):
    """Yield ("info", dict) once, then ("seg", start, end, text) for each piece, and ("skipped", n) at the end.
    Whisper sometimes writes a stock phrase ("Thank you.") over a stretch of silence, with full confidence; a line
    whose stretch of the recording holds no sound is left out."""
    counts, skipped = sound_map(sound), 0
    model = load(device, offline=True)
    segments, info = model.transcribe(sound, language=language, beam_size=5, vad_filter=False,
                                      condition_on_previous_text=False)  # False: one misheard line cannot snowball
    yield ("info", {"duration": round(info.duration, 1), "language": info.language,
                    "device": "graphics card" if device == "cuda" else "processor"})
    for s in segments:
        text = s.text.strip()
        if not text:
            continue
        if seconds_of_sound(counts, s.start, s.end) < MIN_SOUND:
            skipped += 1
            continue
        yield ("seg", round(s.start, 2), round(s.end, 2), text)
    yield ("skipped", skipped)


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass
    ap = argparse.ArgumentParser(description="Transcribe a recording on this laptop with Whisper.")
    ap.add_argument("file", nargs="?")
    ap.add_argument("--out", help="also write the transcript, with times, to this text file")
    ap.add_argument("--language", help="two-letter code such as en or es; left out, Whisper works it out")
    ap.add_argument("--cpu", action="store_true", help="use the processor even if the graphics card is free")
    ap.add_argument("--download", action="store_true", help="fetch the model (needs the internet), then stop")
    args = ap.parse_args()
    try:
        setup(offline=not args.download)
        if args.download:
            MODELS.mkdir(parents=True, exist_ok=True)
            load("cpu", offline=False)
            say(done={"downloaded": MODEL, "to": str(MODELS)})
            return 0
        if not args.file:
            ap.error("give a sound or video file")
        path = Path(args.file)
        if not path.is_file():
            raise RuntimeError(f"{path} is not a file")
        started, lines, info, why_cpu, skipped = time.time(), [], {}, "", 0
        sound = read_sound(path)
        for device in (["cpu"] if args.cpu else ["cuda", "cpu"]):
            try:
                for item in run(sound, device, args.language):
                    if item[0] == "info":
                        info = item[1]
                        if why_cpu:
                            info["note"] = why_cpu
                        say(info=info)
                    elif item[0] == "skipped":
                        skipped = item[1]
                    else:
                        _, start, end, text = item
                        lines.append(f"[{clock(start)}] {text}")
                        say(seg=[start, end, text])
                break
            except Exception as exc:
                if device == "cpu" or lines:   # nothing left to fall back to, or it failed part-way
                    raise
                why_cpu = f"the graphics card could not be used ({type(exc).__name__}: {str(exc)[:160]}), so the processor did it"
        took = time.time() - started
        if args.out:
            head = (f"Transcript of {path.name}\n"
                    f"Length {clock(info.get('duration', 0))}, language {info.get('language', '?')}, made by Whisper "
                    f"({MODEL}) on this laptop.\n"
                    "Speech recognition mishears things, names above all: check quotes against the recording.\n\n")
            body = "\n".join(lines) if lines else "(No speech was found in this recording.)"
            Path(args.out).write_text(head + body + "\n", encoding="utf-8")
        say(done={"seconds": round(took, 1), "duration": info.get("duration", 0), "lines": len(lines), "skipped": skipped,
                  "device": info.get("device", ""), "out": args.out or ""})
        return 0
    except Exception as exc:
        say(error=f"{type(exc).__name__}: {exc}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
