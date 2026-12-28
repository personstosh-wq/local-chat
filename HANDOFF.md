# Handoff

## Wake on LAN, with no button (app 1.0.19, service 1.9, Dec 28 2026)

The owner: "since wake on lan work fine on my laptop, can you build that into the service?" and then "don't make
it a button, just if it receives a request and it doesn't answer, then try and wake it".

- A phone on Tailscale cannot reach a sleeping computer, but another computer in the same house can. So the
  wake signal is sent by whichever other computer answers.
- Service: `wake.py`. `GET /v1/status` has `wake`, this computer's wired and Wi-Fi card addresses (Windows:
  `Get-NetAdapter -Physical`, read once in the background at start). `POST /v1/wake {"mac": [...]}` sends the
  magic packet for up to six addresses out of every house network card (never loopback or Tailscale), ports 9
  and 7, three times. It needs the access code like everything else. Tests: `tests/wake_test.py` (16 checks;
  the packets go to a listener on this computer, never onto the network).
- App: remembers each computer's card addresses (`AppStore.macs`) from when it last answered. When the
  computer in use does not answer at all (`Box.unreached`; not a wrong code, not "awake but the service is
  stopped"), `Chats._autoWake` asks another computer that answers and has service 1.9 to send the signal,
  then asks the sleeper every 5 s for 90 s. The red line reads "Waking NAME. This can take a minute.", and
  after a miss "A wake signal was sent and it did not answer." A second try waits 3 minutes.
- "In use" (`_wanted`) = the computer the open chat lives on, or with no chat open the one chosen for new
  chats. A computer nobody is using is left asleep.
- Limits: both computers must be on the same house network; the sleeper must have answered this device once
  since 1.9 (so its addresses are known); with every computer asleep nobody can send the signal; a computer
  that is shut down, not asleep, wakes only if its firmware allows that.
- Not run on a device. Never sent onto a real network by me.

## Tray icon on Windows, Dec 28 2026 (Claude on windows-laptop)

The owner asked for Local Chat to sit in the tray the way Action Desk does.

- `platform/windows/flutter_window.cpp` and `.h` are this repo's copies of Flutter 3.27.0's generated files with a
  tray icon added; `build.yml` copies them over the generated ones (and stops if the generated files are not the
  71 and 33 lines these were made from, so a Flutter change cannot slip by).
- The X hides the window to the tray and the app keeps running. A click on the icon brings it back. Right-click:
  Open Local Chat, Exit. The first hide shows a one-time balloon (remembered in `HKCU\Software\LocalChat`).
- `--minimized` now starts with only the tray icon. If the icon cannot be added it falls back to the old
  behaviour (minimized on the taskbar; the X closes).
- `platform/windows/one_at_a_time.h`: one copy at a time. A second start shows the first copy's window and ends.
  Needed because a hidden window made a second copy easy to start by accident.
- The updater ends the app with `exit(0)`, which skips the icon's removal; Windows drops the stale icon when the
  pointer passes over it, and the new copy adds its own.
- Not compiled on the laptop (no Flutter or compiler here). No Dart changed.

## Service 1.8: tightened after the first real browsing chats (Dec 27 2026)

From the owner's exported chat: a report listed six sources after opening two (the rest came from search snippets, one figure from a snippet of an unrelated outlet, hardened to "reports confirm"); a small model gave next week's forecast as this week's; small models said "visit the site yourself" instead of opening another result; the compacted summary lost every link.

- **Connection pinned** (`browser._connect`): the name is looked up once and the browser connects to the address it checked; no proxy. Closes the gap the laptop's review found.
- **Rules** (`browser.RULES`): open before relying on a snippet, list only opened pages as sources, search or read on before answering from part 1, open every relevant result when asked to be thorough, keep a source's own certainty, quote exactly.
- **"What was read" line** (`Run.coverage`), made by code and added as the last note of every web answer: pages opened, parts read of parts available, and which links in the answer were never opened.
- **Dates:** the system line now spells out the next seven days.
- **Compact prompt:** keeps the address of every page relied on.
- Tests: `browser_test.py` 41, `loop_test.py` 22, on the Linux box. Real pages still open over HTTPS with the pinned connection. Not yet run with a real model.

## Copy or save a whole chat (app 1.0.17, Dec 27 2026)

Owner's ask, to send a chat for review: the More menu of a chat has **Copy whole chat** and **Save chat as a file**. Both give Markdown from `chatAsText` in `lib/services/export.dart`: title, computer, model, then each message with its attached file names, every step and note, the reasoning (quoted) and the answer. Save uses the file picker's save dialog (`.md`); on Windows the app writes the file itself. Unit-tested text; the save dialog itself has not run on a device.

## Text browser for the model (service 1.7, Dec 27 2026; an experiment, no app change)

Owner's idea: instead of teaching a model to drive Chrome, give it a browser built for it. It runs in the service, on the computer that runs the model; the apps only show the steps.

- **`service/browser.py`** (standard library only): downloads a page, strips scripts and styles, and hands the model plain text in parts (2,500 / 3,500 / 5,000 characters for the 8K / 16K / 32K memory sizes). Every link is numbered, `Tide tables [12]`. Menu, footer and sidebar links go in one `SITE MENU` line at the end; a run of link-only lines becomes one `LINKS:` line, cut at 20.
- **Tools with Web on:** `web_search` plus `open_page(url)`, `follow_link(number)`, `read_more(part?)`, `find_on_page(text)`, `go_back()`, `fill_form(form?, text)`. `read_page` is no longer offered but still answers as `open_page`.
- **State:** one `Browser` per chat in `BROWSERS` (memory only, 20 chats): current page, eight pages of history, cookies. Gone on a service restart or when a chat moves to the other computer.
- **Limits in `server.py`:** `MAX_STEPS = 14` per message, or sooner when tool results outgrow the model's memory (`Run.room`). While browsing only the newest three page views stay whole (`Run.lighten`); in the saved chat only the last one. Each step is a note, `Step 3. Followed link 12, ...`, which both apps already show live and under the answer.
- **Refusals, on purpose:** `open_page` takes only an address a search returned or the person typed (links on a page go by number, so a page cannot name an address for the model to open). No private addresses, before or after a redirect: this computer, the house network, Tailscale. Only GET search boxes are filled, 200 characters at most; no POST, no password forms. No scripts. A site that answers 401/403/429 is reported and not retried.
- **Tests, in `service/tests/`:** `python tests/browser_test.py .` (39 checks against a stand-in site, no model needed) and `python tests/loop_test.py .` (19 checks: the real service with a scripted stand-in for Ollama walking a site). Both passed on the Linux box. Three real public pages were opened by hand. Not yet run with a real model.

## Chats carried between computers (app 1.0.16, service 1.6; Dec 27 2026)

Owner's ask: chats persist and can go on with another computer when theirs is off. The device is the carrier.

- **Service 1.6:** `GET /v1/chats/<id>/whole` gives `{"chat": everything, "pictures": [ids]}`. `PUT /v1/images/<id>` takes a JPEG under its id (kept if already there). `POST /v1/chats/import` with `{"chat": ...}` takes a whole chat: same id, same `updated`; 409 if this computer holds a newer copy or is answering in it. No machine talks to another machine.
- **App:** after every refresh `_carryAll` copies each changed chat whole to `seen/whole_<id>.json` and its pictures to `seen/pics/` (index in `seen/carried.json`), so a chat written from another device is here too. `Chats.move(cid, to)` sends pictures, then the chat, then removes the copy on the old computer if it answers. `choose()` on a model of the other computer now moves the open chat instead of starting a new one (falls back to the old behaviour if either service is older than 1.6: `Box.carries`). The offline notice over a chat gets a "Continue on NAME" button (`Chats.elsewhere`). A new chat no longer starts on a computer that is off while another answers (`cur`).
- **One home:** `_oneHome` at every refresh: a chat on two computers keeps the newer copy; on a tie, the one this device moved it to (`moved` in settings). The other is removed with the ordinary DELETE, which the service keeps in its `deleted` folder. `list` shows a chat once.
- **Limit:** a chat can only be carried from a device that copied its latest state while the old computer was reachable.
- Run: the three routes with two real copies of the service on the Linux box (15 checks, no Ollama). App: CI tests with two stand-in services, including the first computer going off, the move, and its return. Not run on a device or between the two real machines.

## Keyboard after leaving and coming back (app 1.0.15; Dec 28 2026)

Owner on Android: after going to another app and back, the keyboard's space was on screen but blank. The message box kept the cursor across the trip, so nothing asked Android for the keyboard again. `_ComposerState` now watches the app's lifecycle on phones: it drops the cursor when the app leaves the front (remembering that it had it) and takes it back 350 ms after return, which shows the keyboard afresh. Windows is untouched. Compiled and tested in CI only; the fix itself can only be seen on a phone.

## Live reasoning folded away (app 1.0.14; Dec 27 2026)

While an answer is being written with Think on, the reasoning no longer scrolls on screen. It sits behind a folded "Thinking..." line (`_writing` in `chat_screen.dart`), the same line a finished answer has; a tap opens it and it keeps filling.

## How busy each computer is (app 1.0.13, service 1.5; Dec 27 2026)

- `service/usage.py`: processor, graphics card and memory as percents. Windows reads the performance counters Task Manager reads (PDH through ctypes: `GPU Engine(*)\Utilization Percentage`, summed per engine, largest wins), so it is the same code for the NVIDIA laptop and the Radeon machine. Sampled every 2 s, and only while somebody asked in the last 30 s. `install.ps1` copies it.
- `GET /v1/use` gives `{"use": {"cpu", "gpu", "ram"}}`; `/v1/status` carries the same. A figure that cannot be read is left out.
- App: the line per computer under the chat list shows three small green icons with percents in place of the word Connected (`_Computers` in `chat_list.dart`, asks every 4 s while on screen and the app is in front). An older service answers 404 once and is not asked again: that computer keeps the word Connected.

## Hidden models, speed, thinking (app 1.0.12, service 1.4; Dec 27 2026)

- **Hide a model:** Settings, each computer's card, "Models in the menu": a box per model. Saved on the device only (`hidden` in `local_chat.json`, entries "computer id, tab, model"). `Box.offered(keep)` is what the menu lists; the model a chat already uses always stays, a hidden model is never where a new chat starts, and with all hidden all are offered.
- **Speed:** service 1.4 writes `data/speeds.json` after each answer that did not fail and wrote 20 tokens or more (Ollama's `eval_count / eval_duration`, thinking tokens included), and `/v1/status` adds `speed` to that model. The app shows it as "42 tok/s" on the model's line in the menu and in Settings. An older service sends none, so nothing shows.
- **Thinking:** `thinks` per model comes from Ollama's capabilities (since service 1.1). The Think button has been disabled for a model without it since 1.0.5; Settings now also says "Can think" or "No thinking" per model.

## Two computers (app 1.0.9, service 1.3; Dec 27 2026)

His ask: "we are going to have two machine running LLMs, my laptop and one of these radeon machine running windows.
make the app so it's aware of the loaded models per machine." His three picks: ONE chat list for both computers;
picking a model on the other computer starts a NEW chat there; each computer goes by its own name.

- **Settings are a list of computers** (`AppStore.machines`, saved as JSON under `machines`): id, name (optional),
  address, access code. Old settings (one `address` + `code`) count as the first computer, id `m1`, so nothing has to
  be typed again. A Windows app that finds the service installed beside it adds "this computer" by itself (id
  `local`, 127.0.0.1, code read from the service folder) and shows its code for the other devices; the other computer
  is added under Settings, "Add a computer". So the app on the laptop can list the desktop and the other way round.
- **`Api` is per computer** (`Api(machine)`), no longer static. **`Box`** in `chats.dart` holds one computer's side:
  chats, models, web, online, loaded/loading/unloading. `Chats.I.cur` is the computer in use: the one the open chat
  lives on (`chat['at']`, set by the app, never sent), else the one last chosen (`machine` in settings). The old
  getters (`c.models`, `c.online`, `c.loaded`...) read `cur`, so most screens did not change.
- **One list**: `Chats.I.list` joins every computer's chats, newest first; each row says its computer when there are
  two. A computer that is off keeps its chats in the list from the copy on the device.
- **Model menu**: per computer a line "name · In memory: X" (or Loading, Disconnected), its models, and "Unload
  from name". Menu values are "id TAB model". `choose(model:, machine:)`: other computer than the open chat's means
  the chat is left alone, a new empty one is opened there, a line says so, and only that computer is asked to load.
  One model at a time is per computer: the two never unload each other.
- **Bottom of the chat list**: one green/red line per computer.
- **Standing instructions** are kept by each computer; with two, Settings has an "On" dropdown.
- **Service 1.3** (`service/server.py`): `/v1/status` gained `name` (the computer's own name, `socket.gethostname()`),
  and its messages say "this computer" instead of "the laptop". The app works with 1.2 too: it then shows the name
  from the address. Each computer needs `service\install.ps1` run on it; the second one also needs Ollama, the
  service's port carried by `tailscale serve` like the laptop's, and its own access code (never on the board).
- Not built: moving a chat from one computer to the other. Attached files live on the computer they were sent to.
- Tests: `chats_test.dart` runs two stand-in services (own names, own memory, new chat on the other, one off);
  `look_test.dart` draws two computers on phone, E-ink and window (`look-*-two-*.png`). Not run on a device.

## Honest "Loading", connection line, Dec 27 2026 (Claude on linux-playground; app only)

The owner's asks. No service change.

- "Loading" shows only while a model is really being read in. The app asks `/status` afresh before it requests a swap
  and when the model menu opens (`Chats.seeMemory`), never asks for a model that is already the only one in memory,
  and drops a `loading` name that is already in `loaded`.
- The size is gone from the "In memory" line: Ollama's figure was wrong on the laptop (windows-laptop's finding).
- Chat list, bottom line: green "Connected" or red "Disconnected" for the computer, in place of "Settings / Connected
  to the laptop". A tap still opens Settings (gear at the right). No color on E-ink.
- Empty chat says "Ask anything."

## Model in memory, Dec 27 2026 (Claude on linux-playground; service 1.2)

The owner asked to see which model the laptop has loaded, to be able to unload it, and for choosing another model to
swap to it, with only one in memory at a time.

- **Service 1.2** (`service/`): `/status` adds `loaded` (name, `size`, `gpu` in bytes), `loading`, `unloading`,
  `switch_error`. New `POST /v1/model` with `{"model": name}` makes that the one model in memory, `{"model": ""}` empties
  it. It answers at once and works in its own thread holding the GPU lock, so an answer asked for meanwhile waits.
  Refused (409) while an answer is being written, a recording is being read, or another switch is going. Swapping on
  send was already there (`unload_others`) and is unchanged.
  **Run on the Linux box against a stand-in for Ollama only (14 checks), not against real Ollama.** The laptop's agent
  needs to pull, run `service\install.ps1`, and try one load, one swap and one unload with real models.
- **Changed by windows-laptop the same day:** `POST /v1/model` also takes `ctx`, and the app sends its memory size
  (`Chats.switchTo`). Without it the model was read in at Ollama's own size and read in again on the first message.
  The Dart line is not compiled.
- **App**: tap the model name. The menu's first line says what is in memory and how big; the loaded model has a chip
  mark; "Unload from memory" is at the bottom. Choosing a model that is not loaded asks the laptop to swap to it right
  away (`Chats.choose` then `switchTo`, watched every 2 s until done). The top bar shows the chip mark when the chosen
  model is loaded and a busy mark during a swap. With an older service (no `loaded` in `/status`) none of this shows.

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
