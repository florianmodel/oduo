import { browser } from "./ext.js";

// Meeting transcription view (Chromium only: needs tabCapture + offscreen).
const $ = (id) => document.getElementById(id);
const fields = ["title", "lang", "keywords", "mic", "server"];
let current = { recording: false, lines: [], partial: {} };
let startedAt = null;
let starting = false;
let renderedLines = 0;

// ---- settings persistence
const saved = await browser.storage.local.get(fields);
if (saved.server === "ws://127.0.0.1:8765") saved.server = "ws://127.0.0.1:47865"; // old default
for (const f of fields) {
  if (saved[f] === undefined) continue;
  if ($(f).type === "checkbox") $(f).checked = saved[f]; else $(f).value = saved[f];
}
for (const f of fields) {
  $(f).addEventListener("change", () =>
    browser.storage.local.set({ [f]: $(f).type === "checkbox" ? $(f).checked : $(f).value }));
}

// ---- rendering
const fmt = (s) => {
  s = Math.max(0, Math.floor(s));
  const h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60, sec = s % 60;
  const p = (n) => String(n).padStart(2, "0");
  return h ? `${h}:${p(m)}:${p(sec)}` : `${p(m)}:${p(sec)}`;
};

function lineEl(speaker, time, text, pending) {
  const d = document.createElement("div");
  d.className = "line" + (pending ? " pending" : "");
  const meta = document.createElement("div"); meta.className = "meta";
  const who = document.createElement("span"); who.className = "who " + speaker; who.textContent = speaker;
  const t = document.createElement("span"); t.className = "time"; t.textContent = time;
  meta.append(who, t);
  const body = document.createElement("div"); body.className = "text"; body.textContent = text;
  d.append(meta, body);
  return d;
}

// The transcript is a polite live log: finished lines are only ever appended (so a screen reader's
// position is never reset). Interim text lives in one aria-hidden node that is replaced in place.
function render(st) {
  current = st;
  const main = $("transcript");
  const atBottom = main.scrollHeight - main.scrollTop - main.clientHeight < 40;
  if (st.lines.length < renderedLines) { main.replaceChildren(); renderedLines = 0; } // new session
  let partial = main.querySelector(".partial");
  if (!partial) {
    partial = document.createElement("div");
    partial.className = "partial";
    partial.setAttribute("aria-hidden", "true");
    main.append(partial);
  }
  // A final with new_line false grows the last line. Append only the new words as their own node,
  // so the live log announces just those and never re-reads or resets the line.
  const lastEl = partial.previousElementSibling;
  const grown = renderedLines && st.lines[renderedLines - 1];
  if (grown && lastEl?.classList.contains("line")) {
    const body = lastEl.querySelector(".text");
    if (grown.text.length > body.textContent.length && grown.text.startsWith(body.textContent)) {
      body.append(document.createTextNode(grown.text.slice(body.textContent.length)));
    } else if (grown.text !== body.textContent) {
      body.textContent = grown.text;
    }
  }
  for (const l of st.lines.slice(renderedLines)) partial.before(lineEl(l.speaker, fmt(l.start), l.text, false));
  renderedLines = st.lines.length;
  partial.replaceChildren(...Object.entries(st.partial || {}).filter(([, txt]) => txt).map(([sp, txt]) => lineEl(sp, "…", txt, true)));
  let empty = main.querySelector(".empty");
  if (!renderedLines && !partial.children.length) {
    if (!empty) { empty = document.createElement("p"); empty.className = "empty"; main.prepend(empty); }
    empty.textContent = st.recording ? "Listening…" : "Open your Google Meet tab and press Start. Audio never leaves this computer.";
  } else if (empty) empty.remove();
  if (atBottom) main.scrollTop = main.scrollHeight;

  const btn = $("toggle");
  btn.textContent = st.recording ? "Stop" : "Start transcribing";
  btn.classList.toggle("rec", st.recording);
  $("settings").querySelectorAll("input,select").forEach((e) => (e.disabled = st.recording));
  if (st.recording && !startedAt) startedAt = Date.now();
  if (!st.recording) { startedAt = null; $("timer").textContent = ""; }
  if (st.file) { $("file").textContent = st.file.split("/").pop(); $("file").title = st.file; }
  if (st.error) setStatus(st.error, true);
}

// Progress goes to the polite status region, errors to the assertive alert region.
function setStatus(text, error = false) {
  $("status").textContent = error ? "" : text || "";
  $("status-alert").textContent = error ? text || "" : "";
}

setInterval(() => { if (startedAt) $("timer").textContent = fmt((Date.now() - startedAt) / 1000); }, 1000);

browser.runtime.onMessage.addListener((msg) => {
  if (msg.target === "sidepanel" && msg.event === "update") render(msg.state);
});

// ---- actions
async function start() {
  if (starting) return;
  starting = true;
  // aria-disabled (not disabled) so keyboard focus stays on the button, which turns into "Stop".
  const btn = $("toggle");
  btn.setAttribute("aria-disabled", "true");
  setStatus("Starting…");
  try {
    const health = await fetch($("server").value.replace(/^ws/, "http") + "/health").catch(() => null);
    if (!health?.ok) throw new Error("The Oduo server isn't running. Open the Oduo app (Mac), or run ./run_server.sh (Mac) / run_server.ps1 (Windows), then press Start transcribing again.");
    const info = await health.json().catch(() => null);
    if (info?.engine !== "cactus-whistle") throw new Error(`Another program is using ${$("server").value}. Change the port in Settings.`);

    const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
    if (!tab || /^chrome(-extension)?:/.test(tab.url || "")) throw new Error("Switch to your meeting tab first.");
    const streamId = await browser.tabCapture.getMediaStreamId({ targetTabId: tab.id });
    const title = $("title").value.trim() || (tab.title || "Meeting").replace(/^Meet\s*[-–]\s*/, "Google Meet ");
    const res = await browser.runtime.sendMessage({
      target: "background", cmd: "start",
      payload: { streamId, tabId: tab.id, title, lang: $("lang").value, keywords: $("keywords").value,
                 includeMic: $("mic").checked, server: $("server").value.replace(/\/$/, "") },
    });
    if (!res?.ok) throw new Error(res?.error || "Could not start");
    if (!current.error) setStatus(`Transcribing "${title}"`);
  } catch (e) {
    let msg = String(e?.message || e);
    if (/invoked|activeTab|permission/i.test(msg))
      msg = "Chrome needs you to click the Oduo toolbar icon while the meeting tab is in front, then press Start.";
    setStatus(msg, true);
  } finally {
    starting = false;
    btn.removeAttribute("aria-disabled");
  }
}

async function stop() {
  $("toggle").setAttribute("aria-disabled", "true");
  try { await browser.runtime.sendMessage({ target: "background", cmd: "stop" }); }
  finally { $("toggle").removeAttribute("aria-disabled"); }
  setStatus(current.file ? "Saved to " + current.file : "Stopped");
}

$("toggle").addEventListener("click", () => {
  if ($("toggle").getAttribute("aria-disabled") === "true") return;
  return current.recording ? stop() : start();
});
$("grantMic").addEventListener("click", () => browser.tabs.create({ url: "permission.html" }));

function markdown() {
  const title = $("title").value.trim() || "Meeting";
  return `# ${title}\n\n` + current.lines.map((l) => `**[${fmt(l.start)}] ${l.speaker}:** ${l.text}`).join("\n\n") + "\n";
}
$("copy").addEventListener("click", async () => {
  try {
    await navigator.clipboard.writeText(markdown());
    setStatus("Copied transcript");
  } catch {
    setStatus("Couldn't copy. Use Download .md instead.", true);
  }
});
$("download").addEventListener("click", () => {
  const url = URL.createObjectURL(new Blob([markdown()], { type: "text/markdown" }));
  const a = Object.assign(document.createElement("a"), { href: url, download: `transcript-${new Date().toISOString().slice(0, 16).replace(":", "-")}.md` });
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
});

// ---- restore state if a capture is already running
render(await browser.runtime.sendMessage({ target: "background", cmd: "state" }).catch(() => current) || current);
if ($("mic").checked) {
  const perm = await navigator.permissions.query({ name: "microphone" }).catch(() => null);
  if (perm && perm.state !== "granted") setStatus('To include your own voice, click "Allow microphone…" in Settings once.');
}
