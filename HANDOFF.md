# Handoff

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
