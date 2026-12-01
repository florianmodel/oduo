# Whistle Meet

## Project and verification

Read [README.md](README.md). `mac/` covers desktop capture, `chrome/` covers the browser extension, and `server/` owns transcription. Preserve the local audio/text path and the Me/Others speaker labels. For an end-to-end check, use a short test call or fixture and verify the Markdown output and source labels.

## Project skills

Use these when they fit the task: [`systematic-debugging`](.agents/skills/systematic-debugging/SKILL.md), [`conversational-ux`](.agents/skills/conversational-ux/SKILL.md).

## Working rules

- Read the applicable instructions and relevant files before editing. Make related changes together.
- Preserve existing tests and assertions. Explain why a suspected stale test needs to change before editing it.
- Keep changes proportional to the task. Mention useful follow-up separately and obtain authorization before expanding scope.
- Treat corrections as steering on the current task unless the user clearly replaces or cancels it.
- When asked to update project context, use the smallest relevant file. Create scratch, memory, or report files only when the task needs them.
- Before finishing, review the diff for unintended changes and report what you verified.
