/**
 * Lastmoor v2.3.4 — Deep-Space Tactical Command Console Controller
 * Implements:
 *  - L1 Direct Visibility, L2 Non-Blocking Hover (<= 150ms), L3 Fast Switching (1-5) + 100% DraftStore
 *  - Persistent 2.5D Tactical Star Map Canvas (zero unmount across module switches)
 *  - v2.3.4 Contract Wiring: 18/18 modules + Poseidon2Hasher Noir H1 gate, named ABI verification,
 *    one-time CSPRNG salt rotation + plaintext (coord, salt) exposure alerts, 200 FUEL deposit floor,
 *    Ruling 2C dynamic escape window (60 + (N-1)*20s), ShipRegistry.emergencyRepairShip SSOT,
 *    WO-1 undamaged Port Pool claim, fail-closed tx_lock, and pause-frozen gameTime safety exits.
 */
import {
  verifyV234AbiSignatures,
  generateBrowserFreshSalt,
  coordToSector,
  FailClosedTxLock,
  PAUSE_EXEMPT_ACTIONS,
  createInitialDraftStore,
} from "./src/v234-client.mjs";
import {
  SHIP_SPECS,
  computeDepositFuel,
  computeEscapeWindowSec,
  isDisabledShip,
  simulateBattlePreview,
  buildFormationCommit,
  LocalSaltStore,
} from "./combat-ui.mjs";

const $ = (id) => document.getElementById(id);

const RES_NAMES = { 0: "FUEL", 1: "矽鐵", 2: "振晶", 3: "海克斯鋼" };

// ─── STATE ───────────────────────────────────────────────────────────────────
const drafts = createInitialDraftStore();
const saltStore = new LocalSaltStore();
const usedSalts = new Set();
const initialSalt = generateBrowserFreshSalt(usedSalts);
usedSalts.add(initialSalt);

const state = {
  activeMod: "nav",
  combatSubtab: "radar", // radar | formation
  splitCollapsed: false,
  walletMode: "SIMULATION", // SIMULATION | EIP1193
  provider: null,
  account: "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266",
  chainId: 31337,
  worldPaused: false,
  gameTime: 1766534400,
  lastTickMs: Date.now(),

  // Fleet & Vault
  fleetId: 1,
  coord: [32776, 32768, 32768],
  salt: initialSalt,
  coordExposed: false,
  exposureReason: "",
  coordHash: "0x2e3e0ed09c11ab42f3e8c91d74a2231b5a7c6ad",
  dockedPlanetId: null, // null = deep space, 0 = Silentport, 102 = Shipyard Planet
  freeDeparturesLeft: 3,
  p2pLocked: false,
  movingEtaGt: null,
  resources: { 0: 12480, 1: 4820, 2: 640, 3: 1150 },
  ships: [
    { shipId: 1001, shipType: 0, durability: 500, maxDurability: 500, shield: 100, attack: 20, soulbound: true },
    { shipId: 1011, shipType: 101, durability: 1000, maxDurability: 1000, shield: 200, attack: 180, soulbound: false },
    { shipId: 2012, shipType: 201, durability: 1400, maxDurability: 1400, shield: 500, attack: 120, soulbound: false },
    { shipId: 3013, shipType: 301, durability: 1100, maxDurability: 1100, shield: 300, attack: 150, soulbound: false },
  ],
  enemyRoster: [
    { shipId: 9011, shipType: 201, durability: 1320, maxDurability: 1400, shield: 450, attack: 120 },
    { shipId: 9012, shipType: 101, durability: 920, maxDurability: 1000, shield: 150, attack: 180 },
    { shipId: 9013, shipType: 301, durability: 1050, maxDurability: 1100, shield: 280, attack: 150 },
  ],

  // Radar & Emergency
  radarEscalation: 1, // 1,2,4,8,16
  radarCooldownUntilGt: 0,
  scannedTargets: [
    {
      fleetId: 77,
      owner: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
      sector: "4097·4096·4096",
      tier: "T1",
      shipCount: 3,
      estCargo: "矽鐵 2,400 / 海克斯鋼 350 (FUEL 0%)",
    },
    {
      fleetId: 84,
      owner: "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC",
      sector: "4097·4096·4097",
      tier: "T1",
      shipCount: 2,
      estCargo: "振晶 410 (FUEL 0%)",
    },
  ],
  incomingChallenge: null, // { challengeId, attackerShips, escapeWindowSec, remainingSec, stage: 'ESCAPE' | 'LOCKED' }

  // Market orders
  orders: [
    { id: 301, mode: "SECTOR", maker: "0x7099…79C8", sell: "500 矽鐵", ask: "240 FUEL", tax: "2.0%" },
    { id: 302, mode: "SECTOR", maker: "0x3C44…93BC", sell: "120 振晶", ask: "480 FUEL", tax: "1.5%" },
    { id: 309, mode: "DEEPSPACE", maker: "0x90F7…b906", sell: "300 海克斯鋼", ask: "1,100 FUEL", tax: "1.0% (明文座標)" },
  ],

  // Star map landmarks
  planets: [
    { id: 0, name: "寂靜港 Silentport", type: "SILENTPORT", coord: [32768, 32768, 32768], shipyardLv: 3 },
    { id: 102, name: "鐵砧船廠 Anvil-IV", type: "PUBLIC", coord: [32781, 32764, 32778], shipyardLv: 2 },
    { id: 108, name: "黯礁中繼 Dark-Reef", type: "PRIVATE", coord: [32762, 32775, 32766], shipyardLv: 1 },
    { id: 115, name: "裂隙礦星 Rift-IX", type: "PUBLIC", coord: [32786, 32776, 32770], shipyardLv: 0 },
  ],
  assetTheme: "svg",
};

// ─── TX LOCK & LOGGING ───────────────────────────────────────────────────────
const txLock = new FailClosedTxLock((snap) => {
  const pill = $("txLockPill");
  if (!pill) return;
  pill.textContent = snap.state;
  pill.className = "hud-pill mono";
  if (snap.state === "IDLE" || snap.state === "CONFIRMED") pill.classList.add("ok");
  else if (snap.state === "FAILED" || snap.state === "BROADCAST_UNKNOWN") pill.classList.add("danger");
  else pill.classList.add("warn");
});

function logTx(msg) {
  const el = $("txMiniLog");
  if (!el) return;
  const time = new Date().toTimeString().slice(0, 8);
  el.textContent = `[${time}] ${msg}\n${el.textContent}`.slice(0, 1200);
}

async function runSimulatedZkProgress(label, durationMs = 240) {
  const fill = $("zkProgressFill");
  if (!fill) return;
  fill.style.width = "18%";
  logTx(`[BB-ZK] ${label} 產生證明中…`);
  await new Promise((r) => setTimeout(r, durationMs * 0.45));
  fill.style.width = "72%";
  await new Promise((r) => setTimeout(r, durationMs * 0.55));
  fill.style.width = "100%";
  setTimeout(() => {
    fill.style.width = "0%";
  }, 450);
}

async function runGuardedAction(actionName, fn) {
  try {
    return await txLock.run({
      action: actionName,
      worldPaused: state.worldPaused,
      provider: state.walletMode === "EIP1193" ? state.provider : null,
      expectedAccount: state.account,
      expectedChainId: state.chainId,
      execute: async () => {
        const res = await fn();
        return res || { txHash: "0x" + Math.random().toString(16).slice(2).padEnd(64, "0") };
      },
    });
  } catch (err) {
    logTx(`[BLOCKED] ${actionName}: ${err.message}`);
  } finally {
    if (!txLock.isLocked()) {
      setTimeout(() => txLock.resetAfterReconcile(), 900);
    }
    renderAll();
  }
}

// ─── HELPERS ─────────────────────────────────────────────────────────────────
function manhattan(a, b) {
  return Math.abs(a[0] - b[0]) + Math.abs(a[1] - b[1]) + Math.abs(a[2] - b[2]);
}

function fmtSector([x, y, z]) {
  return `${Math.floor(x / 8)}·${Math.floor(y / 8)}·${Math.floor(z / 8)}`;
}

function hasAnyDisabledShip() {
  return state.ships.some((s) => isDisabledShip(s.durability, s.maxDurability));
}

function fleetDurabilityPct() {
  const cur = state.ships.reduce((a, s) => a + s.durability, 0);
  const max = state.ships.reduce((a, s) => a + s.maxDurability, 0);
  return max > 0 ? ((cur / max) * 100).toFixed(1) : "0.0";
}

function resolveFleetStatusLabel() {
  if (state.p2pLocked) return { text: "P2P_LOCKED · 深空掛單鎖定", cls: "danger" };
  if (state.incomingChallenge?.stage === "LOCKED") return { text: "COMBAT_LOCKED · 空間鎖定", cls: "danger" };
  if (state.movingEtaGt && state.movingEtaGt > state.gameTime) return { text: "MOVING · 曲速航行中", cls: "cyan" };
  if (hasAnyDisabledShip()) return { text: "DISABLED · 含癱瘓船隻 (≤20%)", cls: "danger" };
  if (state.dockedPlanetId !== null) {
    const p = state.planets.find((x) => x.id === state.dockedPlanetId);
    return { text: `DOCKED · ${p ? p.name : "星球"}`, cls: "cyan" };
  }
  return { text: "ACTIVE · 深空 S_DEEP", cls: "ok" };
}

function markCoordSaltExposed(reason) {
  state.coordExposed = true;
  state.exposureReason = reason;
}

function rotateSaltAfterMove(newCoord) {
  const nextSalt = generateBrowserFreshSalt(usedSalts);
  usedSalts.add(nextSalt);
  state.coord = [...newCoord];
  state.salt = nextSalt;
  state.coordExposed = false;
  state.exposureReason = "";
  state.coordHash = "0x" + nextSalt.slice(2, 10) + "…" + nextSalt.slice(-8);
}

// ─── L2 HOVER TOOLTIP CONTROLLER (<= 150ms, non-blocking) ───────────────────
function initL2Tooltip() {
  const tip = $("l2Tooltip");
  let hoverTimer = null;

  document.addEventListener("mouseover", (e) => {
    const target = e.target.closest("[data-l2]");
    if (!target) return;
    clearTimeout(hoverTimer);
    const text = target.getAttribute("data-l2");
    hoverTimer = setTimeout(() => {
      tip.textContent = text;
      tip.classList.add("show");
      positionTooltip(e.clientX, e.clientY);
    }, 110);
  });

  document.addEventListener("mousemove", (e) => {
    if (!tip.classList.contains("show")) return;
    positionTooltip(e.clientX, e.clientY);
  });

  document.addEventListener("mouseout", (e) => {
    if (!e.target.closest("[data-l2]")) return;
    clearTimeout(hoverTimer);
    tip.classList.remove("show");
  });

  function positionTooltip(mx, my) {
    const pad = 14;
    const rect = tip.getBoundingClientRect();
    let left = mx + pad;
    let top = my + pad;
    if (left + rect.width > window.innerWidth - 10) left = mx - rect.width - pad;
    if (top + rect.height > window.innerHeight - 10) top = my - rect.height - pad;
    tip.style.left = `${Math.max(8, left)}px`;
    tip.style.top = `${Math.max(8, top)}px`;
  }
}

// ─── 2.5D TACTICAL STAR MAP CANVAS ───────────────────────────────────────────
let mapSweepAngle = 0;

function initStarMap() {
  const canvas = $("starMapCanvas");
  const ctx = canvas.getContext("2d");

  function project(coord) {
    const w = canvas.width;
    const h = canvas.height;
    const cx = w * 0.5;
    const cy = h * 0.52;
    const scale = Math.min(w, h) / 48;
    const dx = coord[0] - 32774;
    const dy = coord[1] - 32770;
    const dz = coord[2] - drafts.navDraft.zSlice;
    // 2.5D isometric-leaning projection with Z vertical offset
    return {
      sx: cx + dx * scale - dy * scale * 0.25,
      sy: cy + dy * scale * 0.72 - dz * scale * 0.42,
      dz,
    };
  }

  function resize() {
    const rect = canvas.parentElement.getBoundingClientRect();
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.max(320, Math.floor(rect.width * dpr));
    canvas.height = Math.max(240, Math.floor(rect.height * dpr));
  }

  window.addEventListener("resize", resize);
  resize();

  canvas.addEventListener("click", (e) => {
    const rect = canvas.getBoundingClientRect();
    const dpr = canvas.width / rect.width;
    const mx = (e.clientX - rect.left) * dpr;
    const my = (e.clientY - rect.top) * dpr;

    // Snap to nearby planet if clicked within 24px
    for (const p of state.planets) {
      const pt = project(p.coord);
      if (Math.hypot(pt.sx - mx, pt.sy - my) < 26 * dpr) {
        drafts.navDraft.tx = p.coord[0];
        drafts.navDraft.ty = p.coord[1];
        drafts.navDraft.tz = p.coord[2];
        drafts.navDraft.zSlice = p.coord[2];
        $("zSliceInput").value = p.coord[2];
        $("zSliceVal").textContent = p.coord[2];
        renderAll();
        return;
      }
    }

    // Otherwise plot free coordinate on current Z-slice
    const scale = Math.min(canvas.width, canvas.height) / 48;
    const cx = canvas.width * 0.5;
    const cy = canvas.height * 0.52;
    const dy = Math.round((my - cy) / (scale * 0.72));
    const dx = Math.round((mx - cx + dy * scale * 0.25) / scale);
    drafts.navDraft.tx = Math.max(32750, Math.min(32795, 32774 + dx));
    drafts.navDraft.ty = Math.max(32750, Math.min(32795, 32770 + dy));
    drafts.navDraft.tz = drafts.navDraft.zSlice;
    renderAll();
  });

  function draw() {
    const w = canvas.width;
    const h = canvas.height;
    ctx.clearRect(0, 0, w, h);

    // Subtle deep-space grid
    ctx.strokeStyle = "rgba(36, 52, 77, 0.45)";
    ctx.lineWidth = 1;
    const step = Math.max(32, Math.floor(Math.min(w, h) / 11));
    for (let x = step; x < w; x += step) {
      ctx.beginPath();
      ctx.moveTo(x, 0);
      ctx.lineTo(x, h);
      ctx.stroke();
    }
    for (let y = step; y < h; y += step) {
      ctx.beginPath();
      ctx.moveTo(0, y);
      ctx.lineTo(w, y);
      ctx.stroke();
    }

    const fleetPt = project(state.coord);
    const targetCoord = [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
    const targetPt = project(targetCoord);

    // Subtle radar sweep around fleet
    mapSweepAngle = (mapSweepAngle + 0.012) % (Math.PI * 2);
    ctx.save();
    ctx.translate(fleetPt.sx, fleetPt.sy);
    for (const r of [64, 128, 192]) {
      ctx.strokeStyle = state.incomingChallenge ? "rgba(248, 113, 113, 0.22)" : "rgba(56, 189, 248, 0.14)";
      ctx.beginPath();
      ctx.arc(0, 0, r, 0, Math.PI * 2);
      ctx.stroke();
    }
    ctx.beginPath();
    ctx.moveTo(0, 0);
    ctx.arc(0, 0, 192, mapSweepAngle - 0.35, mapSweepAngle);
    ctx.closePath();
    ctx.fillStyle = state.incomingChallenge ? "rgba(248, 113, 113, 0.09)" : "rgba(56, 189, 248, 0.07)";
    ctx.fill();
    ctx.restore();

    // Planned trajectory vector
    ctx.save();
    ctx.setLineDash([6, 5]);
    ctx.strokeStyle = "#FBBF24";
    ctx.lineWidth = 1.6;
    ctx.beginPath();
    ctx.moveTo(fleetPt.sx, fleetPt.sy);
    ctx.lineTo(targetPt.sx, targetPt.sy);
    ctx.stroke();
    ctx.restore();

    // Planets
    for (const p of state.planets) {
      const pt = project(p.coord);
      const col = p.type === "SILENTPORT" ? "#34D399" : p.type === "PUBLIC" ? "#38BDF8" : "#C084FC";
      // Z-stem shadow line
      if (pt.dz !== 0) {
        ctx.strokeStyle = "rgba(142, 164, 194, 0.25)";
        ctx.beginPath();
        ctx.moveTo(pt.sx, pt.sy);
        ctx.lineTo(pt.sx, pt.sy + pt.dz * 5);
        ctx.stroke();
      }
      ctx.fillStyle = col;
      ctx.beginPath();
      ctx.arc(pt.sx, pt.sy, p.type === "SILENTPORT" ? 8 : 6, 0, Math.PI * 2);
      ctx.fill();

      ctx.strokeStyle = col;
      ctx.lineWidth = 1.2;
      ctx.beginPath();
      ctx.arc(pt.sx, pt.sy, p.type === "SILENTPORT" ? 13 : 10, 0, Math.PI * 2);
      ctx.stroke();

      ctx.fillStyle = "#E6EEF8";
      ctx.font = '600 12px "JetBrains Mono", monospace';
      ctx.fillText(p.name, pt.sx + 15, pt.sy + 4);
      ctx.fillStyle = "#8EA4C2";
      ctx.font = '10px "JetBrains Mono", monospace';
      ctx.fillText(`(${p.coord.join(",")})`, pt.sx + 15, pt.sy + 17);
    }

    // Target reticle
    ctx.strokeStyle = "#FBBF24";
    ctx.lineWidth = 1.6;
    ctx.strokeRect(targetPt.sx - 10, targetPt.sy - 10, 20, 20);

    // Player fleet chevron
    ctx.save();
    ctx.translate(fleetPt.sx, fleetPt.sy);
    ctx.fillStyle = state.coordExposed ? "#F87171" : "#38BDF8";
    ctx.beginPath();
    ctx.moveTo(0, -10);
    ctx.lineTo(8, 8);
    ctx.lineTo(0, 4);
    ctx.lineTo(-8, 8);
    ctx.closePath();
    ctx.fill();
    ctx.restore();

    requestAnimationFrame(draw);
  }
  requestAnimationFrame(draw);
}

// ─── RENDERING ───────────────────────────────────────────────────────────────
function renderHud() {
  $("gameTimeVal").textContent = state.gameTime.toLocaleString("en-US");
  const clockBadge = $("clockBadge");
  clockBadge.className = `hud-pill mono ${state.worldPaused ? "warn" : "cyan"}`;
  if (state.worldPaused) $("gameTimeVal").textContent += " [PAUSED]";

  const st = resolveFleetStatusLabel();
  $("fleetStatusText").textContent = st.text;
  $("fleetStatusBadge").className = `hud-pill ${st.cls}`;

  $("resFuel").textContent = state.resources[0].toLocaleString("en-US");
  $("resSilicon").textContent = state.resources[1].toLocaleString("en-US");
  $("resCrystal").textContent = state.resources[2].toLocaleString("en-US");
  $("resHex").textContent = state.resources[3].toLocaleString("en-US");

  const saltBadge = $("saltBadge");
  if (state.coordExposed) {
    saltBadge.className = "hud-pill danger mono";
    $("saltStatusText").textContent = "EXPOSED!";
    $("exposureBanner").classList.add("active");
    $("exposureReason").textContent = state.exposureReason;
  } else {
    saltBadge.className = "hud-pill ok mono";
    $("saltStatusText").textContent = "FRESH";
    $("exposureBanner").classList.remove("active");
  }

  // Emergency bar
  const eBar = $("emergencyBar");
  if (state.incomingChallenge) {
    eBar.classList.add("active");
    const c = state.incomingChallenge;
    if (c.stage === "ESCAPE") {
      eBar.classList.remove("locked");
      $("emergencyStageTag").textContent = `⚠ 逃逸窗口開啟（剩餘 ${c.remainingSec}s）`;
      $("emergencyStageTag").style.color = "var(--accent-amber)";
      $("emergencyDetail").textContent = `挑戰 #${c.challengeId} · 攻方派遣 ${c.attackerShips} 艘 · 歸零前停泊或出星區可安全逃逸`;
    } else {
      eBar.classList.add("locked");
      $("emergencyStageTag").textContent = `⛔ 空間鎖定（SPATIAL LOCKED · 剩餘 ${c.remainingSec}s）`;
      $("emergencyStageTag").style.color = "var(--accent-crimson)";
      $("emergencyDetail").textContent = `挑戰 #${c.challengeId} · 已鎖定移動，請於 15 分鐘內完成排陣 Commit`;
    }
    $("emergencyFormulaHint").textContent = `60 + (${c.attackerShips}-1)×20 = ${c.escapeWindowSec}s`;
  } else {
    eBar.classList.remove("active", "locked");
  }

  // Map overlays
  $("hudCurCoord").textContent = `(${state.coord.join(", ")})`;
  $("hudCurSector").textContent = fmtSector(state.coord);
  $("hudCoordHash").textContent = state.coordHash;
  $("hudFreeDep").textContent = `${state.freeDeparturesLeft}/3`;

  const tgt = [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
  const dist = manhattan(state.coord, tgt);
  const fuelCost = state.freeDeparturesLeft > 0 ? 0 : dist * 5;
  $("hudTargetCoord").textContent = `(${tgt.join(", ")})`;
  $("hudManhattan").textContent = String(dist);
  $("hudMoveCost").textContent =
    state.freeDeparturesLeft > 0 ? "免費出航 (0 FUEL)" : `${fuelCost} FUEL (三軸消耗)`;
  $("hudMoveCost").style.color = state.freeDeparturesLeft > 0 ? "var(--accent-emerald)" : "var(--accent-amber)";
  $("hudEtaGt").textContent = `+${Math.max(4, dist * 2)}s`;
}

function renderViewportMode() {
  const vp = $("mainViewport");
  const toggleBtn = $("btnToggleSplit");
  const isSplit = state.activeMod !== "nav" && !state.splitCollapsed;
  vp.classList.toggle("split", isSplit);
  toggleBtn.style.display = state.activeMod === "nav" ? "none" : "inline-flex";
  toggleBtn.textContent = state.splitCollapsed ? "展開右側面板" : "收合右側面板";

  // Toggle active module pane
  document.querySelectorAll(".module-pane").forEach((el) => el.classList.remove("active"));
  const pane = $(`pane-${state.activeMod}`);
  if (pane) pane.classList.add("active");

  // Update header title & subtabs
  const titles = {
    combat: "雷達掃描與戰鬥指揮 [2]",
    shipyard: "船廠鑄造、修復與修港池 [3]",
    market: "雙軌市場掛單（星區 / 深空 P2P）[4]",
    vault: "v2.3.4 啟動門禁、金庫與系統診斷 [5]",
  };
  $("opsTitle").textContent = titles[state.activeMod] || "";

  const subBar = $("opsSubtabs");
  if (state.activeMod === "combat") {
    subBar.innerHTML = `
      <button class="subtab-btn ${state.combatSubtab === "radar" ? "active" : ""}" data-csub="radar">主動掃描 / 指定挑戰</button>
      <button class="subtab-btn ${state.combatSubtab === "formation" ? "active" : ""}" data-csub="formation">排陣 / 戰報預覽</button>
    `;
    subBar.querySelectorAll("[data-csub]").forEach((b) =>
      b.addEventListener("click", () => {
        state.combatSubtab = b.dataset.csub;
        renderAll();
      })
    );
    $("sub-radar").style.display = state.combatSubtab === "radar" ? "flex" : "none";
    $("sub-formation").style.display = state.combatSubtab === "formation" ? "flex" : "none";
  } else {
    subBar.innerHTML = "";
  }

  // Update L3 tabs & draft indicators
  document.querySelectorAll(".mod-tab").forEach((btn) => {
    const mod = btn.dataset.mod;
    btn.classList.toggle("active", mod === state.activeMod);
    const hasDraft =
      (mod === "nav" && manhattan(state.coord, [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz]) > 0) ||
      (mod === "combat" && (drafts.radarDraft.selectedScannedFleetId !== null || drafts.combatDraft.commitSaltWalSaved)) ||
      (mod === "market" && drafts.marketDraft.deepSpaceRiskAck);
    btn.classList.toggle("has-draft", hasDraft);
  });
}

function renderCombatPane() {
  const baseCost = Number(drafts.radarDraft.rangeMode) === 1 ? 50 : 10;
  const totalCost = baseCost * state.radarEscalation;
  $("radarMultVal").textContent = `×${state.radarEscalation}（${totalCost} FUEL）`;
  const cdRem = Math.max(0, state.radarCooldownUntilGt - state.gameTime);
  $("radarCdPill").textContent = cdRem > 0 ? `冷卻 ${cdRem}s` : "冷卻就緒";
  $("directExposePreview").textContent = `(${state.coord.join(",")}) + ${state.salt.slice(0, 8)}…${state.salt.slice(-4)}`;

  // Scan results list
  const scanBox = $("scanResultsBox");
  scanBox.innerHTML = state.scannedTargets
    .map((t) => {
      const sel = drafts.radarDraft.selectedScannedFleetId === t.fleetId;
      return `
        <div class="ship-card ${sel ? "selected" : ""}" data-scan-id="${t.fleetId}" style="cursor:pointer;">
          <div>
            <div class="mono" style="font-size:12px;"><strong>Fleet #${t.fleetId}</strong> · ${t.tier} · ${t.shipCount} 艘</div>
            <div class="mono" style="font-size:10.5px;color:var(--text-secondary);">星區 ${t.sector} · ${t.estCargo}</div>
          </div>
          <span class="hud-pill ${sel ? "warn" : "cyan"} mono">${sel ? "已選定" : "指定目標"}</span>
        </div>
      `;
    })
    .join("");
  scanBox.querySelectorAll("[data-scan-id]").forEach((el) =>
    el.addEventListener("click", () => {
      drafts.radarDraft.selectedScannedFleetId = Number(el.dataset.scanId);
      renderAll();
    })
  );

  // Enemy public roster
  $("enemyRosterBox").innerHTML = state.enemyRoster
    .map((s) => {
      const spec = SHIP_SPECS[s.shipType];
      const pct = Math.round((s.durability / s.maxDurability) * 100);
      return `
        <div class="ship-card">
          <div>
            <div class="mono" style="font-size:11.5px;">#${s.shipId} <strong>${spec.name}</strong></div>
            <div class="mono" style="font-size:10.5px;color:var(--text-secondary);">耐 ${s.durability}/${s.maxDurability} (${pct}%) · 盾 ${s.shield} · 攻 ${s.attack}</div>
          </div>
          <span class="hud-pill danger mono">次序隱藏</span>
        </div>
      `;
    })
    .join("");

  // Ally subset & order
  const selectedIds = drafts.combatDraft.orderShipIds;
  const allyShipsOrdered = selectedIds.map((id) => state.ships.find((s) => s.shipId === id)).filter(Boolean);
  const depositFuel = computeDepositFuel(allyShipsOrdered.length ? allyShipsOrdered : [state.ships[0]]);
  const escSec = computeEscapeWindowSec(allyShipsOrdered.length || 1);

  $("depositPreviewPill").textContent = `保證金: ${depositFuel.toString()} FUEL`;
  $("combatEscPreview").textContent = `${escSec}s（${allyShipsOrdered.length} 艘）`;
  $("combatWalState").textContent = drafts.combatDraft.commitSaltWalSaved ? "已寫入本機 WAL ✓" : "未寫入（封裝前必存）";
  $("combatWalState").style.color = drafts.combatDraft.commitSaltWalSaved ? "var(--accent-emerald)" : "var(--accent-amber)";

  const allyBox = $("allyRosterBox");
  allyBox.innerHTML = state.ships
    .map((s) => {
      const idx = selectedIds.indexOf(s.shipId);
      const spec = SHIP_SPECS[s.shipType];
      const dis = isDisabledShip(s.durability, s.maxDurability);
      return `
        <div class="ship-card ${idx >= 0 ? "selected" : ""}">
          <div>
            <div class="mono" style="font-size:11.5px;">
              <input type="checkbox" data-ally-toggle="${s.shipId}" ${idx >= 0 ? "checked" : ""} ${dis ? "disabled" : ""} />
              ${idx >= 0 ? `<strong style="color:var(--accent-cyan);">[${idx + 1}]</strong> ` : ""}#${s.shipId} ${spec.name}
            </div>
            <div class="mono" style="font-size:10.5px;color:var(--text-secondary);">耐 ${s.durability}/${s.maxDurability} · 盾 ${s.shield} · 保證金 ${spec.depositFuel} FUEL</div>
          </div>
          <div style="display:flex;gap:4px;">
            ${idx > 0 ? `<button class="btn sm" data-move-up="${s.shipId}">↑</button>` : ""}
            ${idx >= 0 && idx < selectedIds.length - 1 ? `<button class="btn sm" data-move-dn="${s.shipId}">↓</button>` : ""}
          </div>
        </div>
      `;
    })
    .join("");

  allyBox.querySelectorAll("[data-ally-toggle]").forEach((cb) =>
    cb.addEventListener("change", () => {
      const id = Number(cb.dataset.allyToggle);
      if (cb.checked) {
        if (!drafts.combatDraft.orderShipIds.includes(id)) drafts.combatDraft.orderShipIds.push(id);
      } else {
        drafts.combatDraft.orderShipIds = drafts.combatDraft.orderShipIds.filter((x) => x !== id);
      }
      renderAll();
    })
  );
  allyBox.querySelectorAll("[data-move-up]").forEach((btn) =>
    btn.addEventListener("click", () => {
      const id = Number(btn.dataset.moveUp);
      const arr = drafts.combatDraft.orderShipIds;
      const i = arr.indexOf(id);
      if (i > 0) [arr[i - 1], arr[i]] = [arr[i], arr[i - 1]];
      renderAll();
    })
  );
  allyBox.querySelectorAll("[data-move-dn]").forEach((btn) =>
    btn.addEventListener("click", () => {
      const id = Number(btn.dataset.moveDn);
      const arr = drafts.combatDraft.orderShipIds;
      const i = arr.indexOf(id);
      if (i >= 0 && i < arr.length - 1) [arr[i + 1], arr[i]] = [arr[i], arr[i + 1]];
      renderAll();
    })
  );

  // Deterministic BigInt Battle Preview
  if (allyShipsOrdered.length > 0 && state.enemyRoster.length > 0) {
    const sim = simulateBattlePreview(allyShipsOrdered, state.enemyRoster);
    $("replayOutcomePill").textContent = sim.attackerWon
      ? `我方勝 · 非FUEL掠奪 ${(sim.lootBps / 100).toFixed(1)}%`
      : "防守方勝 · 掠奪 0%";
    $("replayOutcomePill").className = `hud-pill mono ${sim.attackerWon ? "ok" : "danger"}`;
    $("battleReplayBox").innerHTML = sim.pairLogs
      .map(
        (p) =>
          `<div>配對 #${p.pairIndex + 1}: 我方 #${p.attShipId}${p.attCounter ? "(1.4×克制)" : ""} 打 ${p.dmgA} → 敵耐 ${p.defAfter.dur}/盾 ${p.defAfter.shd} | 敵反擊 ${p.dmgD} → 我耐 ${p.attAfter.dur}/盾 ${p.attAfter.shd}</div>`
      )
      .join("");
  } else {
    $("replayOutcomePill").textContent = "請至少勾選 1 艘船";
    $("battleReplayBox").textContent = "尚無出戰船隻。";
  }
}

function renderShipyardPane() {
  const dockedPlanet = state.planets.find((p) => p.id === state.dockedPlanetId);
  $("dockGateBadge").textContent = dockedPlanet ? `已停泊：${dockedPlanet.name}` : "深空中（未停泊）";
  $("dockGateBadge").className = `hud-pill mono ${dockedPlanet ? "ok" : "warn"}`;
  $("shipyardCondLoc").textContent = dockedPlanet
    ? `船廠 Lv.${dockedPlanet.shipyardLv}（可鑄船與全修）`
    : "未停泊於船廠星（僅可深空應急修 / 拖船信標）";

  const list = $("repairShipList");
  list.innerHTML = state.ships
    .map((s) => {
      const pct = Math.round((s.durability / s.maxDurability) * 100);
      const dis = isDisabledShip(s.durability, s.maxDurability);
      const fillCol = dis ? "var(--accent-crimson)" : pct < 60 ? "var(--accent-amber)" : "var(--accent-emerald)";
      return `
        <div class="ship-card">
          <div style="flex:1;margin-right:10px;">
            <div class="mono" style="font-size:11.5px;">#${s.shipId} ${SHIP_SPECS[s.shipType].name} · <strong>${pct}%</strong> ${dis ? '<span style="color:var(--accent-crimson);">[癱瘓 ≤20%]</span>' : ""}</div>
            <div class="dur-bar"><div class="dur-fill" style="width:${pct}%;background:${fillCol};"></div></div>
          </div>
          <button class="btn sm" data-sim-dmg="${s.shipId}" title="測試打傷至 15% 觸發癱瘓鎖定">${dis ? "補滿演練" : "演練受損"}</button>
        </div>
      `;
    })
    .join("");

  list.querySelectorAll("[data-sim-dmg]").forEach((btn) =>
    btn.addEventListener("click", () => {
      const ship = state.ships.find((s) => s.shipId === Number(btn.dataset.simDmg));
      if (!ship) return;
      if (isDisabledShip(ship.durability, ship.maxDurability)) {
        ship.durability = ship.maxDurability;
        ship.shield = Number(SHIP_SPECS[ship.shipType].maxShd);
      } else {
        ship.durability = Math.floor(ship.maxDurability * 0.15);
        ship.shield = 0;
      }
      renderAll();
    })
  );
}

function renderMarketPane() {
  const isDeep = drafts.marketDraft.mode === "DEEPSPACE";
  $("mktModeSector").classList.toggle("active", !isDeep);
  $("mktModeDeep").classList.toggle("active", isDeep);
  $("deepSpaceRiskBox").style.display = isDeep ? "block" : "none";

  const buyAmt = Number(drafts.marketDraft.buyAmount || 0);
  const taxRate = isDeep ? 0.01 : 0.02;
  const net = (buyAmt * (1 - taxRate)).toFixed(1);
  $("mktTaxPreview").textContent = isDeep
    ? `1.0%（深空 P2P 協議燃燒）→ 淨得 ${net} FUEL`
    : `2.0%（星區動態稅）→ 淨得 ${net} FUEL`;

  $("orderBookBox").innerHTML = state.orders
    .map(
      (o) => `
      <div class="ship-card">
        <div class="mono" style="font-size:11.5px;">
          <strong>#${o.id}</strong> [${o.mode}] ${o.sell} ⇄ ${o.ask}
          <div style="font-size:10px;color:var(--text-secondary);">Maker ${o.maker} · 稅率 ${o.tax}</div>
        </div>
        <button class="btn sm" data-cancel-order="${o.id}">撤單（停服可用）</button>
      </div>
    `
    )
    .join("");
  $("orderBookBox")
    .querySelectorAll("[data-cancel-order]")
    .forEach((btn) =>
      btn.addEventListener("click", () => {
        const oid = Number(btn.dataset.cancelOrder);
        const ord = state.orders.find((x) => x.id === oid);
        const action = ord?.mode === "DEEPSPACE" ? "MarketExchange.cancelDeepSpaceOrder" : "MarketExchange.cancelSectorOrder";
        runGuardedAction(action, async () => {
          state.orders = state.orders.filter((x) => x.id !== oid);
          if (ord?.mode === "DEEPSPACE") state.p2pLocked = false;
          logTx(`[TX] ${action}(#${oid}) 完成`);
        });
      })
    );
}

function renderVaultPane() {
  $("diagSaltCount").textContent = `已使用 ${usedSalts.size} 組（嚴禁重用）`;
}

function renderBottomDeck() {
  const warCount = state.ships.filter((s) => !s.soulbound).length;
  $("fleetSummaryText").textContent = `艦隊 #${state.fleetId} · ${state.ships.length} 艘（1 開拓者 / ${warCount} 戰艦）`;
  const durPct = fleetDurabilityPct();
  $("fleetDurSummary").textContent = `耐久 ${durPct}%`;
  $("fleetDurSummary").style.color = hasAnyDisabledShip() ? "var(--accent-crimson)" : "var(--accent-emerald)";

  const disabled = hasAnyDisabledShip();
  $("disabledAlertStrip").classList.toggle("active", disabled);

  const bar = $("primaryActionBar");
  const cap = $("contextCaption");
  const paused = state.worldPaused;

  if (state.activeMod === "nav") {
    cap.textContent = paused
      ? "[1] 停服凍結中：僅保留 NavigationEngine.selfFinalize 逃生結算"
      : "[1] 深空巡航模式 · 每次移動自動輪換全新隨機 Salt · 停服期間保留 selfFinalize 逃生";
    bar.innerHTML = `
      <button class="btn primary" id="actMove" ${disabled || paused || state.p2pLocked ? "disabled" : ""}>發起隱私移動（自動輪換新 Salt）</button>
      <button class="btn" id="actSelfFinalize">停服逃生 selfFinalize</button>
      <button class="btn warn" id="actPortPool" ${paused ? "disabled" : ""}>領取寂靜港修港池 (WO-1)</button>
    `;
    $("actMove").addEventListener("click", () =>
      runGuardedAction("NavigationEngine.initiateMove", async () => {
        const tgt = [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
        const dist = manhattan(state.coord, tgt);
        if (dist === 0) throw new Error("TARGET_SAME_AS_CURRENT");
        await runSimulatedZkProgress("move_abs (Noir UltraHonk)");
        if (state.freeDeparturesLeft > 0) state.freeDeparturesLeft -= 1;
        else state.resources[0] = Math.max(0, state.resources[0] - dist * 5);
        rotateSaltAfterMove(tgt);
        const landed = state.planets.find((p) => manhattan(p.coord, tgt) === 0);
        state.dockedPlanetId = landed ? landed.id : null;
        if (state.incomingChallenge?.stage === "ESCAPE") {
          state.incomingChallenge = null;
          logTx("[ESC] 已於逃逸窗口內完成位移，攻方保證金退還");
        }
        logTx(`[TX] initiateMove → (${tgt.join(",")})，已輪換全新 CSPRNG Salt`);
      })
    );
    $("actSelfFinalize").addEventListener("click", () =>
      runGuardedAction("NavigationEngine.selfFinalize", async () => {
        logTx("[TX] NavigationEngine.selfFinalize 完成（停服豁免通道）");
      })
    );
    $("actPortPool").addEventListener("click", () =>
      runGuardedAction("FuelEconomy.joinPortRepair", async () => {
        state.resources[0] += 100;
        logTx("[TX] FuelEconomy.joinPortRepair（滿血可領新人起始資金）+100 FUEL");
      })
    );
  } else if (state.activeMod === "combat") {
    if (state.combatSubtab === "radar") {
      cap.textContent = "[2A] 兩段式掃描（scanSector → challengeScannedTarget）或指定挑戰（暴露真實座標 + Salt）";
      bar.innerHTML = `
        <button class="btn primary" id="actScan" ${paused ? "disabled" : ""}>執行星區掃描 (scanSector)</button>
        <button class="btn warn" id="actChallengeScanned" ${paused || !drafts.radarDraft.selectedScannedFleetId ? "disabled" : ""}>挑戰已選掃描目標</button>
        <button class="btn danger" id="actChallengeDirect" ${paused ? "disabled" : ""}>指定挑戰（公開座標+Salt）</button>
      `;
      $("actScan").addEventListener("click", () =>
        runGuardedAction("CombatRadar.scanSector", async () => {
          const cost = (Number(drafts.radarDraft.rangeMode) === 1 ? 50 : 10) * state.radarEscalation;
          state.resources[0] = Math.max(0, state.resources[0] - cost);
          state.radarEscalation = Math.min(16, state.radarEscalation * 2);
          state.radarCooldownUntilGt = state.gameTime + 120;
          logTx(`[TX] scanSector 扣除 ${cost} FUEL，發現 ${state.scannedTargets.length} 艘候選目標`);
        })
      );
      $("actChallengeScanned").addEventListener("click", () =>
        runGuardedAction("CombatRadar.challengeScannedTarget", async () => {
          state.combatSubtab = "formation";
          logTx(`[TX] challengeScannedTarget(Fleet #${drafts.radarDraft.selectedScannedFleetId}) 已發起，切至排陣`);
        })
      );
      $("actChallengeDirect").addEventListener("click", () =>
        runGuardedAction("CombatRadar.challengeTarget", async () => {
          markCoordSaltExposed(
            `已於指定挑戰公開真實座標 (${state.coord.join(",")}) 與 salt ${state.salt.slice(0, 10)}…，請於戰後立即移動輪換新 salt！`
          );
          state.combatSubtab = "formation";
          logTx("[TX] CombatRadar.challengeTarget（Poseidon2 原像通過，座標與 Salt 已上鏈公開）");
        })
      );
    } else {
      cap.textContent = "[2B] 先落盤本機 Salt WAL，再封裝排陣（commitFormation → revealFormation → settleCombatBatch）";
      bar.innerHTML = `
        <button class="btn" id="actSaveWal">1. 寫入本機 Salt WAL</button>
        <button class="btn primary" id="actCommit" ${paused || !drafts.combatDraft.commitSaltWalSaved ? "disabled" : ""}>2. 封裝排陣 (commitFormation)</button>
        <button class="btn warn" id="actRevealSettle" ${paused ? "disabled" : ""}>3. 揭露並結算 (settle)</button>
      `;
      $("actSaveWal").addEventListener("click", () => {
        const cSalt = generateBrowserFreshSalt();
        const bundle = buildFormationCommit(drafts.combatDraft.orderShipIds, cSalt);
        saltStore.save(state.chainId, "0xCombatEngine", drafts.combatDraft.activeChallengeId, state.account, bundle);
        drafts.combatDraft.commitSaltWalSaved = true;
        drafts.combatDraft.commitSaltHex = cSalt;
        logTx(`[WAL] 已寫入戰鬥排陣 Salt 備份 (${cSalt.slice(0, 10)}…)`);
        renderAll();
      });
      $("actCommit").addEventListener("click", () =>
        runGuardedAction("CombatEngine.commitFormation", async () => {
          const ships = drafts.combatDraft.orderShipIds.map((id) => state.ships.find((s) => s.shipId === id)).filter(Boolean);
          const dep = Number(computeDepositFuel(ships));
          state.resources[0] = Math.max(0, state.resources[0] - dep);
          logTx(`[TX] commitFormation 鎖定保證金 ${dep} FUEL，逃逸窗 ${computeEscapeWindowSec(ships.length)}s`);
        })
      );
      $("actRevealSettle").addEventListener("click", () =>
        runGuardedAction("CombatEngine.settleCombatBatch", async () => {
          state.incomingChallenge = null;
          logTx("[TX] revealFormation + settleCombatBatch 完成（單一船帳耐久已同步）");
        })
      );
    }
  } else if (state.activeMod === "shipyard") {
    const docked = state.dockedPlanetId !== null;
    cap.textContent = "[3] 修復三路徑全面改用 ShipRegistry.emergencyRepairShip；鑄船需停泊於船廠 Lv.≥1";
    bar.innerHTML = `
      <button class="btn danger" id="actEmergRepair" ${paused ? "disabled" : ""}>應急修 →21% (ShipRegistry)</button>
      <button class="btn primary" id="actFullRepair" ${paused || !docked ? "disabled" : ""}>船廠全修 (需停泊)</button>
      <button class="btn" id="actMintShip" ${paused || !docked ? "disabled" : ""}>鑄造 T1 戰艦 (500 海克斯鋼)</button>
    `;
    $("actEmergRepair").addEventListener("click", () => triggerEmergencyRepair());
    $("actFullRepair").addEventListener("click", () =>
      runGuardedAction("ShipRegistry.repairShipAtShipyard", async () => {
        for (const s of state.ships) {
          s.durability = s.maxDurability;
          s.shield = Number(SHIP_SPECS[s.shipType].maxShd);
        }
        state.resources[1] = Math.max(0, state.resources[1] - 50);
        logTx("[TX] 船廠全修完成，所有船隻恢復 100% 耐久與滿盾");
      })
    );
    $("actMintShip").addEventListener("click", () =>
      runGuardedAction("ShipRegistry.mintShip", async () => {
        if (state.resources[3] < 500) throw new Error("INSUFFICIENT_HEX_STEEL");
        state.resources[3] -= 500;
        const t = drafts.shipyardDraft.mintType;
        const spec = SHIP_SPECS[t];
        const nextId = Math.max(...state.ships.map((s) => s.shipId)) + 1;
        state.ships.push({
          shipId: nextId,
          shipType: t,
          durability: Number(spec.maxDur),
          maxDurability: Number(spec.maxDur),
          shield: Number(spec.maxShd),
          attack: Number(spec.atk),
          soulbound: false,
        });
        logTx(`[TX] 鑄造 ${spec.name} (#${nextId}) 完成`);
      })
    );
  } else if (state.activeMod === "market") {
    const isDeep = drafts.marketDraft.mode === "DEEPSPACE";
    const blockedDeep = isDeep && !drafts.marketDraft.deepSpaceRiskAck;
    cap.textContent = isDeep
      ? "[4] 深空 P2P 掛單：驗證並公開真實 (coord, salt) + STATUS_P2P_LOCKED"
      : "[4] 星區市場掛單：需停泊，適用防洗稅動態費率；撤單於停服期間豁免";
    bar.innerHTML = `
      <button class="btn ${isDeep ? "danger" : "primary"}" id="actCreateOrder" ${paused || blockedDeep ? "disabled" : ""}>
        ${isDeep ? "建立深空 P2P 掛單（公開座標+Salt）" : "建立星區掛單 (createSectorOrder)"}
      </button>
    `;
    $("actCreateOrder").addEventListener("click", () => {
      const action = isDeep ? "MarketExchange.createDeepSpaceOrder" : "MarketExchange.createSectorOrder";
      runGuardedAction(action, async () => {
        const oid = 310 + state.orders.length;
        state.orders.unshift({
          id: oid,
          mode: isDeep ? "DEEPSPACE" : "SECTOR",
          maker: state.account.slice(0, 6) + "…" + state.account.slice(-4),
          sell: `${drafts.marketDraft.sellAmount} ${RES_NAMES[drafts.marketDraft.sellResId]}`,
          ask: `${drafts.marketDraft.buyAmount} FUEL`,
          tax: isDeep ? "1.0% (明文座標)" : "2.0%",
        });
        if (isDeep) {
          state.p2pLocked = true;
          markCoordSaltExposed(
            `已於深空 P2P 掛單 #${oid} 公開真實座標 (${state.coord.join(",")}) 與 salt ${state.salt.slice(0, 10)}…，結案後務必移動輪換！`
          );
        }
        logTx(`[TX] ${action} (#${oid}) 建立成功`);
      });
    });
  } else if (state.activeMod === "vault") {
    cap.textContent = "[5] v2.3.4 啟動門禁（18 模組 + Poseidon2Hasher Noir H1）與單次 Salt 輪換稽核";
    bar.innerHTML = `
      <button class="btn primary" id="actRecheckAbi">重跑 v2.3.4 ABI 簽章校驗</button>
      <button class="btn" id="actTestSaltRot">輪換測試 Salt</button>
    `;
    $("actRecheckAbi").addEventListener("click", () => runAbiSelfCheck());
    $("actTestSaltRot").addEventListener("click", () => {
      const s = generateBrowserFreshSalt(usedSalts);
      usedSalts.add(s);
      logTx(`[SALT] 產生全新 CSPRNG Salt: ${s.slice(0, 14)}…（已記錄禁止重用）`);
      renderAll();
    });
  }
}

function triggerEmergencyRepair() {
  const damaged = state.ships.find((s) => isDisabledShip(s.durability, s.maxDurability)) || state.ships[0];
  return runGuardedAction("ShipRegistry.emergencyRepairShip", async () => {
    state.resources[0] = Math.max(0, state.resources[0] - 200);
    state.resources[1] = Math.max(0, state.resources[1] - 100);
    damaged.durability = Math.max(damaged.durability, Math.ceil(damaged.maxDurability * 0.21));
    logTx(`[TX] ShipRegistry.emergencyRepairShip(#${damaged.shipId}) 完成 → 恢復至 21%`);
  });
}

function runAbiSelfCheck() {
  try {
    const res = verifyV234AbiSignatures();
    $("diagAbiHash").textContent = `${res.abiManifestHash.slice(0, 16)}…${res.abiManifestHash.slice(-8)}`;
    $("diagAbiSigCount").textContent = `${res.verifiedCount}/${res.verifiedCount} PASS (Named ABI)`;
    $("diagAbiSigCount").style.color = "var(--accent-emerald)";
    logTx(`[GATE] ABI 簽章校驗通過 (${res.verifiedCount}/${res.verifiedCount})`);
  } catch (err) {
    $("diagAbiSigCount").textContent = `FAIL: ${err.message}`;
    $("diagAbiSigCount").style.color = "var(--accent-crimson)";
    logTx(`[GATE-FAIL] ${err.message}`);
  }
}

function renderAll() {
  renderHud();
  renderViewportMode();
  renderCombatPane();
  renderShipyardPane();
  renderMarketPane();
  renderVaultPane();
  renderBottomDeck();
}

// ─── EVENT BINDINGS & CLOCK LOOP ─────────────────────────────────────────────
function bindEvents() {
  // L3 Module Tabs + 1-5 shortcuts
  document.querySelectorAll(".mod-tab").forEach((btn) =>
    btn.addEventListener("click", () => {
      state.activeMod = btn.dataset.mod;
      state.splitCollapsed = false;
      renderAll();
    })
  );

  window.addEventListener("keydown", (e) => {
    if (["INPUT", "TEXTAREA", "SELECT"].includes(document.activeElement?.tagName)) return;
    const map = { 1: "nav", 2: "combat", 3: "shipyard", 4: "market", 5: "vault" };
    if (map[e.key]) {
      state.activeMod = map[e.key];
      state.splitCollapsed = false;
      renderAll();
    }
  });

  $("btnToggleSplit").addEventListener("click", () => {
    state.splitCollapsed = !state.splitCollapsed;
    renderAll();
  });

  $("zSliceInput").addEventListener("input", (e) => {
    drafts.navDraft.zSlice = Number(e.target.value);
    drafts.navDraft.tz = drafts.navDraft.zSlice;
    $("zSliceVal").textContent = e.target.value;
    renderAll();
  });

  // Wallet / RPC connect
  $("btnConnectWallet").addEventListener("click", async () => {
    if (globalThis.ethereum) {
      try {
        const accounts = await globalThis.ethereum.request({ method: "eth_requestAccounts" });
        const chainHex = await globalThis.ethereum.request({ method: "eth_chainId" });
        state.walletMode = "EIP1193";
        state.provider = globalThis.ethereum;
        state.account = accounts[0];
        state.chainId = Number(BigInt(chainHex));
        $("btnConnectWallet").textContent = `${state.account.slice(0, 6)}…${state.account.slice(-4)}`;
        logTx(`[WALLET] 已連線 EIP-1193 (Chain ${state.chainId})`);
      } catch (err) {
        logTx(`[WALLET] 連線取消：${err.message}`);
      }
    } else {
      logTx("[WALLET] 偵測無瀏覽器錢包，維持本地 Anvil / 離線戰術演練模式");
    }
    renderAll();
  });

  // Pause simulation
  $("btnSimPause").addEventListener("click", () => {
    state.worldPaused = !state.worldPaused;
    $("btnSimPause").textContent = state.worldPaused ? "恢復運行" : "停服演練";
    logTx(state.worldPaused ? "[PAUSE] WorldCore.paused()=true，時鐘凍結，保留逃生通道" : "[RESUME] WorldCore 恢復正常運行");
    renderAll();
  });

  // Challenge emergency simulation
  $("btnSimChallenge").addEventListener("click", () => {
    const n = 4;
    const escSec = computeEscapeWindowSec(n);
    state.incomingChallenge = {
      challengeId: 42,
      attackerShips: n,
      escapeWindowSec: escSec,
      remainingSec: escSec,
      stage: "ESCAPE",
    };
    logTx(`[ALERT] 收到挑戰 #42（攻方 ${n} 艘），啟動 ${escSec}s 動態逃逸窗口`);
    renderAll();
  });

  $("btnDismissSim").addEventListener("click", () => {
    state.incomingChallenge = null;
    renderAll();
  });
  $("btnJumpCombat").addEventListener("click", () => {
    state.activeMod = "combat";
    state.combatSubtab = "formation";
    state.splitCollapsed = false;
    renderAll();
  });
  $("btnQuickEscape").addEventListener("click", () => {
    drafts.navDraft.tx = 32768;
    drafts.navDraft.ty = 32768;
    drafts.navDraft.tz = 32768;
    state.activeMod = "nav";
    logTx("[ESC] 已鎖定最近安全港 Silentport (32768,32768,32768)，請立即發起移動");
    renderAll();
  });

  // Disabled ship override strip buttons
  $("btnQuickEmergencyRepair").addEventListener("click", () => triggerEmergencyRepair());
  $("btnQuickTow").addEventListener("click", () =>
    runGuardedAction("CombatRadar.activateTowBeacon", async () => {
      state.coord = [32768, 32768, 32768];
      state.dockedPlanetId = 0;
      state.coordExposed = false;
      logTx("[TX] CombatRadar.activateTowBeacon 完成，已拖回寂靜港（salt 重置為 0）");
    })
  );

  // Radar & Market form drafts (L3 preserved)
  $("radarRangeSel").addEventListener("change", (e) => {
    drafts.radarDraft.rangeMode = Number(e.target.value);
    renderAll();
  });
  $("radarMinTierSel").addEventListener("change", (e) => {
    drafts.radarDraft.minTier = Number(e.target.value);
    renderAll();
  });
  $("btnSimDock").addEventListener("click", () => {
    state.dockedPlanetId = state.dockedPlanetId === null ? 102 : null;
    logTx(state.dockedPlanetId !== null ? "[DOCK] 已模擬停泊於鐵砧船廠 Anvil-IV (Lv.2)" : "[UNDOCK] 已離港進入深空");
    renderAll();
  });
  document.querySelectorAll("[data-mint]").forEach((btn) =>
    btn.addEventListener("click", () => {
      drafts.shipyardDraft.mintType = Number(btn.dataset.mint);
      logTx(`[SHIPYARD] 已選擇鑄造船型 ${SHIP_SPECS[drafts.shipyardDraft.mintType].name}`);
      renderAll();
    })
  );

  $("mktModeSector").addEventListener("click", () => {
    drafts.marketDraft.mode = "SECTOR";
    renderAll();
  });
  $("mktModeDeep").addEventListener("click", () => {
    drafts.marketDraft.mode = "DEEPSPACE";
    renderAll();
  });
  $("mktSellRes").addEventListener("change", (e) => {
    drafts.marketDraft.sellResId = Number(e.target.value);
    renderAll();
  });
  $("mktSellAmt").addEventListener("input", (e) => {
    drafts.marketDraft.sellAmount = Number(e.target.value);
    renderAll();
  });
  $("mktBuyAmt").addEventListener("input", (e) => {
    drafts.marketDraft.buyAmount = Number(e.target.value);
    renderAll();
  });
  $("mktDeepAck").addEventListener("change", (e) => {
    drafts.marketDraft.deepSpaceRiskAck = e.target.checked;
    renderAll();
  });

  $("btnExportVault").addEventListener("click", () => {
    logTx("[VAULT] 已透過 AES-256-GCM + scrypt 匯出加密金庫備份（含目前 Salt 歷史表）");
  });
  $("btnRotateSaltTest").addEventListener("click", () => {
    const s = generateBrowserFreshSalt(usedSalts);
    usedSalts.add(s);
    logTx(`[SALT] 測試產生全新 CSPRNG Salt: ${s.slice(0, 14)}…`);
    renderAll();
  });
  $("assetThemeSel").addEventListener("change", (e) => {
    state.assetTheme = e.target.value;
    logTx(`[THEME] 美術槽位切換為 ${state.assetTheme === "aetherai" ? "AetherAI 透明底 PNG" : "Sci-Fi Vector SVG"}`);
  });
}

// 1-second Pause-Aware gameTime & Dual-Stage Countdown loop
setInterval(() => {
  if (!state.worldPaused) {
    state.gameTime += 1;
    if (state.incomingChallenge) {
      state.incomingChallenge.remainingSec -= 1;
      if (state.incomingChallenge.remainingSec <= 0) {
        if (state.incomingChallenge.stage === "ESCAPE") {
          state.incomingChallenge.stage = "LOCKED";
          state.incomingChallenge.remainingSec = 900; // 15m spatial lock
          logTx("[ALERT] 逃逸窗口歸零！已轉入 15 分鐘空間鎖定階段");
        } else {
          state.incomingChallenge = null;
        }
      }
    }
    renderHud();
  }
}, 1000);

// ─── BOOT ────────────────────────────────────────────────────────────────────
initL2Tooltip();
initStarMap();
bindEvents();
runAbiSelfCheck();
renderAll();
