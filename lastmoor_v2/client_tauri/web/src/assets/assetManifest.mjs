/**
 * Lastmoor v2.3 — Unified Production Asset Manifest (64 Matte Dark-Slate 45° PNGs)
 * Auto-detects asset root so it works identically in Vite/Tauri (`./assets/production`)
 * and direct static file servers (`./public/assets/production`), with SVG fallback.
 */

export const SVG_ICONS = {
  ship_0: `<svg viewBox="0 0 32 32" width="28" height="28"><polygon points="16,4 26,26 16,21 6,26" fill="none" stroke="#7dd3fc" stroke-width="2"/><circle cx="16" cy="15" r="2.5" fill="#7dd3fc"/></svg>`,
  ship_101: `<svg viewBox="0 0 32 32" width="28" height="28"><polygon points="16,2 28,24 19,20 16,29 13,20 4,24" fill="none" stroke="#f87171" stroke-width="2"/></svg>`,
  ship_201: `<svg viewBox="0 0 32 32" width="28" height="28"><path d="M16 3 L27 8 V17 C27 23 22 27 16 29 C10 27 5 23 5 17 V8 Z" fill="none" stroke="#38bdf8" stroke-width="2"/></svg>`,
  ship_301: `<svg viewBox="0 0 32 32" width="28" height="28"><polygon points="16,3 28,16 16,29 4,16" fill="none" stroke="#c084fc" stroke-width="2"/><circle cx="16" cy="16" r="4" fill="none" stroke="#c084fc" stroke-width="1.5"/></svg>`,
  res_0: `<svg viewBox="0 0 24 24" width="20" height="20"><path d="M12 2 C12 2 6 9 6 14 a6 6 0 0 0 12 0 C18 9 12 2 12 2 Z" fill="none" stroke="#fbbf24" stroke-width="2"/></svg>`,
  res_1: `<svg viewBox="0 0 24 24" width="20" height="20"><polygon points="12,3 21,8 21,16 12,21 3,16 3,8" fill="none" stroke="#94a3b8" stroke-width="2"/></svg>`,
  res_2: `<svg viewBox="0 0 24 24" width="20" height="20"><polygon points="12,2 19,12 12,22 5,12" fill="none" stroke="#22d3ee" stroke-width="2"/></svg>`,
  res_3: `<svg viewBox="0 0 24 24" width="20" height="20"><rect x="4" y="4" width="16" height="16" fill="none" stroke="#e2e8f0" stroke-width="2"/><line x1="4" y1="12" x2="20" y2="12" stroke="#e2e8f0" stroke-width="1.5"/></svg>`,
  res_10: `<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="8" fill="none" stroke="#fb923c" stroke-width="2"/><circle cx="12" cy="12" r="2.5" fill="#fb923c"/></svg>`,
  planet_public: `<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="7" fill="none" stroke="#34d399" stroke-width="2"/><ellipse cx="12" cy="12" rx="11" ry="3.5" fill="none" stroke="#34d399" stroke-width="1.2"/></svg>`,
  planet_private: `<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="7" fill="none" stroke="#a78bfa" stroke-width="2" stroke-dasharray="3 2"/></svg>`,
  planet_silentport: `<svg viewBox="0 0 24 24" width="20" height="20"><circle cx="12" cy="12" r="8" fill="none" stroke="#38bdf8" stroke-width="2"/><polygon points="12,6 17,12 12,18 7,12" fill="#38bdf8"/></svg>`,
};

export const PROD_ASSETS = {
  ships: {
    base: {
      0: "ships/base/ship_0.png",
      101: "ships/base/ship_101.png",
      201: "ships/base/ship_201.png",
      301: "ships/base/ship_301.png",
    },
    combat: {
      "0_attack": "ships/combat/ship_0_attack.png",
      "0_hit_shield": "ships/combat/ship_0_hit_shield.png",
      "0_hit_hull": "ships/combat/ship_0_hit_hull.png",
      "0_low_hp": "ships/combat/ship_0_low_hp.png",
      "101_attack": "ships/combat/ship_101_attack.png",
      "101_hit_shield": "ships/combat/ship_101_hit_shield.png",
      "101_hit_hull": "ships/combat/ship_101_hit_hull.png",
      "101_low_hp": "ships/combat/ship_101_low_hp.png",
      "201_attack": "ships/combat/ship_201_attack.png",
      "201_hit_shield": "ships/combat/ship_201_hit_shield.png",
      "201_hit_hull": "ships/combat/ship_201_hit_hull.png",
      "201_low_hp": "ships/combat/ship_201_low_hp.png",
      "301_attack": "ships/combat/ship_301_attack.png",
      "301_hit_shield": "ships/combat/ship_301_hit_shield.png",
      "301_hit_hull": "ships/combat/ship_301_hit_hull.png",
      "301_low_hp": "ships/combat/ship_301_low_hp.png",
    },
    expansion: {
      401: "ships/expansion/ship_401_carrier.png",
      501: "ships/expansion/ship_501_stealth_scout.png",
      601: "ships/expansion/ship_601_dreadnought.png",
      701: "ships/expansion/ship_701_salvager.png",
    },
  },
  planets: {
    silentport: "planets/planet_silentport.png",
    barren: "planets/planet_natural_01_barren.png",
    ice: "planets/planet_natural_02_ice.png",
    volcanic: "planets/planet_natural_03_volcanic.png",
    dust: "planets/planet_natural_04_dust.png",
  },
  sites: {
    ion_storm: "sites/hazard_ion_storm.png",
    asteroid_belt: "sites/hazard_asteroid_belt.png",
    black_hole: "sites/hazard_black_hole.png",
    fleet_derelict: "sites/fleet_derelict.png",
    comm_relay: "sites/landmark_comm_relay.png",
    abandoned_station: "sites/site_abandoned_station.png",
    zone_scuttle: "sites/zone_scuttle.png",
  },
  resources: {
    0: "resources/res_0_fuel.png",
    1: "resources/res_1_silicon_iron.png",
    2: "resources/res_2_resonance_crystal.png",
    3: "resources/res_3_hex_steel.png",
    10: "resources/res_10_tow_beacon.png",
    t3_antimatter: "resources/res_t3_antimatter_cell.png",
    t3_quantum: "resources/res_t3_quantum_core.png",
    t3_void: "resources/res_t3_void_alloy.png",
  },
  items: {
    repair_module: "items/item_repair_module.png",
    shield_cell: "items/item_shield_cell.png",
    hull_patch: "items/item_hull_patch.png",
    ancient_equip: "items/item_ancient_equip.png",
    blueprint: "items/item_blueprint.png",
  },
  emblems: {
    1: "emblems/emblem_01_orbital.png",
    2: "emblems/emblem_02_gyro.png",
    3: "emblems/emblem_03_vector.png",
    4: "emblems/emblem_04_horizon.png",
  },
  vfx: {
    atk_101: "vfx/combat/vfx_atk_101_kinetic.png",
    atk_201: "vfx/combat/vfx_atk_201_pulse.png",
    atk_301: "vfx/combat/vfx_atk_301_emp.png",
    hit_shield: "vfx/combat/vfx_hit_shield_hex.png",
    hit_hull: "vfx/combat/vfx_hit_hull_breach.png",
    low_hp: "vfx/combat/vfx_low_hp_fault.png",
    radar_ping: "vfx/auxiliary/vfx_radar_ping.png",
    tail_focus: "vfx/auxiliary/vfx_tail_focus.png",
    warp_jump: "vfx/auxiliary/vfx_warp_jump.png",
  },
  ui: {
    counter_compass: "ui/ui_counter_compass.png",
    starfield_tile: "ui/bg_starfield_tile.png",
  },
};

const NATURAL_PLANET_KEYS = ["barren", "ice", "volcanic", "dust"];

let resolvedBase = "./assets/production";
const imageCache = new Map();

export async function initAssetBase() {
  for (const candidate of ["./assets/production", "./public/assets/production"]) {
    try {
      const res = await fetch(`${candidate}/assetManifest.json`, { cache: "no-store" });
      if (res.ok) {
        resolvedBase = candidate;
        return resolvedBase;
      }
    } catch {}
  }
  return resolvedBase;
}

export function getAssetBase() {
  return resolvedBase;
}

export function assetUrl(relPath) {
  return `${resolvedBase}/${relPath}`;
}

export function getShipSprite(shipType, combatState = "base") {
  const t = Number(shipType);
  if (combatState && combatState !== "base") {
    const key = `${t}_${combatState}`;
    if (PROD_ASSETS.ships.combat[key]) return assetUrl(PROD_ASSETS.ships.combat[key]);
  }
  if (PROD_ASSETS.ships.base[t]) return assetUrl(PROD_ASSETS.ships.base[t]);
  if (PROD_ASSETS.ships.expansion[t]) return assetUrl(PROD_ASSETS.ships.expansion[t]);
  return assetUrl(PROD_ASSETS.ships.base[0]);
}

/**
 * Pure natural celestial body resolver — NEVER leaks buildings or shipyard presence.
 * Silentport is the sole public safe-zone orbital ring beacon.
 */
export function getPlanetSprite(planet) {
  if (!planet) return assetUrl(PROD_ASSETS.planets.barren);
  if (planet.type === "SILENTPORT" || Number(planet.id) === 0) {
    return assetUrl(PROD_ASSETS.planets.silentport);
  }
  if (planet.biome && PROD_ASSETS.planets[planet.biome]) {
    return assetUrl(PROD_ASSETS.planets[planet.biome]);
  }
  const idx = Math.abs(Number(planet.id || 1)) % NATURAL_PLANET_KEYS.length;
  return assetUrl(PROD_ASSETS.planets[NATURAL_PLANET_KEYS[idx]]);
}

export function getSiteSprite(kind) {
  return assetUrl(PROD_ASSETS.sites[kind] || PROD_ASSETS.sites.comm_relay);
}

export function getResourceSprite(resId) {
  return assetUrl(PROD_ASSETS.resources[resId] || PROD_ASSETS.resources[0]);
}

export function getItemSprite(key) {
  return assetUrl(PROD_ASSETS.items[key] || PROD_ASSETS.items.blueprint);
}

export function getVfxSprite(key) {
  return assetUrl(PROD_ASSETS.vfx[key] || PROD_ASSETS.vfx.atk_101);
}

export function getEmblemSprite(idx) {
  const n = ((Math.max(1, Number(idx || 1)) - 1) % 4) + 1;
  return assetUrl(PROD_ASSETS.emblems[n]);
}

export function getUiSprite(key) {
  return assetUrl(PROD_ASSETS.ui[key] || PROD_ASSETS.ui.counter_compass);
}

export function getCachedImage(url) {
  if (!url) return null;
  let img = imageCache.get(url);
  if (!img) {
    img = new Image();
    img.decoding = "async";
    img.src = url;
    imageCache.set(url, img);
  }
  return img.complete && img.naturalWidth > 0 ? img : null;
}

export function preloadCoreAssets() {
  const urls = [
    ...Object.values(PROD_ASSETS.ships.base),
    ...Object.values(PROD_ASSETS.planets),
    ...Object.values(PROD_ASSETS.sites),
    ...Object.values(PROD_ASSETS.vfx),
    PROD_ASSETS.ui.starfield_tile,
    PROD_ASSETS.ui.counter_compass,
  ].map(assetUrl);
  for (const u of urls) getCachedImage(u);
}

export function resolveIconHtml(slotKey, size = 24) {
  const map = {
    ship_0: PROD_ASSETS.ships.base[0],
    ship_101: PROD_ASSETS.ships.base[101],
    ship_201: PROD_ASSETS.ships.base[201],
    ship_301: PROD_ASSETS.ships.base[301],
    res_0: PROD_ASSETS.resources[0],
    res_1: PROD_ASSETS.resources[1],
    res_2: PROD_ASSETS.resources[2],
    res_3: PROD_ASSETS.resources[3],
    res_10: PROD_ASSETS.resources[10],
    planet_silentport: PROD_ASSETS.planets.silentport,
    planet_public: PROD_ASSETS.planets.barren,
    planet_private: PROD_ASSETS.planets.ice,
  };
  if (map[slotKey]) {
    return `<img src="${assetUrl(map[slotKey])}" alt="${slotKey}" width="${size}" height="${size}" style="object-fit:contain;vertical-align:middle;" />`;
  }
  return SVG_ICONS[slotKey] || "";
}
