// Offscreen document: captures the meeting tab ("Others") and the microphone ("Me"),
// resamples to 16 kHz and streams both to the local Oduo server.

const state = { recording: false, tabId: null, lines: [], partial: {}, file: null, error: null };
let session = null;

function broadcast(event) {
  chrome.runtime.sendMessage({ target: "sidepanel", ...event }).catch(() => {});
}

function onServerEvent(d) {
  if (d.type === "ready") {
    state.file = d.file;
  } else if (d.type === "final") {
    const last = state.lines[state.lines.length - 1];
    // The server decides paragraphs with the same rule as the saved file (speaker change, pause > 2 s, long paragraph).
    const cont = d.new_line === undefined ? d.start - (last?.start ?? 0) < 30 : !d.new_line;
    if (last && last.speaker === d.speaker && cont) last.text += " " + d.text;
    else state.lines.push({ speaker: d.speaker, start: d.start, text: d.text });
  } else if (d.type === "partial") {
    state.partial[d.speaker] = d.pending;
  } else if (d.type === "dropped") {
    state.partial[d.speaker] = ""; // low-confidence line, filtered by the server
  } else if (d.type === "error") {
    state.error = d.message;
  }
  broadcast({ event: "update", state });
}

async function openChannel(stream, speaker, opts, meeting) {
  const params = new URLSearchParams({
    meeting, speaker, title: opts.title || "Google Meet", lang: opts.lang || "", keywords: opts.keywords || "",
  });
  const ws = new WebSocket(`${opts.server}/stream?${params}`);
  ws.binaryType = "arraybuffer";
  await new Promise((resolve, reject) => {
    ws.onopen = resolve;
    ws.onerror = () => reject(new Error(`Can't reach the Oduo server at ${opts.server}. Is it running?`));
  });
  ws.onmessage = (e) => onServerEvent(JSON.parse(e.data));
  ws.onclose = () => { state.partial[speaker] = ""; broadcast({ event: "update", state }); };

  // Chrome resamples the stream into a 16 kHz context for us.
  const ctx = new AudioContext({ sampleRate: 16000 });
  await ctx.audioWorklet.addModule("pcm-worklet.js");
  const src = ctx.createMediaStreamSource(stream);
  const tap = new AudioWorkletNode(ctx, "pcm-tap");
  tap.port.onmessage = (e) => { if (ws.readyState === WebSocket.OPEN) ws.send(e.data); };
  src.connect(tap);
  // Worklet must be pulled; route to a muted gain so nothing is played twice.
  const mute = ctx.createGain();
  mute.gain.value = 0;
  tap.connect(mute).connect(ctx.destination);
  return { ws, ctx };
}

async function start(opts) {
  if (session) return { ok: true };
  state.lines = []; state.partial = {}; state.file = null; state.error = null;
  const meeting = crypto.randomUUID();
  const parts = [];
  try {
    const tabStream = await navigator.mediaDevices.getUserMedia({
      audio: { mandatory: { chromeMediaSource: "tab", chromeMediaSourceId: opts.streamId } },
      video: false,
    });
    // Capturing a tab mutes it for you; play it back so you still hear the call.
    const playback = new AudioContext();
    playback.createMediaStreamSource(tabStream).connect(playback.destination);
    parts.push({ stream: tabStream, ctx: playback });
    parts.push({ stream: tabStream, ...(await openChannel(tabStream, "Others", opts, meeting)) });

    if (opts.includeMic) {
      try {
        // Echo cancellation keeps the call audio from your speakers out of "Me".
        const mic = await navigator.mediaDevices.getUserMedia({
          audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
        });
        parts.push({ stream: mic, ...(await openChannel(mic, "Me", opts, meeting)) });
      } catch (e) {
        state.error = "Microphone not available (" + (e.name || e) + "). Use 'Allow microphone' in the panel. Transcribing the tab only.";
      }
    }
  } catch (e) {
    teardown(parts);
    return { ok: false, error: String(e?.message || e) };
  }
  session = { parts };
  state.recording = true;
  state.tabId = opts.tabId;
  broadcast({ event: "update", state });
  return { ok: true };
}

function teardown(parts) {
  for (const p of parts) {
    if (p.ws && p.ws.readyState === WebSocket.OPEN) p.ws.send("stop"); // server flushes tail, then closes
    p.ctx?.close().catch(() => {});
    p.stream?.getTracks().forEach((t) => t.stop());
  }
}

function stop() {
  if (!session) return { ok: true };
  teardown(session.parts);
  session = null;
  state.recording = false;
  broadcast({ event: "update", state });
  return { ok: true };
}

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg.target !== "offscreen") return;
  if (msg.cmd === "start") { start(msg).then(sendResponse); return true; }
  if (msg.cmd === "stop") sendResponse(stop());
  else if (msg.cmd === "state") sendResponse(state);
});
