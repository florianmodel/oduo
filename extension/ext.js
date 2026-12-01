// Cross-browser API handle: Firefox/Safari expose `browser`, Chromium exposes `chrome`
// (both are promise-based in Manifest V3).
export const browser = globalThis.browser ?? globalThis.chrome;
