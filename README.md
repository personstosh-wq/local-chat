# Local Chat

Talk to the models on the laptop, from the phone or from Windows. One Flutter app for both, and a small service on
the laptop that does the work and keeps the chats, so both show the same conversations.

- `lib/` the app. `platform/` holds the Android and Windows pieces laid over what `flutter create` makes in CI.
- `service/` the laptop side, plain Python: `server.py` (chats, answers, access code), `tools.py` (files, web search,
  Ollama), `transcribe.py` and `voice_worker.py` (Whisper). `install.ps1` installs or updates it.

**How it fits together.** The service listens on 127.0.0.1:8484 only. `tailscale serve` carries the phone to it, so
nothing is open to the house network or the internet. Every request needs the access code, made on the laptop on first
start and shown in the Windows app's Settings; it is typed into the phone once.

**What leaves the laptop.** Nothing, unless Web is on: then the search words go to the search service and opened pages
are downloaded. Photos, files and speech stay between the phone and the laptop.

**Building.** GitHub Actions, "Build Local Chat", on this repo's own runners. Needs the secrets
`ANDROID_KEYSTORE_BASE64` and `ANDROID_KEYSTORE_PASSWORD`. Tests: `test/` in CI; `service/test_service.py` on the laptop.

Details and decisions: `HANDOFF.md`.
