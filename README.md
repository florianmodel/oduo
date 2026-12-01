# Whistle Meet: local meeting transcription

Live transcription of Microsoft Teams, Google Meet, Zoom or any call, running **entirely on your Mac**
with [Cactus Whistle](https://cactuscompute.com/blog/whistle) (a 17 MB open speech model, Apache-2.0).
No audio or text leaves the machine.

- **macOS menu bar app**: captures a meeting app's audio (Teams, Zoom, Webex, Slack, FaceTime, a browser…) plus your mic.
- **Chrome extension**: captures a Google Meet tab plus your mic, with a live side panel.
- Both label speech as **Me** (your mic) and **Others** (the call), and save Markdown to
  `~/Documents/Whistle Transcripts/` while the meeting runs.
- Languages: English, German, French, Spanish, Italian, Dutch, Polish (auto-detected or fixed).

```
 Teams / Zoom app ──ScreenCaptureKit──┐                    ┌─ live text → menu bar window
 Meet tab ─────────chrome.tabCapture──┤  16 kHz PCM over   │
 Microphone ───────────────────────────┤  WebSocket ──────► whistle_server.py ──► Whistle (Cactus engine)
                                       │  127.0.0.1:47865   └─ ~/Documents/Whistle Transcripts/*.md
```

## Setup (once)

```bash
./setup.sh
```

This creates `.venv`, installs `cactus-compute`, downloads the model and builds `build/WhistleMeet.app`.
Needs macOS 14+, Python 3.10+ and Xcode command-line tools.

## Teams (and other desktop apps): menu bar app

1. `open build/WhistleMeet.app` (or drag it to /Applications). A waveform icon appears in the menu bar.
2. Pick the **Meeting app** (Teams is preselected when running), language, optional title and keywords.
3. Press **Start transcribing**. The first time, macOS asks for:
   - **Screen & System Audio Recording**: needed to hear the Teams audio. Allow it in System Settings →
     Privacy & Security, then quit and reopen the app. Only audio is used.
   - **Microphone**: for your own voice ("Me").
4. **Live transcript** opens a window with the running text. Stop when the call ends; the file is already saved.

The app starts the transcription server by itself and stops it when you quit.

## Google Meet: Chrome extension

1. Open `chrome://extensions`, turn on **Developer mode**, click **Load unpacked**, choose the `chrome/` folder.
2. The server must be running: open the Mac app, **or** run `./run_server.sh`, **or** install it as a
   login item with `./install_login_server.sh`.
3. In your Meet tab, **click the Whistle toolbar icon** (Chrome only allows tab capture after that click).
   The side panel opens. Press **Start transcribing**.
4. To include your own voice, open **Settings → Allow microphone…** once.

You keep hearing the call while it is captured. Use **Copy** or **Download .md** in the panel, or open the file
the server wrote.

## Troubleshooting

Open the menu bar icon → **Diagnostics**. It shows permissions, server state, and per channel the input
format, a live level meter, seconds captured, bytes sent and lines received. **Copy** puts all of it on the
clipboard. Detailed logs: `~/Library/Logs/WhistleMeet.log` (app) and `~/Library/Logs/WhistleMeet-server.log`.

- **Permissions granted but still "NOT granted"**: `setup.sh` signs the app with a local self-signed
  certificate (kept in its own keychain file, `~/Library/Keychains/whistlemeet-signing.keychain-db`) so macOS
  remembers permissions across rebuilds. Without it (ad hoc signing) every rebuild counts as a new app and old
  entries stop applying while still looking switched on. To start over, reset them, grant again and reopen the app:
  `tccutil reset ScreenCapture local.whistlemeet.app && tccutil reset Microphone local.whistlemeet.app`
- **"Port … is used by another program"**: start with a different port, e.g. `WHISTLE_PORT=47866 open build/WhistleMeet.app`
  (and change it in the Chrome extension's Settings).
- **Others level stays "silent"** while people talk: the chosen app may play audio through a helper process.
  Choose **All system audio** instead.

## Accuracy safeguards

The server conditions each channel before transcription (`server/audio_gate.py`): sound close to the channel's
background noise level is turned down by 25 dB, and lines Whistle is unsure about (mean word confidence below
0.6, or 0.7 for lines of up to 3 words) are dropped and logged instead of written. In synthetic tests with quiet
mics and background voices this cut word errors from 46% to 27% and removed phantom phrases like
"Vielen Dank". Diagnostics shows how many lines were filtered.

## Tips

- **Headphones** give the cleanest "Me" vs "Others" split. Without them your mic also picks up the other
  people. Chrome's echo cancellation helps for Meet; the Mac app does not cancel echo.
- **Keywords** (names, product names, jargon) bias recognition toward those spellings.
- Set the **language** when you know it. Auto-detect works, but a fixed language is more reliable for short phrases.
- Whistle is a small model: very good for its size, but expect more errors than large cloud models,
  especially with accents, crosstalk and poor audio.

## Files

| Path | What |
| --- | --- |
| `server/whistle_server.py` | Local WebSocket server; one Whistle worker process per audio channel |
| `mac/` | Swift menu bar app (ScreenCaptureKit + AVAudioEngine); `mac/build_app.sh` builds it |
| `chrome/` | Manifest V3 extension (side panel, offscreen capture, AudioWorklet resampler) |
| `setup.sh`, `run_server.sh`, `install_login_server.sh` | Setup and run helpers |

Server options: `./run_server.sh --port 47865 --out ~/Documents/Whistle\ Transcripts --keywords "Acme,Kubernetes"`.
The server only listens on 127.0.0.1 and rejects requests from web pages (only the extension's origin is allowed).

### Protocol (for other clients)

`ws://127.0.0.1:47865/stream?meeting=<id>&speaker=<name>&lang=<en|de|…>&title=<text>&keywords=<a,b>`:
send binary float32 little-endian 16 kHz mono PCM, send the text `stop` to finish. You receive JSON
`ready` / `partial` (`pending` text) / `final` (`start`, `text`) messages. Channels with the same `meeting`
id go into one transcript file.

## Notes

- Cactus sends anonymous usage counts by default; this project sets `CACTUS_TELEMETRY=0`.
- The model is fetched from Hugging Face on first run and cached in `~/.cache/cactus`.
- There is no Teams "add-in" route for local audio: Teams apps run in Microsoft's cloud and can't access
  call audio on your Mac, so the menu bar app captures Teams' audio output instead (this also works for
  Teams in a browser: choose that browser as the meeting app).
