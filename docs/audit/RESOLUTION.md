# Audit resolution (2026-12-01)

Reports: [accessibility.md](accessibility.md) (WCAG 2.2, `accessibility-audit` + `ui-review` skills) and
[ux-design.md](ux-design.md) (Nielsen heuristics, `conversational-ux`, visual critique skills).
Both were run against the first read-aloud build; the fixes below landed in the same release.

## Fixed

| ID | Finding | Fix | Verified by |
| --- | --- | --- | --- |
| UX F1 | First read waited ~37 s while STT engines warmed | STT engines warm on a background thread; Mac app starts the server at launch; "Still starting the voice…" after 3 s | `tests/test_speak.py::test_speak_while_stt_warms` (health 0.3 s, synth 0.7 s); app log: server ready 4 s after launch |
| A11y B1 | Transcription status not announced | `role=status` / `role=alert` in the panel, `aria-disabled` keeps focus; Mac app announces start/fail/stop | Harness with real key presses (panel); Mac: code only |
| A11y S1 | Focus dropped to body when a control disabled | Focus moves to Play / Read page | Harness, real Tab/Return |
| A11y S2 | Transcript not a log, rebuilt on every update | `role=log`, append-only finals, hidden interim node | Harness |
| A11y S3 | Smooth scroll despite reduced motion | `behavior: "instant"` | Code |
| A11y S4 / UX F3 | Menu bar icon had no name and didn't show reading state | Accessible name + tooltip per state, distinct glyphs | Build only |
| A11y S5 | Live transcript yanked scroll to bottom | Auto-scroll only when at bottom, "Jump to latest" | Build only |
| A11y S6 | ⌃⌥R hotkey collided with the VoiceOver modifier | Now ⌥Esc; visible notice if registration fails | App log: "hotkey Option-Escape registered" |
| A11y S7 / UX F4 | Clipboard fallback silent; all announcements high priority | Fallback shown and announced; medium priority except errors | Build only |
| A11y S8 | Small, low-contrast Mac text | `.callout`/`.footnote`, no color-only essential text | Build only |
| A11y S9 | Permission page: no lang, auto-close, raw error | Full document, live status, plain errors, Try again, no auto-close | Harness |
| A11y S10 / UX QW2 | Shortcut hidden in Server section | Hint under the read buttons (⌥⇧R / Alt+Shift+R) | Harness |
| UX F2 / QW1 | Unactionable "server unreachable" copy | Concrete steps + Try again | Harness |
| UX F5 | Permission error listed four options | One sentence, one honest primary action ("Allow reading on all sites") | Harness |
| UX F6 / QW3 | README didn't mention read aloud | README rewritten for both flows and all browsers | Review |
| UX QW4–8, 10 | Loading state, progress, labels, headings, hotkey during loading | Fixed as listed in the report | Harness / build |

## Follow-up after first hands-on test

- "Read selected text" read the clipboard instead of the selection in Chrome (Chromium hides page text from the
  accessibility API until asked). Now: `AXManualAccessibility` for Chromium/Electron, text-marker ranges for web
  views, then a ⌘C fallback that restores the clipboard. The silent clipboard fallback flagged in ux-design.md
  is removed; "nothing selected" is an error with a next step.
- Mac menu split into **Read aloud** / **Transcribe** tabs; voice, speed, shortcut and keywords moved to a
  Settings window; Diagnostics is its own window; first-run setup guide with live permission status.
  The shortcut is now selectable (⌥Esc, ⇧⌥Esc, ⌃Esc, off).

## Open (needs a person or a real device)

- VoiceOver pass on the Mac app and the extension panel (announcements from a background menu bar app, status item name).
- Real installs in Firefox and Safari (sidebar opening, optional permission prompt, Highlight API in content scripts).
- Product decisions from ux-design.md: offscreen audio so reading survives closing the panel, a "read from here"
  click-to-start, whether to keep the optional all-sites permission.
- Contrast of macOS system colors measured with Accessibility Inspector (estimated only).
