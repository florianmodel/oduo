# Oduo

## Project and verification

Read [README.md](README.md). Oduo has two flows: meeting transcription (STT) and read aloud (TTS). `mac/` covers desktop capture and the Mac reader, `extension/` covers the browser extension (Chrome, Edge, Firefox, Safari via `scripts/build_extensions.sh`), and `server/` owns transcription (`/stream`) and speech synthesis (`/speak`). Preserve the local audio/text path, the Me/Others speaker labels, and never log text that is read aloud. For an end-to-end check of transcription, use a short test call or fixture and verify the Markdown output and source labels; for read aloud, run `.venv/bin/python tests/test_speak.py`. Treat accessibility as a core requirement (see `docs/audit/`).

## Project skills

Use these when they fit the task: [`systematic-debugging`](.agents/skills/systematic-debugging/SKILL.md), [`conversational-ux`](.agents/skills/conversational-ux/SKILL.md).

## Working rules

- Read the applicable instructions and relevant files before editing. Make related changes together.
- Preserve existing tests and assertions. Explain why a suspected stale test needs to change before editing it.
- Keep changes proportional to the task. Mention useful follow-up separately and obtain authorization before expanding scope.
- Treat corrections as steering on the current task unless the user clearly replaces or cancels it.
- When asked to update project context, use the smallest relevant file. Create scratch, memory, or report files only when the task needs them.
- Before finishing, review the diff for unintended changes and report what you verified.
