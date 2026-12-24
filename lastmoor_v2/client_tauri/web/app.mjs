/**
 * Lastmoor v2.3.5 — Deep-Space Tactical Command Console Controller
 * Eliminates structural fake success:
 *  - LIVE_CHAIN mode (Anvil JSON-RPC or EIP-1193 wallet): loads real deployments/31337.json manifest,
 *    verifies real Poseidon2Hasher Noir H1 on-chain, reads real gameTime/paused/ownerFleetId/ResourceVault/
 *    CombatRadar.getLastScan, and broadcasts REAL eth_sendTransaction + waits for real receipt.
 *    Actions requiring native Tauri bb ZK sidecar fail closed with REQUIRES_TAURI_BB_SIDECAR.
 *  - OFFLINE_DEMO mode: displays unmistakable amber-striped OFFLINE DEMO banner, tags every log
 *    with [DEMO-LOCAL], and NEVER fabricates fake 0x transaction hashes.
 */
import {
  verifyV234AbiSignatures,
  generateBrowserFreshSalt,
  createJsonRpcProvider,
  fetchLiveWorldState,
  sendScanSector,
  sendChallengeScannedTarget,
  sendChallengeTarget,
  sendSelfFinalize,
  sendJoinPortRepair,
  sendEmergencyRepairShip,
  sendCancelOrder,
  FailClosedTxLock,
  createInitialDraftStore,
  assertValidAddress,
  assertValidCoord,
  assertPositiveInt,
} from "./src/v234-client.mjs";
import { isTauriRuntime, tauriVaultSaveCombatSalt } from "./src/tauri-bridge.mjs";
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
  combatSubtab: "radar",
  splitCollapsed: false,

  // Strict separation: OFFLINE_DEMO vs LIVE_CHAIN
  connectionMode: "OFFLINE_DEMO", // OFFLINE_DEMO | LIVE_CHAIN
  provider: null,
  manifest: null,
  account: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
  chainId: 31337,
  poseidon2LiveVerified: false,

  worldPaused: false,
  gameTime: 1766534400,

  fleetId: 1,
  coord: [32776, 32768, 32768],
  salt: initialSalt,
  coordExposed: false,
  exposureReason: "",
  coordHash: "0x2e3e0ed0…5a7c6ad",
  dockedPlanetId: null,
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

  radarEscalation: 1,
  radarCooldownUntilGt: 0,
  scannedTargets: [
    {
      fleetId: 2,
      owner: "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC",
      sector: "4097·4096·4096",
      tier: "T1",
      shipCount: 3,
      estCargo: "矽鐵 1,000 / 振晶 500 (FUEL 0%)",
    },
  ],
  incomingChallenge: null,
  orders: [
    { id: 301, mode: "SECTOR", maker: "0x7099…79C8", sell: "500 矽鐵", ask: "240 FUEL", tax: "2.0%" },
    { id: 309, mode: "DEEPSPACE", maker: "0x90F7…b906", sell: "300 海克斯鋼", ask: "1,100 FUEL", tax: "1.0% (明文座標)" },
  ],
  planets: [
    { id: 0, name: "寂靜港 Silentport", type: "SILENTPORT", coord: [32768, 32768, 32768], shipyardLv: 3 },
    { id: 102, name: "鐵砧船廠 Anvil-IV", type: "PUBLIC", coord: [32781, 32764, 32778], shipyardLv: 2 },
    { id: 108, name: "黯礁中繼 Dark-Reef", type: "PRIVATE", coord: [32762, 32775, 32766], shipyardLv: 1 },
    { id: 115, name: "裂隙礦星 Rift-IX", type: "PUBLIC", coord: [32786, 32776, 32770], shipyardLv: 0 },
  ],
  assetTheme: "svg",
};

const isLive = () => state.connectionMode === "LIVE_CHAIN" && Boolean(state.provider && state.manifest);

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
  el.textContent = `[${time}] ${msg}\n${el.textContent}`.slice(0, 1400);
}

async function runGuardedAction(actionName, { liveFn, demoFn }) {
  try {
    return await txLock.run({
      action: actionName,
      worldPaused: state.worldPaused,
      provider: isLive() ? state.provider : null,
      expectedAccount: state.account,
      expectedChainId: state.chainId,
      execute: async () => {
        if (isLive()) {
          if (typeof liveFn !== "function") {
            throw new Error(`REQUIRES_TAURI_BB_SIDECAR:${actionName} 需透過本地 Tauri Barretenberg 產生 ZK 證明`);
          }
          const receiptRes = await liveFn();
          await refreshLiveChainState();
          return receiptRes;
        }
        // Offline Demo mode: NEVER fabricate 0x txHash
        await demoFn();
        return { txHash: null, detail: "OFFLINE_DEMO_LOCAL" };
      },
    });
  } catch (err) {
    logTx(`[FAIL] ${actionName}: ${err.message}`);
  } finally {
    if (!txLock.isLocked()) {
      setTimeout(() => txLock.resetAfterReconcile(), 900);
    }
    renderAll();
  }
}

// ─── LIVE CHAIN CONNECTION & STATE SYNC ──────────────────────────────────────
async function loadDeploymentManifest() {
  for (const candidate of ["../../deployments/31337.json", "/deployments/31337.json", "./deployments/31337.json"]) {
    try {
      const res = await fetch(candidate);
      if (res.ok) return await res.json();
    } catch {}
  }
  throw new Error("MANIFEST_NOT_FOUND: 找不到 deployments/31337.json，請先執行 export-manifest.mjs 並以 HTTP 啟動專案根目錄");
}

async function refreshLiveChainState() {
  if (!state.provider || !state.manifest) return;
  const live = await fetchLiveWorldState({
    provider: state.provider,
    manifest: state.manifest,
    account: state.account,
  });
  state.chainId = live.chainId;
  state.gameTime = live.gameTime;
  state.worldPaused = live.paused;
  state.poseidon2LiveVerified = live.poseidon2Ok;
  state.fleetId = live.fleetId;
  state.resources = live.resources;
  state.radarCooldownUntilGt = live.lastScanAt ? live.lastScanAt + 300 : 0;
  state.scannedTargets = live.lastScan.targets.map((fid) => ({
    fleetId: fid,
    owner: "on-chain",
    sector: fmtSector(live.lastScan.scanCenter),
    tier: "LIVE",
    shipCount: "?",
    estCargo: "鏈上掃描目標（FUEL 0% 掠奪）",
  }));
  if (!live.poseidon2Ok) {
    logTx("[GATE-FAIL] POSEIDON2_HASHER Noir H1 鏈上校驗失敗！指定挑戰與深空掛單已阻斷");
  }
}

async function connectProvider(provider, label) {
  try {
    const manifest = await loadDeploymentManifest();
    const accounts = await provider.request({ method: "eth_accounts" });
    const acct = accounts?.[1] || accounts?.[0]; // On Anvil default #1 is Alice, or #0 if single account
    if (!acct) throw new Error("NO_SIGNER_ACCOUNT_AVAILABLE");

    state.provider = provider;
    state.manifest = manifest;
    state.account = acct;
    state.connectionMode = "LIVE_CHAIN";

    await refreshLiveChainState();
    logTx(`[LIVE] 已連線 ${label} · Chain #${state.chainId} · 帳號 ${acct.slice(0, 8)}… · Fleet #${state.fleetId} · Poseidon2=${state.poseidon2LiveVerified ? "OK" : "FAIL"}`);
    renderAll();
  } catch (err) {
    state.connectionMode = "OFFLINE_DEMO";
    state.provider = null;
    logTx(`[CONNECT-FAIL] ${err.message}`);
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
  if (hasAnyDisabledShip()) return { text: "DISABLED · 含癱瘓船隻 (≤20%)", cls: "danger" };
  if (state.dockedPlanetId !== null) {
    const p = state.planets.find((x) => x.id === state.dockedPlanetId);
    return { text: `DOCKED · ${p ? p.name : "星球"}`, cls: "cyan" };
  }
  return { text: isLive() ? `LIVE · FLEET #${state.fleetId}` : "DEMO · 深空 S_DEEP", cls: isLive() ? "ok" : "warn" };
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
      pos(e.clientX, e.clientY);
    }, 110);
  });
  document.addEventListener("mousemove", (e) => {
    if (tip.classList.contains("show")) pos(e.clientX, e.clientY);
  });
  document.addEventListener("mouseout", (e) => {
    if (!e.target.closest("[data-l2]")) return;
    clearTimeout(hoverTimer);
    tip.classList.remove("show");
  });
  function pos(mx, my) {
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
    return { sx: cx + dx * scale - dy * scale * 0.25, sy: cy + dy * scale * 0.72 - dz * scale * 0.42, dz };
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
    ctx.strokeStyle = "rgba(36, 52, 77, 0.45)";
    ctx.lineWidth = 1;
    const step = Math.max(32, Math.floor(Math.min(w, h) / 11));
    for (let x = step; x < w; x += step) {
      ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, h); ctx.stroke();
    }
    for (let y = step; y < h; y += step) {
      ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(w, y); ctx.stroke();
    }

    const fleetPt = project(state.coord);
    const targetPt = project([drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz]);
    mapSweepAngle = (mapSweepAngle + 0.012) % (Math.PI * 2);
    ctx.save();
    ctx.translate(fleetPt.sx, fleetPt.sy);
    for (const r of [64, 128, 192]) {
      ctx.strokeStyle = state.incomingChallenge ? "rgba(248, 113, 113, 0.22)" : "rgba(56, 189, 248, 0.14)";
      ctx.beginPath(); ctx.arc(0, 0, r, 0, Math.PI * 2); ctx.stroke();
    }
    ctx.beginPath();
    ctx.moveTo(0, 0);
    ctx.arc(0, 0, 192, mapSweepAngle - 0.35, mapSweepAngle);
    ctx.closePath();
    ctx.fillStyle = state.incomingChallenge ? "rgba(248, 113, 113, 0.09)" : "rgba(56, 189, 248, 0.07)";
    ctx.fill();
    ctx.restore();

    ctx.save();
    ctx.setLineDash([6, 5]);
    ctx.strokeStyle = "#FBBF24";
    ctx.lineWidth = 1.6;
    ctx.beginPath(); ctx.moveTo(fleetPt.sx, fleetPt.sy); ctx.lineTo(targetPt.sx, targetPt.sy); ctx.stroke();
    ctx.restore();

    for (const p of state.planets) {
      const pt = project(p.coord);
      const col = p.type === "SILENTPORT" ? "#34D399" : p.type === "PUBLIC" ? "#38BDF8" : "#C084FC";
      if (pt.dz !== 0) {
        ctx.strokeStyle = "rgba(142, 164, 194, 0.25)";
        ctx.beginPath(); ctx.moveTo(pt.sx, pt.sy); ctx.lineTo(pt.sx, pt.sy + pt.dz * 5); ctx.stroke();
      }
      ctx.fillStyle = col;
      ctx.beginPath(); ctx.arc(pt.sx, pt.sy, p.type === "SILENTPORT" ? 8 : 6, 0, Math.PI * 2); ctx.fill();
      ctx.strokeStyle = col;
      ctx.lineWidth = 1.2;
      ctx.beginPath(); ctx.arc(pt.sx, pt.sy, p.type === "SILENTPORT" ? 13 : 10, 0, Math.PI * 2); ctx.stroke();
      ctx.fillStyle = "#E6EEF8";
      ctx.font = '600 12px "JetBrains Mono", monospace';
      ctx.fillText(p.name, pt.sx + 15, pt.sy + 4);
      ctx.fillStyle = "#8EA4C2";
      ctx.font = '10px "JetBrains Mono", monospace';
      ctx.fillText(`(${p.coord.join(",")})`, pt.sx + 15, pt.sy + 17);
    }

    ctx.strokeStyle = "#FBBF24";
    ctx.lineWidth = 1.6;
    ctx.strokeRect(targetPt.sx - 10, targetPt.sy - 10, 20, 20);

    ctx.save();
    ctx.translate(fleetPt.sx, fleetPt.sy);
    ctx.fillStyle = state.coordExposed ? "#F87171" : "#38BDF8";
    ctx.beginPath(); ctx.moveTo(0, -10); ctx.lineTo(8, 8); ctx.lineTo(0, 4); ctx.lineTo(-8, 8); ctx.closePath(); ctx.fill();
    ctx.restore();
    requestAnimationFrame(draw);
  }
  requestAnimationFrame(draw);
}

// ─── RENDERING ───────────────────────────────────────────────────────────────
function renderHud() {
  const live = isLive();
  const banner = $("modeBanner");
  const bText = $("modeBannerText");
  const refreshBtn = $("btnRefreshChain");
  if (live) {
    banner.className = "mode-banner live";
    bText.textContent = `● LIVE CHAIN CONNECTED · Chain #${state.chainId} · WorldCore ${state.manifest.worldCore.slice(0, 10)}… · 帳號 ${state.account.slice(0, 8)}… · 實鏈交易模式（零假成功）`;
    refreshBtn.style.display = "inline-flex";
    $("startupBadge").className = `hud-pill ${state.poseidon2LiveVerified ? "ok" : "danger"}`;
    $("startupLabel").textContent = state.poseidon2LiveVerified ? "LIVE · POSEIDON2 OK" : "LIVE · POSEIDON2 FAIL";
  } else {
    banner.className = "mode-banner demo";
    bText.textContent = "⚠ OFFLINE DEMO MODE — 尚未連線至實鏈，所有操作僅為本機模擬（不會產生真實 txHash）";
    refreshBtn.style.display = "none";
    $("startupBadge").className = "hud-pill warn";
    $("startupLabel").textContent = "OFFLINE DEMO（未接鏈）";
  }

  $("gameTimeVal").textContent = state.gameTime.toLocaleString("en-US") + (state.worldPaused ? " [PAUSED]" : "");
  $("clockBadge").className = `hud-pill mono ${state.worldPaused ? "warn" : "cyan"}`;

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

  $("hudCurCoord").textContent = `(${state.coord.join(", ")})`;
  $("hudCurSector").textContent = fmtSector(state.coord);
  $("hudCoordHash").textContent = state.coordHash;
  $("hudFreeDep").textContent = `${state.freeDeparturesLeft}/3`;

  const tgt = [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
  const dist = manhattan(state.coord, tgt);
  const fuelCost = state.freeDeparturesLeft > 0 ? 0 : dist * 5;
  $("hudTargetCoord").textContent = `(${tgt.join(", ")})`;
  $("hudManhattan").textContent = String(dist);
  $("hudMoveCost").textContent = state.freeDeparturesLeft > 0 ? "免費出航 (0 FUEL)" : `${fuelCost} FUEL (三軸消耗)`;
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

  document.querySelectorAll(".module-pane").forEach((el) => el.classList.remove("active"));
  const pane = $(`pane-${state.activeMod}`);
  if (pane) pane.classList.add("active");

  const titles = {
    combat: "雷達掃描與戰鬥指揮 [2]",
    shipyard: "船廠鑄造、修復與修港池 [3]",
    market: "雙軌市場掛單（星區 / 深空 P2P）[4]",
    vault: "v2.3.5 啟動門禁、金庫與系統診斷 [5]",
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

  const scanBox = $("scanResultsBox");
  scanBox.innerHTML =
    state.scannedTargets.length === 0
      ? `<div class="mono" style="font-size:11px;color:var(--text-secondary);">目前星區無掃描候選目標，請先執行 scanSector。</div>`
      : state.scannedTargets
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

  const selectedIds = drafts.combatDraft.orderShipIds;
  const allyShipsOrdered = selectedIds.map((id) => state.ships.find((s) => s.shipId === id)).filter(Boolean);
  const depositFuel = computeDepositFuel(allyShipsOrdered.length ? allyShipsOrdered : [state.ships[0]]);
  const escSec = computeEscapeWindowSec(allyShipsOrdered.length || 1);

  $("depositPreviewPill").textContent = `保證金: ${depositFuel.toString()} FUEL`;
  $("combatEscPreview").textContent = `${escSec}s（${allyShipsOrdered.length} 艘）`;
  $("combatWalState").textContent = drafts.combatDraft.commitSaltWalSaved ? "已暫存記憶體（不寫入 localStorage 明文）✓" : "未建立（封裝前必存）";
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
          <button class="btn sm" data-sim-dmg="${s.shipId}">${dis ? "補滿演練" : "演練受損"}</button>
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
  const net = (buyAmt * (1 - (isDeep ? 0.01 : 0.02))).toFixed(1);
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
        <button class="btn sm" data-cancel-order="${o.id}">${isLive() ? "鏈上撤單" : "[DEMO] 撤單"}</button>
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
        const isDeepOrd = ord?.mode === "DEEPSPACE";
        const action = isDeepOrd ? "MarketExchange.cancelDeepSpaceOrder" : "MarketExchange.cancelSectorOrder";
        runGuardedAction(action, {
          liveFn: async () => {
            const res = await sendCancelOrder({
              provider: state.provider,
              from: state.account,
              marketExchange: state.manifest.marketExchange,
              orderId: oid,
              isDeepSpace: isDeepOrd,
            });
            logTx(`[LIVE-TX] ${action}(#${oid}) confirmed block #${res.blockNumber} tx=${res.txHash.slice(0, 12)}…`);
            return res;
          },
          demoFn: async () => {
            state.orders = state.orders.filter((x) => x.id !== oid);
            if (isDeepOrd) state.p2pLocked = false;
            logTx(`[DEMO-LOCAL] ${action}(#${oid}) 本機模擬完成（未送鏈）`);
          },
        });
      })
    );
}

function renderVaultPane() {
  $("diagSaltCount").textContent = `已使用 ${usedSalts.size} 組（嚴禁重用）`;
  $("diagGateStatus").textContent = isLive() ? (state.poseidon2LiveVerified ? "LIVE PASS" : "LIVE FAIL") : "DEMO (未連鏈)";
}

function renderBottomDeck() {
  const warCount = state.ships.filter((s) => !s.soulbound).length;
  $("fleetSummaryText").textContent = `艦隊 #${state.fleetId} · ${state.ships.length} 艘（1 開拓者 / ${warCount} 戰艦）`;
  $("fleetDurSummary").textContent = `耐久 ${fleetDurabilityPct()}%`;
  $("fleetDurSummary").style.color = hasAnyDisabledShip() ? "var(--accent-crimson)" : "var(--accent-emerald)";

  const disabled = hasAnyDisabledShip();
  $("disabledAlertStrip").classList.toggle("active", disabled);

  const bar = $("primaryActionBar");
  const cap = $("contextCaption");
  const paused = state.worldPaused;
  const tag = isLive() ? "" : "[DEMO] ";

  if (state.activeMod === "nav") {
    cap.textContent = isLive()
      ? "[1] 實鏈模式：selfFinalize / joinPortRepair 送出真實交易；initiateMove 需 Tauri bb ZK sidecar"
      : "[1] 離線演練模式（未接鏈）：連線 Anvil RPC 後自動切換真實鏈上交易";
    bar.innerHTML = `
      <button class="btn primary" id="actMove" ${disabled || paused || state.p2pLocked ? "disabled" : ""}>${tag}發起隱私移動（輪換新 Salt）</button>
      <button class="btn" id="actSelfFinalize">${tag}停服逃生 selfFinalize</button>
      <button class="btn warn" id="actPortPool" ${paused ? "disabled" : ""}>${tag}領取寂靜港修港池 (WO-1)</button>
    `;
    $("actMove").addEventListener("click", () =>
      runGuardedAction("NavigationEngine.initiateMove", {
        liveFn: null, // Browser preview has no bb prover -> fail closed explicitly!
        demoFn: async () => {
          const tgt = [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
          const dist = manhattan(state.coord, tgt);
          if (dist === 0) throw new Error("TARGET_SAME_AS_CURRENT");
          if (state.freeDeparturesLeft > 0) state.freeDeparturesLeft -= 1;
          else state.resources[0] = Math.max(0, state.resources[0] - dist * 5);
          rotateSaltAfterMove(tgt);
          const landed = state.planets.find((p) => manhattan(p.coord, tgt) === 0);
          state.dockedPlanetId = landed ? landed.id : null;
          logTx(`[DEMO-LOCAL] 模擬移動至 (${tgt.join(",")}) 並輪換新 Salt（未送鏈）`);
        },
      })
    );
    $("actSelfFinalize").addEventListener("click", () =>
      runGuardedAction("NavigationEngine.selfFinalize", {
        liveFn: async () => {
          const res = await sendSelfFinalize({
            provider: state.provider,
            from: state.account,
            navigationEngine: state.manifest.navigationEngine,
            fleetId: state.fleetId,
          });
          logTx(`[LIVE-TX] selfFinalize confirmed block #${res.blockNumber} tx=${res.txHash.slice(0, 12)}…`);
          return res;
        },
        demoFn: async () => logTx("[DEMO-LOCAL] selfFinalize 模擬完成（未送鏈）"),
      })
    );
    $("actPortPool").addEventListener("click", () =>
      runGuardedAction("FuelEconomy.joinPortRepair", {
        liveFn: async () => {
          const res = await sendJoinPortRepair({
            provider: state.provider,
            from: state.account,
            fuelEconomy: state.manifest.fuelEconomy || state.manifest.modules.FUEL_ECONOMY,
            fleetId: state.fleetId,
          });
          logTx(`[LIVE-TX] joinPortRepair confirmed block #${res.blockNumber} tx=${res.txHash.slice(0, 12)}…`);
          return res;
        },
        demoFn: async () => {
          state.resources[0] += 100;
          logTx("[DEMO-LOCAL] 模擬領取修港池 +100 FUEL（未送鏈）");
        },
      })
    );
  } else if (state.activeMod === "combat") {
    if (state.combatSubtab === "radar") {
      cap.textContent = isLive()
        ? "[2A] 實鏈雷達：scanSector / challengeScannedTarget / challengeTarget 均送出真實交易並讀取鏈上回傳"
        : "[2A] 離線演練模式（未接鏈）：連線 Anvil RPC 後送出真實 scanSector 交易";
      bar.innerHTML = `
        <button class="btn primary" id="actScan" ${paused ? "disabled" : ""}>${tag}執行星區掃描 (scanSector)</button>
        <button class="btn warn" id="actChallengeScanned" ${paused || !drafts.radarDraft.selectedScannedFleetId ? "disabled" : ""}>${tag}挑戰已選目標</button>
        <button class="btn danger" id="actChallengeDirect" ${paused ? "disabled" : ""}>${tag}指定挑戰（公開座標+Salt）</button>
      `;
      $("actScan").addEventListener("click", () =>
        runGuardedAction("CombatRadar.scanSector", {
          liveFn: async () => {
            const res = await sendScanSector({
              provider: state.provider,
              from: state.account,
              combatRadar: state.manifest.combatRadar,
              fleetId: state.fleetId,
              scanCenter: state.coord,
              rangeMode: drafts.radarDraft.rangeMode,
              minTier: drafts.radarDraft.minTier,
            });
            logTx(`[LIVE-TX] scanSector confirmed block #${res.blockNumber} tx=${res.txHash.slice(0, 12)}… targets=[${res.targets.join(",")}]`);
            return res;
          },
          demoFn: async () => {
            const cost = (Number(drafts.radarDraft.rangeMode) === 1 ? 50 : 10) * state.radarEscalation;
            state.resources[0] = Math.max(0, state.resources[0] - cost);
            state.radarEscalation = Math.min(16, state.radarEscalation * 2);
            logTx(`[DEMO-LOCAL] 模擬 scanSector -${cost} FUEL（未送鏈）`);
          },
        })
      );
      $("actChallengeScanned").addEventListener("click", () =>
        runGuardedAction("CombatRadar.challengeScannedTarget", {
          liveFn: async () => {
            const res = await sendChallengeScannedTarget({
              provider: state.provider,
              from: state.account,
              combatRadar: state.manifest.combatRadar,
              fleetId: state.fleetId,
              targetFleetId: drafts.radarDraft.selectedScannedFleetId,
            });
            drafts.combatDraft.activeChallengeId = res.challengeId;
            state.combatSubtab = "formation";
            logTx(`[LIVE-TX] challengeScannedTarget confirmed block #${res.blockNumber} challengeId=#${res.challengeId} tx=${res.txHash.slice(0, 12)}…`);
            return res;
          },
          demoFn: async () => {
            state.combatSubtab = "formation";
            logTx(`[DEMO-LOCAL] 模擬指定挑戰 Fleet #${drafts.radarDraft.selectedScannedFleetId}（未送鏈）`);
          },
        })
      );
      $("actChallengeDirect").addEventListener("click", () =>
        runGuardedAction("CombatRadar.challengeTarget", {
          liveFn: async () => {
            if (!state.poseidon2LiveVerified) throw new Error("POSEIDON2_HASHER_GATE_FAILED");
            const targetAddr = assertValidAddress($("directTargetAddr").value.trim(), "targetAddr");
            const targetCoord = assertValidCoord([$("directTx").value, $("directTy").value, $("directTz").value], "targetCoord");
            const res = await sendChallengeTarget({
              provider: state.provider,
              from: state.account,
              combatRadar: state.manifest.combatRadar,
              fleetId: state.fleetId,
              targetAddr,
              scannerCoord: state.coord,
              scannerSalt: state.salt,
              targetCoord,
            });
            markCoordSaltExposed(`已於鏈上交易 ${res.txHash.slice(0, 12)}… 公開真實座標 (${state.coord.join(",")}) 與 salt！`);
            state.combatSubtab = "formation";
            logTx(`[LIVE-TX] challengeTarget confirmed block #${res.blockNumber} tx=${res.txHash.slice(0, 12)}…`);
            return res;
          },
          demoFn: async () => {
            assertValidAddress($("directTargetAddr").value.trim(), "targetAddr");
            assertValidCoord([$("directTx").value, $("directTy").value, $("directTz").value], "targetCoord");
            markCoordSaltExposed(`[DEMO] 模擬公開真實座標 (${state.coord.join(",")}) 與 salt ${state.salt.slice(0, 10)}…`);
            state.combatSubtab = "formation";
            logTx("[DEMO-LOCAL] 模擬指定挑戰並觸發暴露紅條（未送鏈）");
          },
        })
      );
    } else {
      cap.textContent = "[2B] 戰鬥排陣 Salt 僅存於記憶體（零 localStorage 明文）";
      bar.innerHTML = `
        <button class="btn" id="actSaveWal">1. 產生記憶體 Salt</button>
        <button class="btn primary" id="actCommit" ${paused || !drafts.combatDraft.commitSaltWalSaved ? "disabled" : ""}>${tag}2. 封裝排陣</button>
        <button class="btn warn" id="actRevealSettle" ${paused ? "disabled" : ""}>${tag}3. 揭露並結算</button>
      `;
      $("actSaveWal").addEventListener("click", () => {
        const cSalt = generateBrowserFreshSalt();
        const bundle = buildFormationCommit(drafts.combatDraft.orderShipIds, cSalt);
        saltStore.save(state.chainId, state.manifest?.combatEngine || "0x0", drafts.combatDraft.activeChallengeId, state.account, bundle);
        drafts.combatDraft.commitSaltWalSaved = true;
        drafts.combatDraft.commitSaltHex = cSalt;
        if (isTauriRuntime()) { tauriVaultSaveCombatSalt({ chainId: state.chainId, combatEngine: state.manifest?.combatEngine || "0x0", challengeId: drafts.combatDraft.activeChallengeId, sideOwner: state.account, payloadJson: JSON.stringify(bundle) }).catch((e) => logTx(`[TAURI-WAL-WARN] ${e.message}`)); }
        logTx(`[MEM-WAL] 已於記憶體建立排陣 Salt (${cSalt.slice(0, 10)}…，不寫入 localStorage 明文${isTauriRuntime() ? "，同步寫入 Tauri 加密 Vault" : ""})`);
        renderAll();
      });
      $("actCommit").addEventListener("click", () =>
        runGuardedAction("CombatEngine.commitFormation", {
          liveFn: null,
          demoFn: async () => {
            const ships = drafts.combatDraft.orderShipIds.map((id) => state.ships.find((s) => s.shipId === id)).filter(Boolean);
            state.resources[0] = Math.max(0, state.resources[0] - Number(computeDepositFuel(ships)));
            logTx(`[DEMO-LOCAL] 模擬 commitFormation（未送鏈）`);
          },
        })
      );
      $("actRevealSettle").addEventListener("click", () =>
        runGuardedAction("CombatEngine.settleCombatBatch", {
          liveFn: null,
          demoFn: async () => {
            state.incomingChallenge = null;
            logTx("[DEMO-LOCAL] 模擬 settleCombatBatch（未送鏈）");
          },
        })
      );
    }
  } else if (state.activeMod === "shipyard") {
    const docked = state.dockedPlanetId !== null;
    cap.textContent = "[3] 應急修已接線 ShipRegistry.emergencyRepairShip（嚴禁走舊艦隊帳）";
    bar.innerHTML = `
      <button class="btn danger" id="actEmergRepair" ${paused ? "disabled" : ""}>${tag}應急修 →21% (ShipRegistry)</button>
      <button class="btn primary" id="actFullRepair" ${paused || !docked ? "disabled" : ""}>${tag}船廠全修 (需停泊)</button>
      <button class="btn" id="actMintShip" ${paused || !docked ? "disabled" : ""}>${tag}鑄造 T1 戰艦 (500 海克斯鋼)</button>
    `;
    $("actEmergRepair").addEventListener("click", () => triggerEmergencyRepair());
    $("actFullRepair").addEventListener("click", () =>
      runGuardedAction("ShipRegistry.repairShipAtShipyard", {
        liveFn: null,
        demoFn: async () => {
          for (const s of state.ships) {
            s.durability = s.maxDurability;
            s.shield = Number(SHIP_SPECS[s.shipType].maxShd);
          }
          logTx("[DEMO-LOCAL] 模擬船廠全修（未送鏈）");
        },
      })
    );
    $("actMintShip").addEventListener("click", () =>
      runGuardedAction("ShipRegistry.buildShipAtShipyard", {
        liveFn: null,
        demoFn: async () => {
          if (state.resources[3] < 500) throw new Error("INSUFFICIENT_HEX_STEEL");
          state.resources[3] -= 500;
          const t = drafts.shipyardDraft.mintType;
          const spec = SHIP_SPECS[t];
          state.ships.push({
            shipId: Math.max(...state.ships.map((s) => s.shipId)) + 1,
            shipType: t,
            durability: Number(spec.maxDur),
            maxDurability: Number(spec.maxDur),
            shield: Number(spec.maxShd),
            attack: Number(spec.atk),
            soulbound: false,
          });
          logTx(`[DEMO-LOCAL] 模擬鑄造 ${spec.name}（未送鏈）`);
        },
      })
    );
  } else if (state.activeMod === "market") {
    const isDeep = drafts.marketDraft.mode === "DEEPSPACE";
    const blockedDeep = isDeep && !drafts.marketDraft.deepSpaceRiskAck;
    cap.textContent = isDeep ? "[4] 深空 P2P 掛單：驗證並公開真實 (coord, salt)" : "[4] 星區市場掛單：撤單已接線實鏈";
    bar.innerHTML = `
      <button class="btn ${isDeep ? "danger" : "primary"}" id="actCreateOrder" ${paused || blockedDeep ? "disabled" : ""}>
        ${tag}${isDeep ? "建立深空 P2P 掛單（公開座標+Salt）" : "建立星區掛單"}
      </button>
    `;
    $("actCreateOrder").addEventListener("click", () =>
      runGuardedAction(isDeep ? "MarketExchange.createDeepSpaceOrder" : "MarketExchange.createSectorOrder", {
        liveFn: null,
        demoFn: async () => {
          assertPositiveInt($("mktSellAmt").value, "sellAmount");
          assertPositiveInt($("mktBuyAmt").value, "buyAmount");
          const oid = 310 + state.orders.length;
          state.orders.unshift({
            id: oid,
            mode: isDeep ? "DEEPSPACE" : "SECTOR",
            maker: state.account.slice(0, 6) + "…" + state.account.slice(-4),
            sell: `${drafts.marketDraft.sellAmount} ${RES_NAMES[drafts.marketDraft.sellResId]}`,
            ask: `${drafts.marketDraft.buyAmount} FUEL`,
            tax: isDeep ? "1.0%" : "2.0%",
          });
          if (isDeep) {
            state.p2pLocked = true;
            markCoordSaltExposed(`[DEMO] 模擬深空 P2P 掛單 #${oid} 公開座標與 salt`);
          }
          logTx(`[DEMO-LOCAL] 模擬建立掛單 #${oid}（未送鏈）`);
        },
      })
    );
  } else if (state.activeMod === "vault") {
    cap.textContent = "[5] v2.3.5 ABI 簽章校驗、實鏈門禁與單次 Salt 輪換";
    bar.innerHTML = `
      <button class="btn primary" id="actRecheckAbi">重跑 v2.3.4 ABI 簽章校驗</button>
      <button class="btn" id="actTestSaltRot">輪換測試 Salt</button>
    `;
    $("actRecheckAbi").addEventListener("click", () => runAbiSelfCheck());
    $("actTestSaltRot").addEventListener("click", () => {
      const s = generateBrowserFreshSalt(usedSalts);
      usedSalts.add(s);
      logTx(`[SALT] 產生全新 CSPRNG Salt: ${s.slice(0, 14)}…`);
      renderAll();
    });
  }
}

function triggerEmergencyRepair() {
  const damaged = state.ships.find((s) => isDisabledShip(s.durability, s.maxDurability)) || state.ships[0];
  return runGuardedAction("ShipRegistry.emergencyRepairShip", {
    liveFn: async () => {
      const res = await sendEmergencyRepairShip({
        provider: state.provider,
        from: state.account,
        shipRegistry: state.manifest.shipRegistry,
        shipId: damaged.shipId,
      });
      logTx(`[LIVE-TX] emergencyRepairShip(#${damaged.shipId}) confirmed block #${res.blockNumber} tx=${res.txHash.slice(0, 12)}…`);
      return res;
    },
    demoFn: async () => {
      state.resources[0] = Math.max(0, state.resources[0] - 200);
      state.resources[1] = Math.max(0, state.resources[1] - 100);
      damaged.durability = Math.max(damaged.durability, Math.ceil(damaged.maxDurability * 0.21));
      logTx(`[DEMO-LOCAL] 模擬 ShipRegistry.emergencyRepairShip(#${damaged.shipId})（未送鏈）`);
    },
  });
}

function runAbiSelfCheck() {
  try {
    const res = verifyV234AbiSignatures();
    $("diagAbiHash").textContent = `${res.abiManifestHash.slice(0, 16)}…${res.abiManifestHash.slice(-8)}`;
    $("diagAbiSigCount").textContent = `${res.verifiedCount}/${res.verifiedCount} PASS (Named ABI)`;
    $("diagAbiSigCount").style.color = "var(--accent-emerald)";
  } catch (err) {
    $("diagAbiSigCount").textContent = `FAIL: ${err.message}`;
    $("diagAbiSigCount").style.color = "var(--accent-crimson)";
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

  // Real EIP-1193 wallet connection
  $("btnConnectWallet").addEventListener("click", async () => {
    if (!globalThis.ethereum) {
      logTx("[WALLET] 未偵測到瀏覽器錢包，請改用上方『連線 Anvil RPC』連接本地實鏈");
      return;
    }
    await globalThis.ethereum.request({ method: "eth_requestAccounts" });
    await connectProvider(globalThis.ethereum, "EIP-1193 Wallet");
  });

  // Real Direct Anvil JSON-RPC connection
  $("btnConnectRpc").addEventListener("click", async () => {
    const url = $("rpcUrlInput").value.trim();
    if (!url) return;
    await connectProvider(createJsonRpcProvider(url), `Anvil RPC (${url})`);
  });

  $("btnRefreshChain").addEventListener("click", async () => {
    try {
      await refreshLiveChainState();
      logTx(`[LIVE] 已刷新鏈上狀態：GT=${state.gameTime} FUEL=${state.resources[0]}`);
      renderAll();
    } catch (err) {
      logTx(`[REFRESH-FAIL] ${err.message}`);
    }
  });

  $("btnSimPause").addEventListener("click", () => {
    if (isLive()) {
      logTx("[LIVE] 實鏈模式下停服狀態以鏈上 WorldCore.paused() 為準，不允許本機假切換");
      return;
    }
    state.worldPaused = !state.worldPaused;
    $("btnSimPause").textContent = state.worldPaused ? "恢復演練" : "停服演練";
    renderAll();
  });

  $("btnSimChallenge").addEventListener("click", () => {
    const n = 4;
    const escSec = computeEscapeWindowSec(n);
    state.incomingChallenge = { challengeId: 42, attackerShips: n, escapeWindowSec: escSec, remainingSec: escSec, stage: "ESCAPE" };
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
    renderAll();
  });

  $("btnQuickEmergencyRepair").addEventListener("click", () => triggerEmergencyRepair());
  $("btnQuickTow").addEventListener("click", () =>
    runGuardedAction("CombatRadar.activateTowBeacon", {
      liveFn: null,
      demoFn: async () => {
        state.coord = [32768, 32768, 32768];
        state.dockedPlanetId = 0;
        state.coordExposed = false;
        logTx("[DEMO-LOCAL] 模擬 Tow Beacon 返回寂靜港（未送鏈）");
      },
    })
  );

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
    renderAll();
  });
  document.querySelectorAll("[data-mint]").forEach((btn) =>
    btn.addEventListener("click", () => {
      drafts.shipyardDraft.mintType = Number(btn.dataset.mint);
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
  $("btnExportVault").addEventListener("click", () => logTx("[VAULT] 加密備份需透過 Tauri MandatoryBackupGate 匯出 AES-256-GCM"));
  $("btnRotateSaltTest").addEventListener("click", () => {
    const s = generateBrowserFreshSalt(usedSalts);
    usedSalts.add(s);
    logTx(`[SALT] 測試產生全新 CSPRNG Salt: ${s.slice(0, 14)}…`);
    renderAll();
  });
  $("assetThemeSel").addEventListener("change", (e) => {
    state.assetTheme = e.target.value;
    renderAll();
  });
}

setInterval(() => {
  if (!state.worldPaused) {
    state.gameTime += 1;
    if (state.incomingChallenge) {
      state.incomingChallenge.remainingSec -= 1;
      if (state.incomingChallenge.remainingSec <= 0) {
        if (state.incomingChallenge.stage === "ESCAPE") {
          state.incomingChallenge.stage = "LOCKED";
          state.incomingChallenge.remainingSec = 900;
        } else {
          state.incomingChallenge = null;
        }
      }
    }
    renderHud();
  }
}, 1000);

initL2Tooltip();
initStarMap();
bindEvents();
runAbiSelfCheck();
renderAll();
