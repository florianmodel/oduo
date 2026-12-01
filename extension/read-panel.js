// "Read aloud" view: extracts the page via the content script, gets speech from the local
// Oduo server (ws /speak), plays it, and tells the page which sentence is current.
import { browser } from "./ext.js";

const $ = (id) => document.getElementById(id);

const DEFAULT_SERVER = "ws://127.0.0.1:47865";
const AHEAD = 2; // sentences requested ahead of the one playing
const SPEEDS = [0.75, 1, 1.25, 1.5, 1.75, 2];
const VOICES = ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"]
  .map((id) => [id, `${id[0] === "F" ? "Female" : "Male"} ${id[1]}`]);
// Native names, ordered by English name.
const LANGS = [
  ["ar", "العربية"], ["bg", "Български"], ["hr", "Hrvatski"], ["cs", "Čeština"], ["da", "Dansk"],
  ["nl", "Nederlands"], ["en", "English"], ["et", "Eesti"], ["fi", "Suomi"], ["fr", "Français"],
  ["de", "Deutsch"], ["el", "Ελληνικά"], ["hi", "हिन्दी"], ["hu", "Magyar"], ["id", "Bahasa Indonesia"],
  ["it", "Italiano"], ["ja", "日本語"], ["ko", "한국어"], ["lv", "Latviešu"], ["lt", "Lietuvių"],
  ["pl", "Polski"], ["pt", "Português"], ["ro", "Română"], ["ru", "Русский"], ["sk", "Slovenčina"],
  ["sl", "Slovenščina"], ["es", "Español"], ["sv", "Svenska"], ["tr", "Türkçe"], ["uk", "Українська"],
  ["vi", "Tiếng Việt"],
];
const LANG_CODES = new Set(LANGS.map(([c]) => c));

export const readerApi = { onShowReader: () => {}, start };

const prefs = { speed: 1, voice: "F1", lang: "auto" };
let serverUrl = DEFAULT_SERVER;

// Session state. `active` means sentences are loaded for a tab (playing, paused or finished).
const S = {
  active: false, finished: false, tabId: null, title: "", url: "", pageLang: "", sentences: [],
  index: 0, wantPlay: false, audioIdx: -1, buffering: false,
  ws: null, connecting: null, meta: null, seq: 0,
  cache: new Map(), // sentence index -> { id, state: pending|ready|failed, url, duration }
  byId: new Map(),
};
const audio = new Audio();
let lastStatus = "";
let bufferTimer = null;

// ------------------------------------------------------------------ small helpers

function fillSelect(el, items, selected) {
  el.replaceChildren(...items.map(([value, label, lang]) => {
    const o = new Option(label, value, false, String(value) === String(selected));
    if (lang) o.lang = lang;
    return o;
  }));
}

function setStatus(text) {
  if (text === lastStatus) return;
  lastStatus = text;
  $("rd-status").textContent = text;
}

function showError(text, { grant = false } = {}) {
  $("rd-error-text").textContent = text;
  $("rd-grant").hidden = !grant;
  $("rd-error").hidden = false;
}

function clearError() {
  $("rd-error").hidden = true;
  $("rd-error-text").textContent = "";
  $("rd-grant").hidden = true;
}

const wsOpen = () => S.ws && S.ws.readyState === WebSocket.OPEN;

function effectiveLang() {
  if (prefs.lang !== "auto") return prefs.lang;
  return LANG_CODES.has(S.pageLang) ? S.pageLang : "auto";
}

function primaryLang(tag) {
  return String(tag || "").toLowerCase().split(/[-_]/)[0];
}

// ------------------------------------------------------------------ rendering

function render() {
  const n = S.sentences.length;
  $("rd-now").hidden = !S.active;
  if (S.active) {
    $("rd-source").textContent = S.title;
    const sentence = $("rd-sentence");
    sentence.textContent = S.sentences[S.index] || "";
    sentence.lang = S.pageLang || "";
    $("rd-progress").textContent = `Sentence ${S.index + 1} of ${n}`;
    $("rd-bar").max = Math.max(1, n);
    $("rd-bar").value = S.index + 1;
  }
  const playing = S.active && S.wantPlay && !S.finished;
  $("rd-play-label").textContent = playing ? "Pause" : S.finished ? "Replay" : "Play";
  $("rd-play-icon").innerHTML = playing
    ? '<path d="M3 2h3.5v12H3zM9.5 2H13v12H9.5z"/>'
    : '<path d="M3 2l11 6-11 6z"/>';
  $("rd-play").disabled = !S.active;
  $("rd-prev").disabled = !S.active || S.index <= 0;
  $("rd-next").disabled = !S.active || S.index >= n - 1;
  $("rd-stop").disabled = !S.active;
  updateMediaSession(playing);
}

function updateMediaSession(playing) {
  try {
    if (!("mediaSession" in navigator)) return;
    navigator.mediaSession.playbackState = !S.active ? "none" : playing ? "playing" : "paused";
    if (S.active) navigator.mediaSession.metadata = new MediaMetadata({ title: S.title || "Oduo", artist: "Oduo read aloud" });
  } catch { /* optional */ }
}

// ------------------------------------------------------------------ talking to the page

async function sendToPage(msg) {
  return browser.tabs.sendMessage(S.tabId, { target: "oduo-reader", ...msg }, { frameId: 0 });
}

function highlight() {
  if (S.tabId == null) return;
  sendToPage({ cmd: "highlight", index: S.index }).catch(() => {
    if (S.active) endSession("The page changed or was closed, so reading stopped. Press Read page to start again.");
  });
}

async function getTargetTab(preferredId) {
  if (preferredId != null) {
    try { return await browser.tabs.get(preferredId); } catch { /* fall through */ }
  }
  const own = browser.runtime.getURL("");
  let [tab] = await browser.tabs.query({ active: true, currentWindow: true });
  if (!tab || (tab.url || "").startsWith(own)) {
    // Opened as a standalone window (no side panel, e.g. Safari): use the browser window behind it.
    [tab] = await browser.tabs.query({ active: true, windowType: "normal" });
  }
  return tab;
}

const READABLE_URL = /^(https?|file|ftp):/i;

// ------------------------------------------------------------------ starting a read

async function startReading(mode, { tabId = null, fallbackText = "" } = {}) {
  readerApi.onShowReader();
  await endSession(null, { silent: true });
  clearError();
  setStatus("Preparing…");
  const tab = await getTargetTab(tabId);
  if (!tab) return failStart("Oduo couldn't find a page to read. Switch to the page and try again.");
  if (tab.url && !READABLE_URL.test(tab.url)) {
    return failStart("Oduo can't read this kind of page (browser pages, extension stores and similar are off limits). Open a normal web page.");
  }
  try {
    await browser.scripting.executeScript({ target: { tabId: tab.id }, files: ["reader.js"] });
  } catch (e) {
    return failStart(
      "Oduo doesn't have permission to read this page yet. Click the Oduo toolbar icon on the page, use its right-click menu, " +
      "or press the shortcut, or allow access below. PDFs and some special pages can't be read.", { grant: true });
  }
  let res;
  try {
    res = await browser.tabs.sendMessage(tab.id, { target: "oduo-reader", cmd: "extract", mode, fallbackText }, { frameId: 0 });
  } catch (e) {
    return failStart("Couldn't talk to the page. Reload it and try again.");
  }
  if (!res?.ok) {
    return failStart(res?.error === "no-selection"
      ? "Nothing is selected. Select some text on the page, then press Read selection."
      : res?.error === "empty"
        ? "Oduo couldn't find readable text here."
        : "Couldn't read this page" + (res?.error ? ` (${res.error})` : "."));
  }
  Object.assign(S, {
    active: true, finished: false, tabId: tab.id, title: res.title || tab.title || "", url: res.url || "",
    pageLang: primaryLang(res.lang), sentences: res.sentences, index: 0, wantPlay: true, audioIdx: -1,
  });
  render();
  highlight();
  try {
    await connect();
  } catch (e) {
    return endSession(String(e.message || e), { error: true });
  }
  const what = mode === "selection" ? "the selection" : "the page";
  setStatus(`Reading ${what}: ${res.sentences.length} sentence${res.sentences.length === 1 ? "" : "s"}.` +
    (res.truncated ? " It is very long, so only the first part will be read." : ""));
  pump();
  tryPlay();
}

function failStart(message, opts) {
  setStatus("");
  showError(message, opts);
}

// ------------------------------------------------------------------ server connection

async function diagnoseServer() {
  const base = serverUrl.replace(/^ws/, "http").replace(/\/$/, "");
  let info = null;
  try {
    const r = await fetch(base + "/health");
    if (r.ok) info = await r.json();
  } catch { /* not reachable */ }
  if (!info) {
    return `Can't reach the Oduo server at ${serverUrl}. Start the Oduo Mac app, or run ./run_server.sh in the Oduo folder, ` +
      "then try again. If it is running, check the address under Server.";
  }
  if (info.engine !== "cactus-whistle") return `Another program is using ${serverUrl}. Change the address under Server.`;
  if (info.tts === false) return "The Oduo server is running but reading aloud isn't set up on it. Run ./setup.sh again, then restart the server.";
  if (info.tts === undefined) return "This Oduo server is too old for reading aloud. Update Oduo and restart the server (quit the Mac app, or stop run_server.sh and start it again).";
  return `The Oduo server at ${serverUrl} refused the connection for reading aloud. Restart it and try again.`;
}

function connect() {
  if (wsOpen()) return Promise.resolve();
  if (S.connecting) return S.connecting;
  S.connecting = new Promise((resolve, reject) => {
    let ws;
    let ready = false;
    let settled = false;
    const fail = async (msg) => {
      if (settled) return;
      settled = true;
      reject(new Error(msg || await diagnoseServer()));
    };
    try {
      ws = new WebSocket(serverUrl.replace(/\/$/, "") + "/speak");
    } catch {
      fail();
      return;
    }
    ws.binaryType = "arraybuffer";
    S.ws = ws;
    ws.onopen = () => { if (!ready) setStatus("Loading the voice…"); };
    ws.onmessage = (e) => {
      if (S.ws !== ws) return;
      if (typeof e.data !== "string") return onAudioFrame(e.data);
      let d;
      try { d = JSON.parse(e.data); } catch { return; }
      if (d.type === "ready" && !ready) {
        ready = true;
        settled = true;
        resolve();
      } else if (d.type === "error" && !ready && !d.id) {
        fail(`The voice couldn't be loaded: ${d.message}`);
      } else {
        onServerMessage(d);
      }
    };
    ws.onerror = () => { if (!ready) fail(); };
    ws.onclose = () => {
      if (!ready) return fail();
      if (S.ws === ws) { S.ws = null; onSocketLost(); }
    };
  }).finally(() => { S.connecting = null; });
  return S.connecting;
}

function closeSocket() {
  const ws = S.ws;
  S.ws = null;
  if (ws) { try { ws.close(); } catch { /* ignore */ } }
  S.meta = null;
}

function onSocketLost() {
  // Anything in flight is gone; keep what already arrived and reconnect on demand.
  for (const [i, e] of S.cache) if (e.state === "pending") { S.byId.delete(e.id); S.cache.delete(i); }
  if (!S.active || S.finished) return;
  if (S.wantPlay) {
    pauseNow();
    setStatus("Connection to the Oduo server was lost. Press Play to reconnect.");
  }
}

function onServerMessage(d) {
  if (d.type === "audio") {
    S.meta = d;
  } else if (d.type === "error") {
    const e = d.id && S.byId.get(d.id);
    if (e) {
      e.state = "failed";
      if (S.cache.get(S.index) === e) { setStatus("Skipping a sentence the voice couldn't read."); tryPlay(); }
    } else if (!d.id) {
      pauseNow();
      showError(`The Oduo server reported a problem: ${d.message}`);
    }
  }
}

function onAudioFrame(buf) {
  const meta = S.meta;
  S.meta = null;
  const e = meta && S.byId.get(meta.id);
  if (!e || S.cache.get(e.index) !== e) return; // cancelled while in flight
  e.url = URL.createObjectURL(new Blob([buf], { type: "audio/wav" }));
  e.duration = meta.duration;
  e.state = "ready";
  tryPlay();
}

// ------------------------------------------------------------------ prefetch + playback

function request(i) {
  const id = `s${++S.seq}`;
  const e = { id, index: i, state: "pending", url: null };
  S.cache.set(i, e);
  S.byId.set(id, e);
  S.ws.send(JSON.stringify({
    type: "synth", id, text: S.sentences[i], lang: effectiveLang(), voice: prefs.voice, speed: prefs.speed,
  }));
}

function pump() {
  if (!S.active || S.finished) return;
  if (!wsOpen()) {
    if (S.wantPlay && !S.connecting) {
      connect().then(pump).catch((e) => endSession(String(e.message || e), { error: true }));
    }
    return;
  }
  const last = Math.min(S.index + AHEAD, S.sentences.length - 1);
  for (let i = S.index; i <= last; i++) if (!S.cache.has(i)) request(i);
}

function dropEntry(i, cancelOnServer) {
  const e = S.cache.get(i);
  if (!e) return;
  if (cancelOnServer && e.state === "pending" && wsOpen()) S.ws.send(JSON.stringify({ type: "cancel", id: e.id }));
  if (e.url) URL.revokeObjectURL(e.url);
  S.byId.delete(e.id);
  S.cache.delete(i);
}

function setBuffering(on) {
  if (on === S.buffering) return;
  S.buffering = on;
  clearTimeout(bufferTimer);
  // Only say something when the wait is noticeable; most sentences are ready in time.
  if (on) bufferTimer = setTimeout(() => { if (S.buffering && S.wantPlay) setStatus("Preparing audio…"); }, 1200);
}

function tryPlay() {
  if (!S.active || S.finished || !S.wantPlay) return;
  if (S.audioIdx === S.index) {
    if (audio.paused) playAudio();
    return;
  }
  const e = S.cache.get(S.index);
  if (!e) { setBuffering(true); pump(); return; }
  if (e.state === "failed") { advance(); return; }
  if (e.state !== "ready") { setBuffering(true); return; }
  setBuffering(false);
  if (lastStatus === "Preparing audio…") setStatus("Playing");
  audio.src = e.url;
  S.audioIdx = S.index;
  playAudio();
}

function playAudio() {
  const p = audio.play();
  if (p && p.catch) {
    p.catch((err) => {
      if (err?.name === "AbortError") return; // a newer load replaced it
      pauseNow();
      setStatus(err?.name === "NotAllowedError"
        ? "The browser blocked automatic playback. Press Play to start."
        : "Couldn't play the audio. Press Play to try again.");
    });
  }
}

function pauseNow() {
  S.wantPlay = false;
  setBuffering(false);
  audio.pause();
  render();
}

function advance() {
  // Called when the current sentence is done (or skipped).
  dropEntry(S.index, false);
  S.audioIdx = -1;
  if (S.index >= S.sentences.length - 1) return finish();
  S.index++;
  render();
  highlight();
  pump();
  tryPlay();
}

function finish() {
  S.finished = true;
  S.wantPlay = false;
  S.audioIdx = -1;
  setBuffering(false);
  for (const i of [...S.cache.keys()]) dropEntry(i, true);
  closeSocket();
  sendToPage({ cmd: "clear" }).catch(() => {});
  setStatus("Finished reading.");
  render();
}

audio.addEventListener("ended", () => { if (S.active && !S.finished) advance(); });
audio.addEventListener("error", () => {
  if (!S.active || S.finished || !audio.src) return;
  setStatus("Skipping a sentence that couldn't be played.");
  advance();
});

function goTo(i) {
  if (!S.active) return;
  i = Math.max(0, Math.min(S.sentences.length - 1, i));
  S.finished = false;
  audio.pause();
  audio.removeAttribute("src");
  S.audioIdx = -1;
  S.index = i;
  for (const k of [...S.cache.keys()]) if (k < i || k > i + AHEAD) dropEntry(k, true);
  render();
  highlight();
  if (S.wantPlay) { pump(); tryPlay(); } else if (wsOpen()) pump();
}

// Voice, speed or language changed: drop anything prefetched with the old settings.
function flushPrefetch() {
  if (!S.active || S.finished) return;
  if (wsOpen()) S.ws.send(JSON.stringify({ type: "cancel" }));
  for (const k of [...S.cache.keys()]) if (k !== S.audioIdx) dropEntry(k, false);
  if (S.wantPlay || wsOpen()) pump();
  if (S.wantPlay) tryPlay();
}

// ------------------------------------------------------------------ controls

function reconnectAndPlay(doneStatus) {
  setStatus("Connecting…");
  connect()
    .then(() => { setStatus(doneStatus); pump(); tryPlay(); })
    .catch((e) => endSession(String(e.message || e), { error: true }));
}

function togglePlay() {
  if (!S.active) return;
  if (S.finished) {
    S.finished = false;
    S.wantPlay = true;
    S.index = 0;
    S.audioIdx = -1;
    render();
    highlight();
    reconnectAndPlay("Reading from the start.");
    return;
  }
  if (S.wantPlay) {
    pauseNow();
    setStatus("Paused");
  } else {
    S.wantPlay = true;
    clearError();
    render();
    if (!wsOpen()) {
      reconnectAndPlay("Playing");
    } else {
      setStatus("Playing");
      pump();
      tryPlay();
    }
  }
}

async function endSession(message, { error = false, silent = false } = {}) {
  const tabId = S.tabId;
  const had = S.active;
  for (const k of [...S.cache.keys()]) dropEntry(k, true);
  audio.pause();
  audio.removeAttribute("src");
  closeSocket();
  setBuffering(false);
  Object.assign(S, { active: false, finished: false, wantPlay: false, audioIdx: -1, sentences: [], index: 0, tabId: null });
  if (tabId != null && had) browser.tabs.sendMessage(tabId, { target: "oduo-reader", cmd: "stop" }, { frameId: 0 }).catch(() => {});
  if (!error) clearError();
  if (error) setStatus("");
  if (message) { if (error) showError(message); else setStatus(message); }
  else if (had && !silent) setStatus("Stopped");
  render();
}

function stopClicked() {
  endSession(null);
}

$("rd-page").addEventListener("click", () => startReading("page"));
$("rd-selection").addEventListener("click", () => startReading("selection"));
$("rd-play").addEventListener("click", togglePlay);
$("rd-prev").addEventListener("click", () => goTo(S.index - 1));
$("rd-next").addEventListener("click", () => goTo(S.index + 1));
$("rd-stop").addEventListener("click", stopClicked);
$("rd-grant").addEventListener("click", () => {
  // Must run synchronously inside the click for the browser to show its prompt.
  browser.permissions.request({ origins: ["http://*/*", "https://*/*"] }).then((ok) => {
    if (ok) { clearError(); startReading("page"); }
    else showError("Access wasn't granted. You can still read a page by clicking the Oduo toolbar icon on it first.", { grant: true });
  }).catch(() => showError("This browser didn't allow the request. Click the Oduo toolbar icon on the page first, then press Read page."));
});

try {
  navigator.mediaSession.setActionHandler("play", () => { if (S.active && !S.wantPlay) togglePlay(); });
  navigator.mediaSession.setActionHandler("pause", () => { if (S.active && S.wantPlay) togglePlay(); });
  navigator.mediaSession.setActionHandler("previoustrack", () => goTo(S.index - 1));
  navigator.mediaSession.setActionHandler("nexttrack", () => goTo(S.index + 1));
  navigator.mediaSession.setActionHandler("stop", stopClicked);
} catch { /* not supported everywhere */ }

// ------------------------------------------------------------------ settings

fillSelect($("rd-speed"), SPEEDS.map((v) => [v, `${v}×`]), prefs.speed);
fillSelect($("rd-voice"), VOICES, prefs.voice);
fillSelect($("rd-lang"), [["auto", "Auto (page language)"], ...LANGS.map(([c, n]) => [c, n, c])], prefs.lang);

function bindPref(id, key, parse) {
  $(id).addEventListener("change", () => {
    prefs[key] = parse($(id).value);
    browser.storage.local.set({ [storageKey(key)]: prefs[key] });
    flushPrefetch();
  });
}
const storageKey = (k) => ({ speed: "speakSpeed", voice: "speakVoice", lang: "speakLang" })[k];
bindPref("rd-speed", "speed", Number);
bindPref("rd-voice", "voice", String);
bindPref("rd-lang", "lang", String);

$("rd-server").addEventListener("change", () => {
  serverUrl = $("rd-server").value.trim().replace(/\/$/, "") || DEFAULT_SERVER;
  browser.storage.local.set({ server: serverUrl });
  closeSocket();
});

// ------------------------------------------------------------------ commands from background

let handledCommandTs = 0;
async function handleCommand(cmd) {
  if (!cmd || Date.now() - cmd.ts > 15000 || cmd.ts === handledCommandTs) return;
  handledCommandTs = cmd.ts;
  browser.storage.local.remove("oduoCommand");
  const opts = { tabId: cmd.tabId, fallbackText: cmd.selectionText || "" };
  if (cmd.action === "read-page") return startReading("page", opts);
  if (cmd.action === "read-selection") return startReading("selection", opts);
  if (cmd.action === "toggle") {
    if (!S.active || S.finished) return startReading("page", opts);
    return togglePlay();
  }
}

// ------------------------------------------------------------------ lifecycle

browser.tabs.onRemoved.addListener((id) => {
  if (S.active && id === S.tabId) endSession("The tab was closed, so reading stopped.");
});
browser.tabs.onUpdated.addListener((id, change) => {
  if (S.active && id === S.tabId && change.status === "loading" && change.url !== undefined) {
    endSession("The page changed, so reading stopped. Press Read page to start again.");
  }
});
addEventListener("pagehide", () => {
  if (S.active && S.tabId != null) browser.tabs.sendMessage(S.tabId, { target: "oduo-reader", cmd: "stop" }, { frameId: 0 }).catch(() => {});
});

browser.storage.onChanged.addListener((changes, area) => {
  if (area !== "local") return;
  if (changes.oduoCommand?.newValue) handleCommand(changes.oduoCommand.newValue);
  if (changes.server && changes.server.newValue) {
    serverUrl = changes.server.newValue;
    $("rd-server").value = serverUrl;
    const t = document.getElementById("server");
    if (t && t.value !== serverUrl) t.value = serverUrl;
  }
});

async function start() {
  const saved = await browser.storage.local.get(["speakSpeed", "speakVoice", "speakLang", "server", "oduoCommand"]);
  if (saved.server && saved.server !== "ws://127.0.0.1:8765") serverUrl = saved.server;
  if (SPEEDS.includes(saved.speakSpeed)) prefs.speed = saved.speakSpeed;
  if (VOICES.some(([v]) => v === saved.speakVoice)) prefs.voice = saved.speakVoice;
  if (saved.speakLang === "auto" || LANG_CODES.has(saved.speakLang)) prefs.lang = saved.speakLang;
  $("rd-server").value = serverUrl;
  $("rd-speed").value = String(prefs.speed);
  $("rd-voice").value = prefs.voice;
  $("rd-lang").value = prefs.lang;
  render();
  if (saved.oduoCommand) handleCommand(saved.oduoCommand);
}
