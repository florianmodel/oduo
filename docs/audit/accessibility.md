# Oduo accessibility audit

**Answer:** Oduo's reading features are largely accessible: contrast, focus rings, tab semantics, reflow and the in-page highlight all pass. The gaps are in feedback to assistive tech. Nothing announces whether transcription started, failed or stopped, and the transport and Start buttons drop keyboard focus when they disable.

**Ready to ship: no, pending a VoiceOver check (blocking 1 inferred, should-fix 10, notes 11).** The check that settles the blocking item: with VoiceOver on, press Start transcribing in the side panel with the server stopped, then do the same in the Mac app. Expected: a spoken failure message. Today nothing is spoken.

## Review record

- Date: 2026-12-01. Standard: WCAG 2.2 A and AA. Severity buckets: ui-review `references/criteria.md` (blocking / should-fix / note). Skills followed: `accessibility-audit`, `ui-review`.
- Purpose (assumed): read web articles aloud and transcribe meetings locally, with Me/Others labels, for users including those who rely on assistive tech.
- Source: `extension/` copied to the scratchpad and served over HTTP with the earlier agent's chrome stub (`stub_chrome.js`). The real `sidepanel.html`, `sidepanel.js`, `read-panel.js` and `transcribe.js` ran unmodified. A contract mock of `/speak` stood in for the server (20 s tones). The only change was the server port.
- The pane's Chrome is 156. Real keypresses (Tab, Shift+Tab, Return, Space, ArrowRight) were sent through the browser tool. Colors were measured by script (computed color composited over effective background, WCAG relative luminance). The script is at `.../scratchpad/a11y/contrast.js` in the session scratchpad.
- Not run: a real screen reader, a real side panel (page zoom), forced-colors emulation, the Mac app. Mac findings are **code-inferred**. System-color contrast figures use published macOS system-color values, so measure them in Accessibility Inspector before fixing.
- Lint: the project has none for the extension. Not run.
- Shared pane: another agent was using the Browser pane. Everything here ran in a private tab, which has been closed. The mock server and HTTP server are stopped. No ports are left open.

## What passes (measured)

| Check | Result |
|---|---|
| Text contrast, Read and Transcribe, light and dark, 360 and 500 | 0 failures across 30+ text styles. Lowest enabled text is 4.70:1 (dark, muted on panel). Disabled controls are exempt. |
| Speaker labels | "Me" 5.97:1 light / 7.82:1 dark. "Others" 7.04:1 / 8.90:1. Text-labelled, so not color-only. |
| Focus ring | 3 px solid, offset 2 px. `#1a4fd6` on white is about 6.7:1. `#8ab4f8` on `#1e1f22` is 7.82:1. Shown on every control reached by Tab. |
| Non-text contrast | Field borders 4.69:1 (light) and 4.47:1 on the dark panel. Dark accent underline and progress fill 3.81:1. Primary button fill vs dark page is 2.91:1, but the button has a text label, so it passes 1.4.11. |
| Target size | Smallest control is 24 px tall (summary and link button). Most are at least 32 px. 2.5.8 passes. |
| Tab pattern | `tablist` > 2 `tab`s with `aria-controls`, and `tabpanel` with `aria-labelledby`. Roving `tabindex` is `[0,-1]`. ArrowRight moves focus and selection. Home and End are handled. |
| Reflow and text spacing | At 320 px there is no horizontal scroll. WCAG 1.4.12 spacing overrides at 360 px clip nothing except `#rd-source` (see N7). At 500 px there is no overflow in either view. |
| Live updates in Read view | `#rd-status` is `role=status` (we saw "Preparing…", "Loading the voice…", "Reading the page: 5 sentences." in the mutation log). `#rd-error` is `role=alert` with a "Problem:" prefix from CSS, so not color-only. The per-sentence text is deliberately not live, so there is no chatter. |
| Reader highlight, page semantics | After `extract` and `highlight`, `document.documentElement.outerHTML` is byte-identical. `document.activeElement` stays BODY, selection ranges stay 0, no ARIA is added. Uses the CSS Custom Highlight API (no wrapper nodes). |
| Reader highlight, cleanup | After `stop()`, `CSS.highlights.has('oduo-reading')` is false, adopted sheets 0, `#oduo-reader-style` count 0. The outline fallback (forced by removing `Highlight`) set `outline: 3px solid #b45309` and removed it on stop. |
| Reader highlight, contrast | Text `#000` on `#ffd54f` is 14.88:1. Yellow vs `#1e1f22` is 11.68:1. Yellow vs white is only 1.41:1, but a 2 px underline carries the indicator there. Fallback outline `#b45309` is 5.02:1 on white and 3.28:1 on `#1e1f22`. |
| Native names and language | `<html lang="en">`. Options carry `lang` for each voice language. The sentence element gets the page language. |

## Findings

### Blocking

**B1. Transcribe: a screen-reader user gets no signal that recording started, failed or stopped (inferred).**
- WCAG 4.1.3 Status Messages (AA), 2.4.3 Focus Order.
- Side panel: `#status` (`sidepanel.html:91`) has no `role` or `aria-live`. The mutation log after Start with the server down shows "Starting…" then the error text, and `role` is null. Pressing Start also disables `#toggle` (`transcribe.js:79`, `:104`), so focus falls to BODY (measured: `activeElement` = BODY, `toggle` re-enabled). The user hears nothing and is no longer on the button that would have said "Stop".
- Capture: `transcribe-error-500-light.jpg` shows the error visible on screen only.
- Mac app (code): `AppState.status` is plain `Text` (`OduoApp.swift:87`, `AppState.swift:168-276`). `grep announce` finds only `Speaker.swift`, so "Can't capture…", "Microphone access denied…" and "Saved: …" are never announced.
- Why it blocks: someone can sit through a meeting believing it is being transcribed.
- Fix: make `#status` `role="status"`, or `role="alert"` when `.error`, and move errors to alert. Keep focus on `#toggle` (use `aria-disabled` plus a guard, or re-focus after `finally`). On Mac, call `NSAccessibility.post(.announcementRequested)` from `AppState` on start, failure, stop and "Saved".
- Check that fails today: VoiceOver Start with server down speaks nothing.

### Should-fix

**S1. Keyboard focus is dropped when a focused button becomes disabled.** WCAG 2.4.3 (A), 3.2.2 context, 2.4.7.
- `button 'Previous'` (`#rd-prev`): reaching sentence 1 with Enter gives `activeElement` = BODY. Measured focus events: `rd-prev`, then `out:rd-prev`.
- `button 'Stop'` (`#rd-stop`): Space makes `activeElement` BODY and the "Stopped" status appears. `render()` at `read-panel.js:99-102` sets `disabled`.
- `button 'Next'` does the same at the last sentence. The Transcribe Start case is in B1.
- A keyboard user must Tab back from the top. Moving focus to the logical next control would fix it.
- Fix: before disabling a focused control, move focus to `#rd-play` (or `#rd-page` after Stop). Or use `aria-disabled="true"` and ignore the click, which also keeps the button discoverable by screen readers.
- Check: after Stop, `document.activeElement.id` is non-empty.

**S2. Transcript region has no usable role or name, is not a live log, and is rebuilt on every update.** WCAG 4.1.2 (A), 4.1.3, 1.3.1.
- `div#transcript` (`sidepanel.html:92`) has `tabindex=0` and `aria-label="Transcript"` on a role-less div. The accessibility tree shows `generic "Transcript"`, so the name is not exposed as a landmark or region.
- `render()` calls `main.replaceChildren()` (`transcribe.js:45`) on every partial, which resets a screen reader's virtual cursor inside the transcript.
- Fix: `role="log"` with `aria-live="off"` and an `aria-label`, plus append-only updates (finalized lines never change). Optionally offer an announce-new-lines toggle. Combine speaker, time and text into one element so reading order is "Me, 00:04, text".
- Check: `getComputedRole(#transcript)` is `log`, and existing child nodes persist across updates.

**S3. Reduced motion is not honored when the site sets `scroll-behavior: smooth`.** WCAG 2.3.3 (AAA, but the project states the intent), 2.2.2.
- `reader.js:371` picks `behavior: "auto"` under reduced motion. `auto` defers to the page's CSS.
- Measured with a patched `matchMedia` and `html{scroll-behavior:smooth}`: scrollY samples `[0,15,70,185,475]` ms-spaced. It animated. With no site CSS the instant path works (`[3290]` right away).
- Fix: use `behavior: "instant"` when `reducedMotion()` is true.
- Check: with reduced motion and site smooth scroll, the first sample after `highlight()` equals the target.

**S4. Mac menu bar icon has no accessible name or recording state (code-inferred).** WCAG 4.1.2, 1.1.1, 1.4.1.
- `OduoApp.swift:12` labels the MenuBarExtra with `Image(systemName: state.isRecording ? "waveform.circle.fill" : "waveform")`. There is no `.accessibilityLabel`. Recording is shown only by a glyph change.
- Fix: `.accessibilityLabel(state.isRecording ? "Oduo, recording" : "Oduo")`.
- Check: Accessibility Inspector shows the label on the status item.

**S5. Mac live transcript snaps to the bottom on every partial (code-inferred).** WCAG 2.2.2, 2.4.3.
- `OduoApp.swift:135-136` calls `proxy.scrollTo("bottom")` on every `lines` or `partial` change, unconditionally. A user reading earlier text is pulled away several times a second. The web panel handles this with an `atBottom` guard (`transcribe.js:44`).
- Fix: only auto-scroll when the view is already near the bottom, and add a "Jump to latest" control when it is not.
- Check: scroll up during a recording and the position holds.

**S6. Mac global shortcut collides with the VoiceOver modifier and fails silently (code-inferred).** WCAG 2.1.4 spirit, 3.3.1, 4.1.3.
- `Speaker.swift:479` registers ⌃⌥R via `RegisterEventHotKey`. Control-Option is the default VoiceOver modifier, so VO users have a whole command namespace there. Registration success is only `dlog`-ed (`:481`). The UI always says "Shortcut: Control-Option-R" (`SpeakerView.swift:19`).
- Not checked here: whether VO or the hotkey wins when both are active. That needs a VO run.
- Fix: let the user change the shortcut (store the key code), show real registration status ("Shortcut unavailable: another app uses it"), and test with VO on.
- Check: press ⌃⌥R with VO running and confirm Oduo reacts or says why not.

**S7. Mac hotkey fallback to the clipboard is silent, and announcements may not be spoken (code-inferred).** WCAG 4.1.3, 3.3.1.
- `Speaker.swift:146-147`: the "Nothing was selected" case sets `notice` only. There is no `announce()`, unlike `.notTrusted` at `:143`. The popover is not visible when the hotkey is used from another app, so a user hears an old clipboard. All announcements use `.priority: high` (`:398`), including the plain "Reading N sentences" confirmation. That interrupts VO right as Oduo's own audio starts.
- The notification is posted on `NSApp` of an `LSUIElement` app that is not frontmost (`build_app.sh:28`). Whether VO speaks it is unverified.
- Fix: announce the fallback, use medium priority for confirmations, and verify background speech with VO.
- Check: with VO on and another app frontmost, press ⌃⌥R with nothing selected; the fallback is spoken.

**S8. Mac text contrast and size (code-inferred, values from published system colors).** WCAG 1.4.3, 1.4.4.
- Essential text uses `.caption` (about 10 pt on macOS): shortcut hint (`SpeakerView.swift:19`), Accessibility-permission instructions (`:25`), errors (`:35`), status (`OduoApp.swift:87`), diagnostics.
- `.red` text is about 3.55:1 on a light window (error `SpeakerView.swift:36`, timer `OduoApp.swift:53`, diagnostics `OduoApp.swift:192-193`). `.secondary` is about 3.9:1. `.tertiary` timestamps (`OduoApp.swift:163`) are about 1.8:1. `Color.blue` "Me" label is about 4.0:1 and `Color.purple` "Others" about 4.1:1 at 10 pt bold (`OduoApp.swift:162`). All fail 4.5:1 in light mode.
- macOS SwiftUI has no Dynamic Type, and the window is fixed at 340 pt (`OduoApp.swift:107`).
- Fix: use `.callout` or `.footnote` for essential text, use `.primary` for errors with the icon carrying severity, use `Color(nsColor: .labelColor)` variants for speaker names with the existing text label, and measure all of them in Accessibility Inspector in light, dark and Increase Contrast.
- Check: each of those text styles reports at least 4.5:1.

**S9. Permission page: no language, silent result, self-closing, raw error code.** WCAG 3.1.1 (A), 4.1.3, 2.2.1, 3.3.1.
- `extension/permission.html`: `document.documentElement.lang` is null, there is no `<main>`, and `#msg` (`permission.js:4`, `:8`) has no live role. Capture `permission-dark.jpg`.
- On success the tab closes after 1.5 s (`permission.js:6`), faster than most SR users can hear "Done". On failure the text shows "(NotAllowedError)". It also tells users to reload the page, which re-triggers the prompt without saying so.
- Fix: add `<html lang="en">`, wrap in `<main>`, add `role="status"` on `#msg`, drop or lengthen the auto-close (at least 10 s, or leave open with a Close button), and replace the error name with plain words.
- Check: the page loads with `lang`, and the result text is a live region.

**S10. The keyboard shortcut is documented only under the "Server" disclosure.** No single SC; discoverability of the keyboard path (2.1.1 in practice).
- The only mention of the keyboard shortcut and right-click menu is inside `<details><summary>Server</summary>` (`sidepanel.html:62-67`), a label that does not suggest it. A screen-reader user scanning for how to start reading from the keyboard will not look under "Server".
- Fix: a separate "Shortcuts" disclosure, or one line under the action buttons.
- Check: the text "Alt+Shift+R" is reachable without opening Server.

### Notes

- **N1. WCAG 2.2.2, `reader.js:367-375`.** The page scrolls itself to every new sentence outside the central 84% of the viewport, with no off switch. A user exploring ahead is pulled back. Offer "Follow reading" on and off.
- **N2. WCAG 1.4.1 and consistency.** Transcribe errors differ from normal status only by color and bold (`sidepanel.css:78`), unlike Read errors that carry "Problem:". Add the same prefix.
- **N3. WCAG 4.1.2.** `#timer` in the header (`sidepanel.html:11`) reads as a bare "00:12" next to the heading. Add `aria-label="Recording time"`, or `role="timer"` with `aria-live="off"`.
- **N4. WCAG 3.2.2 (Mac).** `.keyboardShortcut(.defaultAction)` on Start (`OduoApp.swift:84`) means Return in the Title or Keywords field may start recording. Check this on a real build.
- **N5. WCAG 1.3.1 (Mac).** `LineView` exposes speaker, time and text as three elements (`OduoApp.swift:158-168`). Combine them. `LazyVStack` may leave offscreen lines out of the accessibility tree for long meetings.
- **N6. WCAG 1.4.4 (Mac).** The transcript footer status is `.lineLimit(1)` (`OduoApp.swift:140`), so errors are truncated with no way to read them. The popover version wraps.
- **N7. WCAG 1.4.4, 1.4.10.** `#rd-source` (page title) is `nowrap` plus ellipsis (`sidepanel.css:50`). Measured: scrollWidth 460 vs clientWidth 310 for a realistic title, with no `title`. `#file` truncates the same way and only has a `title` tooltip.
- **N8. WCAG 2.1.1.** `.sentence` has `max-height: 14em; overflow-y: auto` (`sidepanel.css:51`). With a 1,500-character sentence (scroll 810 vs client 210) it is keyboard-focusable in Chrome 156, but unnamed. Chrome 116-129 (manifest minimum) does not focus scrollers, so the clipped text cannot be reached. Add `tabindex="0"` and a label, or drop the cap.
- **N9. WCAG 1.4.10, 1.4.4.** At 180 px (200% of 360) `fieldset.voice` overflows by 21 px and the selects clip. Below the 320 px reflow floor, so not a failure, but real at 200% in a 360 px panel.
- **N10. Forced colors (code-inferred).** `reader.js:329` uses `Highlight` and `HighlightText` for the reading highlight. That is the same color as the user's own text selection, so the two are indistinguishable. The 2 px underline remains. Nothing here could be rendered to check.
- **N11. Mac and web wording.** The extension hint says "Alt" (`sidepanel.html:65`) for a Mac-only product. Say Option. Also `Voice` appears as both a fieldset legend and a field label (`sidepanel.html:49-54`), read twice. Copy failure has no catch and success feedback goes to the non-live `#status` (`transcribe.js:120-123`).

## Edge cases

| Case | Shown |
|---|---|
| Empty (no transcript, no read session) | shown |
| Loading, "Loading the voice…" | shown (status) |
| Error: server down, Read and Transcribe | shown (`read-error-360-dark.jpg`, `transcribe-error-500-light.jpg`) |
| Long content: 1,500-char sentence, long page title | shown (N7, N8) |
| Narrowest and widest: 320, 360, 500, 180 | shown |
| Reduced motion, page highlight scroll | shown (S3, via patched `matchMedia`) |
| Forced colors | not shown, code-inferred (N10) |
| Real screen reader (VoiceOver, NVDA) | not shown |
| Real side panel and page zoom | not shown |
| Offline or connection lost mid-read | not shown (code reviewed, `read-panel.js:268-276`) |
| First use with no mic permission | partly shown (permission page) |
| Mac app UI | not shown, code-inferred |

## For a person to decide

- Should VoiceOver users hear transcript lines live at all? In a call they already hear the meeting. A "speak new lines" toggle (off by default) would be the compromise.
- Should the shortcut be user-configurable on the Mac, or only fixed?
- Should "Follow reading" scroll be on by default for sighted users?

## Dismissed and left out

- Dark primary-button fill at 2.91:1: the text label identifies the control, so 1.4.11 passes.
- Disabled transport buttons at 2.84:1: exempt.
- Sentence text not announced as it advances: intentional, avoids stacking over the audio.
- Code defect: the Mac `Button` action at `OduoApp.swift:73` calls `openWindow` right after an async `toggle()`, so the transcript window may open at Start rather than Stop. A QA point, not an accessibility finding.

## Captures (docs/audit/captures/)

- `read-playing-360-light.jpg`, `read-playing-500-dark.jpg`, `read-error-360-dark.jpg`
- `transcribe-360-light.jpg`, `transcribe-error-500-light.jpg`
- `reader-highlight-light.jpg`, `reader-highlight-darksite.jpg`
- `permission-dark.jpg`

Coverage: side panel Read and Transcribe, light and dark, at 360 and 500 (plus 320 and 180 for reflow); contrast scripted for 4 view-theme states and the reader highlight on light and dark pages; keyboard probes for tab order, focus ring, roving tabs, disabled-focus loss, Start and Stop; reader highlight DOM, focus, scroll, reduced-motion and cleanup probes; permission page rendered dark. Not covered: real screen readers, forced-colors rendering, page zoom in a real side panel, the Mac app beyond code reading (Mac findings are code-inferred), Firefox and Safari variants.
