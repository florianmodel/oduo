# Security and privacy

## What stays local

- Audio, transcripts and text that is read aloud never leave your computer. The only network traffic is the
  one-time model download from Hugging Face during setup (or on first use, if a model is missing). After that
  the server makes no network requests.
- The server (`server/oduo_server.py`) listens on `127.0.0.1` only. It rejects WebSocket and HTTP requests
  from web pages: only requests without an `Origin` header (the Mac app) and from browser extension origins
  (`chrome-extension://`, `moz-extension://`, `safari-web-extension://`) are accepted.
- Text that is read aloud is never written to logs. Transcripts are written as Markdown to
  `~/Documents/Oduo Transcripts` (or `--out`).
- Cactus telemetry is turned off (`CACTUS_TELEMETRY=0`).

## Known limits

- Any browser extension installed in your browser could connect to the local server, not only Oduo's.
- To read selected text in apps that don't expose it through the accessibility API, the Mac app sends ⌘C to
  that app and restores your previous clipboard right after. Clipboard history tools may still record it.
- The Mac app is built and signed locally; it is not notarized by Apple.

## Reporting a problem

Please report security issues privately through GitHub's
[private vulnerability reporting](https://github.com/florianmodel/oduo/security/advisories/new)
rather than in a public issue.
