# Oduo: local voice in, voice out

Oduo does two things, **entirely on your computer**. No audio or text leaves the machine.

<a href="product-teaser/teaser.mp4"><img src="docs/images/teaser.gif" width="720" alt="15-second teaser: the Oduo menu bar app on a Mac starts transcribing, the Live Transcript window fills with a colleague's words, the saved Markdown file opens, a sentence is selected and Oduo reads it aloud. Captions: Runs on your Mac. No cloud. No account. Open source."></a>

*[Watch with sound](product-teaser/teaser.mp4) (15 s, Oduo's own voice).*

1. **Transcribe meetings**: live text of Microsoft Teams, Google Meet, Zoom or any call, labelled **Me** (your mic)
   and **Others** (the call), saved as Markdown while the meeting runs. Uses
   [Cactus Whistle](https://cactuscompute.com/blog/whistle) (17 MB open speech model, Apache-2.0). macOS and Windows.
2. **Read aloud**: a screen reader for web articles and any selected text, with the current sentence
   highlighted on the page. Uses [Supertonic 3](https://github.com/supertone-oss-archive/supertonic)
   (99M-parameter open TTS model, 31 languages, about 5× faster than real time on a laptop CPU).

| | Transcribe meetings | Read aloud | Status |
| --- | --- | --- | --- |
| macOS menu bar app | ✓ Teams, Zoom, Webex, Slack, FaceTime, browsers | ✓ selected text in any app, clipboard | Tested |
| Chrome, Edge (extension) | ✓ Google Meet / any tab | ✓ articles, selections | Tested in Chrome |
| Firefox (extension) | – | ✓ articles, selections | Experimental: builds, not yet tested in Firefox |
| Safari (extension, built with Xcode) | – | ✓ articles, selections | Experimental: builds, not yet tested in Safari |
| Windows (scripts + Edge/Chrome/Firefox extension) | ✓ Teams, Zoom, any app (`transcribe.ps1`); Meet in Chrome/Edge | ✓ articles, selections | Experimental: tested with simulated audio devices only |

Oduo is built from source; there is no signed download yet.

<p>
  <img src="docs/images/setup-guide.png" alt="Oduo's first-run setup guide on macOS: allow Accessibility for read aloud, Screen &amp; System Audio Recording and Microphone for transcription, and load the browser extension." width="430">
  <img src="docs/audit/captures/read-playing-500-dark.jpg" alt="The Oduo browser extension panel reading an article aloud, with play, pause, previous and next sentence, speed and voice controls." width="380">
</p>

```
 Teams / Zoom app ──ScreenCaptureKit──┐                   ┌─► Whistle (STT) ──► ~/Documents/Oduo Transcripts/*.md
 Meet tab ─────────tabCapture─────────┤  WebSocket        │
 Microphone ──────────────────────────┤  127.0.0.1:47865 ─┤
 Web page / selection ──── text ──────┘  oduo_server.py   └─► Supertonic (TTS) ──► WAV per sentence ──► speakers
```

## Setup (once)

**macOS** (macOS 14+, Python 3.10+, Xcode command-line tools):

```bash
./setup.sh
```

Creates `.venv`, installs the engines, downloads both models (Whistle ~17 MB, Supertonic ~380 MB, cached in
`~/.cache/cactus` and `~/.cache/oduo`) and builds `build/Oduo.app`.

**Windows** (Python 3.10+), in PowerShell:

```powershell
.\setup_windows.ps1
.\run_server.ps1
```

## Read aloud

### On the Mac

Open `build/Oduo.app` (or drag it to /Applications). It starts the local server in the background. On first
launch a **setup guide** walks through the permissions (Accessibility for read aloud; Screen & System Audio
Recording and Microphone for transcription) and the browser extension. Reopen it from **Settings**.

- **Any app**: select text, then press **⌥Esc** (Option-Escape), or right-click → **Services → Read Aloud with Oduo**.
  Press the shortcut again to pause or resume.
- **Menu bar icon → Read aloud tab**: *Read selected text* or *Read clipboard*, then play/pause, previous/next
  sentence, stop and speed. The language is detected automatically.
- **Settings** (gear icon): shortcut (⌥Esc, ⇧⌥Esc, ⌃Esc or off), voice (Female 1–5, Male 1–5), speed, a sample,
  transcription keywords.
- Reading selected text needs **Accessibility** permission. Oduo reads the selection through the accessibility
  API (Chrome, Edge and Electron apps are asked to expose their page text); if an app doesn't expose it, Oduo sends
  ⌘C to that app and puts your previous clipboard back right after. If no selection is found, Oduo says so. It
  never falls back to reading the clipboard on its own. The Services entry needs no permission.
- If the Services entry doesn't show up, log out and back in once, or enable it in System Settings → Keyboard →
  Keyboard Shortcuts → Services. If the shortcut is taken, Settings shows that; pick another one.

### In the browser

Load the extension (see [Install the extension](#install-the-extension)), make sure the server runs (Mac: the Oduo
app is open; otherwise `./run_server.sh` or `.\run_server.ps1`), then:

1. On an article, click the **Oduo toolbar icon**. The panel opens on **Read aloud**.
2. Press **Read page**, or select text first and press **Read selection**.
3. The sentence being read is highlighted on the page. Use play/pause, previous/next, speed, voice and language
   (*Auto* uses the page's language).

Shortcuts: **Alt+Shift+R** (⌥⇧R on Mac) reads the page / pauses; right-click → **Read this page with Oduo** or
**Read aloud with Oduo** (selection). Media keys work while reading.

The extension only reads the tab you invoked it on. To read in other tabs without clicking the icon first, press
**Allow reading on all sites** once (optional permission).

## Transcribe meetings (macOS)

### Teams and other desktop apps: menu bar app

1. Open `build/Oduo.app`. A waveform icon appears in the menu bar.
2. Switch to the **Transcribe** tab, pick the **Meeting app** (Teams is preselected when running), the
   **Language** and an optional title. Keywords are in Settings.
3. Press **Start transcribing**. The first time, macOS asks for:
   - **Screen & System Audio Recording**: needed to hear the Teams audio. Allow it in System Settings →
     Privacy & Security, then quit and reopen the app. Only audio is used.
   - **Microphone**: for your own voice ("Me").
4. **Live transcript** opens a window with the running text. Stop when the call ends; the file is already saved.

When another app starts using the microphone (a call starting), Oduo shows a notification, *Transcribe this
call?*, with **Start transcribing**, which picks that app as the meeting app. Nothing is recorded unless you choose
it. Turn this off in Settings.

### Google Meet: Chrome or Edge extension

1. Load the extension (below) and keep the Oduo app open (or run `./run_server.sh`, or install the server as a login
   item with `./install_login_server.sh`).
2. In your Meet tab, **click the Oduo toolbar icon** (the browser only allows tab capture after that click),
   switch to **Transcribe** and press **Start transcribing**.
3. To include your own voice, open **Settings → Allow microphone…** once.

You keep hearing the call while it is captured. Use **Copy** or **Download .md** in the panel, or open the file
the server wrote.

## Transcribe meetings (Windows, experimental)

In PowerShell, in the Oduo folder:

```powershell
.\transcribe.ps1 --title "Weekly sync" --lang de
```

Oduo records what your default speakers play (the call, as **Others**, via WASAPI loopback, so it works with
Teams, Zoom, Webex or a browser) and your default microphone (**Me**). The text appears in the window as people
speak; **Ctrl+C** stops and saves the transcript to `Documents\Oduo Transcripts`. Options: `--no-mic` (only the
call), `--keywords "Acme,Dana"`, `--list-devices`. The server starts by itself if it isn't running (log:
`%LOCALAPPDATA%\Oduo\server.log`). For Google Meet you can also use the Chrome or Edge extension as on the Mac.

Headphones keep your voice out of the "Others" channel. Windows has no per-app capture here: everything your
speakers play is transcribed, so mute other audio during the call.

## Install the extension

| Browser | How |
| --- | --- |
| Chrome / Edge | `chrome://extensions` or `edge://extensions` → **Developer mode** → **Load unpacked** → the `extension/` folder |
| Firefox 128+ | `./scripts/build_extensions.sh`, then `about:debugging#/runtime/this-firefox` → **Load Temporary Add-on** → `dist/firefox/manifest.json` |
| Safari 17.2+ (macOS) | `./scripts/build_extensions.sh --safari`, open `dist/safari/build/Build/Products/Release/Oduo.app` once, then Safari → Settings → Extensions → enable Oduo (unsigned builds need Develop → Allow Unsigned Extensions). The player opens in a small window. |

`./scripts/build_extensions.sh` also writes `dist/oduo-chromium.zip` and `dist/oduo-firefox.zip`.
Shortcuts can be changed at `chrome://extensions/shortcuts` (Edge: `edge://extensions/shortcuts`) or in Firefox's
add-on shortcut settings.

## Troubleshooting

Open the menu bar icon → **Diagnostics** (bottom left). It shows permissions, server state, and per channel the input
format, a live level meter, seconds captured, bytes sent and lines received. **Copy** puts all of it on the
clipboard. Detailed logs: `~/Library/Logs/Oduo.log` (app) and `~/Library/Logs/Oduo-server.log`.

- **"Can't reach the Oduo server"** in the browser: open the Oduo app (Mac) or run `./run_server.sh` /
  `.\run_server.ps1`, then press **Try again**. A server started before this version has no read aloud; restart it.
- **Permissions granted but still "NOT granted"**: `setup.sh` signs the app with a local self-signed
  certificate (kept in its own keychain file, `~/Library/Keychains/oduo-signing.keychain-db`) so macOS
  remembers permissions across rebuilds. Without it (ad hoc signing) every rebuild counts as a new app and old
  entries stop applying while still looking switched on. To start over, reset them, grant again and reopen the app:
  `tccutil reset ScreenCapture local.oduo.app && tccutil reset Microphone local.oduo.app && tccutil reset Accessibility local.oduo.app`
- **"Port … is used by another program"**: start with a different port, e.g. `ODUO_PORT=47866 open build/Oduo.app`
  (and change it in the extension's Settings).
- **Others level stays "silent"** while people talk: the chosen app may play audio through a helper process.
  Choose **All system audio** instead.

## Accuracy safeguards (transcription)

The server conditions each channel before transcription (`server/audio_gate.py`): sound close to the channel's
background noise level is turned down by 25 dB, and lines Whistle is unsure about (mean word confidence below
0.6, or 0.7 for lines of up to 3 words) are dropped and logged instead of written. In synthetic tests with quiet
mics and background voices this cut word errors from 46% to 27% and removed phantom phrases like
"Vielen Dank". Diagnostics shows how many lines were filtered.

Whistle still tends to fill long silences with phrases like "Vielen Dank." (a habit from training on subtitled
video). The gate records which stretches it heard as speech, and the server drops lines Whistle wrote over
background (under 25% speech). A line that is only such a phrase ("Vielen Dank.", "Thank you.") is kept
only if at least 80% of its time was speech. Subtitle credits are always dropped, and repeats in a row
("Vielen Dank. Vielen Dank.") are written once. Sound below -55 dBFS never counts as speech.

## Tips

- **Headphones** give the cleanest "Me" vs "Others" split. Without them your mic also picks up the other
  people. Chrome's echo cancellation helps for Meet; the Mac app does not cancel echo.
- **Keywords** (names, product names, jargon) bias recognition toward those spellings.
- Set the **language** when you know it. Auto-detect works, but a fixed language is more reliable for short phrases.
- Both models are small: very good for their size, but expect more errors than large cloud models.
- Read-aloud quality vs. speed: `ODUO_TTS_STEPS` (default 8; 5 is faster, slightly rougher).

## Files

| Path | What |
| --- | --- |
| `server/oduo_server.py` | Local WebSocket server: `/stream` (transcription), `/speak` (read aloud), `/health` |
| `server/tts.py`, `server/supertonic_helper.py` | Supertonic 3 model download and inference (ONNX Runtime) |
| `mac/` | Swift menu bar app (ScreenCaptureKit, AVAudioEngine, read aloud); `mac/build_app.sh` builds it |
| `extension/` | Manifest V3 extension for Chrome/Edge (side panel, offscreen capture, page reader `reader.js`) |
| `scripts/build_extensions.sh` | Builds Chromium and Firefox packages, and the Safari app with `--safari` |
| `scripts/make_icons.sh` | Regenerates the app icon (`mac/Resources/Oduo.icns`) and extension icons from `make_icon.swift` |
| `setup.sh`, `run_server.sh`, `install_login_server.sh` | macOS setup and run helpers |
| `setup_windows.ps1`, `run_server.ps1`, `transcribe.ps1` | Windows setup, server, and meeting transcription |
| `windows/oduo_transcribe.py` | Windows capture client: speakers (loopback) and microphone to `/stream` |
| `tests/` | Server tests (`.venv/bin/python tests/test_speak.py`) |
| `docs/audit/` | Accessibility and UX audit reports |

Server options: `./run_server.sh --port 47865 --out ~/Documents/Oduo\ Transcripts --keywords "Acme,Kubernetes"`.
The server only listens on 127.0.0.1 and rejects requests from web pages (only extension origins and native apps
are allowed). It never logs the text it reads aloud.

### Protocol (for other clients)

**Transcription**: `ws://127.0.0.1:47865/stream?meeting=<id>&speaker=<name>&lang=<en|de|…>&title=<text>&keywords=<a,b>`:
send binary float32 little-endian 16 kHz mono PCM, send the text `stop` to finish. You receive JSON
`ready` / `partial` (`pending` text) / `final` (`start`, `text`, `new_line`: false when it continues the current paragraph) messages. Channels with the same `meeting`
id go into one transcript file.

**Read aloud**: `ws://127.0.0.1:47865/speak`. The server first sends
`{"type":"ready","voices":[…],"langs":[…],"sample_rate":44100}`. Send
`{"type":"synth","id":"…","text":"…","lang":"en|…|auto","voice":"F1","speed":1.0}` (max 2000 characters, one
sentence or paragraph). Replies come in request order: `{"type":"audio","id":…,"duration":…}` followed by one binary
WAV frame (16-bit mono 44.1 kHz), or `{"type":"error","id":…}`. `{"type":"cancel","id":"…"}` drops one queued
request, `{"type":"cancel"}` all of them.

## Privacy and security

Audio and text stay on your computer. See [SECURITY.md](SECURITY.md) for what the local server accepts and how to
report a problem.

## Notes and licenses

- Oduo itself is released under the [MIT License](LICENSE).

- Cactus sends anonymous usage counts by default; this project sets `CACTUS_TELEMETRY=0`.
- Models are fetched from Hugging Face on first setup: Whistle into `~/.cache/cactus`, Supertonic 3 (pinned
  revision, from the `supertone-oss-archive` namespace) into `~/.cache/oduo/supertonic-3` (override with
  `ODUO_TTS_MODEL_DIR`). After that everything runs offline: the server points Cactus at the downloaded files, so it
  makes no network requests when it starts.
- Supertone archived the Supertonic project in 2026. Oduo vendors its MIT-licensed inference code
  (`server/LICENSE-supertonic.txt`) and downloads the weights, which are under the BigScience OpenRAIL-M license
  (use restrictions apply; they are not redistributed here).
- There is no Teams "add-in" route for local audio: Teams apps run in Microsoft's cloud and can't access
  call audio on your computer, so Oduo captures Teams' audio output instead (this also works for
  Teams in a browser: choose that browser as the meeting app).
