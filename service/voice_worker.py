#!/usr/bin/env python3
"""Turns short spoken messages into text. Stays loaded between messages; the service starts and stops it.
On the processor, so the chat model keeps its place on the graphics card. One file path a line in, one JSON object a
line out: {"ready": true}, then {"text": "..."} or {"error": "..."} for each path."""
import json
import sys
from pathlib import Path

import transcribe as t

sys.stdin.reconfigure(encoding="utf-8")
sys.stdout.reconfigure(encoding="utf-8")


def say(**d) -> None:
    print(json.dumps(d), flush=True)


try:
    t.setup(offline=True)
    from faster_whisper import WhisperModel
    model = WhisperModel(t.MODEL, device="cpu", compute_type="int8", cpu_threads=8, download_root=str(t.MODELS),
                         local_files_only=True)
except Exception as exc:
    say(error=f"{type(exc).__name__}: {exc}")
    sys.exit(1)
say(ready=True)
for line in sys.stdin:
    try:
        sound = t.read_sound(Path(line.strip()))
        counts = t.sound_map(sound)
        parts, _ = model.transcribe(sound, language="en", beam_size=1, vad_filter=False, condition_on_previous_text=False)
        say(text=" ".join(s.text.strip() for s in parts if t.seconds_of_sound(counts, s.start, s.end) >= t.MIN_SOUND))
    except Exception as exc:
        say(error=f"{type(exc).__name__}: {exc}")
