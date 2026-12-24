/**
 * F02 — Pluggable Asset Slot Manifest (Vector Sci-Fi SVG Default + Optional AetherAI PNG Theme).
 * Drop AetherAI-processed PNGs into client_tauri/web/public/assets/aetherai/ and run:
 *   node scripts/import-aetherai-assets.mjs
 */
export const SVG_ICONS = {
  ship_0: `<svg viewBox="0 0 32 32" width="28" height="28"><polygon points="16,4 26,26 16,21 6,26" fill="none" stroke="#7dd3fc" stroke-width="2"/><circle cx="16" cy="15" r="2.5" fill="#7dd3fc"/></svg>`,
  ship_101: `<svg viewBox="0 0 32 32" width="28" height="28"><polygon points="16,2 28,24 19,20 16,29 13,20 4,24" fill="none" stroke="#f87171" stroke-width="2"/></svg>`,
  ship_201: `<svg viewBox="0 0 32 32" width="28" height="28"><path d="M16 3 L27 8 V17 C27 23 22 27 16 29 C10 27 5 23 5 17 V8 Z" fill="none" stroke="#38bdf8" stroke-width="2"/></svg>`,
  ship_301: `<svg viewBox="0 0 32 32" width="28" height="28"><polygon points="16,3 28,16 16,29 4,16" fill="none" stroke="#c084fc" stroke-width="2"/><circle cx="16" cy="16" r="4" fill="none" stroke="#c084fc" stroke-width="1.5"/></svg>`,
  res_0: `<svg viewBox="0 0 24 24" width="20" height="20"><path d="M12 2 C12 2 6 9 6 14 a6 6 0 0 0 12 0 C18 9 12 2 12 2 Z" fill="none" stroke="#fbbf24" stroke-width="2"/></svg>`,
  res_1: `<svg viewBox="0 0 24 24" width="20" height="20"><polygon points="12,3 21,8 21,16 12,21 3,16 3,8" fill="none" stroke="#94a3b8" stroke-width="2"/></svg>`,
  res_2: `<svg viewBox="0 0 24 24" width="20" height="20"><polygon points="12,2 19,12 12,22 5,12" fill="none" stroke="#22d3ee" stroke-width="2"/></svg>`,
  res_3: `<svg viewBox="0 0 24 24" width="20" height="20"><rect x="4" y="4" width="16" height="16" rx="2" fill="none" stroke="#e2e8f0" stroke-width="2"/><line x1="4" y1="12" x2="20" y2="12" stroke="#e2e8f0" stroke-width="1.5"/></svg>`,
  res_10: `<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="8" fill="none" stroke="#fb923c" stroke-width="2"/><circle cx="12" cy="12" r="2.5" fill="#fb923c"/></svg>`,
  planet_public: `<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="7" fill="none" stroke="#34d399" stroke-width="2"/><ellipse cx="12" cy="12" rx="11" ry="3.5" fill="none" stroke="#34d399" stroke-width="1.2"/></svg>`,
  planet_private: `<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="7" fill="none" stroke="#a78bfa" stroke-width="2" stroke-dasharray="3 2"/></svg>`,
  planet_silentport: `<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="8" fill="none" stroke="#38bdf8" stroke-width="2"/><polygon points="12,6 17,12 12,18 7,12" fill="#38bdf8"/></svg>`,
};

export function resolveIconHtml(slotKey, theme = "svg", aetherMap = {}) {
  if (theme === "aetherai" && aetherMap[slotKey]?.src) {
    return `<img src="${aetherMap[slotKey].src}" alt="${slotKey}" width="28" height="28" style="image-rendering:pixelated;vertical-align:middle;" />`;
  }
  return SVG_ICONS[slotKey] || "";
}
