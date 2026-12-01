**Verdict: the read-aloud player itself is clear and well-behaved, but the first-run and "something is not ready" paths are not. The 37 s silent wait, a misleading "start the Mac app" error, invisible Mac feedback when the menu is closed, and a README that never mentions read aloud are what a new user hits first. Fix those before release.**

# Oduo UX and design audit

Scope: macOS menu bar app (`mac/Sources/Oduo/*.swift`, code-inferred), extension side panel (`extension/`, rendered), server behaviour that shapes UX (`server/oduo_server.py`), README and setup scripts. Pure WCAG checks are left to `docs/audit/accessibility.md`.
Method: heuristic evaluation (Nielsen, severity 0-4), plus the project's `conversational-ux` skill for the voice side (pacing, error recovery, what is spoken vs shown), the visual-critique skills (hierarchy, affordance, density) for the panel, and `product-simplicity` for scope.

Evidence and limits:
- Panel rendered at 380 px in the browser pane. The harness is a copy of the live `extension/` with a stubbed `chrome.*` and a mock `/speak` server. It sets a ready delay and a per-sentence audio length, so the 37 s wait appears as 6 s. The real page reader (`reader.js`) and the real TTS were not exercised.
- The Mac app was not run. Mac findings are marked **(code-inferred)**.
- Captures are in `docs/audit/captures/ux-*.jpg`.
- The harness servers are stopped and the viewport is reset.

## What works (keep)

- The page is highlighted sentence by sentence, with an outline fallback (`reader.js:322-397`). Reading and seeing stay in sync, which is the best part of the design.
- The transport has text labels and icons, a "Replay" state after finishing, and media-key support (`read-panel.js:509-515`).
- Most extension error copy names the cause. The server diagnosis tells apart "not running", "another program", "too old" and "TTS not set up" (`read-panel.js:199-214`).
- Right-click, toolbar icon and shortcut all lead to the same player. Voice names, the speed range and the speed labels match on Mac and extension.
- Local-only operation is consistent: loopback only, no accounts.

## Findings (sorted by severity)

### Severity 4

**F1. First read-aloud is silent for ~37 s, and neither client says why.** Heuristics: 1 Visibility of system status, 9 Error recovery. `conversational-ux`: keep responses under 8 s, signal "processing".
- Root cause: `Server.__init__` builds `EnginePool(warm=2)` (`server/oduo_server.py:302-308`). Each `Engine()` blocks on `out_q.get` until its Whistle process is ready (`:237`). Only then does `serve()` run (`:538`). Read aloud needs none of this: the model loads in 0.3 s and synthesis runs at ~0.2× real time. The user waits for two speech-to-text engines they never asked for.
- Extension (`ux-02`): the status line shows "Loading the voice…" in small grey text, and the button already reads "Pause" as if audio were playing. There is no spinner, no elapsed time and no timeout wording. The progress bar sits at 20 % ("Sentence 1 of 5") before anything has been heard. If the server is still booting when the user clicks, the extension gets "connection refused" and shows "Can't reach the Oduo server" (`ux-01`), which reads as a failure.
- Mac **(code-inferred)**:
  - `Speaker.connectAndRequest` waits in `ensureRunning()`, which polls for up to 2 min (`Transcriber.swift:185`). The only feedback is a small spinner inside the menu window (`SpeakerView.swift:73-79`).
  - From the hotkey or the Services menu the menu is closed, so there is no feedback at all. The `announce()` calls (`Speaker.swift:176`) go to VoiceOver only.
  - Pressing the hotkey again while loading hits the `default` branch of `hotkeyPressed` (`Speaker.swift:159`) and restarts the read. The user cannot cancel or pause during the wait.
- Recommendation:
  1. Start accepting connections first and warm the STT pool on a background thread. `get_pool()` already supports a lazy pool.
  2. Add `stt_ready` to `/health`.
  3. Mac: show "Starting the read-aloud engine…" in the menu and give the menu bar icon a reading/loading state. Make the hotkey toggle cancel while loading.
  4. Extension: after about 3 s, show "Still starting the voice. The first read can take up to a minute." Show a real spinner and disable the Pause label until audio is playing.

### Severity 3

**F2. The extension's main recovery instruction does not work.** Heuristics: 9 Error recovery, 2 Match with the real world.
- `diagnoseServer` (`read-panel.js:207`) and `transcribe.js:83` say "Start the Oduo Mac app, or run ./run_server.sh". Launching the app does not start the server: `AppState.init` only calls `checkHealth`, and `ensureRunning` is called only from Start transcribing or a read (`AppState.swift:171`, `Speaker.swift:298`). The Mac menu itself says "not running (starts on Start)" (`AppState.swift:87`).
- A user who follows the extension's advice to the letter still sees the same error. `./run_server.sh` is a developer instruction. The failure panel has no retry button, and "check the address under Server" points at a collapsed disclosure (`ux-01`, `ux-05`).
- Recommendation:
  - Make the app start the server at launch. That is a person's decision, see D1.
  - Otherwise change the copy to "Open Oduo on your Mac and press **Read clipboard** or **Start transcribing** once. Or run `./install_login_server.sh` so it always runs."
  - Add a **Try again** button, and open "Server" automatically when the address is the likely problem.

**F3. Mac read-aloud state is invisible whenever the menu is closed (hotkey, Services).** Heuristics: 1, 9. **(code-inferred)**
- The menu bar icon only reflects recording (`OduoApp.swift:12`). Loading, playing and errors appear only inside the popover (`SpeakerView.swift`). A failure from ⌃⌥R is announced to VoiceOver only (`fail()` → `announce`, `Speaker.swift:392`). A sighted user gets silence.
- Recommendation: add an icon state for reading and loading (for example `speaker.wave.2`), and post a notification or short HUD on error ("Can't read aloud: engine not running"). Make the icon click or the hotkey stop playback.

**F4. With nothing selected, the hotkey and Services silently read the clipboard aloud.** Heuristics: 5 Error prevention, 3 User control. **(code-inferred)**
- `readSelectionOrClipboard` falls back to the clipboard when nothing is selected or Accessibility access is missing (`Speaker.swift:138-148`). The explanation ("Nothing was selected, so Oduo is reading the clipboard") appears only in the closed menu. A stale copy, or a copied password, gets spoken out loud.
- Recommendation: the hotkey and Services read the selection only. Without a selection, say so (HUD, F3). Keep the explicit **Read clipboard** button for intentional use.

**F5. The extension hits a permission wall on every new tab, and the grant button hides its scope.** Heuristics: 2, 9, 5.
- `startReading` fails when `executeScript` fails (`read-panel.js:155-160`). The panel stays open across tabs, but `activeTab` only covers the tab where the icon was clicked. The error then offers four alternatives in one sentence ("click the icon… use its right-click menu, or press the shortcut, or allow access below…", `ux-06`). The button "Allow Oduo to read pages" actually requests access to all websites (`read-panel.js:503`). The label does not say so, and it is not paired with a privacy statement.
- Recommendation: one primary path, with the scope stated in the button ("Allow on all websites"). Keep the secondary path ("or click the toolbar icon on this tab") as one short line below. Add "Page text goes only to 127.0.0.1" next to it. After a grant, remember it.

**F6. README and setup do not cover the new use case, and they are stale.** Heuristics: 10 Help and documentation, 4 Consistency.
- The README never mentions read aloud: no `Read page`, no `⌃⌥R`, no Services entry, no Supertonic. The title and tagline ("live local transcription") describe one product.
- Stale or incomplete details:
  - It says to load `chrome/`, but the folder is `extension/` (`README.md:43`, `:92`, and the final `echo` in `setup.sh`).
  - Only Chrome is named, while `dist/` has Edge/Firefox/Safari builds and `scripts/build_extensions.sh` exists.
  - It states a "17 MB" model, while `setup.sh` also downloads ~380 MB for read aloud. Local-only wording covers transcription only.
  - `AGENTS.md` is titled "Whistle Meet" and `build/WhistleMeet.app` still exists.
- Recommendation: restructure the README as "Oduo does two things" with a short section for each: what it does, setup, the one shortcut, and where output goes (Markdown file vs speakers). Correct the paths and sizes.

### Severity 2

**F7. Information architecture: two products under one thin frame.**
- The Mac menu is one scroll of Transcribe form, Start, status, Read aloud, Diagnostics, links (340 pt, ~20 controls). Only the Read aloud section has a heading. The transcription block has none, so the two modes are not symmetric (`OduoApp.swift:47-110`, `SpeakerView.swift:10`).
- Footer links "Live transcript" and "Transcripts folder" belong to one mode only. Diagnostics shows transcription channels only.
- The extension is already better: tabs "Read aloud" and "Transcribe" (`sidepanel.html:15-17`). The Mac should mirror those names (headers "Transcribe a meeting" / "Read aloud") and put the mode used most (read aloud, quick actions) near the top. A segmented control or two collapsible sections would cut the density. See also D2.
- The icon is the same waveform for both modes, and the extension's `REC` badge exists only for transcription.

**F8. Shortcuts differ in key and meaning, and are hard to find.**
- Mac `⌃⌥R` reads the selection (clipboard fallback) or pauses. Extension `Alt+Shift+R` reads the page, then pauses or resumes (`manifest.json:38`, `background.js:59-63`). On a Mac, `Alt` is Option, so the text should say `⌥⇧R`.
- The extension shortcut and right-click hint live inside the disclosure labelled "Server" (`ux-05`). First-time users will not open "Server" to look for shortcuts. Chrome may leave the key unassigned on a conflict, and the panel does not say how to check (`chrome://extensions/shortcuts`).
- Mac: if hotkey registration fails, only the log records it (`Speaker.swift:481`). The menu still advertises the shortcut (`SpeakerView.swift:19`).
- Recommendation: use `MacCtrl+Alt+R` as the extension's `mac` default so one gesture exists on both. Align the meaning (selection first, else page, or document the difference). Move the hint out of "Server", for example a footer line "Shortcut ⌃⌥R · or right-click". Show an inline notice if registration fails. **(code-inferred for the Mac parts)**

**F9. Error recovery is a tier too weak after the first failure.** `conversational-ux`: never repeat the same error; each reprompt adds information.
- A lost connection mid-read shows as muted grey status text (`ux-04`), identical in style to "Paused". The wording is good ("Press Play to reconnect").
- If the server is still down, Play calls `endSession` (`read-panel.js:320`, `:442`). The player disappears, the reading position is lost, and the same "Can't reach…" appears (`ux-01`). The second failure adds nothing, and the user loses their place.
- Recommendation: keep the session and position on reconnect failure. Show "Still can't reach the server" with new information (state, what changed) and a Try again button. Style the lost-connection message as a warning, not as status.

**F10. Progress is sentence-based and starts at 20 %.**
- "Sentence 1 of 5" with a bar set to `index + 1` (`read-panel.js:90-92`) shows 20 % before anything is heard. For a long article, "Sentence 37 of 412" is meaningless. There is no remaining time and no way to scrub. The Mac player has the same counter (`SpeakerView.swift:81`).
- Recommendation: use `index / n` for the bar and an approximate "about 8 min left" based on characters per minute and speed. Keep the sentence counter as the accessible text.

**F11. Visual hierarchy and density of the panel (`ux-03`, `ux-01`).**
- Hierarchy: while playing, **Read page** and **Pause** are both filled blue, so the entry point splits between "start over" and "current action". The now-playing card is the correct focus, but it carries the same weight as its neighbours.
- Empty state: four disabled transport buttons plus a blank status line fill the top third before anything has happened. There is no one-line explanation of Page vs Selection, and the details of the shortcut sit in "Server". Disabled controls teach nothing here.
- Density: Speed, Voice and Language are three full-width stacked selects (~230 px, about 40 % of the 780 px viewport) under a fieldset legend "Voice" that also contains a "Voice" label. This is rarely changed and should be compact.
- Recommendation: demote **Read page** to secondary once a session is active. Hide the transport until a session exists. Lay out the three selects in one row or a single collapsed "Voice and speed" row. Rename the legend "Playback" or drop it.

**F12. Changing voice or speed gives no feedback and only applies from the next sentence.** Heuristic: 1. `read-panel.js:428-434` and `Speaker.settingsChanged` keep the current sentence on the old voice (sentences can run to 1500 chars). The status stays "Playing", with no sample and no "applies from the next sentence". Recommendation: restart the current sentence on change, or show "Applies from the next sentence".

**F13. Privacy messaging is uneven.**
- "Audio never leaves this computer" appears only in the Transcribe empty state, and disappears when the first line arrives (`ux-07`). In Read aloud, "Reading aloud runs on your Mac" is inside the collapsed "Server" disclosure (`ux-05`). The Mac menu has no statement. The extension holds all-sites access (F5) without a visible statement of where page text goes.
- Recommendation: one consistent short line in a stable place on both clients: "Everything stays on this Mac. Page text goes only to the local server (127.0.0.1)." Tie it to the permission prompt in F5.

**F14. Read aloud is not guarded against recording.** **(code-inferred)** Nothing checks `isRecording` before speaking (`Speaker.read`). With "All system audio" selected, the synthetic voice is captured as "Others". On the mic it ends up as "Me". Recommendation: warn once ("A meeting is being transcribed; reading aloud will be recorded") or pause the read on start.

**F15. Reading ends silently when the panel is closed.** The audio element lives in the panel, and `pagehide` stops reading (`read-panel.js:567-569`). People expect to read something aloud and then close the panel. See D4.

**F16. Mac read aloud has no language control, but the menu has a "Language" picker.** The menu's "Language" applies to transcription (`OduoApp.swift:62`). Read aloud auto-detects from the first 2000 chars (`Speaker.swift:23-30`), with no override. The extension has a 31-language picker. A user may assume the menu picker applies to read aloud. Label it "Transcription language", and add an override in `SpeakerSection` if mis-detection is observed.

### Severity 1

- **F17. Duplicate server fields.** Read aloud has "Server address" and Transcribe has "Server" (`sidepanel.html:60`, `:88`). Both write the same storage key. Mac has none. For `product-simplicity`, keep one, under an "Advanced" disclosure, or hide it unless a health check fails.
- **F18. Control and term consistency.**
  - Mac player buttons are icon-only with tooltips (`SpeakerView.swift:93-100`). The extension's are labelled.
  - "Read selected text" (Mac) vs "Read selection" (extension).
  - "Start/Stop" in the transcript window (`OduoApp.swift:144`) vs "Start/Stop transcribing" in the menu.
  - Window "Live Transcript" vs link "Live transcript".
  - "Diagnostics" row text uses "NOT granted" in capitals.
- **F19. "Previous" always jumps a full sentence back** (`read-panel.js:498`, `Speaker.previous`), instead of first restarting the current one.
- **F20. Status copy.** "Reading the page: 5 sentences." stays on screen during playback instead of becoming "Playing" (`read-panel.js:186`). The Transcribe empty state says "press Start" while the button reads "Start transcribing" (`transcribe.js:50`). The microphone permission link is hidden in collapsed Settings, with only a status hint pointing to it.

## Naming and information architecture: summary

- "Oduo" works as an umbrella name. The tagline and README still define it only as transcription. The tab labels "Read aloud" / "Transcribe" are the clearest naming in the product. Reuse them in the Mac menu and README.
- Keep "Read aloud" (not "Speak" or "TTS") everywhere users see it. The server's `/speak` and `Speaker` naming is internal.
- Terms to unify: selection / selected text, Start / Start transcribing, Server / engine ("read-aloud engine" in Mac errors, "Oduo server" in the extension, "transcription engine" in status).

## Error copy review (actionable?)

| Message | Where | Verdict |
| --- | --- | --- |
| "Can't reach the Oduo server at ws://… Start the Oduo Mac app, or run ./run_server.sh…" | Extension | Not actionable (F2); URL and script jargon |
| "Oduo doesn't have permission to read this page yet…" | Extension | Four options at once (F5) |
| "Connection to the Oduo server was lost. Press Play to reconnect." | Extension | Good wording, wrong style tier (F9) |
| "Nothing is selected. Select some text on the page, then press Read selection." | Extension | Good |
| "Couldn't reach the read-aloud engine on port N. If the Oduo server was started earlier (login item or run_server.sh), restart it…" | Mac **(code-inferred)** | Long, technical; no button; closed-menu visibility (F3) |
| "The clipboard has no text. Copy some text first, then try again." | Mac **(code-inferred)** | Good |
| "Server crashed on start (exit N). See Diagnostics → Server log." | Mac **(code-inferred)** | Acceptable for developers; no one-click open of the log |
| "Server did not start in 2 min." | Mac **(code-inferred)** | A 2-minute wait with no progress copy (F1) |

## Quick wins (≤30 min each)

1. Rewrite the "Can't reach the server" copy (F2). Add a Try again button.
2. Move the shortcut and right-click hint out of the "Server" disclosure into a visible footer line (F8). Show `⌥⇧R` on macOS.
3. README: add a Read aloud section, fix `chrome/` to `extension/`, mention the ~380 MB download, name the other browsers, fix the `setup.sh` echo (F6). Retitle `AGENTS.md`.
4. Extension loading state: after 3 s show "Still starting the voice…", and keep "Play" (not "Pause") with a spinner until audio starts (F1, F10).
5. Bar value `index / n` instead of `index + 1`. Replace the persistent "Reading the page: N sentences." with "Playing" once audio starts (F10, F20).
6. Rename the fieldset legend "Voice" to "Playback". Hide the disabled transport until a session exists (F11).
7. Mac: label the menu picker "Transcription language" and add a heading for the transcription section (F7, F16).
8. Mac: hotkey during `.loading` should pause or cancel instead of restarting the read (F1, `Speaker.swift:159`).
9. Server: warm the STT pool on a background thread so `serve()` starts at once (`oduo_server.py:308`). Small code change, but needs a test with a pool request arriving mid-warm-up (F1).
10. Mac: log-and-show a notice when hotkey registration fails (F8).

## Bigger changes

- Menu bar icon states and error HUD or notification for read aloud (F3).
- Restructure the Mac menu into two clear modes with symmetric headings, or a segmented control (F7).
- Unified shortcut definition: one gesture, one meaning, per-platform defaults (F8).
- Time-based progress and remaining-time estimate (F10).
- Session-preserving reconnect with escalating error steps (F9).
- Guard or warn when reading aloud during a recording (F14).
- Mac: language override for read aloud (F16).

## For a person to decide

- **D1. Should the Mac app start the server at launch?** It fixes F1's first-read wait and F2's instruction, at the cost of memory and CPU for a menu bar app that may sit idle. Middle option: start at launch, warm TTS only, and warm STT when Start is pressed.
- **D2. One panel with two modes, or two surfaces?** The extension tabs are working. On the Mac, a single popover with 20 controls is the stretch point.
- **D3. Hotkey semantics.** Does the shortcut read the selection (Mac) or the page (extension) first? Does the clipboard fallback exist at all (F4)?
- **D4. Where should audio live?** Moving playback to an offscreen document would let reading continue after the panel closes (F15), at the cost of more extension plumbing.
- **D5. Permission model.** Keep the optional all-sites grant or stay `activeTab`-only with a clearer one-click path (F5).
- **D6. Who is the user?** Setup is clone, `setup.sh`, a build with the repo path baked in, and a ~400 MB download. Whether Oduo is a developer tool or a product for others changes how much of F2, F6 and F13 matters.
- **D7. Click-to-start.** "Start reading from here" on a clicked paragraph would be a strong affordance for long articles; it is new scope.
