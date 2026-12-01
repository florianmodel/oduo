// Player bootstrap: view tabs, capability detection, shared settings.
import { browser } from "./ext.js";

const $ = (id) => document.getElementById(id);

// Transcription needs tabCapture + offscreen documents (Chromium only); hide it elsewhere.
const canTranscribe = !!(browser.tabCapture && browser.offscreen);

const views = [
  { tab: $("tab-read"), panel: $("panel-read"), key: "read" },
  ...(canTranscribe ? [{ tab: $("tab-transcribe"), panel: $("panel-transcribe"), key: "transcribe" }] : []),
];

export function selectView(key, focus = false) {
  const view = views.find((v) => v.key === key) || views[0];
  for (const v of views) {
    const on = v === view;
    v.tab.setAttribute("aria-selected", String(on));
    v.tab.tabIndex = on ? 0 : -1;
    v.panel.hidden = !on;
  }
  if (focus) view.tab.focus();
  try { browser.storage.local.set({ panelView: view.key }); } catch { /* not critical */ }
}

if (canTranscribe) {
  $("tabs").hidden = false;
  for (const [i, v] of views.entries()) {
    v.tab.addEventListener("click", () => selectView(v.key));
    v.tab.addEventListener("keydown", (e) => {
      const next = { ArrowRight: i + 1, ArrowLeft: i - 1, Home: 0, End: views.length - 1 }[e.key];
      if (next === undefined) return;
      e.preventDefault();
      selectView(views[(next + views.length) % views.length].key, true);
    });
  }
  // A failure in the transcription view must not take the reader down with it.
  await import("./transcribe.js").catch((e) => console.error("Oduo: transcription view failed to load", e));
} else {
  $("panel-transcribe").remove();
}

const { readerApi } = await import("./read-panel.js");
const { panelView } = await browser.storage.local.get("panelView");
selectView(canTranscribe && panelView === "transcribe" ? "transcribe" : "read");
readerApi.onShowReader = () => selectView("read");
readerApi.start();
