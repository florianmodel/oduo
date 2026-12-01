// Service worker: opens the side panel, owns the offscreen capture document.

chrome.action.onClicked.addListener(async (tab) => {
  // Opening from the action click also grants activeTab, which tabCapture needs.
  await chrome.sidePanel.open({ tabId: tab.id });
});

chrome.runtime.onInstalled.addListener(() => {
  chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: false }).catch(() => {});
});

async function ensureOffscreen() {
  const contexts = await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
  if (contexts.length) return;
  await chrome.offscreen.createDocument({
    url: "offscreen.html",
    reasons: ["USER_MEDIA"],
    justification: "Capture meeting tab and microphone audio for local transcription",
  });
}

async function closeOffscreen() {
  const contexts = await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
  if (contexts.length) await chrome.offscreen.closeDocument();
}

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg.target !== "background") return;
  (async () => {
    try {
      if (msg.cmd === "start") {
        await ensureOffscreen();
        const res = await chrome.runtime.sendMessage({ target: "offscreen", cmd: "start", ...msg.payload });
        if (res?.ok) {
          await chrome.action.setBadgeBackgroundColor({ color: "#d93025" });
          await chrome.action.setBadgeText({ text: "REC" });
        } else {
          await closeOffscreen();
        }
        sendResponse(res);
      } else if (msg.cmd === "stop") {
        const res = await chrome.runtime.sendMessage({ target: "offscreen", cmd: "stop" }).catch(() => null);
        await chrome.action.setBadgeText({ text: "" });
        // Give the server a moment to flush the final words, then free the document.
        setTimeout(closeOffscreen, 15000);
        sendResponse(res || { ok: true });
      } else if (msg.cmd === "state") {
        const contexts = await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
        if (!contexts.length) return sendResponse({ recording: false, lines: [], partial: {} });
        sendResponse(await chrome.runtime.sendMessage({ target: "offscreen", cmd: "state" }));
      }
    } catch (e) {
      sendResponse({ ok: false, error: String(e?.message || e) });
    }
  })();
  return true;
});

// If the captured tab closes, stop.
chrome.tabs.onRemoved.addListener(async (tabId) => {
  const contexts = await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
  if (!contexts.length) return;
  const st = await chrome.runtime.sendMessage({ target: "offscreen", cmd: "state" }).catch(() => null);
  if (st?.recording && st.tabId === tabId) {
    await chrome.runtime.sendMessage({ target: "offscreen", cmd: "stop" }).catch(() => {});
    await chrome.action.setBadgeText({ text: "" });
    setTimeout(closeOffscreen, 15000);
  }
});
