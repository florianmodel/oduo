// Oduo reader: content script, injected on demand with scripting.executeScript.
// Extracts readable sentences from the LIVE DOM (nothing is cloned or modified), keeps a
// Range per sentence and highlights the current one in place. Idempotent; stop cleans up.
(() => {
  "use strict";
  if (globalThis.__oduoReader) return;

  const browser = globalThis.browser ?? globalThis.chrome;
  const HL_NAME = "oduo-reading";
  const STYLE_ID = "oduo-reader-style";
  const MIN_SENTENCE = 20; // fragments shorter than this are merged into a neighbour
  const MAX_SENTENCE = 1500; // the server accepts at most 2000 characters per request
  const MAX_SENTENCES = 6000;
  const LOOSE_MIN = 40; // text sitting directly in a <div> etc. must be at least this long

  const BLOCK_SEL = "p,h1,h2,h3,h4,h5,h6,li,blockquote,figcaption,pre,td,th,dt,dd";
  const TECH_SKIP = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE", "SVG", "CANVAS", "IFRAME", "OBJECT", "EMBED",
    "VIDEO", "AUDIO", "HEAD", "MATH", "SELECT", "TEXTAREA", "INPUT", "OPTION"]);
  const NOISE_TAGS = new Set(["FORM", "BUTTON", "NAV", "ASIDE", "FOOTER", "DIALOG", "MENU"]);
  const NOISE_ROLES = new Set(["navigation", "complementary", "contentinfo", "search", "dialog", "alertdialog",
    "banner", "form", "menu", "menubar", "toolbar", "button"]);
  const NOISE_RE = new RegExp("(?:^|[\\s_-])(?:share|sharing|social|promo|promoted|comments?|cookies?|cookie-?banner|" +
    "newsletter|subscribe|advert(?:isement)?s?|ads?|sponsor(?:ed)?|breadcrumbs?|sidebar|popup|modal|paywall|" +
    "related|navbox|infobox|reflist|references|mw-references-wrap|mw-editsection|hatnote|catlinks|printfooter|ambox|noprint|shortdescription)" +
    "(?:$|[\\s_-])", "i");
  const FOOTNOTE_RE = /^[[(]?\s*(?:\d{1,3}|[a-z]|note\s*\d+)\s*[\])]?$/i;
  const HAS_WORD = /[\p{L}\p{N}]/u;

  const S = { ranges: [], blocks: [], current: -1, outlined: null, styleEl: null, sheet: null };

  // ---------------------------------------------------------------- extraction

  function ownExcluded(el, ctx) {
    if (TECH_SKIP.has(el.tagName.toUpperCase())) return true;
    if (el.hidden || el.getAttribute("aria-hidden") === "true" || el.inert) return true;
    const cs = getComputedStyle(el);
    if (cs.display === "none" || cs.visibility === "hidden" || cs.visibility === "collapse") return true;
    if (!ctx.noise || el === ctx.root) return false;
    const tag = el.tagName.toUpperCase();
    if (NOISE_TAGS.has(tag)) return true;
    if (tag === "HEADER" && !el.closest("article,main,[role=main]")) return true;
    if (tag === "SUP" && FOOTNOTE_RE.test(el.textContent.trim())) return true;
    const role = (el.getAttribute("role") || "").toLowerCase();
    if (NOISE_ROLES.has(role) && !(role === "banner" && el.closest("article,main,[role=main]"))) return true;
    const cls = el.getAttribute("class");
    if (cls && NOISE_RE.test(cls)) return true;
    if (el.id && NOISE_RE.test(el.id)) return true;
    return false;
  }

  function excluded(el, ctx) {
    if (!el || el === ctx.rootParent) return false;
    let v = ctx.cache.get(el);
    if (v === undefined) {
      v = ownExcluded(el, ctx) || excluded(el.parentElement, ctx);
      ctx.cache.set(el, v);
    }
    return v;
  }

  function paragraphScore(el) {
    let n = 0;
    for (const p of el.querySelectorAll("p")) n += p.textContent.trim().length;
    return n;
  }

  function pickRoot() {
    const cands = [...document.querySelectorAll("article,main,[role=main]")]
      .map((el) => ({ el, score: paragraphScore(el) }))
      .filter((c) => c.score >= 150);
    if (cands.length) {
      cands.sort((a, b) => b.score - a.score);
      const best = cands[0];
      // Prefer a tighter container inside the winner when it holds most of the text.
      const inner = cands.find((c) => c !== best && best.el.contains(c.el) && c.score >= best.score * 0.7);
      return (inner || best).el;
    }
    const scores = new Map();
    for (const p of document.querySelectorAll("p")) {
      const len = p.textContent.trim().length;
      if (len < 25 || !p.parentElement) continue;
      scores.set(p.parentElement, (scores.get(p.parentElement) || 0) + len);
      const gp = p.parentElement.parentElement;
      if (gp) scores.set(gp, (scores.get(gp) || 0) + len / 2);
    }
    let best = null;
    let top = 0;
    for (const [el, sc] of scores) if (sc > top) { top = sc; best = el; }
    return best || document.body || document.documentElement;
  }

  // Collect groups of text-node slices, one group per innermost block, in reading order.
  function collectGroups(ctx, startNode, textFilter) {
    const groups = [];
    let cur = null;
    let pendingBreak = false;

    function keyFor(textNode) {
      const parent = textNode.parentElement;
      const block = parent && parent.closest(BLOCK_SEL);
      if (block && (!ctx.root || ctx.root.contains(block))) return { el: block, loose: false };
      return { el: parent, loose: true };
    }

    function addText(node, from, to) {
      if (from >= to) return;
      const k = keyFor(node);
      if (!k.el) return;
      if (!cur || cur.el !== k.el) {
        cur = { el: k.el, loose: k.loose, parts: [] };
        groups.push(cur);
      }
      cur.parts.push({ node, from, to, breakBefore: pendingBreak });
      pendingBreak = false;
    }

    function walk(node) {
      for (let c = node.firstChild; c; c = c.nextSibling) {
        if (c.nodeType === Node.TEXT_NODE) {
          textFilter ? textFilter(c, addText) : addText(c, 0, c.data.length);
        } else if (c.nodeType === Node.ELEMENT_NODE) {
          if (c.tagName === "BR") { pendingBreak = true; continue; }
          if (excluded(c, ctx)) continue;
          walk(c);
        }
      }
    }
    walk(startNode);
    return groups;
  }

  // Normalised text of a group plus a map from each character back to (part, offset).
  function buildText(group) {
    let s = "";
    const partIdx = [];
    const offs = [];
    let lastSpace = true;
    group.parts.forEach((part, pi) => {
      if (part.breakBefore && !lastSpace) {
        s += " ";
        partIdx.push(pi);
        offs.push(part.from);
        lastSpace = true;
      }
      const d = part.node.data;
      for (let o = part.from; o < part.to; o++) {
        const ch = d[o];
        if (/\s/.test(ch)) {
          if (lastSpace) continue;
          s += " ";
          lastSpace = true;
        } else {
          s += ch;
          lastSpace = false;
        }
        partIdx.push(pi);
        offs.push(o);
      }
    });
    return { s, partIdx, offs };
  }

  function makeSegmenter(lang) {
    for (const l of [lang, undefined]) {
      try { return new Intl.Segmenter(l, { granularity: "sentence" }); } catch { /* try next */ }
    }
    return null;
  }

  // [start, end) pairs into `s`, trimmed, short fragments merged, long ones split.
  function sentenceSpans(s, seg) {
    const spans = [];
    if (seg) {
      for (const { segment, index } of seg.segment(s)) {
        const lead = segment.length - segment.trimStart().length;
        const text = segment.trim();
        if (text) spans.push([index + lead, index + lead + text.length]);
      }
    } else {
      for (const m of s.matchAll(/[^.!?]+[.!?]*\s*/g)) {
        const t = m[0].trim();
        if (t) spans.push([m.index, m.index + t.length]);
      }
    }
    const merged = [];
    let pending = null;
    for (const [a, b] of spans) {
      if (pending) {
        pending[1] = b;
        if (pending[1] - pending[0] >= MIN_SENTENCE) { merged.push(pending); pending = null; }
      } else if (b - a < MIN_SENTENCE) {
        pending = [a, b];
      } else {
        merged.push([a, b]);
      }
    }
    if (pending) {
      if (merged.length) merged[merged.length - 1][1] = pending[1]; else merged.push(pending);
    }
    const out = [];
    for (let [a, b] of merged) {
      while (b - a > MAX_SENTENCE) {
        let cut = s.lastIndexOf(" ", a + MAX_SENTENCE);
        if (cut <= a + MAX_SENTENCE / 2) cut = a + MAX_SENTENCE;
        out.push([a, cut]);
        a = cut;
        while (s[a] === " ") a++;
      }
      if (b > a) out.push([a, b]);
    }
    return out.filter(([a, b]) => HAS_WORD.test(s.slice(a, b)));
  }

  function linkRatio(group, total) {
    let n = 0;
    for (const p of group.parts) {
      if (p.node.parentElement && p.node.parentElement.closest("a")) n += p.to - p.from;
    }
    return total ? n / total : 0;
  }

  function extract(mode, fallbackText) {
    cleanupHighlight();
    S.ranges = [];
    S.blocks = [];
    const sentences = [];
    let root = null;
    let truncated = false;
    let groups = [];
    let langEl = document.documentElement;

    if (mode === "selection") {
      const sel = getSelection();
      const hasSel = sel && sel.rangeCount && !sel.isCollapsed && sel.toString().trim();
      if (!hasSel) {
        if (!(fallbackText && fallbackText.trim())) return { ok: false, error: "no-selection" };
        return fromPlainText(fallbackText);
      }
      for (let i = 0; i < sel.rangeCount; i++) {
        const r = sel.getRangeAt(i);
        const common = r.commonAncestorContainer;
        const startEl = common.nodeType === Node.ELEMENT_NODE ? common : common.parentElement;
        if (!startEl) continue;
        langEl = startEl;
        const ctx = { noise: false, root: null, rootParent: null, cache: new Map() };
        const slice = (t, add) => {
          if (!r.intersectsNode(t)) return;
          add(t, t === r.startContainer ? r.startOffset : 0, t === r.endContainer ? r.endOffset : t.data.length);
        };
        const base = common.nodeType === Node.ELEMENT_NODE ? common : common.parentNode;
        // A selection inside a single text node has no element children to walk.
        if (common.nodeType === Node.TEXT_NODE) {
          const k = { el: common.parentElement, loose: false, parts: [] };
          const from = r.startOffset;
          const to = r.endOffset;
          k.parts.push({ node: common, from, to, breakBefore: false });
          groups.push(k);
        } else {
          groups.push(...collectGroups(ctx, base, slice));
        }
      }
    } else {
      root = pickRoot();
      langEl = root;
      const ctx = { noise: true, root, rootParent: root.parentElement, cache: new Map() };
      if (excluded(root, ctx)) return { ok: false, error: "empty" };
      groups = collectGroups(ctx, root, null);
    }

    const lang = pageLanguage(langEl);
    const seg = makeSegmenter(lang);
    outer:
    for (const g of groups) {
      const { s, partIdx, offs } = buildText(g);
      if (!s.trim() || !HAS_WORD.test(s)) continue;
      const heading = /^H[1-6]$/.test(g.el.tagName);
      if (g.loose && s.trim().length < LOOSE_MIN) continue;
      if (mode !== "selection" && !heading && s.length < 50 && linkRatio(g, s.length) > 0.9) continue;
      for (const [a, b] of sentenceSpans(s, seg)) {
        if (sentences.length >= MAX_SENTENCES) { truncated = true; break outer; }
        const range = document.createRange();
        try {
          const first = g.parts[partIdx[a]];
          const last = g.parts[partIdx[b - 1]];
          range.setStart(first.node, offs[a]);
          range.setEnd(last.node, offs[b - 1] + 1);
        } catch { continue; }
        sentences.push(s.slice(a, b));
        S.ranges.push(range);
        S.blocks.push(g.el);
      }
    }
    if (!sentences.length) return { ok: false, error: "empty" };
    return {
      ok: true, mode, sentences, lang, truncated,
      title: document.title || location.hostname, url: location.href,
      root: root ? describe(root) : "selection",
    };
  }

  // Context-menu selection text when the live selection is gone: no highlighting possible.
  function fromPlainText(text) {
    const s = text.replace(/\s+/g, " ").trim();
    const lang = pageLanguage(document.documentElement);
    const sentences = sentenceSpans(s, makeSegmenter(lang)).map(([a, b]) => s.slice(a, b));
    if (!sentences.length) return { ok: false, error: "empty" };
    S.ranges = sentences.map(() => null);
    S.blocks = sentences.map(() => null);
    return { ok: true, mode: "selection", sentences, lang, truncated: false, title: document.title || location.hostname,
      url: location.href, root: "selection-text" };
  }

  function describe(el) {
    return el.tagName.toLowerCase() + (el.id ? "#" + el.id : "");
  }

  function pageLanguage(el) {
    const own = el && el.closest && el.closest("[lang]");
    return (own && own.getAttribute("lang")) || document.documentElement.lang || navigator.language || "en";
  }

  // ---------------------------------------------------------------- highlighting

  function ensureStyle() {
    if (S.sheet || S.styleEl) return;
    const css =
      `::highlight(${HL_NAME}){background-color:#ffd54f;color:#000;text-decoration:underline;` +
      `text-decoration-thickness:2px;text-underline-offset:2px}` +
      `@media (forced-colors:active){::highlight(${HL_NAME}){background-color:Highlight;color:HighlightText}}`;
    try {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(css);
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]; // not subject to page CSP
      S.sheet = sheet;
      return;
    } catch { /* fall back to a <style> element */ }
    const el = document.createElement("style");
    el.id = STYLE_ID;
    el.textContent = css;
    (document.head || document.documentElement).append(el);
    S.styleEl = el;
  }

  function removeStyle() {
    if (S.sheet) {
      try { document.adoptedStyleSheets = document.adoptedStyleSheets.filter((x) => x !== S.sheet); } catch { /* ignore */ }
      S.sheet = null;
    }
    if (S.styleEl) { S.styleEl.remove(); S.styleEl = null; }
  }

  function cleanupHighlight() {
    try { if (globalThis.CSS && CSS.highlights) CSS.highlights.delete(HL_NAME); } catch { /* ignore */ }
    if (S.outlined) {
      const { el, outline, offset } = S.outlined;
      el.style.outline = outline;
      el.style.outlineOffset = offset;
      S.outlined = null;
    }
    S.current = -1;
  }

  function reducedMotion() {
    return !!(matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches);
  }

  function scrollTo(range, block) {
    const rect = range.getBoundingClientRect();
    const vh = innerHeight || document.documentElement.clientHeight;
    if (rect.height && rect.top >= vh * 0.08 && rect.bottom <= vh * 0.92) return; // already comfortably visible
    const behavior = reducedMotion() ? "auto" : "smooth";
    const anchor = range.startContainer.nodeType === Node.ELEMENT_NODE ? range.startContainer : range.startContainer.parentElement;
    if (anchor && rect.height < vh * 0.6) anchor.scrollIntoView({ block: "center", inline: "nearest", behavior });
    else (block || anchor)?.scrollIntoView({ block: "start", inline: "nearest", behavior });
  }

  function highlight(index) {
    cleanupHighlight();
    const range = S.ranges[index];
    if (!range) return { ok: true, highlighted: false };
    S.current = index;
    let done = false;
    try {
      if (globalThis.CSS && CSS.highlights && globalThis.Highlight) {
        ensureStyle();
        CSS.highlights.set(HL_NAME, new Highlight(range));
        done = true;
      }
    } catch { /* use the outline fallback */ }
    const block = S.blocks[index];
    if (!done && block) {
      S.outlined = { el: block, outline: block.style.outline, offset: block.style.outlineOffset };
      block.style.outline = "3px solid #b45309";
      block.style.outlineOffset = "2px";
    }
    try { scrollTo(range, block); } catch { /* never break the page */ }
    return { ok: true, highlighted: true };
  }

  function stop() {
    cleanupHighlight();
    removeStyle();
    S.ranges = [];
    S.blocks = [];
    return { ok: true };
  }

  // ---------------------------------------------------------------- messages

  globalThis.__oduoReader = { extract, highlight, stop };

  browser.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (!msg || msg.target !== "oduo-reader") return;
    try {
      if (msg.cmd === "ping") sendResponse({ ok: true });
      else if (msg.cmd === "extract") sendResponse(extract(msg.mode, msg.fallbackText));
      else if (msg.cmd === "highlight") sendResponse(highlight(msg.index));
      else if (msg.cmd === "clear") { cleanupHighlight(); sendResponse({ ok: true }); }
      else if (msg.cmd === "stop") sendResponse(stop());
    } catch (e) {
      sendResponse({ ok: false, error: String(e && e.message || e) });
    }
  });
})();
