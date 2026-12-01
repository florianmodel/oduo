// Background (service worker in Chromium, event page in Firefox/Safari). Classic script, no imports.
// Opens the player, owns the context menu and keyboard command, and (Chromium only) the
// offscreen capture document for meeting transcription.
(() => {
  const browser = globalThis.browser ?? globalThis.chrome;
  const hasSidePanel = !!browser.sidePanel?.open;
  const hasSidebar = !!browser.sidebarAction?.open;
  const hasCapture = !!(browser.tabCapture && browser.offscreen && browser.runtime.getContexts);

  // ---- Player: side panel (Chromium), sidebar (Firefox), small window (Safari).
  // Must be called synchronously from a user-action handler (Firefox requires it).
  function openPlayer(tab) {
    try {
      if (hasSidePanel) {
        return browser.sidePanel.open(tab?.id != null ? { tabId: tab.id } : { windowId: tab?.windowId });
      }
      if (hasSidebar) return browser.sidebarAction.open();
      return openPlayerWindow();
    } catch (e) {
      return Promise.reject(e);
    }
  }

  async function openPlayerWindow() {
    const url = browser.runtime.getURL("sidepanel.html");
    const [existing] = await browser.tabs.query({ url });
    if (existing) {
      await browser.windows.update(existing.windowId, { focused: true });
    } else {
      await browser.windows.create({ url, type: "popup", width: 400, height: 760 });
    }
  }

  // Hand a request to the player. It may not be loaded yet, so go through storage;
  // the player consumes it on load and on change.
  async function sendCommand(action, tab, extra = {}) {
    await browser.storage.local.set({ oduoCommand: { action, tabId: tab?.id ?? null, ts: Date.now(), ...extra } });
  }

  browser.action.onClicked.addListener((tab) => {
    // The click also grants activeTab for this tab (needed for reading and for tab capture).
    openPlayer(tab).catch(() => {});
  });

  browser.runtime.onInstalled.addListener(() => {
    browser.sidePanel?.setPanelBehavior?.({ openPanelOnActionClick: false }).catch(() => {});
    Promise.resolve(browser.contextMenus.removeAll()).then(() => {
      browser.contextMenus.create({ id: "oduo-read-selection", title: "Read aloud with Oduo", contexts: ["selection"] });
      browser.contextMenus.create({ id: "oduo-read-page", title: "Read this page with Oduo", contexts: ["page", "frame"] });
    });
  });

  browser.contextMenus.onClicked.addListener((info, tab) => {
    const opened = openPlayer(tab); // first, synchronously
    const action = info.menuItemId === "oduo-read-selection" ? "read-selection" : "read-page";
    Promise.allSettled([opened, sendCommand(action, tab, { selectionText: info.selectionText || "" })]);
  });

  browser.commands.onCommand.addListener((command, tab) => {
    if (command !== "read-toggle") return;
    const opened = openPlayer(tab); // first, synchronously
    Promise.allSettled([opened, sendCommand("toggle", tab)]);
  });

  // ---- Meeting transcription (Chromium only)
  if (!hasCapture) return;

  async function ensureOffscreen() {
    const contexts = await browser.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
    if (contexts.length) return;
    await browser.offscreen.createDocument({
      url: "offscreen.html",
      reasons: ["USER_MEDIA"],
      justification: "Capture meeting tab and microphone audio for local transcription",
    });
  }

  async function closeOffscreen() {
    const contexts = await browser.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
    if (contexts.length) await browser.offscreen.closeDocument();
  }

  browser.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (msg.target !== "background") return;
    (async () => {
      try {
        if (msg.cmd === "start") {
          await ensureOffscreen();
          const res = await browser.runtime.sendMessage({ target: "offscreen", cmd: "start", ...msg.payload });
          if (res?.ok) {
            await browser.action.setBadgeBackgroundColor({ color: "#d93025" });
            await browser.action.setBadgeText({ text: "REC" });
          } else {
            await closeOffscreen();
          }
          sendResponse(res);
        } else if (msg.cmd === "stop") {
          const res = await browser.runtime.sendMessage({ target: "offscreen", cmd: "stop" }).catch(() => null);
          await browser.action.setBadgeText({ text: "" });
          // Give the server a moment to flush the final words, then free the document.
          setTimeout(closeOffscreen, 15000);
          sendResponse(res || { ok: true });
        } else if (msg.cmd === "state") {
          const contexts = await browser.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
          if (!contexts.length) return sendResponse({ recording: false, lines: [], partial: {} });
          sendResponse(await browser.runtime.sendMessage({ target: "offscreen", cmd: "state" }));
        }
      } catch (e) {
        sendResponse({ ok: false, error: String(e?.message || e) });
      }
    })();
    return true;
  });

  // If the captured tab closes, stop.
  browser.tabs.onRemoved.addListener(async (tabId) => {
    const contexts = await browser.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
    if (!contexts.length) return;
    const st = await browser.runtime.sendMessage({ target: "offscreen", cmd: "state" }).catch(() => null);
    if (st?.recording && st.tabId === tabId) {
      await browser.runtime.sendMessage({ target: "offscreen", cmd: "stop" }).catch(() => {});
      await browser.action.setBadgeText({ text: "" });
      setTimeout(closeOffscreen, 15000);
    }
  });
})();
