#!/usr/bin/env python3
"""Local Chat service: runs on the laptop, holds the chats, and talks to Ollama for the Local Chat apps.

The phone and the Windows app are only windows onto this program. It answers on 127.0.0.1 alone; the phone reaches it
through "tailscale serve", so nothing listens on the house network or the internet. Every request needs the access
code from service.json (the Windows app shows it; it is typed into the phone once).

With web search off nothing leaves the laptop. With it on, the search words the model writes go to Serper and opened
pages are downloaded from here by the text browser (browser.py), one small step at a time. Attached files, photos and recordings are never sent anywhere.

An answer is made here whether or not the app is still listening: a phone that loses its signal picks the answer up
where it left off. One answer at a time, and one model in memory at a time.

  python server.py [--port 8484] [--data folder]
"""
from __future__ import annotations

import argparse
import base64
import ctypes
import hmac
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import browser
import tools
import usage
import wake

VERSION = "1.9"
HERE = Path(__file__).resolve().parent
PREFERRED = "gemma4:26b-a4b-it-qat"
CONTEXTS = [8192, 16384, 32768]
AUDIO_EXT = {".mp3", ".wav", ".m4a", ".aac", ".flac", ".ogg", ".opus", ".wma", ".aif", ".aiff",
             ".mp4", ".mov", ".m4v", ".mkv", ".webm", ".avi"}
MAX_UPLOAD = 60_000_000
MAX_RECORDING = 2_000_000_000
REPLY_RESERVE = 1500     # tokens kept free for the answer
IMAGE_TOKENS = 300       # rough cost of one picture
ID = re.compile(r"^[a-z0-9]{8,40}$")
COMPACT_PROMPT = (
    "Write a summary of this whole conversation so far. It will replace the conversation so that we can carry on "
    "with less memory, so it must stand on its own. Keep every name, number, date, place and decision exactly as "
    "given. Describe each photo or document I attached and what we learned from it. Keep any standing instructions "
    "or preferences I gave. End with what we were doing most recently and anything still unanswered. Write plain "
    "notes, 400 words at most. Keep the full web address of every page an answer relied on, and say when a figure "
    "came from a page that could be wrong for the question (a different week, a different place). Do not add "
    "anything that was not said.")

MAX_STEPS = 14           # searches and browser steps for one message; after that the model must answer
VIEWS_KEPT = 3           # page views the model keeps in full while it browses; older ones are cut short
BROWSERS: dict[str, browser.Browser] = {}   # one per chat, in memory only

DATA = HERE / "data"


class Problem(Exception):
    """Something to tell the person using the app, in plain words."""
    def __init__(self, text: str, status: int = 400):
        super().__init__(text)
        self.status = status


# ---------------------------------------------------------------- files

def write_json(path: Path, obj) -> None:
    """Written beside the old file and swapped in, so a crash never leaves half a chat."""
    tmp = path.with_suffix(f".{secrets.token_hex(4)}.tmp")
    tmp.write_text(json.dumps(obj, ensure_ascii=False), encoding="utf-8")
    for tries in range(10):
        try:
            os.replace(tmp, path)
            return
        except PermissionError:  # Windows: somebody is reading it this very moment
            if tries == 9:
                tmp.unlink(missing_ok=True)
                raise
            time.sleep(0.05)


def read_json(path: Path, default=None):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def new_id() -> str:
    return f"{int(time.time()):x}{secrets.token_hex(5)}"


def log(text: str) -> None:
    """What happened, never what was said."""
    path = DATA / "service.log"
    try:
        if path.exists() and path.stat().st_size > 1_000_000:
            os.replace(path, path.with_suffix(".old.log"))
        with path.open("a", encoding="utf-8") as f:
            f.write(f"{datetime.now():%Y-%m-%d %H:%M:%S}  {text}\n")
    except OSError:
        pass


def access_code() -> str:
    path = DATA / "service.json"
    d = read_json(path, {}) or {}
    if not d.get("code"):
        letters = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # no I, O, 0 or 1 to mix up
        raw = "".join(secrets.choice(letters) for _ in range(12))
        d["code"] = f"{raw[:4]}-{raw[4:8]}-{raw[8:]}"
        write_json(path, d)
    return d["code"]


def bare(code: str) -> str:
    return re.sub(r"[^A-Z0-9]", "", code.upper())


# ---------------------------------------------------------------- chats

LOCK = threading.RLock()


def chat_path(cid: str) -> Path:
    if not ID.match(cid):
        raise Problem("No such chat.", 404)
    return DATA / "chats" / f"{cid}.json"


def load_chat(cid: str) -> dict:
    c = read_json(chat_path(cid))
    if c is None:
        raise Problem("That chat is no longer there.", 404)
    return c


def save_chat(c: dict, touch: bool = True) -> None:
    if touch:
        c["updated"] = time.time()
    write_json(chat_path(c["id"]), c)


def new_chat() -> dict:
    c = {"id": new_id(), "title": "", "created": time.time(), "updated": time.time(), "model": "", "ctx": 16384,
         "web": False, "used": 0, "messages": [], "shown": [], "urls": []}
    save_chat(c)
    return c


def list_chats() -> list[dict]:
    out = []
    for p in (DATA / "chats").glob("*.json"):
        c = read_json(p)
        if c and c.get("id"):
            out.append({k: c.get(k) for k in ("id", "title", "updated", "model")} | {"count": len(c["shown"])})
    return sorted(out, key=lambda c: -c["updated"])


def public(c: dict) -> dict:
    """A chat as the app sees it: what was said, without the full text of documents."""
    run = RUN if RUN and RUN.cid == c["id"] and not RUN.over else None
    return {k: c.get(k) for k in ("id", "title", "updated", "model", "ctx", "web", "used", "shown")} | {
        "running": bool(run), "run": run.rid if run else ""}


def pictures_of(c: dict) -> list[str]:
    """Every picture a chat refers to, by id."""
    ids = [i for m in c.get("messages", []) for i in m.get("image_ids", [])]
    ids += [i for s in c.get("shown", []) for f in s.get("files", []) for i in f.get("images", [])]
    return sorted({str(i) for i in ids if ID.match(str(i))})


def whole(cid: str) -> dict:
    """A chat with everything in it, for a device to keep, so the chat can be carried to another computer."""
    with LOCK:
        c = load_chat(cid)
        return {"chat": c, "pictures": pictures_of(c)}


def take_chat(d: dict) -> dict:
    """A whole chat brought here from another computer by a device that kept it. It keeps its id and its time.
    A copy already here stays if it is the newer one. Pictures are sent before it, each under its own id."""
    c = d.get("chat")
    if not isinstance(c, dict) or not ID.match(str(c.get("id", ""))):
        raise Problem("That chat could not be read.")
    if not isinstance(c.get("messages"), list) or not isinstance(c.get("shown"), list):
        raise Problem("That chat could not be read.")
    if not all(isinstance(m, dict) and m.get("role") in ("system", "user", "assistant", "tool") for m in c["messages"]):
        raise Problem("That chat could not be read.")
    if not all(isinstance(s, dict) for s in c["shown"]):
        raise Problem("That chat could not be read.")
    try:
        new = {"id": str(c["id"]), "title": " ".join(str(c.get("title") or "").split())[:120],
               "created": float(c.get("created") or time.time()), "updated": float(c.get("updated") or time.time()),
               "model": str(c.get("model") or ""), "ctx": int(c.get("ctx") or 16384), "web": bool(c.get("web")),
               "used": int(c.get("used") or 0), "messages": c["messages"], "shown": c["shown"],
               "urls": [str(u) for u in c.get("urls") or []][:500]}
    except (TypeError, ValueError):
        raise Problem("That chat could not be read.") from None
    with LOCK:
        if RUN and RUN.cid == new["id"] and not RUN.over:
            raise Problem("This computer is writing an answer in that chat. Wait for it, or stop it first.", 409)
        have = read_json(chat_path(new["id"]))
        if have and float(have.get("updated") or 0) > new["updated"]:
            raise Problem("This computer already has a newer copy of that chat.", 409)
        save_chat(new, touch=False)
        missing = [i for i in pictures_of(new) if not (DATA / "images" / f"{i}.jpg").is_file()]
    log(f"chat brought here: {new['id']} {len(new['shown'])} items, {len(missing)} pictures missing")
    return public(new) | {"missing": missing}


def title_from(text: str, files: list[dict]) -> str:
    line = " ".join(text.split()) or (files[0]["name"] if files else "New chat")
    return line if len(line) <= 60 else line[:57].rsplit(" ", 1)[0] + "..."


# ---------------------------------------------------------------- attachments

FILES: dict[str, dict] = {}   # uploads not yet sent with a message


def save_image(b64: str) -> str:
    iid = new_id()
    (DATA / "images" / f"{iid}.jpg").write_bytes(base64.b64decode(b64))
    return iid


def load_image(iid: str) -> str | None:
    try:
        return base64.b64encode((DATA / "images" / f"{iid}.jpg").read_bytes()).decode("ascii")
    except OSError:
        return None


def file_card(f: dict) -> dict:
    return {k: f.get(k) for k in ("id", "name", "kind", "note", "state", "stage", "error")} | {"images": f.get("images", [])[:1]}


def take_file(name: str, path: Path) -> dict:
    """Read an upload for the model. A recording is written down in the background; the app asks how far it is."""
    f = {"id": new_id(), "name": name, "kind": "", "note": "", "text": "", "images": [], "state": "ready", "stage": "",
         "error": "", "at": time.time()}
    if path.suffix.lower() in AUDIO_EXT:
        f.update(kind="recording", state="working", stage="waiting")
        FILES[f["id"]] = f
        threading.Thread(target=write_down, args=(f, path), daemon=True).start()
        return f
    try:
        a = tools.read_attachment(path)
    except ValueError as exc:
        raise Problem(f"{name} was not attached: {exc}.") from exc
    finally:
        path.unlink(missing_ok=True)
    f.update(kind=a.kind, note=a.note, text=a.text, images=[save_image(i) for i in a.images])
    FILES[f["id"]] = f
    return f


def write_down(f: dict, path: Path) -> None:
    try:
        with GPU:  # not while the model is answering; the model leaves memory first
            f["stage"] = "making room"
            tools.unload_others("")
            f["stage"] = "loading Whisper"
            out = DATA / "transcripts" / f"{Path(f['name']).stem[:80]} {datetime.now():%Y-%m-%d %H%M%S}.txt"
            transcribe(path, out=out, news=lambda s: f.update(stage=s))
        f.update(text=out.read_text(encoding="utf-8"), state="ready", stage="")
    except Exception as exc:
        f.update(state="failed", error=str(exc))
    finally:
        path.unlink(missing_ok=True)


class Voice:
    """Whisper, kept loaded for ten minutes after the last spoken message, so that only the first one waits for it."""
    def __init__(self):
        self.lock, self.proc, self.used = threading.Lock(), None, 0.0

    def start(self) -> None:   # caller holds the lock
        self.used = time.time()
        if self.proc and self.proc.poll() is None:
            return
        exe = Path(sys.executable).with_name("python.exe")
        self.proc = subprocess.Popen([str(exe if exe.is_file() else sys.executable), "-X", "utf8", str(HERE / "voice_worker.py")],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
                                     encoding="utf-8", creationflags=0x08000000 if os.name == "nt" else 0)
        d = self.read()
        if not d.get("ready"):
            self.end()
            raise RuntimeError(d.get("error") or "Whisper did not start")

    def read(self) -> dict:
        while True:
            line = self.proc.stdout.readline()
            if not line:
                return {}
            try:
                return json.loads(line)
            except ValueError:
                continue

    def warm(self) -> None:
        with self.lock:
            try:
                self.start()
            except (RuntimeError, OSError) as exc:
                log(f"voice: {exc}")

    def text(self, path: Path) -> str:
        with self.lock:
            self.start()
            self.proc.stdin.write(f"{path}\n")
            self.proc.stdin.flush()
            d = self.read()
            self.used = time.time()
            if "text" not in d:
                self.end()
                raise RuntimeError(d.get("error") or "Whisper stopped")
            return d["text"].strip()

    def end(self) -> None:
        if self.proc:
            self.proc.kill()
            self.proc = None

    def rest(self) -> None:
        if self.proc and time.time() - self.used > 600 and self.lock.acquire(blocking=False):
            try:
                self.end()
            finally:
                self.lock.release()


VOICE = Voice()


def transcribe(path: Path, out: Path | None = None, news=None) -> str:
    exe = Path(sys.executable).with_name("python.exe")
    args = [str(exe if exe.is_file() else sys.executable), "-X", "utf8", str(HERE / "transcribe.py"), str(path)]
    if out:
        args += ["--out", str(out)]
    lines, error, done, length = [], "", False, 0.0
    proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL,
                            creationflags=0x08000000 if os.name == "nt" else 0)
    for raw in proc.stdout:
        try:
            ev = json.loads(raw.decode("utf-8", errors="replace"))
        except ValueError:
            continue
        if "info" in ev:
            length = float(ev["info"].get("duration") or 0)
        elif "seg" in ev:
            lines.append(ev["seg"][2])
            if news and length:
                news(f"transcribing {min(99, int(100 * ev['seg'][1] / length))}%")
        elif "done" in ev:
            done = True
        elif "error" in ev:
            error = ev["error"]
    proc.wait()
    if not done:
        raise RuntimeError(error or "Whisper stopped before it finished")
    return " ".join(lines).strip()


# ---------------------------------------------------------------- one answer

GPU = threading.Lock()          # held while the model answers or Whisper reads a recording
RUN: "Run | None" = None


class Run:
    """One answer being written. The words are kept here, so an app can join late or come back."""

    def __init__(self, chat: dict, model: str, web: bool, ctx: int, compact: bool = False, think: bool = False):
        self.cid, self.rid = chat["id"], new_id()
        self.model, self.web, self.ctx, self.compact = model, web, ctx, compact
        self.think = think and not compact   # reason first, in a field of its own; slower
        self.thought = ""
        self.events: list[dict] = []
        self.cond = threading.Condition()
        self.stop = threading.Event()
        self.over = False
        self.reply, self.notes, self.extra = "", [], []
        self.opened: dict = {}     # pages the browser opened for this answer
        self.searched = False
        self.resp = None

    def say(self, t: str, **more) -> None:
        with self.cond:
            self.events.append({"t": t, **more})
            if t in ("done", "error"):
                self.over = True
            self.cond.notify_all()

    def halt(self) -> None:
        self.stop.set()

    # -- the work, in its own thread
    def go(self) -> None:
        awake(True)
        start = time.time()
        last, error = None, ""
        try:
            with GPU:
                last, error = self.ask()
        except Exception as exc:
            log("run: " + traceback.format_exc(limit=3).replace("\n", " | "))
            error = f"{type(exc).__name__}: {exc}"
        finally:
            awake(False)
        try:
            with LOCK:
                self.finish(last, error, time.time() - start)
        except Exception as exc:
            log("finish: " + traceback.format_exc(limit=3).replace("\n", " | "))
            self.say("error", s=f"The answer could not be saved: {exc}")

    def finish(self, last: dict | None, error: str, took: float) -> None:
        stopped = self.stop.is_set()
        if not error:
            note_speed(self.model, last)
        try:
            c = load_chat(self.cid)
        except Problem:
            self.say("done", used=0, seconds=0)
            return
        text = self.reply.strip()
        if self.compact:
            if error or stopped or not last or not text:
                self.say("error", s=(error + " " if error else "") + "The chat was not compacted; nothing has changed.")
                return
            before, pictures = c["used"], any(m.get("image_ids") for m in c["messages"])
            c["messages"] = [m for m in c["messages"] if m["role"] == "system"][:1] + [
                {"role": "user", "content": "Summary of our conversation so far (the full text was removed to save memory):\n\n" + text},
                {"role": "assistant", "content": "Understood. I will carry on from that summary."}]
            c["used"] = last.get("eval_count", len(text) // 3) + 60
            line = f"Compacted: the model now works from this summary (about {c['used']:,} tokens instead of {before:,})."
            if pictures:
                line += " It can no longer see the earlier photos; attach them again if you need them looked at."
            c["shown"].append({"role": "compact", "text": text, "notes": [line], "time": time.time(), "model": self.model})
        else:
            line = self.coverage(text) if text else ""
            if line:
                self.notes.append(line)
            self.lighten(1)   # what stays in the chat: the last page view in full, the earlier ones cut short
            if text or self.extra:
                c["messages"] += self.extra
            if text:
                c["messages"].append({"role": "assistant", "content": text})
            if last:
                c["used"] = last.get("prompt_eval_count", 0) + last.get("eval_count", 0) or c["used"]
            item = {"role": "assistant", "text": text, "notes": self.notes, "time": time.time(), "model": self.model,
                    "seconds": round(took, 1)}
            if self.thought.strip():   # shown folded away; never sent back to the model
                item["thinking"] = self.thought.strip()[:60000]
            if stopped:
                item["stopped"] = True
            if error:
                item["error"] = error
            elif not text and not stopped:
                item["error"] = "The model gave an empty answer. Try again."
            c["shown"].append(item)
        save_chat(c)
        log(f"answer: {self.model} {took:.0f}s web={self.web} think={self.think} {'stopped' if stopped else 'error' if error else 'ok'}")
        if error:
            self.say("error", s=error)
        else:
            self.say("done", used=c["used"], seconds=round(took, 1))

    def payload(self) -> dict:
        c = load_chat(self.cid)
        sees = tools.can_see(self.model)
        messages, hidden = [], False
        for m in c["messages"]:
            m = dict(m)
            ids = m.pop("image_ids", None)
            if ids and sees:
                m["images"] = [i for i in map(load_image, ids) if i]
            elif ids:
                hidden = True
            messages.append(m)
        if hidden:
            self.note(f"{self.model} reads text only, so it does not see the pictures in this chat.")
        if self.compact:
            messages.append({"role": "user", "content": COMPACT_PROMPT})
        now = datetime.now()
        # Small models get "this week" wrong (Dec 27 2026: a forecast for Jan 4 to 8 given as this week), so the
        # coming days are spelled out.
        days = ", ".join(f"{d:%a %b} {d.day}" for d in (now + timedelta(days=k) for k in range(1, 8)))
        rules = (tools.WEB_RULES if self.web else tools.DATE_RULES).format(
            today=f"{now:%A, %B} {now.day}, {now.year} (the next seven days are {days})")
        if messages and messages[0]["role"] == "system":
            messages[0]["content"] += "\n\n" + rules
        else:
            messages.insert(0, {"role": "system", "content": rules})
        # Qwen told not to think writes its reasoning into the answer; told to think, it keeps it in its own field.
        # gpt-oss always reasons in its own field, and is fine either way.
        p = {"model": self.model, "stream": True, "think": self.think or self.model.lower().startswith("qwen"),
             "messages": messages, "options": {"num_ctx": self.ctx}}
        if self.web:
            p["tools"] = tools.WEB_TOOLS[:1] + browser.TOOLS
            messages[0]["content"] += browser.RULES
        self.urls = set(c.get("urls", []))
        # Addresses the person wrote may be opened too, as well as the ones a search returned.
        self.given = {browser.tidy(u) for s in c["shown"] if s.get("role") == "user" for u in browser.typed(str(s.get("text", "")))}
        self.room = max(9000, (self.ctx - int(c.get("used") or 0) - REPLY_RESERVE) * 3 - 3000)   # characters of results
        return p

    def lighten(self, keep: int) -> None:
        """Page views pile up as the model browses. All but the newest few are cut to their first lines, so a long
        walk through a site does not push the question out of the model's memory."""
        views = [m for m in self.extra if m.get("role") == "tool" and m.get("tool_name") in browser.NAMES
                 and len(m.get("content", "")) > 700]
        for m in views[:-keep] if keep else views:
            m["content"] = m["content"][:500] + "\n[The rest of this earlier page view was dropped to save memory. Open the page again if you need it.]"

    def note(self, line: str) -> None:
        self.notes.append(line)
        self.say("note", s=line)

    def ask(self) -> tuple[dict | None, str]:
        p = self.payload()
        base, calls = p["messages"], 0
        try:
            loaded = tools.loaded_models()
            if self.model not in loaded:
                self.say("info", s="Loading the model. The first time after a restart takes a few minutes...")
            tools.unload_others(self.model)
            while not self.stop.is_set():
                content, wants, last, thinking = "", [], None, False
                req = urllib.request.Request(tools.HOST + "/api/chat", data=json.dumps(p).encode("utf-8"),
                                             headers={"Content-Type": "application/json"})
                try:
                    with urllib.request.urlopen(req, timeout=1800) as resp:
                        for raw in resp:
                            if self.stop.is_set():
                                return None, ""   # closing the connection makes Ollama stop writing
                            d = json.loads(raw)
                            if d.get("error"):
                                return None, str(d["error"])
                            msg = d.get("message", {})
                            if msg.get("thinking"):
                                if not thinking and not content:
                                    thinking = True
                                    self.say("info", s="Thinking...")
                                if self.think:
                                    self.thought += msg["thinking"]
                                    self.say("thought", s=msg["thinking"])
                            if msg.get("content"):
                                content += msg["content"]
                                self.reply += msg["content"]
                                self.say("piece", s=msg["content"])
                            wants += msg.get("tool_calls") or []
                            if d.get("done"):
                                last = d
                                break
                except urllib.error.HTTPError as exc:
                    body = exc.read().decode("utf-8", errors="replace")
                    try:
                        body = json.loads(body).get("error", body)
                    except ValueError:
                        pass
                    if "tools" in p and "does not support tools" in str(body):
                        p.pop("tools")
                        self.note("This model cannot use web search; answering without it.")
                        continue
                    if p.get("think") and "does not support thinking" in str(body):
                        p["think"] = False
                        self.note("This model cannot think first; answering without it.")
                        continue
                    return None, f"Ollama reported a problem: {str(body)[:400]}"
                if last is None:
                    return None, "The model stopped without finishing."
                if not wants or "tools" not in p:
                    return last, ""
                self.extra.append({"role": "assistant", "content": content, "tool_calls": wants})
                if content.strip():   # words written before a search are not the answer
                    self.reply = ""
                    self.say("clear")
                if self.thought and not self.thought.endswith("\n\n"):
                    self.thought += "\n\n"
                for w in wants:
                    if self.stop.is_set():
                        return None, ""
                    calls += 1
                    fn = w.get("function") or {}
                    self.say("info", s=browser.DOING.get(fn.get("name", ""), "Searching the web..."))
                    result, line = self.tool(fn)
                    self.extra.append({"role": "tool", "tool_name": fn.get("name", ""), "content": result})
                    self.note(f"Step {calls}. {line}")
                self.lighten(VIEWS_KEPT)
                p["messages"] = base + self.extra
                held = sum(len(m.get("content", "")) for m in self.extra if m.get("role") == "tool")
                if calls >= MAX_STEPS or held > self.room:
                    self.note(f"Stopped after {calls} steps (" + ("the limit for one message" if calls >= MAX_STEPS
                              else "the model's memory is nearly full") + "); answering from what it has.")
                    p.pop("tools")
                    # Without this a model that wanted one more search can come back with nothing at all.
                    p["messages"] = p["messages"] + [{"role": "user", "content":
                        "(No more searches or pages are available for this message. Answer now from the results above.)"}]
            return None, ""
        except urllib.error.URLError:
            return None, "Ollama is not running on this computer. Start Ollama, then try again."

    def tool(self, call: dict) -> tuple[str, str]:
        name, args = call.get("name", ""), call.get("arguments") or {}
        if isinstance(args, str):
            try:
                args = json.loads(args)
            except ValueError:
                args = {}
        try:
            if name == "web_search":
                query = " ".join(str(args.get("query", "")).split())[:300]
                text, links = tools.web_search(query, tools.serper_key())
                self.searched = True
                self.urls.update(links)
                with LOCK:
                    c = load_chat(self.cid)
                    c["urls"] = sorted(self.urls)[-400:]
                    save_chat(c)
                sites = list({tools.site(u): tools.as_link(u) for u in reversed(links)}.values())[::-1]
                return text, f'Searched the web for "{query}": ' + (", ".join(sites[:6]) or "no results")
            if name in browser.NAMES:
                b = BROWSERS.get(self.cid)
                if b is None:
                    while len(BROWSERS) >= 20:   # the oldest chat's browser goes
                        BROWSERS.pop(next(iter(BROWSERS)))
                    b = BROWSERS[self.cid] = browser.Browser()
                b.part_chars = 2500 if self.ctx <= 8192 else 3500 if self.ctx <= 16384 else 5000
                try:
                    return self.step(b, name, args)
                finally:
                    if b.page is not None:   # what this answer really opened, for the line under it
                        self.opened[b.page.url] = b.page
            return f"There is no tool called {name}.", f"The model asked for an unknown tool ({name})"
        except tools.WebError as exc:
            return f"The search failed: {exc}.", f"The search failed: {exc}"
        except browser.BrowseError as exc:
            return (f"That did not work: {exc}. Try another link or another search result.",
                    f"{browser.DOING.get(name, 'A step')[:-3]} failed: {exc}")

    def coverage(self, text: str) -> str:
        """One plain line, made by this program and not by the model: how much was really read, and which links in
        the answer were never opened. Dec 27 2026: a report listed six sources after opening two of them."""
        if not self.opened and not self.searched:
            return ""
        cited = []
        for u in re.findall(r"\]\((https?://[^)\s]+)\)|(?<![(\[])\b(https?://[^\s)>\]]+)", text):
            u = (u[0] or u[1]).rstrip(".,;")
            if u not in cited:
                cited.append(u)
        seen = {browser.tidy(u) for u in self.opened}
        missed = [u for u in cited if browser.tidy(u) not in seen]
        parts = sum(len(p.parts) for p in self.opened.values())
        read = sum(len(p.read) for p in self.opened.values())
        line = (f"What was read: {len(self.opened)} page{'s' if len(self.opened) != 1 else ''} opened, "
                f"{read} of {parts} parts read." if self.opened else "What was read: no page was opened; this answer rests on search snippets alone.")
        if missed:
            line += (f" {len(missed)} of the {len(cited)} links in the answer were not opened: "
                     + ", ".join(tools.as_link(u) for u in missed[:8]) + ("..." if len(missed) > 8 else ""))
        return line

    def step(self, b, name: str, args: dict) -> tuple[str, str]:
        if name in ("open_page", "read_page"):
            url = str(args.get("url", "")).strip()
            t = browser.tidy(url)
            if not t or (t not in {browser.tidy(u) for u in self.urls} and t not in self.given):
                # Only an address a search returned or the person wrote. A page cannot talk the model into
                # opening an address of the page's choosing; links on a page are followed by number.
                return ("That address did not come from a search result or from me, so it was not opened. "
                        "Search first and open one of the links returned, or use follow_link with a link's "
                        "number on the page you are reading."), f"Did not open {url[:90]} (not from a search result or from you)"
            return b.open(url if re.match(r"(?i)https?://", url) else "https://" + url)
        if name == "follow_link":
            return b.follow(args.get("number", args.get("link", "")))
        if name == "read_more":
            return b.more(args.get("part"))
        if name == "find_on_page":
            return b.find(str(args.get("text", args.get("query", ""))))
        if name == "go_back":
            return b.back()
        return b.fill(args.get("form"), str(args.get("text", "")))


def awake(on: bool) -> None:
    """Keep the laptop from going to sleep in the middle of an answer. Only for this thread, only while it runs."""
    if os.name == "nt":
        ctypes.windll.kernel32.SetThreadExecutionState(0x80000001 if on else 0x80000000)


def speeds() -> dict:
    d = read_json(DATA / "speeds.json", {})
    return d if isinstance(d, dict) else {}


def note_speed(model: str, last: dict | None) -> None:
    """Remembers how fast a model wrote its last answer, in tokens a second, as Ollama measured it.
    Very short answers are left out: their figure says little."""
    try:
        count, nanos = int((last or {}).get("eval_count") or 0), int((last or {}).get("eval_duration") or 0)
        if count < 20 or nanos <= 0:
            return
        d = speeds()
        d[model] = {"tps": round(count / (nanos / 1e9), 1), "time": int(time.time())}
        write_json(DATA / "speeds.json", d)
    except (TypeError, ValueError, OSError):
        pass


def models() -> list[dict]:
    try:
        with urllib.request.urlopen(tools.HOST + "/api/tags", timeout=10) as r:
            names = [m["name"] for m in json.load(r).get("models", [])]
    except (OSError, ValueError, KeyError):
        return []
    names.sort(key=lambda n: (n != PREFERRED, n))
    fast = speeds()
    out = []
    for n in names:
        m = {"name": n, "sees": tools.can_see(n), "thinks": tools.can_think(n)}
        s = fast.get(n)
        if isinstance(s, dict) and s.get("tps"):
            m["speed"] = s["tps"]   # tokens a second in its last answer here
        out.append(m)
    return out


# A model being put into or taken out of memory because an app asked, outside an answer.
SWITCH = {"busy": False, "model": "", "error": ""}


def switch_model(model: str, ctx: int = 16384) -> None:
    """Make `model` the one model in memory, or with "" empty the memory. Answers at once; the work goes on in its
    own thread and /status says how it stands. An answer asked for meanwhile waits its turn behind it."""
    if model and model not in [m["name"] for m in models()]:
        raise Problem("That model is not on this computer.", 404)
    with LOCK:
        if RUN and not RUN.over:
            raise Problem("This computer is still writing an answer. Wait for it, or stop it first.", 409)
        if SWITCH["busy"]:
            raise Problem("This computer is already changing models. Give it a moment.", 409)
        if not GPU.acquire(blocking=False):
            raise Problem("This computer is busy with a recording. Try again when it is done.", 409)
        SWITCH.update(busy=True, model=model, error="")
    threading.Thread(target=_switch, args=(model, ctx if ctx in CONTEXTS else 16384), daemon=True).start()


def _switch(model: str, ctx: int) -> None:   # holds GPU, taken by switch_model
    awake(True)
    try:
        tools.unload_others(model)
        if model and model not in tools.loaded_models():
            tools.load(model, ctx)
    except Exception as exc:
        log("switch: " + traceback.format_exc(limit=3).replace("\n", " | "))
        SWITCH["error"] = f"{model or 'The model'} could not be {'loaded' if model else 'unloaded'}: {exc}"
    finally:
        SWITCH.update(busy=False, model="")
        GPU.release()
        awake(False)


def begin(c: dict, model: str, web: bool, ctx: int, compact: bool = False, think: bool = False) -> Run:
    """Caller holds LOCK."""
    global RUN
    if RUN and not RUN.over:
        raise Problem("This computer is still writing another answer. Wait for it, or stop it first.", 409)
    RUN = Run(c, model, web, ctx, compact, think)
    threading.Thread(target=RUN.go, daemon=True).start()
    return RUN


def send(cid: str, d: dict) -> dict:
    with LOCK:
        c = load_chat(cid)
        key = str(d.get("key") or "")
        if key and any(i.get("key") == key for i in c["shown"][-4:]):   # the same message again after a lost signal
            return public(c)
        if RUN and not RUN.over:
            raise Problem("This computer is still writing another answer. Wait for it, or stop it first.", 409)
        have = models()
        if not have:
            raise Problem("Ollama is not running on this computer, or it has no models.", 503)
        model = d.get("model") or c.get("model") or have[0]["name"]
        if model not in [m["name"] for m in have]:
            raise Problem(f"{model} is not on this computer any more. Choose another model.")
        ctx = int(d.get("ctx") or c.get("ctx") or 16384)
        ctx = ctx if ctx in CONTEXTS else 16384
        web = bool(d.get("web"))
        if web and not tools.serper_key():
            raise Problem("Web search has no key on this computer.")
        if d.get("retry"):
            if not c["shown"] or c["shown"][-1]["role"] != "assistant":
                raise Problem("There is nothing to try again.")
            c["shown"].pop()
            while c["messages"] and c["messages"][-1]["role"] != "user":
                c["messages"].pop()
            if not c["messages"]:
                raise Problem("There is nothing to try again.")
        else:
            text = str(d.get("text") or "").strip()
            atts = []
            for fid in d.get("files") or []:
                f = FILES.get(str(fid))
                if not f:
                    raise Problem("An attached file is no longer on this computer. Attach it again.")
                if f["state"] != "ready":
                    raise Problem(f"{f['name']} is still being transcribed." if f["state"] == "working"
                                  else f"{f['name']} could not be transcribed. Remove it and send again.")
                atts.append(f)
            if not text and not atts:
                raise Problem("There is nothing to send.")
            images = [i for f in atts for i in f["images"]]
            if images and not next(m["sees"] for m in have if m["name"] == model):
                seers = [m["name"] for m in have if m["sees"]]
                raise Problem(f"{model} cannot read pictures."
                              + (f" Choose {' or '.join(seers)} and send again." if seers else ""))
            room = ctx - c["used"] - REPLY_RESERVE - IMAGE_TOKENS * len(images) - len(text) // 3
            budget = max(2000, room * 3)   # characters, at about 3 per token
            total = sum(len(f["text"]) for f in atts)
            parts, cut = [text] if text else [], []
            for f in atts:
                body = f["text"]
                if not body:
                    continue
                if total > budget:
                    keep = max(500, int(len(body) * budget / total))
                    if keep < len(body):
                        cut.append(f"{f['name']}: only the first {keep * 100 // len(body)}% fits in the model's memory.")
                        body = body[:keep] + "\n[the rest of this file was cut off]"
                parts.append(f"--- File: {f['name']} ---\n{body}\n--- End of {f['name']} ---")
            if not c["messages"]:
                try:
                    standing = (DATA / "instructions.txt").read_text(encoding="utf-8").strip()
                except OSError:
                    standing = ""
                if standing:
                    c["messages"].append({"role": "system", "content": standing})
            msg = {"role": "user", "content": "\n\n".join(parts) or "Describe what is attached."}
            if images:
                msg["image_ids"] = images
            c["messages"].append(msg)
            item = {"role": "user", "text": text, "time": time.time(), "key": key, "notes": cut,
                    "files": [{"name": f["name"], "kind": f["kind"], "note": f["note"], "images": f["images"]} for f in atts]}
            c["shown"].append(item)
            c["title"] = c["title"] or title_from(text, item["files"])
            for f in atts:
                FILES.pop(f["id"], None)
        c.update(model=model, web=web, ctx=ctx)
        save_chat(c)
        begin(c, model, web, ctx, think=bool(d.get("think")))
        return public(c)


def compact(cid: str) -> dict:
    with LOCK:
        c = load_chat(cid)
        if not any(m["role"] == "assistant" for m in c["messages"]):
            raise Problem("There is nothing to compact yet.")
        begin(c, c["model"], False, c["ctx"], compact=True)
        return public(c)


# ---------------------------------------------------------------- the door

class Door(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version, sys_version = "LocalChat", ""
    timeout = 120
    code = ""

    def log_message(self, *a) -> None:
        pass

    def answer(self, obj, status: int = 200) -> None:
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        if self.close_connection:
            self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def body(self, limit: int = 2_000_000) -> bytes:
        n = int(self.headers.get("Content-Length") or 0)
        if n < 0 or n > limit:
            self.close_connection = True
            raise Problem("That is too large to send.", 413)
        self.unread = 0
        return self.rfile.read(n)

    def upload(self, suffix: str, limit: int) -> Path:
        """The request body into a temporary file, a piece at a time."""
        n = int(self.headers.get("Content-Length") or 0)
        if n <= 0 or n > limit:
            self.close_connection = True
            raise Problem("That file is empty." if n <= 0 else "That file is too large.", 413)
        fd, name = tempfile.mkstemp(suffix=suffix, dir=DATA / "incoming")
        path, self.unread = Path(name), 0
        try:
            with os.fdopen(fd, "wb") as f:
                while n:
                    chunk = self.rfile.read(min(n, 1 << 20))
                    if not chunk:
                        raise Problem("The upload was cut short. Try again.")
                    f.write(chunk)
                    n -= len(chunk)
            return path
        except BaseException:
            path.unlink(missing_ok=True)
            self.close_connection = True
            raise

    def handle_any(self) -> None:
        self.unread = int(self.headers.get("Content-Length") or 0)
        try:
            given = (self.headers.get("Authorization") or "").removeprefix("Bearer ")
            if not hmac.compare_digest(bare(given).encode(), bare(self.code).encode()):
                time.sleep(0.5)
                raise Problem("The access code is not right.", 401)
            url = urllib.parse.urlsplit(self.path)
            q = dict(urllib.parse.parse_qsl(url.query))
            self.route(self.command, [p for p in url.path.split("/") if p], q)
        except Problem as exc:
            if self.unread:
                self.close_connection = True   # an unread body would be taken for the next request
            self.answer({"error": str(exc)}, exc.status)
        except (ConnectionError, TimeoutError):
            self.close_connection = True
        except Exception as exc:
            log("request: " + traceback.format_exc(limit=4).replace("\n", " | "))
            self.close_connection = True
            try:
                self.answer({"error": f"The Local Chat service had a problem ({type(exc).__name__})."}, 500)
            except OSError:
                pass

    do_GET = do_POST = do_PUT = do_DELETE = handle_any

    def json_body(self) -> dict:
        try:
            d = json.loads(self.body() or b"{}")
        except ValueError:
            d = None
        if not isinstance(d, dict):
            raise Problem("The request could not be read.")
        return d

    def route(self, verb: str, path: list[str], q: dict) -> None:
        match verb, path:
            case "GET", ["v1", "status"]:
                run = RUN if RUN and not RUN.over else None
                self.answer({"version": VERSION, "name": socket.gethostname(), "models": models(), "contexts": CONTEXTS, "web": bool(tools.serper_key()),
                             "busy": run.cid if run else "", "loaded": tools.loaded(),
                             "loading": SWITCH["model"] if SWITCH["busy"] else "",
                             "unloading": SWITCH["busy"] and not SWITCH["model"], "switch_error": SWITCH["error"], "use": usage.read(),
                             "wake": wake.own()})
            case "POST", ["v1", "wake"]:   # wake another computer in this house (wake on LAN)
                given = self.json_body().get("mac")
                macs = [m for m in (wake.tidy(x) for x in (given if isinstance(given, list) else [given])[:6]) if m]
                if not macs:
                    raise Problem("That is not a network card address.")
                cards = wake.send(macs)
                if not cards:
                    raise Problem("This computer has no house network to send the wake signal on.", 503)
                log(f"wake: sent for {len(macs)} address{'es' if len(macs) != 1 else ''} on {cards} card{'s' if cards != 1 else ''}")
                self.answer({"sent": len(macs), "cards": cards})
            case "GET", ["v1", "use"]:   # asked every few seconds while an app shows it; nothing else is looked up
                self.answer({"use": usage.read()})
            case "POST", ["v1", "model"]:
                body = self.json_body()
                try:
                    ctx = int(body.get("ctx") or 16384)
                except (TypeError, ValueError):
                    ctx = 16384
                switch_model(str(body.get("model") or ""), ctx)
                self.answer({"loading": SWITCH["model"] if SWITCH["busy"] else "",
                             "unloading": SWITCH["busy"] and not SWITCH["model"]})
            case "GET", ["v1", "photo-apps"]:
                self.answer({"open": tools.photo_apps_running()})
            case "GET", ["v1", "instructions"]:
                p = DATA / "instructions.txt"
                self.answer({"text": p.read_text(encoding="utf-8") if p.is_file() else ""})
            case "PUT", ["v1", "instructions"]:
                (DATA / "instructions.txt").write_text(str(self.json_body().get("text", ""))[:20000], encoding="utf-8")
                self.answer({})
            case "GET", ["v1", "chats"]:
                self.answer({"chats": list_chats()})
            case "POST", ["v1", "chats"]:
                self.body()
                self.answer(public(new_chat()))
            case "POST", ["v1", "chats", "import"]:
                try:
                    d = json.loads(self.body(60_000_000) or b"{}")
                except ValueError:
                    d = None
                if not isinstance(d, dict):
                    raise Problem("The request could not be read.")
                self.answer(take_chat(d))
            case "GET", ["v1", "chats", cid, "whole"]:
                self.answer(whole(cid))
            case "GET", ["v1", "chats", cid]:
                self.answer(public(load_chat(cid)))
            case "PUT", ["v1", "chats", cid]:
                d = self.json_body()
                with LOCK:
                    c = load_chat(cid)
                    c["title"] = " ".join(str(d.get("title", "")).split())[:120] or c["title"]
                    save_chat(c, touch=False)
                self.answer(public(c))
            case "DELETE", ["v1", "chats", cid]:
                with LOCK:
                    if RUN and RUN.cid == cid and not RUN.over:
                        raise Problem("Stop the answer first.", 409)
                    load_chat(cid)
                    os.replace(chat_path(cid), DATA / "deleted" / f"{cid}.json")   # kept in the deleted folder
                self.answer({})
            case "POST", ["v1", "chats", cid, "send"]:
                self.answer(send(cid, self.json_body()))
            case "POST", ["v1", "chats", cid, "compact"]:
                self.body()
                self.answer(compact(cid))
            case "POST", ["v1", "chats", cid, "stop"]:
                self.body()
                if RUN and RUN.cid == cid and not RUN.over:
                    RUN.halt()
                self.answer({})
            case "GET", ["v1", "chats", cid, "events"]:
                self.events(cid, q)
            case "POST", ["v1", "files"]:
                name = Path(q.get("name", "file").replace("\\", "/")).name[:150] or "file"
                ext = Path(name).suffix.lower()
                p = self.upload(ext if re.fullmatch(r"\.[a-z0-9]{1,8}", ext) else ".bin",
                                MAX_RECORDING if ext in AUDIO_EXT else MAX_UPLOAD)
                self.answer(file_card(take_file(name, p)))
            case "GET", ["v1", "files", fid]:
                if fid not in FILES:
                    raise Problem("That file is no longer on this computer.", 404)
                self.answer(file_card(FILES[fid]))
            case "DELETE", ["v1", "files", fid]:
                f = FILES.pop(fid, None)
                for i in (f or {}).get("images", []):
                    (DATA / "images" / f"{i}.jpg").unlink(missing_ok=True)
                self.answer({})
            case "POST", ["v1", "voice", "ready"]:   # the microphone was tapped: load Whisper while they speak
                self.body()
                threading.Thread(target=VOICE.warm, daemon=True).start()
                self.answer({})
            case "POST", ["v1", "voice"]:
                p = self.upload(".m4a" if q.get("type") != "wav" else ".wav", MAX_UPLOAD)
                try:
                    self.answer({"text": VOICE.text(p)})
                except (RuntimeError, OSError) as exc:
                    raise Problem(f"The recording could not be turned into text: {exc}") from exc
                finally:
                    p.unlink(missing_ok=True)
            case "PUT", ["v1", "images", iid]:   # a picture of a chat being brought here
                if not ID.match(iid):
                    raise Problem("That picture could not be taken.")
                data = self.body(15_000_000)
                if data[:2] != b"\xff\xd8":
                    raise Problem("That picture could not be taken.")
                p = DATA / "images" / f"{iid}.jpg"
                if not p.is_file():
                    tmp = p.with_suffix(".new")
                    tmp.write_bytes(data)
                    os.replace(tmp, p)
                self.answer({})
            case "GET", ["v1", "images", iid]:
                if not ID.match(iid) or not (DATA / "images" / f"{iid}.jpg").is_file():
                    raise Problem("That picture is no longer there.", 404)
                data = (DATA / "images" / f"{iid}.jpg").read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "image/jpeg")
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "private, max-age=31536000")
                self.end_headers()
                self.wfile.write(data)
            case _:
                raise Problem("There is nothing at that address.", 404)

    def events(self, cid: str, q: dict) -> None:
        """The answer as it is written, one JSON object a line, starting after the first `from` events."""
        run = RUN
        if not run or run.cid != cid or (q.get("run") and q["run"] != run.rid):
            raise Problem("That answer has finished.", 410)
        at = max(0, int(q["from"])) if q.get("from", "").isdigit() else 0
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        while True:
            with run.cond:
                if at >= len(run.events) and not run.over:
                    run.cond.wait(10)
                fresh, over = run.events[at:], run.over
            at += len(fresh)
            lines = [json.dumps(e, ensure_ascii=False) for e in fresh] or ['{"t":"wait"}']
            self.wfile.write(("\n".join(lines) + "\n").encode("utf-8"))
            self.wfile.flush()
            if over and at >= len(run.events):
                return


class Server(ThreadingHTTPServer):
    allow_reuse_address = False    # on Windows "reuse" would let a second copy share the port
    daemon_threads = True

    def handle_error(self, request, client_address) -> None:
        pass


def tidy() -> None:
    """Uploads never sent are forgotten after a day."""
    while True:
        time.sleep(60)
        VOICE.rest()
        for fid, f in list(FILES.items()):
            if time.time() - f["at"] > 86400 and f["state"] != "working":
                FILES.pop(fid, None)
                for i in f["images"]:
                    (DATA / "images" / f"{i}.jpg").unlink(missing_ok=True)


def main() -> int:
    global DATA
    ap = argparse.ArgumentParser(description="Local Chat service")
    ap.add_argument("--port", type=int, default=8484)
    ap.add_argument("--data", default=str(DATA))
    a = ap.parse_args()
    DATA = Path(a.data).resolve()
    for d in ("chats", "images", "deleted", "transcripts", "incoming"):
        (DATA / d).mkdir(parents=True, exist_ok=True)
    try:
        srv = Server(("127.0.0.1", a.port), Door)
    except OSError:
        log(f"port {a.port} is taken: another copy is probably running")
        return 1
    for p in (DATA / "incoming").iterdir():   # left over from a crash
        p.unlink(missing_ok=True)
    Door.code = access_code()
    threading.Thread(target=tidy, daemon=True).start()
    wake.own()   # read the card addresses now, so the first status already has them
    log(f"started, version {VERSION}")
    try:
        srv.serve_forever()
    finally:
        VOICE.end()
    return 0


if __name__ == "__main__":
    sys.exit(main())
