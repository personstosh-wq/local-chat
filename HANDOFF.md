# Handoff

## Start minimized, Dec 27 2026 (Claude on linux-playground)

The owner asked for it. `local_chat.exe --minimized` opens the window on the taskbar, not on screen. Done in the Windows
job of `build.yml` by a one-line change to the generated `windows/runner/win32_window.cpp` (the build fails if the line
is not found). Compiled only. The laptop's Startup shortcut can pass the argument and drop its minimizing script.

## Think switch, Dec 27 2026 (Claude on windows-laptop; service 1.1)

The owner asked for a way to turn the model's thinking on, beside Web, knowing it is slower.

- **Service** (`service/`, run on the laptop against real models): `send` takes `think`; the reasoning arrives as
  `thought` events and is saved on the answer as `thinking` (never sent back to the model). `/status` models carry
  `thinks`. Compacting never thinks. After the search limit the model is told to answer from what it has: Inkling 2
  Mini with thinking on came back empty without that.
- **App** (`lib/`, NOT compiled or run: this laptop has no Flutter): a Think chip beside Web in `widgets/composer.dart`
  (setting `think`, greyed for a model that cannot), the reasoning shown in small italics while it arrives
  (`screens/chat_screen.dart`) and folded under "Thinking" on a saved answer (`widgets/message.dart`).
  `test/look_test.dart` now expects both. Needs a build, fixes if the analyzer objects, and staging.
- **Built as 1.0.5 by linux-playground.** One change to fit the Mudita's width: on a screen under 360 wide the Web and
  Think chips drop their icon and check mark and show on or off by fill alone. Wider screens are as written.
- An older app with the newer service is fine: it ignores what it does not know.

## 1.0.3, Dec 27 2026: first build (Claude on linux-playground)

Taken over from windows-laptop. Version is 1.0.<run number>; runs 1 and 2 failed or were cancelled, 3 is the first good one.

- **Signing key** made on the Linux box, not the laptop: NAS `Claude Files/local-chat/keystore/` (PKCS12, alias `upload`,
  password beside it). The two repo secrets hold the same. Certificate SHA-256 starts `e3630512`. If the laptop also has a
  key folder `Apps\Local Chat Signing`, it was never used for a build and can go.
- **Fixed to get a build:** `platform/windows/app_icon.ico` was missing (`.gitignore` hid it; the rule is now `/windows/`),
  and the stand-in service in `test/chats_test.dart` detached the socket after sending headers, which Dart refuses.
- Analyzer clean (3 infos), 6 tests pass, look pictures drawn for E-ink, phone and window. Pinned packages all resolved.
- Staged: NAS `Claude Files/local-chat/latest/` and the updater manifest (`~/bin/update_manifest.py` on the box).
- **Not run on any device.** `record` on Windows, the paste override in the composer and the camera path are unproven.
- Still to do: first run on the phone and on the laptop, then retire `local_chat.pyw` (ask the owner first).

## 1.0, Dec 27 2026 (Claude on windows-laptop)

First version. Replaces the Python window `Apps\Local Chat\local_chat.pyw`, whose file, web and model code lives on in
`service/tools.py`.

- **An answer is made whether or not an app is listening.** `Run` in `server.py` keeps every event; an app follows
  `/events?from=n` and comes back at `n` after a lost signal. A message carries a key, so sending it again after a
  timeout does not ask twice.
- **One answer at a time, one model in memory.** `GPU` is held by the model or by Whisper on a recording.
- **Spoken messages use the processor**, so Gemma is not thrown off the graphics card: about 10 s for a short message,
  15 s for the first (loading starts when the microphone is tapped; Whisper leaves after ten idle minutes).
- **The first answer after a restart takes minutes** (210 s measured): 15 GB read from disk. After that, seconds.
- **Photo programs.** The user's choice: the phone never asks before using the graphics card. On the laptop the app
  asks while Lightroom, Photoshop or Topaz is open, as the old one did (a yes lasts 30 minutes).
- **Pictures in an answer are shown as words**, never fetched: the address could carry the chat to a stranger.
- Deleted chats go to `data\deleted` on the laptop.
- Not carried over from the old window: the tray icon (closing the window loses nothing now) and saving a reply or a
  chat to a file. Old chats were not imported.
