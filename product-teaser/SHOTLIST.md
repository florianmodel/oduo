# Oduo teaser: shot list

15 s, 1920×1080, 30 fps, H.264 + AAC. No music. The only sound is Oduo's own voice reading one line (8.45 s).
Light mode, one fixed camera on a mocked desktop. Copy is set in New York, the UI is the Mac app's own SwiftUI.

| Time | Shot | What the viewer notices |
| --- | --- | --- |
| 0.0–0.8 | Oduo menu open (Transcribe tab), cursor clicks Start transcribing | It's a Mac menu bar app |
| 0.8–6.4 | Live Transcript fills with the Others' words, menu timer runs | Live transcription |
| 2.1–6.3 | "Runs on your Mac." | Local |
| 6.45–7.0 | Stop → "Saved: 2026-12-01 Weekly sync.md", menu closes | It saved a file |
| 7.25–8.1 | The saved Markdown, the last sentence selected | Your own file |
| 8.25–9.5 | ⌥ esc, menu bar icon turns into the speaker, menu shows the player | Read aloud |
| 8.8–10.7 | Voice reads "Can somebody read the notes back to me later?" | It reads it back |
| 9.4–11.4 | "No cloud. No account." | Private |
| 11.55–12.85 | "Open source." | Open source |
| 13.05–15.0 | Icon, Oduo, github.com/florianmodel/oduo | Where to get it |

## What is real and what is mocked

**Real (Oduo's own code and output):**
- Every Oduo menu and Live Transcript frame is rendered from the app's actual SwiftUI views by
  `mac-render/` (see below). Pixels are Oduo's, not a redraw.
- The transcript is Whistle's actual output for a fixture recording, fed to the real `/stream` endpoint and
  then through the app's own event reducer (`AppState.handle`).
- The voice is the real `/speak` output (F1, 1×, en) for the selected sentence.
- The editor text is the Markdown file the server saved for that fixture meeting.

**Mocked (HTML/CSS in `index.html`):**
- The desktop, wallpaper, menu bar, window title bars and the plain text editor window.
- The cursor, the ⌥ esc keycaps and the text selection.
- The button "press" dims.

Nothing was recorded from a screen. Not shown in the footage: real system-audio capture (the fixture streams
straight to the server), and the microphone (off, so only "Others").

## Pipeline

1. `capture/transcribe_fixture.py <port>`: voices two Others lines with Oduo's TTS, streams them in real time
   into `/stream` on a private server (`.venv/bin/python server/oduo_server.py --port <port> --out <scratch>`),
   and writes `assets/transcript-events.json`.
2. `mac-render/build.sh`: copies `mac/Sources/Oduo`, patches the **copy** (no `@main`, no server launch or app
   discovery at init, `handle` and Speaker state made settable), compiles it with `main.swift`, and renders the
   views with scripted state in light appearance into an invisible window. Output: `mac-render/shots/*.png`
   (2×) plus `transcript-log.json`.
3. `capture/voice_line.py <port>`: writes `assets/voice-line.wav`.
4. Compose and render:

```bash
cd product-teaser
npm install && npx playwright install chromium
ffmpeg -y -i assets/voice-line.wav -af "adelay=8450:all=1,apad,atrim=0:15,aresample=48000" -ac 2 assets/mix.wav
node render.mjs assets/mix.wav
```

The copy uses the system New York font from `/System/Library/Fonts` (render on a Mac; the font isn't bundled).
Tested with Playwright 1.65.1 (Chromium 1255), Node 25.6, Swift 6.4 and FFmpeg from Homebrew.
`OUTDIR=/tmp node preview.mjs 3 9.5` writes stills of the composition.
