/**
 * Lastmoor v2.3.9 — Production Deep-Space Tactical Console Controller (MUSE Red-Team Remediated)
 *  - All 5 wiring defects & 6 UI/gate misdirection defects fixed and verified
 *  - LIVE_CHAIN strictly hydrates real on-chain Fleet, Ships, Dock, Orders, Listings, ChallengeId
 *  - Strict chainId manifest matching (zero fallback to 31337.json)
 *  - Post-TX state refresh isolated from txLock so confirmed txs never report FAIL
 *  - Poseidon2 Noir H1 gate enforced on-chain; FailClosedTxLock separates DEMO_OK vs CONFIRMED
 *  - Honest Salt WAL persistence (only marks WAL saved when Tauri Vault succeeds)
 */

import {
  verifyV234AbiSignatures,
  coordToSector,
  generateBrowserFreshSalt,
  createJsonRpcProvider,
  fetchLiveWorldState,
  hashCoordOnChain,
  sendInitiateMove,
  sendScanSector,
  sendChallengeScannedTarget,
  sendChallengeTarget,
  sendEscapeChallenge,
  sendActivateTowBeacon,
  sendCompleteMove,
  sendSelfFinalize,
  sendCancelStaleEscrow,
  sendJoinPortRepair,
  sendEmergencyRepairShip,
  sendShipyardRepairShip,
  sendBuildShipAtShipyard,
  sendUseConsumable,
  sendSetRadarDelegate,
  sendCargoTransfer,
  sendCreateSectorOrder,
  sendCreateDeepSpaceOrder,
  sendCancelOrder,
  sendBuyAsset,
  sendPlanetDock,
  sendPlanetUndock,
  sendUpgradeBuilding,
  sendSettleMining,
  sendSetPlanetTaxes,
  sendCommitFormation,
  sendRevealFormation,
  sendSettleCombatBatch,
  sendResolveTimeout,
  fetchRadarChallengeParams,
  sendMintPioneer,
  sendRespondRadarPing,
  sendStartMining,
  sendStartRefining,
  sendCompleteTow,
  sendCraftTowBeacon,
  sendClaimPortRepair,
  sendFillSectorOrder,
  sendFillDeepSpaceOrder,
  sendListAsset,
  sendCancelListing,
  sendWithdrawEth,
  sendDispatchShipToPort,
  sendSettlePortDispatch,
  sendRecallShipFromPort,
  sendGMGrantFuel,
  sendGMResetFleetCoord,
  sendGMForceFinalizePendingMove,
  sendGMForceRefundBattle,
  sendGMForceCancelOrder,
  sendGMForceUnstakeShip,
  sendGMForceCompleteTow,
  sendGMForceRecallPortDispatch,
  ethCall,
  encodeOwnerFleetId,
  decodeWordUint,
  ONE_E18,
  FailClosedTxLock,
  createInitialDraftStore,
  assertValidAddress,
  assertValidCoord,
  assertPositiveInt,
} from "./src/v234-client.mjs";
import {
  isTauriRuntime,
  tauriVaultSaveCombatSalt,
} from "./src/tauri-bridge.mjs";
import {
  MAIN_SECTOR_ID,
  buildSpawnCircuitInputs,
  buildMoveAbsCircuitInputs,
  buildRadarEvadeCircuitInputs,
  proveCircuitWasm,
} from "./src/zk-prover.mjs";
import {
  hasEncryptedFleetSecret,
  saveFleetSecretEncrypted,
  loadFleetSecretEncrypted,
  hasPendingFleetSecret,
  savePendingFleetSecretEncrypted,
  loadPendingFleetSecretEncrypted,
  clearPendingFleetSecret,
  promotePendingFleetSecret,
  exportFleetSecretBackup,
  importFleetSecretBackup,
} from "./src/fleet-secret-store.mjs";
import {
  DEFAULT_BASE_SEPOLIA_RPC,
  getSavedWcProjectId,
  connectWalletConnect,
  restoreWalletConnectSession,
  disconnectWalletConnect,
  getActiveWcProvider,
} from "./src/walletconnect-adapter.mjs";
import {
  SHIP_SPECS,
  computeDepositFuel,
  computeEscapeWindowSec,
  isDisabledShip,
  simulateBattlePreview,
  buildFormationCommit,
  LocalSaltStore,
} from "./combat-ui.mjs";
import {
  initAssetBase,
  getShipSprite,
  getPlanetSprite,
  getSiteSprite,
  getResourceSprite,
  getItemSprite,
  getVfxSprite,
  getEmblemSprite,
  getUiSprite,
  getCachedImage,
  preloadCoreAssets,
} from "./src/assets/assetManifest.mjs";

const $ = (id) => document.getElementById(id);
const AUTOPILOT_EXACT_WARNING = "[輔助駕駛] 執行此行動後將會公開目前座標，直到下一次航行。";

// ─── STATE & DRAFTS ──────────────────────────────────────────────────────────
const drafts = createInitialDraftStore();
const saltStore = new LocalSaltStore();
const usedSalts = new Set();
const initialSalt = generateBrowserFreshSalt(usedSalts);
usedSalts.add(initialSalt);

const L2_META = {
  fleet_roster:     { group: "fleet",    cat: "艦隊", title: "編組整備" },
  fleet_repair:     { group: "fleet",    cat: "艦隊", title: "整修派遣" },
  fleet_nav:        { group: "fleet",    cat: "艦隊", title: "空間躍遷" },
  cargo_hold:       { group: "cargo",    cat: "貨艙", title: "艦隊貨艙" },
  cargo_market:     { group: "cargo",    cat: "貨艙", title: "交易市場", subtabs: [["sector", "星區市場"], ["p2p", "深空交易"], ["secondary", "艦裝市場"]] },
  sector_planets:   { group: "sector",   cat: "星域", title: "已探據點" },
  sector_ops:       { group: "sector",   cat: "星域", title: "星球運作", subtabs: [["build", "設施建設"], ["mine", "採礦精煉"], ["shipyard", "船廠建造"]] },
  sector_sovereign: { group: "sector",   cat: "星域", title: "星主管理" },
  detect_radar:     { group: "detect",   cat: "偵測", title: "偵測交戰" },
  detect_battle:    { group: "detect",   cat: "偵測", title: "戰局戰報" },
  alliance_emblem:  { group: "alliance", cat: "聯盟", title: "組織紋章" },
  alliance_gov:     { group: "alliance", cat: "聯盟", title: "治理提案" },
  sys_prefs:        { group: "system",   cat: "系統", title: "介面偏好" },
  sys_keys:         { group: "system",   cat: "系統", title: "座標保險箱" },
  sys_diag:         { group: "system",   cat: "系統", title: "系統與連線" },
};

const state = {
  openMenuGroup: null,
  activeL2: null,
  subtab: { cargo_market: "sector", sector_ops: "build" },
  battleOpen: false,
  mapLod: "tactical",
  prefs: { fleetRenderMode: "flagship", reducedMotion: false },

  // Live Chain vs Offline Demo
  connectionMode: "OFFLINE_DEMO",
  readOnly: false,
  rpcUrl: "http://127.0.0.1:8545",
  provider: null,
  manifest: null,
  account: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
  delegateAddr: "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC",
  chainId: 31337,
  abiOk: false,
  abiCount: 0,
  poseidon2LiveVerified: false,
  radarDelegateActive: true,
  hasPendingMove: false,
  chainHasDisabledShip: false,

  worldPaused: false,
  gameTime: 1766534400,
  axisRates: { x: 1.0, y: 1.12, z: 1.35 },
  sectorEnv: "正常空域",

  fleetId: 1,
  flagshipId: 1011,
  coord: [32776, 32768, 32768],
  salt: initialSalt,
  coordExposed: false,
  exposureReason: "",
  coordHash: "0x" + initialSalt.slice(2, 10) + "…" + initialSalt.slice(-6),
  rawCoordHash: null,
  secretVerified: false,
  vaultPassphrase: null,
  moveNonce: 0,
  pendingEthWei: 0n,
  dockedPlanetId: null,
  freeDeparturesLeft: 10,
  isGM: false,
  fleetBlockedByPortDispatch: false,
  devMode: typeof location !== "undefined" && new URLSearchParams(location.search).get("dev") === "1",
  detectWizardStep: 1,
  derelict: false,
  p2pLocked: false,
  movingEtaGt: null,
  pendingMove: null,
  pendingMoveDest: null,
  pendingMoveStartGt: null,
  portRepair: null,

  resources: { 0: 12480, 1: 4820, 2: 640, 3: 1150, 10: 2 },
  t3Resources: { t3_antimatter: 12, t3_quantum: 4, t3_void: 18 },
  items: { repair_module: 1, shield_cell: 6, hull_patch: 4, ancient_equip: 1, blueprint: 2 },

  // Initial DEMO-ONLY fixtures (overwritten with live on-chain state upon connectProvider)
  ships: [
    { shipId: 1001, shipType: 0, durability: 500, maxDurability: 500, shield: 100, maxShield: 100, attack: 20, soulbound: true, hasRepairModule: false },
    { shipId: 1011, shipType: 101, durability: 1000, maxDurability: 1000, shield: 200, maxShield: 200, attack: 180, soulbound: false, hasRepairModule: false },
    { shipId: 2012, shipType: 201, durability: 1400, maxDurability: 1400, shield: 500, maxShield: 500, attack: 120, soulbound: false, hasRepairModule: true },
    { shipId: 3013, shipType: 301, durability: 1100, maxDurability: 1100, shield: 300, maxShield: 300, attack: 150, soulbound: false, hasRepairModule: false },
  ],
  enemyRoster: [
    { shipId: 9011, shipType: 201, durability: 1320, maxDurability: 1400, shield: 450, maxShield: 500, attack: 120 },
    { shipId: 9012, shipType: 101, durability: 920, maxDurability: 1000, shield: 150, maxShield: 200, attack: 180 },
    { shipId: 9013, shipType: 301, durability: 1050, maxDurability: 1100, shield: 280, maxShield: 300, attack: 150 },
  ],
  planets: [
    { id: 0, name: "寂靜港 Silentport", type: "SILENTPORT", biome: "silentport", coord: [32768, 32768, 32768], owner: "公域安全港", hasShipyard: true, shipyardLv: 3, taxBps: 0 },
    { id: 102, name: "荒岩星體 K-102", type: "PUBLIC", biome: "barren", coord: [32781, 32764, 32768], owner: "0x82A1…9F04", hasShipyard: true, shipyardLv: 2, taxBps: 250 },
    { id: 108, name: "冰殼星體 C-108", type: "PRIVATE", biome: "ice", coord: [32762, 32775, 32769], owner: "0x7099…79C8", hasShipyard: true, shipyardLv: 1, taxBps: 150 },
    { id: 115, name: "熔岩星體 V-115", type: "PUBLIC", biome: "volcanic", coord: [32786, 32774, 32766], owner: "未宣告", hasShipyard: false, shipyardLv: 0, taxBps: 0 },
    { id: 121, name: "塵環星體 D-121", type: "PUBLIC", biome: "dust", coord: [32770, 32758, 32771], owner: "0x3C44…93BC", hasShipyard: false, shipyardLv: 0, taxBps: 300 },
  ],
  sites: [
    { id: "site_ion_1", kind: "ion_storm", name: "離子風暴帶 I-04", category: "異常天象", coord: [32779, 32773, 32768], note: "雷達衰減 · 護盾緩降" },
    { id: "site_ast_1", kind: "asteroid_belt", name: "矽鐵小行星帶 A-12", category: "異常天象", coord: [32766, 32762, 32769], note: "高密度矽鐵礦脈" },
    { id: "site_bh_1", kind: "black_hole", name: "微奇點重力井 G-01", category: "異常天象", coord: [32790, 32762, 32770], note: "極高 Z 軸推進損耗" },
    { id: "site_der_1", kind: "fleet_derelict", name: "遺棄殘骸艦 #77", category: "艦隊", coord: [32772, 32776, 32768], note: "可拖曳或打撈（FUEL 0%）" },
    { id: "site_rel_1", kind: "comm_relay", name: "深空中繼信標 R-09", category: "異常天象", coord: [32784, 32769, 32767], note: "星區廣播節點" },
  ],
  pinned: [
    { key: "planet:0", category: "星球", name: "寂靜港 Silentport", coord: [32768, 32768, 32768], icon: () => getPlanetSprite({ id: 0, type: "SILENTPORT" }), action: () => openL2("sector_planets") },
    { key: "site:site_ion_1", category: "異常天象", name: "離子風暴帶 I-04", coord: [32779, 32773, 32768], icon: () => getSiteSprite("ion_storm"), action: () => openL2("fleet_nav") },
  ],

  selectedEntity: null,
  hoveredEntity: null,

  radarEscalation: 1,
  radarCooldownUntilGt: 0,
  scannedTargets: [
    { fleetId: 2, owner: "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC", sector: "4097·4096·4096", tier: "T1", shipCount: 3, estCargo: "矽鐵 1,000 / 振晶 500 (FUEL 0%)" },
  ],
  incomingChallenge: null,
  battle: { selectedAllySlot: 0, allyStates: {}, enemyStates: {}, lastSim: null, logLines: [], replaying: false },
  orders: [
    { id: 301, mode: "SECTOR", maker: "0x7099…79C8", sell: "500 矽鐵", ask: "240 FUEL", tax: "2.0%" },
    { id: 309, mode: "DEEPSPACE", maker: "0x90F7…b906", sell: "300 海克斯鋼", ask: "1,100 FUEL", tax: "1.0% (公開座標)" },
  ],
  secondaryListings: [
    { listingId: 1, kind: "ship", shipType: 101, title: "101 突擊艦（耐久 100%）", seller: "0x90F7…b906", priceLabel: "2,400 FUEL", payMode: 1 },
    { listingId: 2, kind: "item", itemKey: "ancient_equip", title: "遠古電容模組 +12% 護盾", seller: "0x3C44…93BC", priceLabel: "0.0500 ETH", payMode: 0 },
  ],
  sovereignPlanetId: 108,
  buildingLine: 2,
  alliance: {
    name: "孤錨測繪局",
    tag: "LM-01",
    emblemId: 1,
    members: 14,
    proposals: [
      { id: "P-07", title: "調整 SEC 4097 星區公共港停泊稅率至 1.5%", yes: 9, no: 2, status: "表決中" },
      { id: "P-06", title: "資助 K-102 船廠升級至 Lv.3", yes: 12, no: 1, status: "已通過" },
    ],
  },
  txLogs: [],
};

const isLive = () => (state.connectionMode === "LIVE_CHAIN" || state.connectionMode === "LIVE_READONLY") && Boolean(state.provider && state.manifest);
const isReadOnly = () => state.connectionMode === "LIVE_READONLY" || Boolean(state.readOnly);
const modAddr = (key) => state.manifest?.modules?.[key] || state.manifest?.[key.toLowerCase()];

// ─── CHAIN STATE MAPPING (SEPARATES LIVE CONFIRM VS DEMO) ────────────────────
function mapLockStateToShort(rawState) {
  switch (rawState) {
    case "PROVING":
    case "PREFLIGHT": return "proof";
    case "AWAITING_SIGNATURE": return "sign";
    case "BROADCAST": return "chaining";
    case "CONFIRMED": return "confirm";
    case "DEMO_OK": return "demo";
    case "FAILED":
    case "BROADCAST_UNKNOWN": return "fault";
    default: return "idle";
  }
}

const txLock = new FailClosedTxLock((snap) => {
  const short = mapLockStateToShort(snap.state);
  const slot = $("chainStateSlot");
  const val = $("chainStateVal");
  if (!slot || !val) return;
  val.textContent = short;
  slot.className = short;
});

function logTx(msg) {
  const t = new Date().toTimeString().slice(0, 8);
  const prefix = isLive() ? "[LIVE]" : "[DEMO-LOCAL]";
  state.txLogs.unshift(`[${t}] ${prefix} ${msg}`);
  if (state.txLogs.length > 60) state.txLogs.pop();
  const diagEl = $("diagLogBox");
  if (diagEl) diagEl.textContent = state.txLogs.join("\n");
}

/**
 * Isolated TX execution + post-TX state refresh:
 * If tx succeeds and returns a confirmed receipt, refreshLiveChainState() runs OUTSIDE txLock.run
 * so a transient RPC read failure NEVER marks a confirmed tx as FAILED or lures user into double-sending!
 */
async function runGuardedAction(actionName, { proveFn = null, liveFn, demoFn }) {
  if (isReadOnly()) {
    logTx(`[READONLY] ${actionName} 已阻斷：目前為 RPC 唯讀模式，請改用 EIP-1193 錢包或 WalletConnect 掃碼連線以簽署送出交易。`);
    renderAll();
    return null;
  }
  let txResult = null;
  try {
    txResult = await txLock.run({
      action: actionName,
      worldPaused: state.worldPaused,
      provider: isLive() ? state.provider : null,
      expectedAccount: state.account,
      expectedChainId: state.chainId,
      manifestChainId: isLive() ? Number(state.manifest?.chainId) : null,
      poseidon2Verified: state.poseidon2LiveVerified,
      proveFn: isLive() ? proveFn : null,
      execute: async (proofResult) => {
        if (isLive()) {
          if (typeof liveFn !== "function") {
            throw new Error(`LIVE_ACTION_NOT_WIRED:${actionName}`);
          }
          const receiptRes = await liveFn(proofResult);
          if (receiptRes?.txHash) {
            logTx(`[TX-CONFIRMED] ${actionName} · tx=${receiptRes.txHash.slice(0, 12)}… · block #${receiptRes.blockNumber ?? "?"}`);
            if (receiptRes.scanReadError) {
              logTx(`[SYNC-WARN] 掃描交易已上鏈確認，但讀回掃描結果失敗：${receiptRes.scanReadError}。請勿重複掃描以免重複扣 FUEL！`);
            }
            if (receiptRes.challengeReadError) {
              logTx(`[SYNC-WARN] 挑戰交易已上鏈確認，但讀回 challengeId 失敗：${receiptRes.challengeReadError}。請改按手動同步。`);
            }
          }
          return receiptRes;
        }
        await demoFn();
        return { txHash: null, detail: "OFFLINE_DEMO_LOCAL" };
      },
    });
  } catch (err) {
    logTx(`[FAIL] ${actionName}: ${err.message}`);
  }

  // Post-TX live sync is isolated: never rolls confirmed TX back to FAILED
  if (isLive() && txResult?.txHash) {
    try {
      await refreshLiveChainState();
    } catch (syncErr) {
      logTx(`[SYNC-WARN] 交易已上鏈確認 (${txResult.txHash.slice(0, 12)}…)，但狀態同步暫時失敗：${syncErr.message}。請勿重複送單，請改按手動同步。`);
    }
  }

  if (!txLock.isLocked()) {
    setTimeout(() => txLock.resetAfterReconcile(), 950);
  }
  renderAll();
  return txResult;
}

// ─── AUTOPILOT WARNING MODAL (EXACT COPY) ────────────────────────────────────
let pendingAutopilotAction = null;
function requireAutopilotConfirm(actionDetail, onConfirm) {
  $("autopilotExactCopy").textContent = AUTOPILOT_EXACT_WARNING;
  $("autopilotActionDetail").textContent = actionDetail;
  pendingAutopilotAction = onConfirm;
  $("autopilotModal").classList.add("open");
}
function closeAutopilotModal() {
  pendingAutopilotAction = null;
  $("autopilotModal").classList.remove("open");
}

// ─── STRICT CHAIN-MATCHED MANIFEST LOADER (ZERO FALLBACK TO 31337) ──────────
async function loadDeploymentManifest(chainId) {
  const candidates = [
    `../../deployments/${chainId}.json`,
    `/deployments/${chainId}.json`,
    `./deployments/${chainId}.json`,
  ];
  for (const candidate of candidates) {
    try {
      const res = await fetch(candidate);
      if (res.ok) {
        const manifest = await res.json();
        if (Number(manifest.chainId) !== Number(chainId)) {
          throw new Error(`CHAIN_MANIFEST_MISMATCH: expected=${chainId}, got=${manifest.chainId}`);
        }
        return manifest;
      }
    } catch (err) {
      if (String(err.message).startsWith("CHAIN_MANIFEST_MISMATCH")) throw err;
    }
  }
  throw new Error(`MANIFEST_NOT_FOUND_FOR_CHAIN_${chainId}: 找不到 deployments/${chainId}.json（已停用跨鏈 fallback 以防誤送錯鏈）`);
}

let activeProviderCleanup = null;

function detachProviderListeners() {
  if (typeof activeProviderCleanup === "function") {
    try { activeProviderCleanup(); } catch {}
    activeProviderCleanup = null;
  }
}

function invalidateLiveSession(reason) {
  detachProviderListeners();
  state.connectionMode = "OFFLINE_DEMO";
  state.readOnly = false;
  state.provider = null;
  state.manifest = null;
  state.poseidon2LiveVerified = false;
  // H2 & WO-B4: Clear ALL stale live-chain & demo UI state so old chain data never lingers on screen
  state.fleetId = 0;
  state.flagshipId = 0;
  state.ships = [];
  state.orders = [];
  state.secondaryListings = [];
  state.scannedTargets = [];
  state.planets = [];
  state.sites = [];
  state.pinned = [];
  state.enemyRoster = [];
  state.resources = { 0: 0, 1: 0, 2: 0, 3: 0, 10: 0 };
  state.t3Resources = {};
  state.items = {};
  state.pendingEthWei = 0n;
  state.rawCoordHash = null;
  state.secretVerified = false;
  state.coordSynced = false;
  state.dockedPlanetId = null;
  state.sovereignPlanetId = null;
  state.pendingMove = null;
  state.pendingMoveDest = null;
  state.pendingMoveStartGt = null;
  state.portRepair = null;
  state.hasPendingMove = false;
  state.movingEtaGt = 0;
  state.incomingChallenge = null;
  state.hasPendingMove = false;
  state.alliance = { name: "未加入聯盟", tag: "NONE", emblemId: 0, members: 0, proposals: [] };
  logTx(reason);
  renderAll();
}

async function refreshLiveChainState() {
  if (!state.provider || !state.manifest) return;
  const manifestChainId = Number(state.manifest.chainId);
  try {
    const live = await fetchLiveWorldState({
      provider: state.provider,
      manifest: state.manifest,
      account: state.account,
    });

    // H2: NEVER overwrite state.chainId with a mismatched chain — fail-closed & drop old manifest!
    if (Number(live.chainId) !== manifestChainId) {
      invalidateLiveSession(`[CHAIN-MISMATCH] 偵測到錢包已切換至 Chain #${live.chainId}（與已載入 manifest #${manifestChainId} 不符），已中斷實鏈連線並卸載舊地址以防誤送錯鏈！`);
      throw new Error(`CHAIN_MISMATCH_DISCONNECTED:manifest=${manifestChainId}:live=${live.chainId}`);
    }

    state.chainId = live.chainId;
    state.gameTime = live.gameTime;
    state.worldPaused = live.paused;
    state.poseidon2LiveVerified = Boolean(live.poseidon2Ok);
    state.fleetId = live.fleetId;
    state.dockedPlanetId = live.dockedPlanetId;
    state.hasPendingMove = live.hasPendingMove;
    state.pendingMove = live.pendingMove || null;
    state.portRepair = live.portRepair || null;
    state.isGM = Boolean(live.isGM);
    state.fleetBlockedByPortDispatch = Boolean(live.fleetBlockedByPortDispatch);
    state.chainHasDisabledShip = live.hasDisabledActiveShip;
    if (live.axisRates) state.axisRates = live.axisRates;
    // WO-B4: Strict overwrite — ZERO Demo resource/item/site/alliance leakage in LIVE_CHAIN!
    state.resources = { ...live.resources };
    state.t3Resources = {};
    state.items = {};
    state.sites = [];
    state.pinned = [];
    state.pendingEthWei = live.pendingEthWei ?? 0n;
    state.alliance = { name: "未加入聯盟", tag: "NONE", emblemId: 0, members: 0, proposals: [] };

    if (live.fleetId > 0 && live.fleetInfo) {
      state.freeDeparturesLeft = live.fleetInfo.freeDepartures;
      state.moveNonce = live.fleetInfo.moveNonce ?? 0;
      state.rawCoordHash = live.fleetInfo.coordHash;
      state.coordHash = `${live.fleetInfo.coordHash.slice(0, 10)}…${live.fleetInfo.coordHash.slice(-6)}`;
      state.delegateAddr = live.fleetInfo.radarDelegate;
      state.radarDelegateActive = !/^0x0{40}$/i.test(live.fleetInfo.radarDelegate);

      // WO-1 Dual-Slot Active/Pending Secret Restore & Auto-Promotion
      const hasher = modAddr("POSEIDON2_HASHER");
      const expectedHash = live.fleetInfo.coordHash.toLowerCase();
      let restoredOk = false;
      const hasEnc = hasEncryptedFleetSecret({ chainId: live.chainId, account: state.account, fleetId: live.fleetId });
      const hasPendEnc = hasPendingFleetSecret({ chainId: live.chainId, account: state.account, fleetId: live.fleetId });

      // 1) Try Active encrypted slot
      if (hasEnc && state.vaultPassphrase && hasher) {
        const savedSecret = await loadFleetSecretEncrypted({
          chainId: live.chainId,
          account: state.account,
          fleetId: live.fleetId,
          passphrase: state.vaultPassphrase,
        }).catch(() => null);
        if (savedSecret) {
          const checkHash = await hashCoordOnChain({ provider: state.provider, poseidon2Hasher: hasher, coord: savedSecret.coord, salt: savedSecret.salt }).catch(() => null);
          if (checkHash && checkHash.toLowerCase() === expectedHash) {
            state.coord = [...savedSecret.coord];
            state.salt = savedSecret.salt;
            usedSalts.add(savedSecret.salt);
            state.coordSynced = true;
            state.secretVerified = true;
            restoredOk = true;
          }
        }
      }

      // 2) Try Pending encrypted slot (auto-promote when completeMove / selfFinalize updated on-chain coordHash!)
      if (!restoredOk && hasPendEnc && state.vaultPassphrase && hasher) {
        const pendSecret = await loadPendingFleetSecretEncrypted({
          chainId: live.chainId,
          account: state.account,
          fleetId: live.fleetId,
          passphrase: state.vaultPassphrase,
        }).catch(() => null);
        if (pendSecret) {
          const pHash = await hashCoordOnChain({ provider: state.provider, poseidon2Hasher: hasher, coord: pendSecret.coord, salt: pendSecret.salt }).catch(() => null);
          if (pHash && pHash.toLowerCase() === expectedHash) {
            await promotePendingFleetSecret({
              chainId: live.chainId,
              account: state.account,
              fleetId: live.fleetId,
              passphrase: state.vaultPassphrase,
            }).catch(() => {});
            state.coord = [...pendSecret.coord];
            state.salt = pendSecret.salt;
            usedSalts.add(pendSecret.salt);
            state.pendingMoveDest = null;
            state.coordSynced = true;
            state.secretVerified = true;
            restoredOk = true;
            logTx(`[VAULT-PROMOTED] 航行結算已確認，已自動晉升新座標 (${pendSecret.coord.join(",")}) 為主密鑰。`);
          }
        }
      }

      // 3) If still in transit, hydrate pendingMoveDest from pending secret so map & nav show true destination
      if (live.pendingMove?.active && hasPendEnc && state.vaultPassphrase) {
        const pendSecret = await loadPendingFleetSecretEncrypted({
          chainId: live.chainId,
          account: state.account,
          fleetId: live.fleetId,
          passphrase: state.vaultPassphrase,
        }).catch(() => null);
        if (pendSecret && pendSecret.coordHash === live.pendingMove.newCoordHash.toLowerCase()) {
          state.pendingMoveDest = [...pendSecret.coord];
        }
      } else if (!live.pendingMove?.active) {
        state.pendingMoveDest = null;
      }

      // 4) Fallback to in-memory coord/salt check
      if (!restoredOk && hasher) {
        const memHash = await hashCoordOnChain({ provider: state.provider, poseidon2Hasher: hasher, coord: state.coord, salt: state.salt }).catch(() => null);
        if (memHash && memHash.toLowerCase() === expectedHash) {
          if (state.vaultPassphrase) {
            await saveFleetSecretEncrypted({
              chainId: live.chainId,
              account: state.account,
              fleetId: live.fleetId,
              coord: state.coord,
              salt: state.salt,
              coordHash: expectedHash,
              passphrase: state.vaultPassphrase,
            }).catch(() => {});
          }
          state.coordSynced = true;
          state.secretVerified = true;
          restoredOk = true;
        }
      }
      if (!restoredOk) {
        state.secretVerified = false;
        const sid = BigInt(live.fleetInfo.sectorId ?? 0n);
        if (sid > 0n && coordToSector(state.coord) !== sid) {
          const sx = Number((sid >> 32n) & 0xffffn);
          const sy = Number((sid >> 16n) & 0xffffn);
          const sz = Number(sid & 0xffffn);
          state.coord = [sx * 8 + 4, sy * 8 + 4, sz * 8 + 4];
        }
        state.coordSynced = false;
        if (hasEnc && !state.vaultPassphrase) {
          logTx("[VAULT-LOCKED] 偵測到 AES-256-GCM 加密艦隊密鑰，請至 [6] 系統 → 金鑰委託 輸入密碼解鎖。");
        } else {
          logTx("[SECRET-MISSING] 本地找不到與鏈上 coordHash 相符的座標/Salt 密鑰，請至 [6] 系統 → 金鑰委託 匯入加密備份檔。");
        }
      }
    } else {
      // Unspawned live wallet: clean zero state
      state.flagshipId = 0;
      state.freeDeparturesLeft = 0;
      state.moveNonce = 0;
      state.rawCoordHash = null;
      state.coordHash = "尚未啟航（請先部署先驅艦）";
      state.coordSynced = false;
      state.secretVerified = false;
      state.delegateAddr = "0x0000000000000000000000000000000000000000";
      state.radarDelegateActive = false;
    }

    // Overwrite DEMO fixtures with real on-chain arrays (never keep stale demo ships/planets/enemyRoster!)
    state.ships = live.ships;
    if (state.ships.length && !state.ships.some((s) => s.shipId === state.flagshipId)) {
      state.flagshipId = state.ships[0].shipId;
    }
    drafts.combatDraft.orderShipIds = state.ships.slice(0, 4).map((s) => s.shipId);
    state.orders = live.orders;
    state.secondaryListings = live.secondaryListings;

    // WO-4: Always keep public Silentport Hub (主星區 4096·4096·4096) in LIVE mode, plus any docked planet
    const livePlanets = [{
      id: 0,
      type: "SILENTPORT",
      isHub: true,
      name: "寂靜港 Silentport (公有主星區 4096·4096·4096)",
      coord: [32772, 32772, 32772],
      owner: "公有安全星區",
      miningTaxBps: 0,
      refineTaxBps: 0,
      buildings: { portRepair: true },
      sprite: "planet_silentport",
    }];
    if (live.dockedPlanetId !== null) {
      livePlanets.push({
        id: live.dockedPlanetId,
        name: `星球 #${live.dockedPlanetId} (LIVE)`,
        coord: [...state.coord],
        owner: "on-chain",
        miningTaxBps: 0,
        refineTaxBps: 0,
        buildings: {},
        sprite: "planet_barren",
      });
    }
    state.planets = livePlanets;
    state.enemyRoster = [];
    state.sovereignPlanetId = null;
    state.movingEtaGt = live.pendingMove?.active ? live.pendingMove.arrivalGameTime : 0;
    state.p2pLocked = false;
    state.derelict = false;

    state.radarCooldownUntilGt = live.lastScanAt ? live.lastScanAt + 300 : 0;
    drafts.combatDraft.activeChallengeId = live.activeChallengeId;
    if (live.activeChallengeId > 0) {
      state.incomingChallenge = {
        challengeId: live.activeChallengeId,
        attackerShips: 1,
        escapeWindowSec: computeEscapeWindowSec(1),
        remainingSec: computeEscapeWindowSec(1),
        stage: "ESCAPE",
      };
    } else {
      state.incomingChallenge = null;
    }

    state.scannedTargets = (live.lastScan?.targets || []).map((fid) => ({
      fleetId: fid,
      owner: "on-chain",
      sector: fmtSector(live.lastScan.scanCenter),
      tier: "LIVE",
      shipCount: "?",
      estCargo: "鏈上目標（FUEL 0% 掠奪）",
    }));

    if (!live.poseidon2Ok) {
      logTx("[GATE-BLOCK] POSEIDON2_HASHER Noir H1 鏈上校驗失敗！已硬性阻斷航行、指定挑戰與深空掛單。");
    }
  } catch (err) {
    // H5: NEVER retain stale poseidon2LiveVerified = true across a failed refresh!
    state.poseidon2LiveVerified = false;
    throw err;
  }
}

async function connectProvider(provider, label) {
  detachProviderListeners();
  state.poseidon2LiveVerified = false;
  state.readOnly = false;
  try {
    const chainHex = await provider.request({ method: "eth_chainId", params: [] });
    const chainId = Number(BigInt(chainHex));
    const manifest = await loadDeploymentManifest(chainId);
    let accounts = await provider.request({ method: "eth_accounts" }).catch(() => []);
    let acct = accounts?.[0] || null;
    if (!acct && !provider.isDirectRpc) {
      // EIP-1193 fallback (required for Phantom and locked injected wallets)
      accounts = await provider.request({ method: "eth_requestAccounts" }).catch(() => []);
      acct = accounts?.[0] || null;
    }
    const readOnlyMode = !acct && Boolean(provider.isDirectRpc);
    if (!acct && !readOnlyMode) {
      throw new Error("NO_SIGNER_ACCOUNT_AVAILABLE");
    }

    state.provider = provider;
    state.manifest = manifest;
    state.account = acct || "0x0000000000000000000000000000000000000000";
    state.chainId = chainId;
    state.readOnly = readOnlyMode;
    state.connectionMode = readOnlyMode ? "LIVE_READONLY" : "LIVE_CHAIN";

    // H2: Bind EIP-1193 chainChanged & accountsChanged listeners to immediately unload stale manifest on switch
    if (typeof provider.on === "function") {
      const onChainChanged = (newHex) => {
        const nextCid = Number(BigInt(newHex));
        if (nextCid !== Number(state.manifest?.chainId)) {
          invalidateLiveSession(`[CHAIN-CHANGED] 錢包已切換至 Chain #${nextCid}，已立即卸載舊鏈 manifest 並中斷實鏈連線，請重新連線確認新鏈合約。`);
        }
      };
      const onAccountsChanged = (nextAccts) => {
        state.poseidon2LiveVerified = false;
        const next = nextAccts?.[0];
        if (!next) {
          invalidateLiveSession("[ACCOUNT-DISCONNECTED] 錢包帳號已斷線，已中斷實鏈連線。");
          return;
        }
        state.account = next;
        logTx(`[ACCOUNT-CHANGED] 切換帳號至 ${next.slice(0, 8)}…，重新同步鏈上狀態…`);
        refreshLiveChainState().then(() => renderAll()).catch((e) => {
          logTx(`[SYNC-WARN] 切換帳號同步失敗：${e.message}`);
          renderAll();
        });
      };
      const onDisconnect = () => {
        invalidateLiveSession("[WALLET-DISCONNECTED] 錢包連線已中斷，已自動退回離線模式並清除實鏈狀態。");
      };
      provider.on("chainChanged", onChainChanged);
      provider.on("accountsChanged", onAccountsChanged);
      provider.on("disconnect", onDisconnect);
      activeProviderCleanup = () => {
        if (typeof provider.removeListener === "function") {
          provider.removeListener("chainChanged", onChainChanged);
          provider.removeListener("accountsChanged", onAccountsChanged);
          provider.removeListener("disconnect", onDisconnect);
        }
      };
    }

    await refreshLiveChainState();
    if (readOnlyMode) {
      logTx(`已連線 ${label}（RPC 唯讀模式）· Chain #${state.chainId} · 僅檢視鏈上狀態（送出交易請連線錢包）· Poseidon2=${state.poseidon2LiveVerified ? "OK" : "BLOCKED"}`);
    } else {
      logTx(`已連線 ${label} · Chain #${state.chainId} · 帳號 ${acct.slice(0, 8)}… · Fleet #${state.fleetId} · 實鏈艦隻 ${state.ships.length} 艘 · Poseidon2=${state.poseidon2LiveVerified ? "OK" : "BLOCKED"}`);
    }
    renderAll();
  } catch (err) {
    detachProviderListeners();
    state.connectionMode = "OFFLINE_DEMO";
    state.readOnly = false;
    state.provider = null;
    state.manifest = null;
    state.poseidon2LiveVerified = false;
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
  if (isLive() && state.chainHasDisabledShip) return true;
  return state.ships.some((s) => isDisabledShip(s.durability, s.maxDurability));
}
function fmtEtaSec(sec) {
  const s = Math.max(0, Math.floor(sec));
  const m = Math.floor(s / 60);
  const r = s % 60;
  return m > 0 ? `${m}m ${String(r).padStart(2, "0")}s` : `${r}s`;
}
function computeMoveFuelQuote(from, to) {
  const dx = Math.abs(to[0] - from[0]);
  const dy = Math.abs(to[1] - from[1]);
  const dz = Math.abs(to[2] - from[2]);
  const dist = dx + dy + dz;
  const fromSector = coordToSector(from);
  const toSector = coordToSector(to);
  const leavingMainSector = fromSector === MAIN_SECTOR_ID && toSector !== MAIN_SECTOR_ID;
  const intraMainSector = fromSector === MAIN_SECTOR_ID && toSector === MAIN_SECTOR_ID;
  if (dist === 0) return { dist: 0, free: true, fuel: 0, leavingMainSector: false, intraMainSector };
  // v2.5.0 rule: 10 free warps, <= 64 cells per trip, works BOTH inside and outside Silentport
  if (state.freeDeparturesLeft > 0 && dist <= 64) {
    return { dist, free: true, fuel: 0, leavingMainSector, intraMainSector };
  }
  const weighted = dx * state.axisRates.x + dy * state.axisRates.y + dz * state.axisRates.z;
  return { dist, free: false, fuel: Math.ceil(weighted * 5), leavingMainSector, intraMainSector };
}
function resolveFleetState() {
  if (state.worldPaused) return { text: "PAUSED (FROZEN)", cls: "amber", led: "warn" };
  if (state.derelict) return { text: "遺棄 DERELICT", cls: "crimson", led: "danger" };
  if (state.p2pLocked) return { text: "P2P 鎖定", cls: "crimson", led: "danger" };
  if (state.incomingChallenge?.stage === "LOCKED") return { text: "交戰鎖定", cls: "crimson", led: "danger" };
  if (state.pendingMove?.active || state.hasPendingMove || (state.movingEtaGt && state.movingEtaGt > state.gameTime)) {
    const arr = state.pendingMove?.arrivalGameTime || state.movingEtaGt || 0;
    const rem = arr > state.gameTime ? arr - state.gameTime : 0;
    const txt = rem > 0 ? `空間躍遷中 · ${fmtEtaSec(rem)}` : (state.pendingMove?.moveCompleted ? "待探索結算" : "已抵達 · 可離開躍遷");
    return { text: txt, cls: "amber", led: "warn" };
  }
  if (state.fleetBlockedByPortDispatch) return { text: "主艦派遣中", cls: "amber", led: "warn" };
  if (hasAnyDisabledShip()) return { text: "艦體受損鎖定", cls: "crimson", led: "danger" };
  if (state.dockedPlanetId !== null) {
    const p = state.planets.find((x) => x.id === state.dockedPlanetId);
    return { text: `停泊 · ${p ? p.name.split(" ")[0] : "#" + state.dockedPlanetId}`, cls: "emerald", led: "on" };
  }
  return { text: "深空活躍", cls: "cyan", led: "cyan" };
}
function markCoordExposed(reason) {
  state.coordExposed = true;
  state.exposureReason = reason;
}
function ensureVaultPassphrase(promptText = "請輸入艦隊座標保險箱密碼（至少 4 字元，用於加密保護你的深空座標）：") {
  if (state.vaultPassphrase && state.vaultPassphrase.length >= 4) return state.vaultPassphrase;
  const entered = (typeof window !== "undefined" && typeof window.prompt === "function")
    ? (window.prompt(promptText, "") || "")
    : "";
  if (entered.length < 4) {
    throw new Error("VAULT_PASSPHRASE_REQUIRED: 至少需輸入 4 字元保險箱密碼以保護艦隊座標");
  }
  state.vaultPassphrase = entered;
  return entered;
}

async function rotateSaltAfterMove(newCoord, preGeneratedSalt = null, verifiedCoordHash = null) {
  const nextSalt = preGeneratedSalt || generateBrowserFreshSalt(usedSalts);
  usedSalts.add(nextSalt);
  state.coord = [...newCoord];
  state.salt = nextSalt;
  state.coordExposed = false;
  state.exposureReason = "";
  state.rawCoordHash = verifiedCoordHash || state.rawCoordHash;
  state.coordHash = verifiedCoordHash
    ? `${verifiedCoordHash.slice(0, 10)}…${verifiedCoordHash.slice(-6)}`
    : "0x" + nextSalt.slice(2, 10) + "…" + nextSalt.slice(-6);
  if (isLive() && state.fleetId > 0) {
    try {
      const pass = ensureVaultPassphrase("請輸入金庫密碼以 AES-256-GCM 加密保存新座標與 Salt：");
      await saveFleetSecretEncrypted({
        chainId: state.chainId,
        account: state.account,
        fleetId: state.fleetId,
        coord: newCoord,
        salt: nextSalt,
        coordHash: verifiedCoordHash || "",
        passphrase: pass,
      });
      state.secretVerified = true;
      state.coordSynced = true;
    } catch (encErr) {
      state.secretVerified = false;
      logTx(`[VAULT-WARN] 新座標加密存檔失敗（${encErr.message}），請立即至 [6] 系統 → 金鑰委託 解鎖並備份！`);
    }
  }
  const docked = state.planets.find((p) => p.coord[0] === newCoord[0] && p.coord[1] === newCoord[1] && p.coord[2] === newCoord[2]);
  state.dockedPlanetId = docked ? docked.id : null;
}

// ─── TOP HUD & EMERGENCY STRIP RENDER ────────────────────────────────────────
function renderTopHud() {
  $("hudFuelIcon").src = getResourceSprite(0);
  $("hudSectorCode").textContent = `SEC ${fmtSector(state.coord)}`;
  $("hudRadarMult").textContent = `×${state.radarEscalation}`;
  $("hudSectorEnv").textContent = state.sectorEnv;

  const fs = resolveFleetState();
  $("fleetStateChip").className = `hud-chip ${fs.cls}`;
  $("fleetStateLed").className = `led-dot ${fs.led}`;
  $("fleetStateText").textContent = fs.text;

  $("hudFuelVal").textContent = Number(state.resources[0] || 0).toLocaleString("en-US");
  $("rateX").textContent = state.axisRates.x.toFixed(2);
  $("rateY").textContent = state.axisRates.y.toFixed(2);
  $("rateZ").textContent = state.axisRates.z.toFixed(2);

  $("hudGameTime").textContent = state.gameTime.toLocaleString("en-US");
  $("wcLed").className = `led-dot ${isLive() ? "on" : "warn"}`;
  $("delegateLed").className = `led-dot ${state.radarDelegateActive ? "on" : ""}`;

  const modeChip = $("modeLedChip");
  const modeLed = $("modeLed");
  const modeText = $("modeText");
  if (isLive()) {
    modeChip.className = `hud-chip clickable ${state.poseidon2LiveVerified ? "emerald" : "crimson"}`;
    modeLed.className = `led-dot ${state.poseidon2LiveVerified ? "on" : "danger"}`;
    modeText.textContent = state.poseidon2LiveVerified ? (state.isGM ? "星網連線 · GM" : "星網連線") : "星網校驗異常";
  } else {
    modeChip.className = "hud-chip clickable amber";
    modeLed.className = "led-dot warn";
    modeText.textContent = "模擬演練";
  }

  const em = $("emergencyStrip");
  if (state.incomingChallenge) {
    em.classList.add("active");
    const c = state.incomingChallenge;
    if (c.stage === "ESCAPE") {
      em.classList.remove("locked");
      $("emStageTag").textContent = `逃逸窗口開啟 · ${c.remainingSec}s`;
      $("emDetail").textContent = `挑戰 #${c.challengeId} · 攻方 ${c.attackerShips} 艘 · 歸零前停泊或離區可脫離`;
      $("btnEmEvade").style.display = "inline-flex";
    } else {
      em.classList.add("locked");
      $("emStageTag").textContent = `空間鎖定 SPATIAL LOCKED · ${c.remainingSec}s`;
      $("emDetail").textContent = `挑戰 #${c.challengeId} · 已鎖定移動，請立即進入戰局提交排陣`;
      $("btnEmEvade").style.display = "none";
    }
    $("emFormula").textContent = `60 + (${c.attackerShips}-1)×20 = ${c.escapeWindowSec}s`;
  } else {
    em.classList.remove("active", "locked");
  }

  const exp = $("exposureStrip");
  if (state.coordExposed) {
    exp.classList.add("active");
    $("exposureText").textContent = `[座標已公開 · ${state.exposureReason}] 執行下一次空間躍遷後將自動恢復隱匿。`;
  } else {
    exp.classList.remove("active");
  }

  $("mapZLockVal").textContent = state.coord[2];
  $("mapFleetCoord").textContent = `(${state.coord.join(", ")})`;
  $("btnLodTactical").classList.toggle("active", state.mapLod === "tactical");
  $("btnLodOverview").classList.toggle("active", state.mapLod === "overview");
}

// ─── LEFT CATEGORIZED PINNED DOCK ────────────────────────────────────────────
function renderPinnedDock() {
  const dock = $("pinnedDock");
  if (!state.pinned.length) { dock.innerHTML = ""; return; }
  const order = ["星球", "艦隊", "異常天象"];
  const groups = {};
  for (const item of state.pinned) (groups[item.category] ||= []).push(item);
  dock.innerHTML = order
    .filter((cat) => groups[cat]?.length)
    .map((cat) => {
      const rows = groups[cat]
        .map(
          (it) => `
          <div class="pin-item" data-pin-key="${it.key}">
            <img src="${it.icon()}" alt="" />
            <div class="pin-meta">
              <div class="pin-name">${it.name}</div>
              <div class="pin-coord">(${it.coord.join(",")}) · ΔZ ${it.coord[2] - state.coord[2]}</div>
            </div>
            <button class="pin-unpin" data-unpin="${it.key}" title="取消釘選">×</button>
          </div>`
        )
        .join("");
      return `<div class="pin-group"><div class="pin-group-title"><span>${cat}</span><span>${groups[cat].length}</span></div>${rows}</div>`;
    })
    .join("");

  dock.querySelectorAll(".pin-unpin").forEach((btn) => {
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      const k = btn.getAttribute("data-unpin");
      state.pinned = state.pinned.filter((x) => x.key !== k);
      renderPinnedDock();
    });
  });
  dock.querySelectorAll(".pin-item").forEach((row) => {
    row.addEventListener("click", () => {
      const k = row.getAttribute("data-pin-key");
      const it = state.pinned.find((x) => x.key === k);
      if (!it) return;
      drafts.navDraft.tx = it.coord[0]; drafts.navDraft.ty = it.coord[1]; drafts.navDraft.tz = it.coord[2];
      if (it.action) it.action();
      renderAll();
    });
  });
}

// ─── 2.5D FLAGSHIP-LOCKED Z-SLICE STAR MAP ───────────────────────────────────
let mapSweep = 0;
let mapEntitiesScreen = [];

function getAllMapEntities() {
  const list = [];
  for (const p of state.planets) {
    list.push({ key: `planet:${p.id}`, entityType: "planet", category: "星球", name: p.name, coord: p.coord, owner: p.owner, iconUrl: getPlanetSprite(p), data: p });
  }
  for (const s of state.sites) {
    list.push({ key: `site:${s.id}`, entityType: "site", category: s.category, name: s.name, coord: s.coord, owner: s.note, iconUrl: getSiteSprite(s.kind), data: s });
  }
  return list;
}

function initStarMap() {
  const canvas = $("starMapCanvas");
  const ctx = canvas.getContext("2d");

  function resize() {
    const rect = canvas.parentElement.getBoundingClientRect();
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.max(320, Math.floor(rect.width * dpr));
    canvas.height = Math.max(240, Math.floor(rect.height * dpr));
  }
  window.addEventListener("resize", resize);
  resize();

  function project(coord) {
    const w = canvas.width;
    const h = canvas.height;
    const cx = w * (state.activeL2 ? 0.42 : 0.5);
    const cy = h * 0.52;
    const zoom = state.mapLod === "overview" ? 0.58 : 1.0;
    const scale = (Math.min(w, h) / 34) * zoom;
    const dx = coord[0] - state.coord[0];
    const dy = coord[1] - state.coord[1];
    const dz = coord[2] - state.coord[2];
    const baseX = cx + dx * scale - dy * scale * 0.24;
    const baseY = cy + dy * scale * 0.72;
    const sy = baseY - dz * scale * 0.55;
    return { sx: baseX, sy, baseX, baseY, dz };
  }

  canvas.addEventListener("mousemove", (e) => {
    const rect = canvas.getBoundingClientRect();
    const dpr = canvas.width / rect.width;
    const mx = (e.clientX - rect.left) * dpr;
    const my = (e.clientY - rect.top) * dpr;
    const tip = $("mapHoverTip");
    let hit = null;
    for (const item of mapEntitiesScreen) {
      if (Math.hypot(item.sx - mx, item.sy - my) < 22 * dpr) { hit = item; break; }
    }
    state.hoveredEntity = hit;
    if (hit) {
      tip.innerHTML = `<div><b>${hit.entity.name}</b></div><div class="tip-sub">(${hit.entity.coord.join(",")}) · ΔZ ${hit.dz >= 0 ? "+" : ""}${hit.dz} · ${hit.entity.owner}</div>`;
      tip.classList.add("show");
      tip.style.left = `${Math.min(window.innerWidth - 250, e.clientX + 14)}px`;
      tip.style.top = `${Math.min(window.innerHeight - 60, e.clientY + 14)}px`;
    } else {
      tip.classList.remove("show");
    }
  });
  canvas.addEventListener("mouseleave", () => $("mapHoverTip").classList.remove("show"));

  canvas.addEventListener("click", (e) => {
    closeAllMenus();
    const rect = canvas.getBoundingClientRect();
    const dpr = canvas.width / rect.width;
    const mx = (e.clientX - rect.left) * dpr;
    const my = (e.clientY - rect.top) * dpr;
    for (const item of mapEntitiesScreen) {
      if (Math.hypot(item.sx - mx, item.sy - my) < 24 * dpr) {
        state.selectedEntity = item.entity;
        showMapCallout(item.entity, e.clientX - rect.left, e.clientY - rect.top);
        return;
      }
    }
    hideMapCallout();
    const w = canvas.width;
    const h = canvas.height;
    const cx = w * (state.activeL2 ? 0.42 : 0.5);
    const cy = h * 0.52;
    const zoom = state.mapLod === "overview" ? 0.58 : 1.0;
    const scale = (Math.min(w, h) / 34) * zoom;
    const dy = Math.round((my - cy) / (scale * 0.72));
    const dx = Math.round((mx - cx + dy * scale * 0.24) / scale);
    drafts.navDraft.tx = Math.max(0, Math.min(65535, state.coord[0] + dx));
    drafts.navDraft.ty = Math.max(0, Math.min(65535, state.coord[1] + dy));
    drafts.navDraft.tz = state.coord[2];
    if (state.activeL2 === "fleet_nav") renderWorkCard();
  });

  const warpStars = Array.from({ length: 72 }, (_, idx) => {
    const tier = idx % 3; // 0=slow, 1=mid, 2=fast
    const seed = (idx * 9301 + 49297) % 233280;
    const seed2 = (idx * 4201 + 19391) % 233280;
    return {
      nx: seed / 233280,
      ny: seed2 / 233280,
      tier,
      speed: tier === 0 ? 0.35 : tier === 1 ? 0.95 : 1.85,
      size: tier === 0 ? 1.0 : tier === 1 ? 1.5 : 2.1,
    };
  });

  function draw(ts) {
    const now = typeof ts === "number" ? ts : performance.now();
    const w = canvas.width;
    const h = canvas.height;
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    ctx.clearRect(0, 0, w, h);

    // #14: Directional warp starfield with speed tiers (drifts opposite to warp heading during transit)
    const inWarp = Boolean(state.pendingMove?.active);
    const warpDest = (inWarp && state.pendingMoveDest) ? state.pendingMoveDest : [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
    let dirX = 0;
    let dirY = 0;
    if (inWarp && !state.prefs.reducedMotion) {
      const fP = project(state.coord);
      const dP = project(warpDest);
      const vx = dP.sx - fP.sx;
      const vy = dP.sy - fP.sy;
      const mag = Math.hypot(vx, vy) || 1;
      dirX = -vx / mag;
      dirY = -vy / mag;
    }
    const warpDist = inWarp ? Math.max(1, manhattan(state.coord, warpDest)) : 0;
    const speedTierMult = warpDist >= 48 ? 2.4 : warpDist >= 20 ? 1.6 : 1.0;

    ctx.save();
    for (const st of warpStars) {
      let sx = st.nx * w;
      let sy = st.ny * h;
      if (inWarp && !state.prefs.reducedMotion) {
        const travel = (now * 0.14 * st.speed * speedTierMult * dpr);
        sx = ((sx + dirX * travel) % w + w) % w;
        sy = ((sy + dirY * travel) % h + h) % h;
        const streakLen = (10 + st.speed * 14 * speedTierMult) * dpr;
        ctx.strokeStyle = st.tier === 2 ? "rgba(56, 189, 248, 0.72)" : st.tier === 1 ? "rgba(186, 230, 253, 0.48)" : "rgba(148, 163, 184, 0.30)";
        ctx.lineWidth = st.size * dpr * 0.75;
        ctx.beginPath();
        ctx.moveTo(sx, sy);
        ctx.lineTo(sx - dirX * streakLen, sy - dirY * streakLen);
        ctx.stroke();
      } else {
        ctx.fillStyle = st.tier === 2 ? "rgba(186, 230, 253, 0.45)" : "rgba(148, 163, 184, 0.28)";
        ctx.fillRect(sx, sy, st.size * dpr, st.size * dpr);
      }
    }
    ctx.restore();

    ctx.strokeStyle = "rgba(36, 52, 77, 0.36)";
    ctx.lineWidth = 1;
    const step = Math.max(36, Math.floor(Math.min(w, h) / 10));
    const gridOffX = (inWarp && !state.prefs.reducedMotion) ? ((now * 0.04 * speedTierMult * dirX * dpr) % step) : 0;
    const gridOffY = (inWarp && !state.prefs.reducedMotion) ? ((now * 0.04 * speedTierMult * dirY * dpr) % step) : 0;
    for (let x = step + gridOffX; x < w + step; x += step) { ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, h); ctx.stroke(); }
    for (let y = step + gridOffY; y < h + step; y += step) { ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(w, y); ctx.stroke(); }

    const fleetPt = project(state.coord);
    const tgtCoord = [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
    const tgtPt = project(tgtCoord);

    mapSweep = (mapSweep + (state.prefs.reducedMotion ? 0 : 0.01)) % (Math.PI * 2);
    ctx.save();
    ctx.translate(fleetPt.sx, fleetPt.sy);
    for (const r of [68 * dpr, 136 * dpr, 204 * dpr]) {
      ctx.strokeStyle = state.incomingChallenge ? "rgba(248, 113, 113, 0.24)" : "rgba(56, 189, 248, 0.13)";
      ctx.beginPath(); ctx.arc(0, 0, r, 0, Math.PI * 2); ctx.stroke();
    }
    if (!state.prefs.reducedMotion) {
      ctx.beginPath(); ctx.moveTo(0, 0); ctx.arc(0, 0, 204 * dpr, mapSweep - 0.32, mapSweep); ctx.closePath();
      ctx.fillStyle = state.incomingChallenge ? "rgba(248, 113, 113, 0.08)" : "rgba(56, 189, 248, 0.06)";
      ctx.fill();
    }
    ctx.restore();

    const activeDest = (state.pendingMove?.active && state.pendingMoveDest) ? state.pendingMoveDest : tgtCoord;
    const activeDestPt = project(activeDest);
    ctx.save();
    ctx.setLineDash([6 * dpr, 5 * dpr]);
    if (state.pendingMove?.active) {
      ctx.lineDashOffset = -(now * 0.03 * dpr);
      ctx.strokeStyle = "#38BDF8";
      ctx.lineWidth = 2.0 * dpr;
    } else {
      ctx.strokeStyle = "#FBBF24";
      ctx.lineWidth = 1.6 * dpr;
    }
    const midPt = project([activeDest[0], state.coord[1], state.coord[2]]);
    const xyPt = project([activeDest[0], activeDest[1], state.coord[2]]);
    ctx.beginPath();
    ctx.moveTo(fleetPt.sx, fleetPt.sy); ctx.lineTo(midPt.sx, midPt.sy); ctx.lineTo(xyPt.sx, xyPt.sy); ctx.lineTo(activeDestPt.sx, activeDestPt.sy);
    ctx.stroke();
    if (state.pendingMove?.active) {
      const arr = state.pendingMove.arrivalGameTime || 0;
      const rem = Math.max(0, arr - state.gameTime);
      const totalEst = Math.max(10, manhattan(state.coord, activeDest) * 10);
      const prog = Math.min(1, Math.max(0.05, 1 - rem / totalEst));
      const px = fleetPt.sx + (activeDestPt.sx - fleetPt.sx) * prog;
      const py = fleetPt.sy + (activeDestPt.sy - fleetPt.sy) * prog;
      const pulse = 5 + Math.sin(now * 0.006) * 2.5;
      ctx.setLineDash([]);
      ctx.fillStyle = "#38BDF8";
      ctx.beginPath(); ctx.arc(px, py, 4.5 * dpr, 0, Math.PI * 2); ctx.fill();
      ctx.strokeStyle = "rgba(56, 189, 248, 0.7)";
      ctx.lineWidth = 1.4 * dpr;
      ctx.beginPath(); ctx.arc(px, py, pulse * dpr, 0, Math.PI * 2); ctx.stroke();
      ctx.fillStyle = "#FBBF24";
      ctx.font = `600 ${11 * dpr}px "JetBrains Mono", monospace`;
      const tierLbl = speedTierMult >= 2.4 ? "超距躍遷" : speedTierMult >= 1.6 ? "高速躍遷" : "巡航躍遷";
      ctx.fillText(rem > 0 ? `${tierLbl} · 剩餘 ${fmtEtaSec(rem)}` : "已抵達 · 可離開躍遷", px + 10 * dpr, py - 6 * dpr);
    }
    ctx.restore();

    ctx.strokeStyle = "#FBBF24";
    ctx.lineWidth = 1.5 * dpr;
    const rBox = 9 * dpr;
    ctx.strokeRect(tgtPt.sx - rBox, tgtPt.sy - rBox, rBox * 2, rBox * 2);

    mapEntitiesScreen = [];
    for (const entity of getAllMapEntities()) {
      const pt = project(entity.coord);
      const absDz = Math.abs(pt.dz);
      if (absDz > 2) continue;
      mapEntitiesScreen.push({ entity, sx: pt.sx, sy: pt.sy, dz: pt.dz });

      if (pt.dz !== 0) {
        ctx.save();
        ctx.strokeStyle = "rgba(155, 176, 204, 0.38)";
        ctx.setLineDash([3 * dpr, 3 * dpr]);
        ctx.beginPath(); ctx.moveTo(pt.sx, pt.sy); ctx.lineTo(pt.baseX, pt.baseY); ctx.stroke();
        ctx.fillStyle = "rgba(155, 176, 204, 0.55)";
        ctx.fillRect(pt.baseX - 2 * dpr, pt.baseY - 2 * dpr, 4 * dpr, 4 * dpr);
        ctx.restore();
      }
      if (absDz === 2) {
        ctx.save();
        ctx.strokeStyle = "rgba(155, 176, 204, 0.65)";
        ctx.lineWidth = 1.2 * dpr;
        const b = 12 * dpr;
        ctx.strokeRect(pt.sx - b, pt.sy - b, b * 2, b * 2);
        ctx.fillStyle = "rgba(155, 176, 204, 0.72)";
        ctx.font = `${10 * dpr}px "JetBrains Mono", monospace`;
        ctx.fillText(`ΔZ ${pt.dz > 0 ? "+2" : "-2"}`, pt.sx + b + 5 * dpr, pt.sy + 3 * dpr);
        ctx.restore();
        continue;
      }

      const alpha = absDz === 0 ? 1.0 : 0.42;
      ctx.save();
      ctx.globalAlpha = alpha;
      const img = getCachedImage(entity.iconUrl);
      const sz = (entity.entityType === "planet" ? (entity.data.type === "SILENTPORT" ? 42 : 34) : 30) * dpr * (state.mapLod === "overview" ? 0.78 : 1.0);
      if (img) ctx.drawImage(img, pt.sx - sz / 2, pt.sy - sz / 2, sz, sz);
      else { ctx.fillStyle = entity.entityType === "planet" ? "#38BDF8" : "#C084FC"; ctx.beginPath(); ctx.arc(pt.sx, pt.sy, 7 * dpr, 0, Math.PI * 2); ctx.fill(); }
      ctx.fillStyle = "#E6EEF8";
      ctx.font = `600 ${11 * dpr}px "Noto Sans TC", sans-serif`;
      ctx.fillText(entity.name, pt.sx + sz * 0.56, pt.sy + 3 * dpr);
      ctx.restore();
    }

    // #12: Always render flagship marker with crisp vector chevron fallback if sprite is missing/unloaded
    ctx.save();
    const accentColor = state.coordExposed ? "#F87171" : "#38BDF8";
    if (state.prefs.fleetRenderMode === "flagship" && state.ships.length > 0) {
      const flagship = state.ships.find((s) => s.shipId === state.flagshipId) || state.ships[0];
      const fImg = getCachedImage(getShipSprite(flagship.shipType, "base"));
      const fSz = 42 * dpr;
      const spriteReady = Boolean(fImg && fImg.complete && fImg.naturalWidth > 0);
      if (spriteReady) {
        ctx.drawImage(fImg, fleetPt.sx - fSz / 2, fleetPt.sy - fSz / 2, fSz, fSz);
      } else {
        // High-contrast vector flagship chevron fallback so ship icon never vanishes
        ctx.fillStyle = accentColor;
        ctx.beginPath();
        ctx.moveTo(fleetPt.sx, fleetPt.sy - 14 * dpr);
        ctx.lineTo(fleetPt.sx + 11 * dpr, fleetPt.sy + 11 * dpr);
        ctx.lineTo(fleetPt.sx, fleetPt.sy + 5 * dpr);
        ctx.lineTo(fleetPt.sx - 11 * dpr, fleetPt.sy + 11 * dpr);
        ctx.closePath();
        ctx.fill();
        ctx.strokeStyle = "#E6EEF8";
        ctx.lineWidth = 1.5 * dpr;
        ctx.stroke();
      }
      ctx.strokeStyle = accentColor;
      ctx.lineWidth = 1.4 * dpr;
      ctx.strokeRect(fleetPt.sx - fSz / 2 - 2 * dpr, fleetPt.sy - fSz / 2 - 2 * dpr, fSz + 4 * dpr, fSz + 4 * dpr);
      ctx.fillStyle = "#E6EEF8";
      ctx.font = `600 ${10 * dpr}px "Noto Sans TC", sans-serif`;
      ctx.fillText(`我方艦隊 #${state.fleetId || 1}`, fleetPt.sx + fSz * 0.56, fleetPt.sy - 6 * dpr);
    } else {
      ctx.fillStyle = accentColor;
      ctx.beginPath(); ctx.arc(fleetPt.sx, fleetPt.sy, 6 * dpr, 0, Math.PI * 2); ctx.fill();
      ctx.strokeStyle = "#E6EEF8";
      ctx.lineWidth = 1.4 * dpr;
      ctx.beginPath(); ctx.arc(fleetPt.sx, fleetPt.sy, 11 * dpr, 0, Math.PI * 2); ctx.stroke();
    }
    ctx.restore();

    if (state.selectedEntity && $("mapCallout").classList.contains("show")) {
      const sp = project(state.selectedEntity.coord);
      const co = $("mapCallout");
      const cx2 = parseFloat(co.style.left || "0") * dpr;
      const cy2 = (parseFloat(co.style.top || "0") + 16) * dpr;
      ctx.save();
      ctx.strokeStyle = "#38BDF8";
      ctx.lineWidth = 1.2 * dpr;
      ctx.beginPath(); ctx.moveTo(sp.sx, sp.sy); ctx.lineTo(cx2, cy2); ctx.stroke();
      ctx.restore();
    }

    requestAnimationFrame(draw);
  }
  requestAnimationFrame(draw);
}

function showMapCallout(entity, clickX, clickY) {
  const co = $("mapCallout");
  $("calloutIcon").src = entity.iconUrl;
  $("calloutName").textContent = entity.name;
  const dist = manhattan(state.coord, entity.coord);
  const dz = entity.coord[2] - state.coord[2];
  $("calloutBody").innerHTML = `
    <div class="callout-row"><span>分類</span><span class="mono">${entity.category}</span></div>
    <div class="callout-row"><span>座標</span><span class="mono">(${entity.coord.join(", ")})</span></div>
    <div class="callout-row"><span>距離 / ΔZ</span><span class="mono">${dist} 格 / ${dz >= 0 ? "+" : ""}${dz}</span></div>
    <div class="callout-row"><span>歸屬 / 狀態</span><span class="mono">${entity.owner}</span></div>
  `;
  const isPinned = state.pinned.some((p) => p.key === entity.key);
  $("btnCalloutPin").textContent = isPinned ? "取消釘選" : "釘選";
  const maxL = Math.max(16, $("mainViewport").clientWidth - 270);
  const maxT = Math.max(16, $("mainViewport").clientHeight - 190);
  co.style.left = `${Math.min(maxL, Math.max(246, clickX + 26))}px`;
  co.style.top = `${Math.min(maxT, Math.max(54, clickY - 24))}px`;
  co.classList.add("show");
}
function hideMapCallout() { $("mapCallout").classList.remove("show"); state.selectedEntity = null; }

// ─── MENU & WORK CARD CONTROLLER ─────────────────────────────────────────────
function closeAllMenus() {
  state.openMenuGroup = null;
  document.querySelectorAll(".menu-group").forEach((g) => g.classList.remove("open"));
  document.querySelectorAll(".l1-btn").forEach((b) => b.classList.remove("open"));
}
function toggleMenuGroup(groupName) {
  const wasOpen = state.openMenuGroup === groupName;
  closeAllMenus();
  if (!wasOpen) {
    state.openMenuGroup = groupName;
    const grp = document.querySelector(`.menu-group[data-group="${groupName}"]`);
    if (grp) { grp.classList.add("open"); grp.querySelector(".l1-btn")?.classList.add("open"); }
  }
}
function openL2(l2Key) {
  closeAllMenus();
  if (l2Key === "detect_battle") {
    state.activeL2 = null;
    $("workCard").classList.remove("open");
    openBattleOverlay();
    return;
  }
  state.battleOpen = false;
  $("battleOverlay").classList.remove("open");
  state.activeL2 = l2Key;
  renderWorkCard();
  updateMenuHighlights();
}
function closeWorkCard() { state.activeL2 = null; $("workCard").classList.remove("open"); updateMenuHighlights(); }
function updateMenuHighlights() {
  const activeGroup = state.activeL2 ? L2_META[state.activeL2]?.group : state.battleOpen ? "detect" : null;
  document.querySelectorAll(".l1-btn").forEach((btn) => btn.classList.toggle("has-active", btn.getAttribute("data-l1") === activeGroup));
  document.querySelectorAll(".l2-item").forEach((btn) => {
    const k = btn.getAttribute("data-l2");
    btn.classList.toggle("active", k === state.activeL2 || (state.battleOpen && k === "detect_battle"));
  });
}

function renderWorkCard() {
  const card = $("workCard");
  if (!state.activeL2) { card.classList.remove("open"); return; }
  const meta = L2_META[state.activeL2];
  card.classList.add("open");
  $("wcCat").textContent = meta.cat;
  $("wcTitle").textContent = meta.title;

  const stBar = $("wcSubtabs");
  if (meta.subtabs) {
    stBar.style.display = "flex";
    const curSub = state.subtab[state.activeL2] || meta.subtabs[0][0];
    stBar.innerHTML = meta.subtabs.map(([k, label]) => `<button class="wc-subtab ${curSub === k ? "active" : ""}" data-sub="${k}">${label}</button>`).join("");
    stBar.querySelectorAll(".wc-subtab").forEach((btn) => btn.addEventListener("click", () => { state.subtab[state.activeL2] = btn.getAttribute("data-sub"); renderWorkCard(); }));
  } else {
    stBar.style.display = "none"; stBar.innerHTML = "";
  }

  const body = $("wcBody");
  switch (state.activeL2) {
    case "fleet_roster": renderFleetRoster(body); break;
    case "fleet_repair": renderFleetRepair(body); break;
    case "fleet_nav": renderFleetNav(body); break;
    case "cargo_hold": renderCargoHold(body); break;
    case "cargo_market": renderCargoMarket(body); break;
    case "sector_planets": renderSectorPlanets(body); break;
    case "sector_ops": renderSectorOps(body); break;
    case "sector_sovereign": renderSectorSovereign(body); break;
    case "detect_radar": renderDetectRadar(body); break;
    case "alliance_emblem": renderAllianceEmblem(body); break;
    case "alliance_gov": renderAllianceGov(body); break;
    case "sys_prefs": renderSysPrefs(body); break;
    case "sys_keys": renderSysKeys(body); break;
    case "sys_diag": renderSysDiag(body); break;
  }
}

// ─── L3 PANEL RENDERERS ──────────────────────────────────────────────────────
function renderFleetRoster(body) {
  const rows = state.ships.map((s) => {
    const spec = SHIP_SPECS[s.shipType] || { name: `Type ${s.shipType}` };
    const disabled = isDisabledShip(s.durability, s.maxDurability);
    const hullPct = s.maxDurability ? Math.round((s.durability / s.maxDurability) * 100) : 0;
    const shdPct = s.maxShield ? Math.round((s.shield / s.maxShield) * 100) : 0;
    const isFlag = s.shipId === state.flagshipId;
    return `
      <div class="item-row">
        <img class="thumb" src="${getShipSprite(s.shipType, disabled ? "low_hp" : "base")}" alt="" />
        <div class="item-info">
          <div class="item-title">
            <span>#${s.shipId} ${spec.name}</span>
            ${isFlag ? '<span class="mono" style="font-size:10px;color:var(--accent-cyan);">[主艦]</span>' : ""}
            ${s.hasRepairModule ? '<span class="mono" style="font-size:10px;color:var(--accent-emerald);">[維修模組]</span>' : ""}
            ${disabled ? '<span class="mono" style="font-size:10px;color:var(--accent-crimson);">[≤20%癱瘓]</span>' : ""}
          </div>
          <div class="item-sub">船體 ${s.durability}/${s.maxDurability} (${hullPct}%) · 護盾 ${s.shield}/${s.maxShield} · 攻 ${s.attack}</div>
          <div class="bar-track"><div class="bar-fill ${disabled ? "danger" : hullPct < 50 ? "warn" : ""}" style="width:${hullPct}%"></div></div>
          <div class="bar-track"><div class="bar-fill shield" style="width:${shdPct}%"></div></div>
        </div>
        <button data-set-flagship="${s.shipId}" ${isFlag ? "disabled" : ""}>設為主艦</button>
      </div>`;
  }).join("") || '<div class="notice-box warn">此帳號目前尚未持有任何鏈上艦隻。</div>';

  const spawnPanel = state.fleetId === 0 ? `
    <div class="sec-box">
      <div class="sec-head"><span>新指揮官報到：部署先驅艦</span><span class="mono">寂靜港主星區</span></div>
      <div class="notice-box emerald">尚未部署艦隊。請選擇寂靜港內的起始座標（X/Y/Z 皆在 32768–32775），系統將以加密隱匿方式為你建立先驅艦。</div>
      <div class="coord-inputs">
        <div class="coord-field"><span>起始 X</span><input type="number" id="spawnX" min="32768" max="32775" value="32768" /></div>
        <div class="coord-field"><span>起始 Y</span><input type="number" id="spawnY" min="32768" max="32775" value="32768" /></div>
        <div class="coord-field"><span>起始 Z</span><input type="number" id="spawnZ" min="32768" max="32775" value="32768" /></div>
      </div>
      <button class="primary" id="btnMintPioneer" style="width:100%;" title="在寂靜港主星區建立你的第一艘先驅艦並啟航">部署先驅艦並啟航</button>
    </div>` : "";

  const newcomerGuide = state.fleetId > 0 && Number(state.resources[0] || 0) < 100
    ? `<div class="notice-box emerald" style="line-height:1.65;">
        <strong>新手啟航指南</strong><br/>
        1. <b>先派遣挖 FUEL</b>：出發前可先至 <b>[1] 艦隊 → 整修派遣</b>，將艦隻派遣進寂靜港挖取 FUEL（每小時 120 FUEL，召回時自動結算入帳；注意主艦派遣中艦隊暫無法躍遷）。<br/>
        2. <b>善用 10 次免費空間躍遷</b>：新艦隊享有 <b>${state.freeDeparturesLeft}/10 次免費躍遷</b>（單次 ≤64 格，寂靜港內外皆適用）。<br/>
        3. <b>首次躍遷建議離開寂靜港</b>：至 <b>[1] 艦隊 → 空間躍遷</b>，輸入任一軸 &lt;32768 或 &gt;32775 的深空座標探索未知星球（發現機率 35%）。
      </div>`
    : "";

  body.innerHTML = `
    ${spawnPanel}
    ${newcomerGuide}
    <div class="sec-box">
      <div class="sec-head"><span>現役艦隊編組（${state.ships.length} 艘）</span><span class="mono">FLEET #${state.fleetId}</span></div>
      <div class="item-list">${rows}</div>
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>擴充艦型藍圖（待船廠解鎖）</span><span class="mono">T2 / T3</span></div>
      <div class="res-grid">
        ${[[401, "401 航母"], [501, "501 匿蹤偵察"], [601, "601 無畏主力"], [701, "701 打撈工程"]].map(
          ([id, lbl]) => `<div class="res-tile"><img src="${getShipSprite(id, "base")}" alt="" /><div class="mono" style="font-size:11px;">${lbl}</div></div>`
        ).join("")}
      </div>
    </div>`;

  body.querySelectorAll("[data-set-flagship]").forEach((btn) => {
    btn.addEventListener("click", () => { state.flagshipId = Number(btn.getAttribute("data-set-flagship")); renderAll(); });
  });

  $("btnMintPioneer")?.addEventListener("click", () => {
    const spawnCoord = assertValidCoord([
      Number($("spawnX")?.value ?? 32768),
      Number($("spawnY")?.value ?? 32768),
      Number($("spawnZ")?.value ?? 32768),
    ], "spawnCoord");
    if (isLive()) {
      try {
        ensureVaultPassphrase("鑄造先驅艦前請先設定金庫密碼（AES-256-GCM，至少 4 字元），未設定將阻斷鑄造以防座標密鑰遺失：");
      } catch (e) {
        logTx(`[VAULT-BLOCK] ${e.message}`);
        renderAll();
        return;
      }
    }
    runGuardedAction("FleetRegistry.mintPioneer", {
      proveFn: async () => {
        const spawnSalt = generateBrowserFreshSalt(usedSalts);
        const hasher = modAddr("POSEIDON2_HASHER");
        const coordHash = await hashCoordOnChain({ provider: state.provider, poseidon2Hasher: hasher, coord: spawnCoord, salt: spawnSalt });
        const inputs = buildSpawnCircuitInputs({
          coord: spawnCoord,
          salt: spawnSalt,
          coordHash,
          player: state.account,
          chainId: state.chainId,
        });
        logTx("[ZK-WASM] 正在 Web Worker 產生 spawn Groth16 (256B) 證明…");
        const proofOut = await proveCircuitWasm({ circuitName: "spawn", inputs, timeoutMs: 120_000 });
        return { proofHex: proofOut.proofHex, spawnSalt, coordHash };
      },
      liveFn: async (proofCtx) => {
        const fleetReg = modAddr("FLEET_REGISTRY");
        const res = await sendMintPioneer({
          provider: state.provider,
          from: state.account,
          fleetRegistry: fleetReg,
          poseidon2Hasher: modAddr("POSEIDON2_HASHER"),
          proof: proofCtx.proofHex,
          coord: spawnCoord,
          salt: proofCtx.spawnSalt,
          coordHash: proofCtx.coordHash,
        });
        // Persist (coord, salt) durably immediately after on-chain confirmation!
        const fidRaw = await ethCall(state.provider, fleetReg, encodeOwnerFleetId(state.account)).catch(() => "0x0");
        const newFleetId = Number(decodeWordUint(fidRaw, 0));
        if (newFleetId > 0) {
          state.fleetId = newFleetId;
          state.coord = [...spawnCoord];
          state.salt = proofCtx.spawnSalt;
          state.rawCoordHash = proofCtx.coordHash;
          state.coordSynced = true;
          try {
            const pass = ensureVaultPassphrase("先驅艦已出生！請設定金庫密碼以 AES-256-GCM 加密保存座標與 Salt：");
            await saveFleetSecretEncrypted({
              chainId: state.chainId,
              account: state.account,
              fleetId: newFleetId,
              coord: spawnCoord,
              salt: proofCtx.spawnSalt,
              coordHash: proofCtx.coordHash,
              passphrase: pass,
            });
            state.secretVerified = true;
          } catch (encErr) {
            state.secretVerified = false;
            logTx(`[VAULT-WARN] 加密保存失敗（${encErr.message}），請立即至 [6] 系統 → 金鑰委託 設定密碼並匯出備份！`);
          }
        }
        return res;
      },
      demoFn: async () => {
        state.fleetId = 1;
        rotateSaltAfterMove(spawnCoord);
        logTx(`已於 (${spawnCoord.join(",")}) 鑄造先驅艦並啟航`);
      },
    });
  });
}

function renderFleetRepair(body) {
  const dockedPlanet = state.planets.find((p) => p.id === state.dockedPlanetId);
  const atShipyard = Boolean(dockedPlanet?.hasShipyard) || (isLive() && state.dockedPlanetId !== null);
  const anyRepairModule = state.ships.some((s) => s.hasRepairModule);

  const shipRows = state.ships.map((s) => {
    const damaged = s.durability < s.maxDurability || s.shield < s.maxShield;
    const disabled = isDisabledShip(s.durability, s.maxDurability);
    const canDeepRepair = s.hasRepairModule || anyRepairModule;
    const canRepairNow = atShipyard || canDeepRepair || isLive();
    const isDispatched = Boolean(s.portDispatched);
    const isFlagship = s.shipId === state.flagshipId;
    return `
      <div class="item-row">
        <img class="thumb" src="${getShipSprite(s.shipType, disabled ? "low_hp" : "base")}" alt="" />
        <div class="item-info">
          <div class="item-title">#${s.shipId} ${(SHIP_SPECS[s.shipType] || { name: "艦船" }).name} ${isFlagship ? '<span class="mono" style="font-size:10px;color:var(--accent-cyan);">[主艦]</span>' : ""} ${isDispatched ? '<span class="mono" style="font-size:10px;color:var(--accent-emerald);">[寂靜港派遣中]</span>' : ""}</div>
          <div class="item-sub">船體 ${s.durability}/${s.maxDurability} · 護盾 ${s.shield}/${s.maxShield}${isDispatched ? ` · 待結算 FUEL +${Math.floor(s.pendingPortFuel || 0)}` : ""}</div>
        </div>
        <div style="display:flex;gap:4px;flex-wrap:wrap;justify-content:flex-end;">
          <button class="${disabled ? "danger" : "primary"}" data-repair-ship="${s.shipId}" title="修復此艦的船體損傷（停泊船廠或配備維修模組時可用）" ${(!damaged && !isLive()) || !canRepairNow ? "disabled" : ""}>
            ${atShipyard ? "船廠修復" : canDeepRepair || isLive() ? "深空搶修" : "無法修復"}
          </button>
          <button data-use-shield="${s.shipId}" title="消耗護盾充能電池立即回復護盾" ${(!isLive() && (s.shield >= s.maxShield || state.items.shield_cell <= 0)) ? "disabled" : ""}>補盾</button>
        </div>
      </div>`;
  }).join("") || '<div class="item-sub">尚無艦隻</div>';

  const dispatchRows = state.ships.map((s) => {
    const isFlagship = s.shipId === state.flagshipId;
    const isDispatched = Boolean(s.portDispatched);
    return `
      <div class="item-row" style="padding:6px 8px;">
        <div class="item-info">
          <div class="item-title" style="font-size:12px;">#${s.shipId} ${(SHIP_SPECS[s.shipType] || { name: "艦船" }).name} ${isFlagship ? '<span style="color:var(--accent-amber);font-size:10px;">(主艦)</span>' : ""}</div>
          <div class="item-sub">${isDispatched ? `派遣作業中 · 累積 FUEL：<b>+${Math.floor(s.pendingPortFuel || 0)}</b>（召回或結算自動入帳）` : "待命中 · 派遣進寂靜港每小時產出 120 FUEL"}</div>
        </div>
        <div style="display:flex;gap:4px;">
          ${isDispatched
            ? `<button class="emerald" data-settle-dispatch="${s.shipId}" title="不召回艦隻，直接結算目前已累積的 FUEL">結算 FUEL</button>
               <button class="amber" data-recall-dispatch="${s.shipId}" title="將艦隻召回艦隊，並自動結算所有累積 FUEL">召回</button>`
            : `<button class="primary" data-dispatch-ship="${s.shipId}" data-is-flagship="${isFlagship ? "1" : "0"}" title="${isFlagship ? "派遣主艦進寂靜港挖取 FUEL（期間艦隊無法進行空間躍遷）" : "派遣單艘副艦進寂靜港挖取 FUEL，不影響艦隊移動"}">派遣挖 FUEL</button>`}
        </div>
      </div>`;
  }).join("") || '<div class="item-sub">尚無可派遣艦隻</div>';

  const towCount = Number(state.resources[10] || 0);

  body.innerHTML = `
    <div class="notice-box ${atShipyard ? "emerald" : anyRepairModule ? "" : "warn"}">
      ${atShipyard
        ? `已停泊於據點 #${state.dockedPlanetId}，可直接使用星球船廠完整修復艦體。`
        : anyRepairModule
          ? "目前位於深空：艦隊已配備維修模組，可即時執行深空搶修。"
          : "深空整修提醒：未配備維修模組時，請返航至具船廠的星球或啟動拖曳信標返港。"}
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>寂靜港派遣（挖取 FUEL）</span><span class="mono">120 FUEL / 小時 · 自動結算</span></div>
      ${state.fleetBlockedByPortDispatch ? `<div class="notice-box warn" style="margin-bottom:6px;">主艦目前正在寂靜港執行派遣作業，艦隊暫時無法進行空間躍遷。召回主艦後立即恢復機動。</div>` : ""}
      <div class="item-list">${dispatchRows}</div>
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>緊急拖曳信標（單步立即返港）</span><span class="mono">持有 ×${towCount}</span></div>
      <div class="notice-box" style="margin-bottom:6px;">拖曳信標為可交易消耗道具，預設回歸寂靜港（#0）。啟動後將立即把艦隊拖回安全港，無須等待多階段完成。</div>
      <div class="form-row">
        <label>回歸據點</label>
        <input type="number" id="towTargetPlanetId" min="0" value="${drafts.shipyardDraft.towTargetPlanetId ?? 0}" />
        <button class="amber" id="btnActivateTow" title="消耗 1 個拖曳信標，立即將艦隊拖回選定據點（預設寂靜港 #0）">啟動拖曳信標（立即拖回）</button>
      </div>
      ${atShipyard ? `<div style="display:flex;gap:6px;margin-top:4px;"><button id="btnCraftTowBeacon" title="在目前停泊的星球補充製作 1 個拖曳信標道具">於此據點補充拖曳信標</button></div>` : ""}
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>艦體損傷與護盾整修</span><span class="mono">${state.ships.length} 艘現役</span></div>
      <div class="item-list">${shipRows}</div>
      ${!isLive() && state.devMode ? `<div style="margin-top:6px;"><button id="btnSimDamage" title="[測試] 模擬艦體戰損至 18% 癱瘓狀態">[測試] 模擬戰損</button></div>` : ""}
    </div>`;

  body.querySelectorAll("[data-repair-ship]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const sid = Number(btn.getAttribute("data-repair-ship"));
      if (atShipyard && state.dockedPlanetId !== null) {
        runGuardedAction("船廠修復", {
          liveFn: () => sendShipyardRepairShip({ provider: state.provider, from: state.account, shipRegistry: modAddr("SHIP_REGISTRY"), shipId: sid, planetId: state.dockedPlanetId }),
          demoFn: async () => {
            const sh = state.ships.find((x) => x.shipId === sid);
            if (sh) { sh.durability = sh.maxDurability; sh.shield = sh.maxShield; }
            logTx(`船廠完成艦隻 #${sid} 修復`);
          },
        });
      } else {
        runGuardedAction("深空搶修", {
          liveFn: () => sendEmergencyRepairShip({ provider: state.provider, from: state.account, shipRegistry: modAddr("SHIP_REGISTRY"), shipId: sid }),
          demoFn: async () => {
            const sh = state.ships.find((x) => x.shipId === sid);
            if (sh) { sh.durability = sh.maxDurability; sh.shield = sh.maxShield; }
            logTx(`完成深空搶修艦隻 #${sid}`);
          },
        });
      }
    });
  });

  body.querySelectorAll("[data-use-shield]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const sid = Number(btn.getAttribute("data-use-shield"));
      runGuardedAction("補充護盾", {
        liveFn: () => sendUseConsumable({ provider: state.provider, from: state.account, itemConsumables: modAddr("ITEM_CONSUMABLES"), shipId: sid, kind: "shield_cell" }),
        demoFn: async () => {
          const sh = state.ships.find((x) => x.shipId === sid);
          if (sh && state.items.shield_cell > 0) { state.items.shield_cell -= 1; sh.shield = sh.maxShield; }
          logTx(`已對艦隻 #${sid} 使用護盾充能電池`);
        },
      });
    });
  });

  body.querySelectorAll("[data-dispatch-ship]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const sid = Number(btn.getAttribute("data-dispatch-ship"));
      const isFlagship = btn.getAttribute("data-is-flagship") === "1";
      runGuardedAction("寂靜港派遣", {
        liveFn: () => sendDispatchShipToPort({ provider: state.provider, from: state.account, fuelEconomy: modAddr("FUEL_ECONOMY"), shipId: sid, isFlagship }),
        demoFn: async () => {
          const sh = state.ships.find((x) => x.shipId === sid);
          if (sh) { sh.portDispatched = true; sh.portDispatchFlagship = isFlagship; sh.pendingPortFuel = 60; }
          if (isFlagship) state.fleetBlockedByPortDispatch = true;
          logTx(`已將艦隻 #${sid}${isFlagship ? "（主艦）" : ""} 派遣至寂靜港挖取 FUEL`);
        },
      });
    });
  });

  body.querySelectorAll("[data-settle-dispatch]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const sid = Number(btn.getAttribute("data-settle-dispatch"));
      runGuardedAction("結算派遣 FUEL", {
        liveFn: () => sendSettlePortDispatch({ provider: state.provider, from: state.account, fuelEconomy: modAddr("FUEL_ECONOMY"), shipId: sid }),
        demoFn: async () => {
          const sh = state.ships.find((x) => x.shipId === sid);
          const earned = Math.floor(sh?.pendingPortFuel || 60);
          state.resources[0] = Number(state.resources[0] || 0) + earned;
          if (sh) sh.pendingPortFuel = 0;
          logTx(`已自動結算艦隻 #${sid} 寂靜港派遣收益：+${earned} FUEL`);
        },
      });
    });
  });

  body.querySelectorAll("[data-recall-dispatch]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const sid = Number(btn.getAttribute("data-recall-dispatch"));
      runGuardedAction("召回派遣艦隻", {
        liveFn: () => sendRecallShipFromPort({ provider: state.provider, from: state.account, fuelEconomy: modAddr("FUEL_ECONOMY"), shipId: sid }),
        demoFn: async () => {
          const sh = state.ships.find((x) => x.shipId === sid);
          const earned = Math.floor(sh?.pendingPortFuel || 60);
          state.resources[0] = Number(state.resources[0] || 0) + earned;
          if (sh) { sh.portDispatched = false; sh.portDispatchFlagship = false; sh.pendingPortFuel = 0; }
          state.fleetBlockedByPortDispatch = state.ships.some((x) => x.portDispatched && x.portDispatchFlagship);
          logTx(`已召回艦隻 #${sid} 並自動結算 +${earned} FUEL`);
        },
      });
    });
  });

  $("btnActivateTow")?.addEventListener("click", () => {
    const targetPid = Math.max(0, Number($("towTargetPlanetId")?.value || 0));
    drafts.shipyardDraft.towTargetPlanetId = targetPid;
    runGuardedAction("啟動拖曳信標", {
      liveFn: () => sendActivateTowBeacon({ provider: state.provider, from: state.account, combatRadar: modAddr("COMBAT_RADAR"), fleetId: state.fleetId, targetPlanetId: targetPid }),
      demoFn: async () => {
        if (state.resources[10] > 0) state.resources[10] -= 1;
        rotateSaltAfterMove([32768, 32768, 32768]);
        logTx(`拖曳信標已啟動，艦隊立即拖回據點 #${targetPid}`);
      },
    });
  });

  $("btnCraftTowBeacon")?.addEventListener("click", () => {
    const pid = state.dockedPlanetId ?? 0;
    runGuardedAction("補充拖曳信標", {
      liveFn: () => sendCraftTowBeacon({ provider: state.provider, from: state.account, fuelEconomy: modAddr("FUEL_ECONOMY"), planetId: pid }),
      demoFn: async () => { state.resources[10] = (state.resources[10] || 0) + 1; logTx(`已於據點 #${pid} 補充 1 個拖曳信標`); },
    });
  });

  $("btnSimDamage")?.addEventListener("click", () => {
    const s = state.ships[1] || state.ships[0];
    if (s) { s.durability = Math.floor(s.maxDurability * 0.18); s.shield = 0; logTx(`[測試] 模擬戰損：#${s.shipId} 船體降至 18%`); }
    renderAll();
  });
}

function computeNavBlockReason(quote) {
  if (isLive() && !state.poseidon2LiveVerified) return "星網座標校驗未通過，已暫時鎖定空間躍遷";
  if (isLive() && !state.secretVerified) return "座標保險箱尚未解鎖（請先至 [6] 系統 → 座標保險箱 解鎖或匯入備份）";
  if (state.fleetBlockedByPortDispatch) return "主艦目前派遣於寂靜港挖取 FUEL，請先至 [1] 艦隊 → 整修派遣 召回主艦後再進行躍遷";
  if (state.pendingMove?.active) return "艦隊正在空間躍遷途中，請等待抵達後點擊「離開空間躍遷」";
  if (state.p2pLocked) return "深空交易託管鎖定中，無法進行空間躍遷";
  if (state.incomingChallenge?.stage === "LOCKED") return "交戰空間鎖定中，無法進行空間躍遷";
  if (hasAnyDisabledShip()) return "艦隊含受損癱瘓艦隻（≤20%），請先至 [1] 艦隊 → 整修派遣 修復";
  if (quote.dist === 0) return "目標座標與目前位置相同";
  if (!quote.free && Number(state.resources[0] || 0) < quote.fuel) {
    if (quote.dist > 64 && state.freeDeparturesLeft > 0) {
      return `免費空間躍遷單次上限為 64 格（目前 ${quote.dist} 格超過上限），本次需消耗 ${quote.fuel} FUEL。`;
    }
    return `FUEL 不足（需 ${quote.fuel}，目前 ${Number(state.resources[0] || 0)}）。可先至 [1] 艦隊 → 整修派遣 派遣艦隻進寂靜港挖取 FUEL。`;
  }
  return null;
}

function renderFleetNav(body) {
  const tgt = [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
  const quote = computeMoveFuelQuote(state.coord, tgt);
  const dz = tgt[2] - state.coord[2];
  const blockedReason = computeNavBlockReason(quote);
  const pm = state.pendingMove?.active ? state.pendingMove : null;
  const etaRem = pm ? Math.max(0, pm.arrivalGameTime - state.gameTime) : 0;
  const graceRem = pm ? Math.max(0, (pm.arrivalGameTime + 3600) - state.gameTime) : 0;
  const canComplete = isLive() ? Boolean(pm && !pm.moveCompleted && etaRem === 0) : true;
  const canSelfFinalize = isLive() ? Boolean(pm && graceRem === 0) : true;

  const transitBanner = pm
    ? `<div class="notice-box amber" id="navTransitBanner">
        <strong>空間躍遷追蹤</strong><br/>
        目標座標：${state.pendingMoveDest ? `(${state.pendingMoveDest.join(",")})` : "加密保護中"} · 狀態：${pm.moveCompleted ? "已抵達，待探索結算" : (etaRem > 0 ? `空間躍遷中 · 剩餘 <b>${fmtEtaSec(etaRem)}</b>` : "<b style='color:var(--accent-emerald);'>已抵達！請點擊「離開空間躍遷」</b>")}<br/>
        自行結算寬限：${graceRem > 0 ? `剩餘 ${fmtEtaSec(graceRem)}（抵達後 1 小時解鎖）` : "<b style='color:var(--accent-emerald);'>已解鎖，可點擊「自行結算探索」</b>"}
      </div>`
    : "";

  const inMainNow = coordToSector(state.coord) === MAIN_SECTOR_ID;
  const firstWarpTip = inMainNow && state.freeDeparturesLeft === 10
    ? `<div class="notice-box emerald" style="margin-bottom:8px;">
        <strong>新手躍遷建議：</strong>首次躍遷建議直接離開寂靜港主星區（任一軸 &lt;32768 或 &gt;32775，單次 ≤64 格免費）探索深空星球；若尚未備妥 FUEL，也可先至「整修派遣」派艦進港挖取。
      </div>`
    : "";

  body.innerHTML = `
    ${transitBanner}
    ${firstWarpTip}
    <div class="sec-box">
      <div class="sec-head"><span>空間躍遷導航</span><span class="mono" id="navDzBadge">ΔZ ${dz >= 0 ? "+" : ""}${dz}</span></div>
      <div class="coord-inputs">
        <div class="coord-field"><span>目標 X</span><input type="number" id="navTx" min="0" max="65535" value="${tgt[0]}" /></div>
        <div class="coord-field"><span>目標 Y</span><input type="number" id="navTy" min="0" max="65535" value="${tgt[1]}" /></div>
        <div class="coord-field"><span>目標 Z</span><input type="number" id="navTz" min="0" max="65535" value="${tgt[2]}" /></div>
      </div>
      <div class="kv-grid" id="navQuoteGrid">
        <div class="kv"><span class="k">目前座標</span><span class="v">(${state.coord.join(",")})</span></div>
        <div class="kv"><span class="k">躍遷距離</span><span class="v" id="navDistVal">${quote.dist} 格（約 ${fmtEtaSec(quote.dist * 10)}）</span></div>
        <div class="kv"><span class="k">免費躍遷額度</span><span class="v">${state.freeDeparturesLeft}/10（單次 ≤64 格，內外皆適用）</span></div>
        <div class="kv"><span class="k">預估 FUEL</span><span class="v" id="navFuelVal" style="color:var(--accent-amber);">${quote.free ? "0（免費躍遷）" : quote.fuel.toLocaleString("en-US")}</span></div>
      </div>
      <div id="navNoticeBox" class="notice-box ${blockedReason ? "danger" : ""}">${blockedReason || `抵達並離開空間躍遷後，系統將自動把新座標安全寫入保險箱並更新可視切片 (${tgt[2]} ±2)。`}</div>
      <div style="display:flex;gap:6px;flex-wrap:wrap;">
        <button class="primary" id="btnExecuteMove" style="flex:1;" title="啟動空間躍遷引擎前往目標座標（需先解鎖座標保險箱）" ${blockedReason ? "disabled" : ""}>進入空間躍遷</button>
        <button id="btnCompleteMove" ${canComplete ? "" : "disabled"} title="${pm && etaRem > 0 ? `躍遷途中，尚需等待 ${fmtEtaSec(etaRem)}` : "抵達目標座標後離開空間躍遷並確認位置"}">${pm && !pm.moveCompleted && etaRem > 0 ? `離開空間躍遷 (${fmtEtaSec(etaRem)})` : "離開空間躍遷"}</button>
        <button id="btnSelfFinalize" ${canSelfFinalize ? "" : "disabled"} title="抵達後滿 1 小時若尚未結算探索結果，可自行完成探索判定">${pm && graceRem > 0 ? `自行結算探索 (${fmtEtaSec(graceRem)})` : "自行結算探索"}</button>
        <button id="btnCancelEscrow" title="若星域暫停導致躍遷逾期，可撤銷並退還預扣燃料">撤銷逾期躍遷</button>
      </div>
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>快速座標填入</span><span class="mono">已探據點</span></div>
      <div class="item-list">
        ${state.planets.map(
          (p) => `
            <div class="item-row" style="padding:5px 8px;">
              <img class="thumb" style="width:24px;height:24px;" src="${getPlanetSprite(p)}" alt="" />
              <div class="item-info">
                <div class="item-title" style="font-size:11px;">${p.name}</div>
                <div class="item-sub">(${p.coord.join(",")}) · 距 ${manhattan(state.coord, p.coord)} 格</div>
              </div>
              <button data-fill-coord="${p.coord.join(",")}" title="將此據點座標填入躍遷目標">填入</button>
            </div>`
        ).join("")}
      </div>
    </div>`;

  const refreshNavQuoteInPlace = () => {
    const nextTgt = [drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz];
    const q = computeMoveFuelQuote(state.coord, nextTgt);
    const nextDz = nextTgt[2] - state.coord[2];
    const blk = computeNavBlockReason(q);
    if ($("navDzBadge")) $("navDzBadge").textContent = `ΔZ ${nextDz >= 0 ? "+" : ""}${nextDz}`;
    if ($("navDistVal")) $("navDistVal").textContent = `${q.dist} 格（約 ${fmtEtaSec(q.dist * 10)}）`;
    if ($("navFuelVal")) $("navFuelVal").textContent = q.free ? "0（免費躍遷）" : q.fuel.toLocaleString("en-US");
    const nb = $("navNoticeBox");
    if (nb) {
      nb.className = `notice-box ${blk ? "danger" : ""}`;
      nb.textContent = blk || `抵達並離開空間躍遷後，系統將自動把新座標安全寫入保險箱並更新可視切片 (${nextTgt[2]} ±2)。`;
    }
    if ($("btnExecuteMove")) $("btnExecuteMove").disabled = Boolean(blk);
  };
  ["navTx", "navTy", "navTz"].forEach((id, i) => {
    $(id)?.addEventListener("input", (e) => {
      const v = Number(e.target.value);
      if (Number.isInteger(v) && v >= 0 && v <= 65535) {
        if (i === 0) drafts.navDraft.tx = v;
        if (i === 1) drafts.navDraft.ty = v;
        if (i === 2) drafts.navDraft.tz = v;
        refreshNavQuoteInPlace();
      }
    });
  });
  body.querySelectorAll("[data-fill-coord]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const [x, y, z] = btn.getAttribute("data-fill-coord").split(",").map(Number);
      drafts.navDraft.tx = x; drafts.navDraft.ty = y; drafts.navDraft.tz = z;
      renderWorkCard();
    });
  });

  $("btnExecuteMove")?.addEventListener("click", () => {
    const dest = assertValidCoord([drafts.navDraft.tx, drafts.navDraft.ty, drafts.navDraft.tz], "targetCoord");
    const absDelta = [Math.abs(dest[0] - state.coord[0]), Math.abs(dest[1] - state.coord[1]), Math.abs(dest[2] - state.coord[2])];
    if (isLive()) {
      try {
        ensureVaultPassphrase("進入空間躍遷前請先解鎖艦隊座標保險箱（至少 4 字元），確保抵達後座標不會遺失：");
      } catch (e) {
        logTx(`[保險箱阻斷] ${e.message}`);
        renderAll();
        return;
      }
    }
    runGuardedAction("進入空間躍遷", {
      proveFn: async () => {
        const nextSalt = generateBrowserFreshSalt(usedSalts);
        const hasher = modAddr("POSEIDON2_HASHER");
        const [oldCoordHash, newCoordHash] = await Promise.all([
          hashCoordOnChain({ provider: state.provider, poseidon2Hasher: hasher, coord: state.coord, salt: state.salt }),
          hashCoordOnChain({ provider: state.provider, poseidon2Hasher: hasher, coord: dest, salt: nextSalt }),
        ]);
        const newSectorId = coordToSector(dest);
        const inputs = buildMoveAbsCircuitInputs({
          oldCoordHash,
          newCoordHash,
          newSectorId,
          absDelta,
          fleetId: state.fleetId,
          moveNonce: state.moveNonce ?? 0,
          fromCoord: state.coord,
          oldSalt: state.salt,
          toCoord: dest,
          newSalt: nextSalt,
        });
        logTx("[躍遷計算] 正在加密計算空間躍遷航線…");
        const proofOut = await proveCircuitWasm({ circuitName: "move_abs", inputs, timeoutMs: 120_000 });
        return { proofHex: proofOut.proofHex, nextSalt };
      },
      liveFn: async (proofCtx) => {
        const res = await sendInitiateMove({
          provider: state.provider,
          from: state.account,
          navigationEngine: modAddr("NAVIGATION_ENGINE"),
          poseidon2Hasher: modAddr("POSEIDON2_HASHER"),
          fleetId: state.fleetId,
          proof: proofCtx.proofHex,
          destCoord: dest,
          nextSalt: proofCtx.nextSalt,
          absDelta,
        });
        await savePendingFleetSecretEncrypted({
          chainId: state.chainId,
          account: state.account,
          fleetId: state.fleetId,
          coord: dest,
          salt: proofCtx.nextSalt,
          coordHash: res.newCoordHash,
          passphrase: state.vaultPassphrase,
        });
        usedSalts.add(proofCtx.nextSalt);
        state.pendingMoveDest = [...dest];
        logTx(`[保險箱] 已將目標座標 (${dest.join(",")}) 存入待決槽位；原座標保留至離開躍遷完成。`);
        return res;
      },
      demoFn: async () => {
        if (!quote.free) state.resources[0] = Math.max(0, state.resources[0] - quote.fuel);
        else if (quote.dist > 0) state.freeDeparturesLeft = Math.max(0, state.freeDeparturesLeft - 1);
        rotateSaltAfterMove(dest);
        if (state.incomingChallenge?.stage === "ESCAPE") {
          state.incomingChallenge = null;
          logTx("已於逃逸窗口內完成機動脫離，挑戰取消");
        }
        logTx(`已躍遷至 (${dest.join(",")})，星圖切片已更新`);
      },
    });
  });

  $("btnCompleteMove")?.addEventListener("click", () => {
    runGuardedAction("離開空間躍遷", {
      liveFn: () => sendCompleteMove({ provider: state.provider, from: state.account, navigationEngine: modAddr("NAVIGATION_ENGINE"), fleetId: state.fleetId }),
      demoFn: async () => { state.hasPendingMove = false; logTx("已離開空間躍遷並確認抵達位置"); },
    });
  });

  $("btnSelfFinalize")?.addEventListener("click", () => {
    runGuardedAction("自行結算探索", {
      liveFn: () => sendSelfFinalize({ provider: state.provider, from: state.account, navigationEngine: modAddr("NAVIGATION_ENGINE"), fleetId: state.fleetId }),
      demoFn: async () => { state.movingEtaGt = null; state.hasPendingMove = false; logTx("已完成探索結算"); },
    });
  });

  $("btnCancelEscrow")?.addEventListener("click", () => {
    runGuardedAction("撤銷逾期躍遷", {
      liveFn: () => sendCancelStaleEscrow({ provider: state.provider, from: state.account, navigationEngine: modAddr("NAVIGATION_ENGINE"), fleetId: state.fleetId }),
      demoFn: async () => { state.hasPendingMove = false; logTx("已撤銷逾期躍遷並退還預扣燃料"); },
    });
  });
}

function renderCargoHold(body) {
  const baseRes = [
    [0, "FUEL 推進燃料", state.resources[0]],
    [1, "矽鐵", state.resources[1]],
    [2, "振晶", state.resources[2]],
    [3, "海克斯鋼", state.resources[3]],
    [10, "拖曳信標", state.resources[10]],
    ["t3_antimatter", "T3 反物質電池", state.t3Resources.t3_antimatter],
    ["t3_quantum", "T3 量子核心", state.t3Resources.t3_quantum],
    ["t3_void", "T3 虛空合金", state.t3Resources.t3_void],
  ];
  const itemEntries = [
    ["repair_module", "深空維修模組", state.items.repair_module],
    ["shield_cell", "護盾充能電池", state.items.shield_cell],
    ["hull_patch", "緊急船體修補片", state.items.hull_patch],
    ["ancient_equip", "遠古模組裝備", state.items.ancient_equip],
    ["blueprint", "艦體建造藍圖", state.items.blueprint],
  ];
  const totalCargo = Number(state.resources[1] || 0) + Number(state.resources[2] || 0) + Number(state.resources[3] || 0);
  const maxCargo = Math.max(1, state.ships.reduce((a, s) => a + Number(SHIP_SPECS[s.shipType]?.cargo || 400), 0));

  const devManualTransfer = state.devMode ? `
    <div class="sec-box">
      <div class="sec-head"><span>[工程] 手動貨艙調撥</span><span class="mono">DEV ONLY</span></div>
      <div class="form-row">
        <label>資源</label>
        <select id="cargoResId">
          <option value="1">矽鐵 (ID 1)</option>
          <option value="2">振晶 (ID 2)</option>
          <option value="3">海克斯鋼 (ID 3)</option>
        </select>
        <input type="number" id="cargoAmt" value="100" min="1" style="max-width:90px;" />
      </div>
      <div style="display:flex;gap:6px;">
        <button class="primary" id="btnCargoLoad" style="flex:1;" title="[工程] 手動裝入隨艦貨艙">裝入貨艙</button>
        <button id="btnCargoUnload" style="flex:1;" title="[工程] 手動卸回安全庫存">卸回安全庫存</button>
      </div>
    </div>` : "";

  body.innerHTML = `
    <div class="notice-box emerald">艦隊物資已與指揮官總庫存整合顯示，交易、修復與建築消耗將由系統自動調度，無需手動搬運。</div>
    <div class="sec-box">
      <div class="sec-head"><span>物資總覽與貨艙容量</span><span class="mono">${totalCargo.toLocaleString()} / ${maxCargo.toLocaleString()}</span></div>
      <div class="bar-track" style="height:7px;"><div class="bar-fill" style="width:${Math.min(100, Math.round((totalCargo / maxCargo) * 100))}%"></div></div>
      <div class="res-grid">
        ${baseRes.map(
          ([k, label, val]) => `
            <div class="res-tile">
              <img src="${getResourceSprite(k)}" alt="" />
              <div style="min-width:0;">
                <div style="font-size:11px;color:var(--text-secondary);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${label}</div>
                <div class="mono" style="font-weight:700;">${Number(val || 0).toLocaleString("en-US")}</div>
              </div>
            </div>`
        ).join("")}
      </div>
    </div>
    ${devManualTransfer}
    <div class="sec-box">
      <div class="sec-head"><span>消耗品、裝備與藍圖</span><span class="mono">裝備庫</span></div>
      <div class="item-list">
        ${itemEntries.map(
          ([k, label, val]) => `
            <div class="item-row" style="padding:5px 8px;">
              <img class="thumb" style="width:28px;height:28px;" src="${getItemSprite(k)}" alt="" />
              <div class="item-info"><div class="item-title" style="font-size:12px;">${label}</div></div>
              <span class="mono" style="font-weight:700;">×${Number(val || 0)}</span>
            </div>`
        ).join("")}
      </div>
    </div>`;

  if (state.devMode) {
    const doCargo = (direction) => {
      const resId = Number($("cargoResId").value);
      const amount = assertPositiveInt($("cargoAmt").value, "cargoAmount");
      runGuardedAction(direction === "load" ? "裝入貨艙" : "卸回安全庫存", {
        liveFn: () => sendCargoTransfer({ provider: state.provider, from: state.account, resourceVault: modAddr("RESOURCE_VAULT"), fleetId: state.fleetId, resId, amountUnits: amount, direction }),
        demoFn: async () => { logTx(`已${direction === "load" ? "裝入" : "卸出"} 資源 #${resId} ×${amount}`); },
      });
    };
    $("btnCargoLoad")?.addEventListener("click", () => doCargo("load"));
    $("btnCargoUnload")?.addEventListener("click", () => doCargo("unload"));
  }
}

function renderCargoMarket(body) {
  const sub = state.subtab.cargo_market || "sector";
  if (sub === "sector") {
    const list = state.orders.filter((o) => o.mode === "SECTOR");
    body.innerHTML = `
      <div class="sec-box">
        <div class="sec-head"><span>星區委託簿（不公開座標）</span><span class="mono">稅率 2.0%</span></div>
        <div class="item-list">
          ${list.map(
            (o) => `
              <div class="item-row">
                <div class="item-info">
                  <div class="item-title">#${o.id} 售 ${o.sell} → 換 ${o.ask}</div>
                  <div class="item-sub">掛單者 ${o.maker} · ${o.tax}</div>
                </div>
                <div style="display:flex;gap:4px;"><button class="emerald" data-fill-order="${o.id}" data-mode="SECTOR">吃單</button><button class="danger" data-cancel-order="${o.id}" data-mode="SECTOR">撤單</button></div>
              </div>`
          ).join("") || '<div class="item-sub">目前無星區掛單</div>'}
        </div>
      </div>
      <div class="sec-box">
        <div class="sec-head"><span>建立星區掛單</span><span class="mono">MarketExchange</span></div>
        <div class="form-row">
          <label>出售資源</label>
          <select id="mktSellRes">
            <option value="1" ${drafts.marketDraft.sellResId === 1 ? "selected" : ""}>矽鐵</option>
            <option value="2" ${drafts.marketDraft.sellResId === 2 ? "selected" : ""}>振晶</option>
            <option value="3" ${drafts.marketDraft.sellResId === 3 ? "selected" : ""}>海克斯鋼</option>
          </select>
          <input type="number" id="mktSellAmt" value="${drafts.marketDraft.sellAmount}" style="max-width:92px;" />
        </div>
        <div class="form-row">
          <label>索取資源</label>
          <select id="mktBuyRes">
            <option value="0" ${drafts.marketDraft.buyResId === 0 ? "selected" : ""}>FUEL</option>
            <option value="1" ${drafts.marketDraft.buyResId === 1 ? "selected" : ""}>矽鐵</option>
            <option value="2" ${drafts.marketDraft.buyResId === 2 ? "selected" : ""}>振晶</option>
          </select>
          <input type="number" id="mktAskAmt" value="${drafts.marketDraft.buyAmount}" style="max-width:92px;" />
        </div>
        <button class="primary" id="btnCreateSectorOrder">送出星區掛單 (createSectorOrder)</button>
      </div>`;
  } else if (sub === "p2p") {
    const list = state.orders.filter((o) => o.mode === "DEEPSPACE");
    body.innerHTML = `
      <div class="notice-box warn">${AUTOPILOT_EXACT_WARNING}</div>
      <div class="sec-box">
        <div class="sec-head"><span>深空 P2P 掛單（稅率 1.0% · 公開座標）</span><span class="mono">P2P LOCK</span></div>
        <div class="item-list">
          ${list.map(
            (o) => `
              <div class="item-row">
                <div class="item-info">
                  <div class="item-title">#${o.id} 售 ${o.sell} → 換 ${o.ask}</div>
                  <div class="item-sub">掛單者 ${o.maker} · ${o.tax}</div>
                </div>
                <div style="display:flex;gap:4px;"><button class="emerald" data-fill-order="${o.id}" data-mode="DEEPSPACE">吃單</button><button class="danger" data-cancel-order="${o.id}" data-mode="DEEPSPACE">撤單</button></div>
              </div>`
          ).join("") || '<div class="item-sub">目前無深空掛單</div>'}
        </div>
        <div class="form-row">
          <label>出售資源</label>
          <select id="p2pSellRes">
            <option value="1" ${drafts.marketDraft.p2pSellResId === 1 ? "selected" : ""}>矽鐵</option>
            <option value="2" ${drafts.marketDraft.p2pSellResId === 2 ? "selected" : ""}>振晶</option>
            <option value="3" ${drafts.marketDraft.p2pSellResId === 3 ? "selected" : ""}>海克斯鋼</option>
          </select>
          <input type="number" id="p2pSellAmt" value="${drafts.marketDraft.p2pSellAmount}" style="max-width:92px;" />
        </div>
        <div class="form-row">
          <label>索取 FUEL</label>
          <input type="number" id="p2pBuyAmt" value="${drafts.marketDraft.p2pBuyAmount}" />
        </div>
        <button class="amber" id="btnCreateP2pOrder">建立深空 P2P 掛單（需座標公開確認）</button>
      </div>`;
  } else {
    body.innerHTML = `
      <div class="sec-box">
        <div class="sec-head"><span>二級資產市集（自動偵測 ETH / FUEL / 海克斯鋼付款）</span><span class="mono">AssetMarketplace</span></div>
        <div class="item-list">
          ${state.secondaryListings.map(
            (l) => `
              <div class="item-row">
                <img class="thumb" src="${l.kind === "ship" ? getShipSprite(l.shipType, "base") : getItemSprite(l.itemKey)}" alt="" />
                <div class="item-info">
                  <div class="item-title">#${l.listingId} ${l.title}</div>
                  <div class="item-sub">賣家 ${l.seller} · 售價 ${l.priceLabel} ${l.payMode === 0 ? "(附 ETH msg.value)" : ""}</div>
                </div>
                <div style="display:flex;gap:4px;">
                  <button class="primary" data-buy-asset="${l.listingId}">購買</button>
                  <button class="danger" data-cancel-listing="${l.listingId}">撤單</button>
                </div>
              </div>`
          ).join("") || '<div class="item-sub">目前無活躍二級資產掛單</div>'}
        </div>
      </div>
      <div class="sec-box">
        <div class="sec-head"><span>上架艦船 NFT (listAsset)</span><span class="mono">ShipRegistry ERC-721</span></div>
        <div class="form-row">
          <label>艦船 Token ID</label>
          <input type="number" id="listShipTokenId" min="1" value="${state.ships[0]?.shipId || 1}" style="max-width:90px;" />
          <label>計價</label>
          <select id="listShipPayMode">
            <option value="0">ETH (Wei×1e18)</option>
            <option value="1">FUEL</option>
            <option value="2">海克斯鋼</option>
          </select>
        </div>
        <div class="form-row">
          <label>售價 (單位)</label>
          <input type="number" id="listShipPrice" step="0.01" min="0.0001" value="0.05" />
          <button class="primary" id="btnListAsset">上架掛賣</button>
        </div>
      </div>
      <div class="sec-box">
        <div class="sec-head"><span>賣方 ETH 收益提領</span><span class="mono">${(Number(state.pendingEthWei || 0n) / 1e18).toFixed(4)} ETH</span></div>
        <button class="emerald" id="btnWithdrawEth" style="width:100%;">提領待領 ETH 收益 (withdrawEth)</button>
      </div>`;
  }

  body.querySelectorAll("[data-cancel-order]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const oid = Number(btn.getAttribute("data-cancel-order"));
      const mode = btn.getAttribute("data-mode");
      runGuardedAction(mode === "DEEPSPACE" ? "MarketExchange.cancelDeepSpaceOrder" : "MarketExchange.cancelSectorOrder", {
        liveFn: () => sendCancelOrder({ provider: state.provider, from: state.account, marketExchange: modAddr("MARKET_EXCHANGE"), orderId: oid, isDeepSpace: mode === "DEEPSPACE" }),
        demoFn: async () => {
          state.orders = state.orders.filter((x) => x.id !== oid);
          if (mode === "DEEPSPACE") state.p2pLocked = false;
          logTx(`已撤銷掛單 #${oid}（Pause-Exempt 豁免通道）`);
        },
      });
    });
  });

  body.querySelectorAll("[data-buy-asset]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const lid = Number(btn.getAttribute("data-buy-asset"));
      runGuardedAction("AssetMarketplace.buyAsset", {
        liveFn: () => sendBuyAsset({ provider: state.provider, from: state.account, assetMarketplace: modAddr("ASSET_MARKETPLACE"), listingId: lid }),
        demoFn: async () => {
          state.secondaryListings = state.secondaryListings.filter((x) => x.listingId !== lid);
          logTx(`已於二級市集成交資產掛單 #${lid}`);
        },
      });
    });
  });

  body.querySelectorAll("[data-fill-order]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const oid = Number(btn.getAttribute("data-fill-order"));
      const mode = btn.getAttribute("data-mode");
      const isDs = mode === "DEEPSPACE";
      runGuardedAction(isDs ? "MarketExchange.fillDeepSpaceOrder" : "MarketExchange.fillSectorOrder", {
        liveFn: () => isDs
          ? sendFillDeepSpaceOrder({ provider: state.provider, from: state.account, marketExchange: modAddr("MARKET_EXCHANGE"), orderId: oid, takerFleetId: state.fleetId })
          : sendFillSectorOrder({ provider: state.provider, from: state.account, marketExchange: modAddr("MARKET_EXCHANGE"), orderId: oid, takerFleetId: state.fleetId }),
        demoFn: async () => {
          state.orders = state.orders.filter((x) => x.id !== oid);
          logTx(`已吃單成交 ${mode} 掛單 #${oid}`);
        },
      });
    });
  });

  body.querySelectorAll("[data-cancel-listing]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const lid = Number(btn.getAttribute("data-cancel-listing"));
      runGuardedAction("AssetMarketplace.cancelListing", {
        liveFn: () => sendCancelListing({ provider: state.provider, from: state.account, assetMarketplace: modAddr("ASSET_MARKETPLACE"), listingId: lid }),
        demoFn: async () => {
          state.secondaryListings = state.secondaryListings.filter((x) => x.listingId !== lid);
          logTx(`已撤銷二級資產掛單 #${lid}`);
        },
      });
    });
  });

  $("btnListAsset")?.addEventListener("click", () => {
    const tokenId = assertPositiveInt($("listShipTokenId")?.value, "tokenId");
    const payMode = Number($("listShipPayMode")?.value ?? 0);
    const priceFloat = Number($("listShipPrice")?.value || 0);
    if (!Number.isFinite(priceFloat) || priceFloat <= 0) { logTx("[FAIL] 售價須大於 0"); return; }
    const priceWei = BigInt(Math.round(priceFloat * 1e6)) * (10n ** 12n);
    runGuardedAction("AssetMarketplace.listAsset", {
      liveFn: () => sendListAsset({ provider: state.provider, from: state.account, assetMarketplace: modAddr("ASSET_MARKETPLACE"), nft: modAddr("SHIP_REGISTRY"), tokenId, priceWei, payMode }),
      demoFn: async () => {
        state.secondaryListings.unshift({ listingId: 100 + state.secondaryListings.length, kind: "ship", shipType: 101, title: `艦船 NFT #${tokenId}`, seller: state.account.slice(0, 6) + "…" + state.account.slice(-4), priceLabel: `${priceFloat}`, payMode });
        logTx(`已上架艦船 NFT #${tokenId}`);
      },
    });
  });

  $("btnWithdrawEth")?.addEventListener("click", () => {
    runGuardedAction("AssetMarketplace.withdrawEth", {
      liveFn: () => sendWithdrawEth({ provider: state.provider, from: state.account, assetMarketplace: modAddr("ASSET_MARKETPLACE") }),
      demoFn: async () => { state.pendingEthWei = 0n; logTx("已提領二級市場 ETH 收益"); },
    });
  });

  $("btnCreateSectorOrder")?.addEventListener("click", () => {
    const sellResId = Number($("mktSellRes").value);
    const buyResId = Number($("mktBuyRes").value);
    const sell = assertPositiveInt($("mktSellAmt").value, "sellAmount");
    const ask = assertPositiveInt($("mktAskAmt").value, "buyAmount");
    drafts.marketDraft.sellResId = sellResId;
    drafts.marketDraft.buyResId = buyResId;
    drafts.marketDraft.sellAmount = sell;
    drafts.marketDraft.buyAmount = ask;
    runGuardedAction("MarketExchange.createSectorOrder", {
      liveFn: () => sendCreateSectorOrder({ provider: state.provider, from: state.account, marketExchange: modAddr("MARKET_EXCHANGE"), fleetId: state.fleetId, sellResId, sellAmount: sell, buyResId, buyAmount: ask }),
      demoFn: async () => {
        const nid = 310 + state.orders.length;
        state.orders.unshift({ id: nid, mode: "SECTOR", maker: state.account.slice(0, 6) + "…" + state.account.slice(-4), sell: `${sell} 資源#${sellResId}`, ask: `${ask} 資源#${buyResId}`, tax: "2.0%" });
        logTx(`已建立星區掛單 #${nid}`);
      },
    });
  });

  $("btnCreateP2pOrder")?.addEventListener("click", () => {
    const sellResId = Number($("p2pSellRes").value);
    const sellAmt = assertPositiveInt($("p2pSellAmt").value, "p2pSellAmount");
    const buyAmt = assertPositiveInt($("p2pBuyAmt").value, "p2pBuyAmount");
    drafts.marketDraft.p2pSellResId = sellResId;
    drafts.marketDraft.p2pSellAmount = sellAmt;
    drafts.marketDraft.p2pBuyAmount = buyAmt;
    requireAutopilotConfirm(`動作：建立深空 P2P 掛單（售出資源 #${sellResId} ×${sellAmt} 換 ${buyAmt} FUEL，將公開當前座標）。`, () => {
      runGuardedAction("MarketExchange.createDeepSpaceOrder", {
        liveFn: () => sendCreateDeepSpaceOrder({ provider: state.provider, from: state.account, marketExchange: modAddr("MARKET_EXCHANGE"), fleetId: state.fleetId, coord: state.coord, salt: state.salt, sellResId, sellAmount: sellAmt, buyResId: 0, buyAmount: buyAmt }),
        demoFn: async () => {
          const nid = 320 + state.orders.length;
          state.orders.unshift({ id: nid, mode: "DEEPSPACE", maker: state.account.slice(0, 6) + "…" + state.account.slice(-4), sell: `${sellAmt} 資源#${sellResId}`, ask: `${buyAmt} FUEL`, tax: "1.0% (公開座標)" });
          state.p2pLocked = true;
          markCoordExposed("深空 P2P 掛單");
          logTx(`已建立深空 P2P 掛單 #${nid}，艦隊進入 P2P 鎖定並公開座標`);
        },
      });
    });
  });
}

function renderSectorPlanets(body) {
  body.innerHTML = `
    <div class="notice-box">星球外觀僅呈現自然星體（寂靜港為唯一公開軌道環安全港），所有設施與船廠資訊須透過實際探測或停泊方能確認。</div>
    <div class="form-row">
      <label>停泊時數</label>
      <input type="number" id="dockHoursInput" min="1" max="720" value="${drafts.shipyardDraft.dockHours}" />
    </div>
    <div class="item-list">
      ${state.planets.map((p) => {
        const dist = manhattan(state.coord, p.coord);
        const isDocked = state.dockedPlanetId === p.id;
        const isSilentport = p.id === 0 || Boolean(p.isHub);
        return `
          <div class="item-row">
            <img class="thumb" src="${getPlanetSprite(p)}" alt="" />
            <div class="item-info">
              <div class="item-title">${p.name} ${isDocked ? '<span class="mono" style="color:var(--accent-emerald);font-size:10px;">[停泊中]</span>' : isSilentport ? '<span class="mono" style="color:var(--accent-cyan);font-size:10px;">[公有安全港]</span>' : ""}</div>
              <div class="item-sub">(${p.coord.join(",")}) · 距 ${dist} 格 · ${isSilentport ? "免停泊 · 可直接派遣挖 FUEL" : `歸屬 ${p.owner}`}</div>
            </div>
            <div style="display:flex;gap:4px;">
              ${isSilentport
                ? `<button class="primary" data-go-port-dispatch="1" title="寂靜港為公有安全主星區，無須停泊；前往整修派遣挖取 FUEL">前往派遣</button>`
                : isDocked
                  ? `<button class="amber" data-planet-undock="${p.id}" title="結束停泊並釋放泊位">離港</button>`
                  : dist === 0
                    ? `<button class="emerald" data-planet-dock="${p.id}" title="於此星球預繳停泊費並進港作業">停泊</button>`
                    : `<button class="primary" data-planet-nav="${p.id}" title="將此星球座標填入空間躍遷目標">空間躍遷</button>`}
            </div>
          </div>`;
      }).join("")}
    </div>`;

  $("dockHoursInput")?.addEventListener("change", (e) => { drafts.shipyardDraft.dockHours = Math.max(1, Number(e.target.value || 6)); });
  body.querySelectorAll("[data-go-port-dispatch]").forEach((btn) => {
    btn.addEventListener("click", () => openL2("fleet_repair"));
  });
  body.querySelectorAll("[data-planet-nav]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const p = state.planets.find((x) => x.id === Number(btn.getAttribute("data-planet-nav")));
      if (!p) return;
      drafts.navDraft.tx = p.coord[0]; drafts.navDraft.ty = p.coord[1]; drafts.navDraft.tz = p.coord[2];
      openL2("fleet_nav");
    });
  });
  body.querySelectorAll("[data-planet-dock]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const pid = Number(btn.getAttribute("data-planet-dock"));
      const hrs = assertPositiveInt($("dockHoursInput")?.value || drafts.shipyardDraft.dockHours, "dockHours", 720);
      runGuardedAction("PlanetManager.dock", {
        // FIXED parameter order: (fleetId, planetId, hours)
        liveFn: () => sendPlanetDock({ provider: state.provider, from: state.account, planetManager: modAddr("PLANET_MANAGER"), fleetId: state.fleetId, planetId: pid, hours: hrs }),
        demoFn: async () => { state.dockedPlanetId = pid; logTx(`已停泊於星球 #${pid}（${hrs} 小時）`); },
      });
    });
  });
  body.querySelectorAll("[data-planet-undock]").forEach((btn) => {
    btn.addEventListener("click", () => {
      runGuardedAction("PlanetManager.undock", {
        liveFn: () => sendPlanetUndock({ provider: state.provider, from: state.account, planetManager: modAddr("PLANET_MANAGER"), fleetId: state.fleetId }),
        demoFn: async () => { state.dockedPlanetId = null; logTx("已解除停泊，返回深空"); },
      });
    });
  });
}

function renderSectorOps(body) {
  const sub = state.subtab.sector_ops || "mine";
  const docked = state.planets.find((p) => p.id === state.dockedPlanetId) || (state.dockedPlanetId !== null ? { id: state.dockedPlanetId, name: `星球 #${state.dockedPlanetId}`, hasShipyard: true, shipyardLv: 1, owner: "" } : null);
  const hasRefiningModule = state.ships.some((s) => Boolean(s.hasRefiningModule || s.shipType === 701));
  const isOwner = Boolean(docked && (
    docked.id === state.sovereignPlanetId ||
    (docked.owner && state.account && docked.owner.toLowerCase().includes(state.account.slice(0, 6).toLowerCase()))
  ));

  if (!docked) {
    body.innerHTML = `
      <div class="notice-box warn">目前艦隊位於深空，尚未停泊於星球。</div>
      <div class="notice-box">${hasRefiningModule ? "本艦隊已裝配艦載精煉模組，可於深空待命或停泊星球強化效率。" : "精煉條件：本艦隊未裝配艦載精煉模組，僅可於停泊星球時使用星球精煉廠進行精煉。"}</div>`;
    return;
  }

  if (sub === "build") {
    if (!isOwner && !state.devMode) {
      body.innerHTML = `<div class="notice-box">此據點（${docked.name}）非你所屬，僅星主可進行設施建設與升級。一般訪客仍可切換至「採礦精煉」或「船廠建造」作業。</div>`;
      return;
    }
    body.innerHTML = `
      <div class="notice-box">星主專屬設施建設：興建與升級星球設施需預先投入 FUEL 啟動能源。</div>
      <div class="sec-box">
        <div class="sec-head"><span>${docked.name} · 設施建設</span><span class="mono">星主專屬</span></div>
        <div class="form-row">
          <label>建築線路</label>
          <select id="buildingLineSel">
            <option value="0" ${state.buildingLine === 0 ? "selected" : ""}>採礦場</option>
            <option value="1" ${state.buildingLine === 1 ? "selected" : ""}>精煉廠</option>
            <option value="2" ${state.buildingLine === 2 ? "selected" : ""}>軌道船廠</option>
          </select>
        </div>
        <button class="primary" id="btnUpgradeShipyard" title="消耗 FUEL 與建材升級此星球的選定設施">升級選定設施</button>
      </div>`;
    $("buildingLineSel")?.addEventListener("change", (e) => { state.buildingLine = Number(e.target.value); });
    $("btnUpgradeShipyard")?.addEventListener("click", () => {
      const line = Number($("buildingLineSel").value);
      runGuardedAction("升級星球設施", {
        liveFn: () => sendUpgradeBuilding({ provider: state.provider, from: state.account, planetManager: modAddr("PLANET_MANAGER"), planetId: docked.id, buildingType: line }),
        demoFn: async () => {
          state.resources[0] = Math.max(0, state.resources[0] - 600);
          docked.shipyardLv = (docked.shipyardLv || 0) + 1;
          docked.hasShipyard = true;
          logTx(`${docked.name} 設施線路 #${line} 升級完成`);
        },
      });
    });
  } else if (sub === "mine") {
    body.innerHTML = `
      <div class="notice-box ${hasRefiningModule ? "emerald" : ""}">${hasRefiningModule ? "已裝配艦載精煉模組，可隨時精煉。" : "精煉條件：未裝配精煉模組的艦隊僅可於停泊星球時使用星球精煉廠（目前已停泊，可精煉）。"}</div>
      <div class="sec-box">
        <div class="sec-head"><span>${docked.name} · 採礦與精煉作業</span><span class="mono">一般玩家可用</span></div>
        <div class="kv-grid">
          <div class="kv"><span class="k">執行艦隊</span><span class="v">艦隊 #${state.fleetId}</span></div>
          <div class="kv"><span class="k">停泊據點</span><span class="v">#${docked.id}</span></div>
        </div>
        <div style="display:flex;gap:6px;margin-bottom:8px;">
          <button class="primary" id="btnStartMining" style="flex:1;" title="派遣艦隊於此星球開採矽鐵與振晶原礦">開始採礦</button>
          <button class="emerald" id="btnHarvestMine" style="flex:1;" title="收取目前累積的採礦原礦產出">收取採礦產出</button>
        </div>
        <div class="form-row">
          <label>精煉配方</label>
          <select id="refineRecipeId">
            <option value="0">基礎精煉</option>
            <option value="1">海克斯鋼冶煉</option>
            <option value="2">FUEL 燃料合成</option>
          </select>
          <button class="amber" id="btnStartRefining" title="將原礦送入星球精煉廠合成高階材料或 FUEL">開始精煉</button>
        </div>
      </div>`;
    $("btnStartMining")?.addEventListener("click", () => {
      runGuardedAction("開始採礦", {
        liveFn: () => sendStartMining({ provider: state.provider, from: state.account, planetManager: modAddr("PLANET_MANAGER"), fleetId: state.fleetId, planetId: docked.id }),
        demoFn: async () => { logTx(`艦隊 #${state.fleetId} 已於星球 #${docked.id} 開始採礦`); },
      });
    });
    $("btnStartRefining")?.addEventListener("click", () => {
      const recipeId = Number($("refineRecipeId")?.value || 0);
      runGuardedAction("開始精煉", {
        liveFn: () => sendStartRefining({ provider: state.provider, from: state.account, planetManager: modAddr("PLANET_MANAGER"), fleetId: state.fleetId, planetId: docked.id, recipeId }),
        demoFn: async () => { logTx(`艦隊 #${state.fleetId} 已於星球 #${docked.id} 啟動精煉配方 #${recipeId}`); },
      });
    });
    $("btnHarvestMine")?.addEventListener("click", () => {
      runGuardedAction("收取採礦產出", {
        liveFn: () => sendSettleMining({ provider: state.provider, from: state.account, planetManager: modAddr("PLANET_MANAGER"), fleetId: state.fleetId }),
        demoFn: async () => {
          state.resources[1] += 120; state.resources[2] += 28;
          logTx(`艦隊 #${state.fleetId} 收取採礦產出：矽鐵 +120 / 振晶 +28`);
        },
      });
    });
  } else {
    body.innerHTML = `
      <div class="sec-box">
        <div class="sec-head"><span>${docked.name} · 船廠建造</span><span class="mono">一般玩家可用</span></div>
        <div class="item-list">
          ${[101, 201, 301].map(
            (t) => `
              <div class="item-row">
                <img class="thumb" src="${getShipSprite(t, "base")}" alt="" />
                <div class="item-info">
                  <div class="item-title">${SHIP_SPECS[t].name}</div>
                  <div class="item-sub">造價：500 海克斯鋼</div>
                </div>
                <button class="primary" data-mint-ship="${t}" title="消耗海克斯鋼在軌道船廠建造一艘新艦加入艦隊">建造</button>
              </div>`
          ).join("")}
        </div>
      </div>`;
    body.querySelectorAll("[data-mint-ship]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const t = Number(btn.getAttribute("data-mint-ship"));
        runGuardedAction("船廠建造新艦", {
          liveFn: () => sendBuildShipAtShipyard({ provider: state.provider, from: state.account, shipRegistry: modAddr("SHIP_REGISTRY"), planetId: docked.id, shipType: t }),
          demoFn: async () => {
            const sp = SHIP_SPECS[t];
            const newId = 4000 + state.ships.length + 1;
            state.ships.push({ shipId: newId, shipType: t, durability: Number(sp.maxDur), maxDurability: Number(sp.maxDur), shield: Number(sp.maxShd), maxShield: Number(sp.maxShd), attack: Number(sp.atk), soulbound: false, hasRepairModule: false });
            logTx(`已於 ${docked.name} 建造新艦 #${newId}`);
          },
        });
      });
    });
  }
}

function renderSectorSovereign(body) {
  if (!state.sovereignPlanetId && !state.devMode) {
    body.innerHTML = `<div class="notice-box">你目前尚未持有任何星球主權。探索深空發掘新星球並建立主權後，可於此設定星球的採礦與精煉稅率。</div>`;
    return;
  }
  body.innerHTML = `
    <div class="sec-box">
      <div class="sec-head"><span>星主稅率管理</span><span class="mono">星主專屬</span></div>
      <div class="form-row"><label>星球編號</label><input type="number" id="sovPlanetIdInput" min="1" value="${state.sovereignPlanetId || 1}" /></div>
      <div class="form-row"><label>採礦稅率 %</label><input type="number" id="sovMiningTax" step="0.5" min="0" max="10" value="1.5" /></div>
      <div class="form-row"><label>精煉稅率 %</label><input type="number" id="sovRefineTax" step="0.5" min="0" max="10" value="1.5" /></div>
      <button class="primary" id="btnSaveSovTax" title="更新此星球對訪客收取的採礦與精煉稅率">儲存星主稅率</button>
    </div>`;
  $("btnSaveSovTax")?.addEventListener("click", () => {
    const pid = assertPositiveInt($("sovPlanetIdInput").value, "planetId");
    const mBps = Math.round(Math.max(0, Math.min(10, Number($("sovMiningTax").value || 0))) * 100);
    const rBps = Math.round(Math.max(0, Math.min(10, Number($("sovRefineTax").value || 0))) * 100);
    state.sovereignPlanetId = pid;
    runGuardedAction("調整星主稅率", {
      liveFn: () => sendSetPlanetTaxes({ provider: state.provider, from: state.account, planetManager: modAddr("PLANET_MANAGER"), planetId: pid, miningTaxBps: mBps, refineTaxBps: rBps }),
      demoFn: async () => { logTx(`已調整星球 #${pid} 採礦/精煉稅率為 ${mBps / 100}% / ${rBps / 100}%`); },
    });
  });
}

function renderDetectRadar(body) {
  const step = state.detectWizardStep || 1;
  const scanCost = 50 * state.radarEscalation;
  const tc = drafts.radarDraft.targetCoord;
  const stepsMeta = [
    [1, "1.掃描"],
    [2, "2.挑戰"],
    [3, "3.排陣"],
    [4, "4.揭示"],
    [5, "5.結算"],
  ];

  const stepBar = `
    <div style="display:flex;gap:4px;margin-bottom:10px;flex-wrap:wrap;">
      ${stepsMeta.map(([n, lbl]) => `<button class="${step === n ? "primary" : ""}" data-wiz-step="${n}" style="flex:1;padding:4px 6px;font-size:11px;" title="切換至戰鬥流程步驟 ${lbl}">${lbl}</button>`).join("")}
    </div>`;

  let stepContent = "";
  if (step === 1) {
    stepContent = `
      <div class="sec-box">
        <div class="sec-head"><span>步驟 1 · 星區主動掃描</span><span class="mono">熱度倍率 ×${state.radarEscalation}</span></div>
        <div class="notice-box" style="margin-bottom:6px;">掃描目前所在星區或鄰近空域以偵測敵方艦隊訊號，偵測成功後將自動引導進入「步驟 2 · 挑戰」。</div>
        <div class="form-row">
          <label>掃描模式</label>
          <select id="radRangeMode">
            <option value="0" ${drafts.radarDraft.rangeMode === 0 ? "selected" : ""}>單星區精掃</option>
            <option value="1" ${drafts.radarDraft.rangeMode === 1 ? "selected" : ""}>鄰域廣域掃描</option>
          </select>
        </div>
        <div class="form-row">
          <label>最低艦級</label>
          <select id="radMinTier">
            <option value="1" ${drafts.radarDraft.minTier === 1 ? "selected" : ""}>T1 以上</option>
            <option value="2" ${drafts.radarDraft.minTier === 2 ? "selected" : ""}>T2 以上</option>
            <option value="3" ${drafts.radarDraft.minTier === 3 ? "selected" : ""}>T3 以上</option>
          </select>
        </div>
        <button class="primary" id="btnRunScan" style="width:100%;" title="消耗 FUEL 發射雷達脈衝搜尋同星區艦隊">發射雷達掃描（消耗 ${scanCost} FUEL）</button>
      </div>`;
  } else if (step === 2) {
    stepContent = `
      <div class="sec-box">
        <div class="sec-head"><span>步驟 2 · 鎖定並發起挑戰（${state.scannedTargets.length} 目標）</span><span class="mono">接戰</span></div>
        <div class="item-list">
          ${state.scannedTargets.map(
            (t) => `
              <div class="item-row">
                <div class="item-info">
                  <div class="item-title">艦隊 #${t.fleetId} · ${t.tier} (${t.shipCount} 艘)</div>
                  <div class="item-sub">星區 ${t.sector} · ${t.estCargo}</div>
                </div>
                <button class="danger" data-challenge-scanned="${t.fleetId}" title="對已掃描的艦隊發起交戰挑戰並進入排陣">發起挑戰</button>
              </div>`
          ).join("") || '<div class="item-sub">尚無掃描目標，請先回到「1.掃描」搜尋星區。</div>'}
        </div>
      </div>
      <div class="sec-box">
        <div class="sec-head"><span>進階：指定座標直襲</span><span class="mono">將公開己方座標</span></div>
        <div class="form-row"><label>目標指揮官</label><input type="text" id="dirTargetAddr" value="${drafts.radarDraft.targetAddr}" /></div>
        <div class="coord-inputs">
          <div class="coord-field"><span>目標 X</span><input type="number" id="dirTx" min="0" max="65535" value="${tc[0]}" /></div>
          <div class="coord-field"><span>目標 Y</span><input type="number" id="dirTy" min="0" max="65535" value="${tc[1]}" /></div>
          <div class="coord-field"><span>目標 Z</span><input type="number" id="dirTz" min="0" max="65535" value="${tc[2]}" /></div>
        </div>
        <button class="amber" id="btnDirectChallenge" title="對已知座標直接發起奇襲（會公開我方目前座標）">指定座標發起挑戰</button>
      </div>`;
  } else if (step === 3) {
    stepContent = `
      <div class="sec-box">
        <div class="sec-head"><span>步驟 3 · 戰術排陣提交</span><span class="mono">戰役 #${drafts.combatDraft.activeChallengeId || "待建立"}</span></div>
        <div class="notice-box" style="margin-bottom:8px;">進入戰術指揮台編排艦隻出戰順序與目標鎖定，並以密文提交排陣。</div>
        <button class="primary" id="btnOpenBattleStep3" style="width:100%;" title="開啟對角戰術指揮台設定艦隊陣型並提交排陣">開啟戰術指揮台進行排陣</button>
      </div>`;
  } else if (step === 4) {
    stepContent = `
      <div class="sec-box">
        <div class="sec-head"><span>步驟 4 · 揭示雙方陣型</span><span class="mono">戰役 #${drafts.combatDraft.activeChallengeId || "待建立"}</span></div>
        <div class="notice-box" style="margin-bottom:8px;">雙方皆提交排陣後，於戰術指揮台揭示我方陣型以進入交火判定。</div>
        <button class="amber" id="btnOpenBattleStep4" style="width:100%;" title="開啟戰術指揮台揭示已提交的艦隊陣型">開啟戰術指揮台揭示陣型</button>
      </div>`;
  } else {
    stepContent = `
      <div class="sec-box">
        <div class="sec-head"><span>步驟 5 · 戰役結算與戰利品</span><span class="mono">戰役 #${drafts.combatDraft.activeChallengeId || "待建立"}</span></div>
        <div class="notice-box emerald" style="margin-bottom:8px;">雙方揭示完成或對方逾時未回應時，開啟戰術指揮台執行戰鬥結算、取回保證金與戰利品。</div>
        <button class="emerald" id="btnOpenBattleStep5" style="width:100%;" title="開啟戰術指揮台完成最終戰鬥結算">開啟戰術指揮台結算戰役</button>
      </div>`;
  }

  const evadePanel = `
    <div class="sec-box">
      <div class="sec-head"><span>防禦反制：雷達隱匿閃避</span><span class="mono">${state.incomingChallenge ? "偵測到鎖定" : "待命"}</span></div>
      <div class="form-row">
        <label>挑戰編號</label>
        <input type="number" id="evadeChallengeId" min="1" value="${drafts.combatDraft.activeChallengeId || 1}" />
        <button class="emerald" id="btnRespondRadarPing" title="在不公開我方座標的前提下，證明我方不在敵方掃描半徑內以解除鎖定">發送隱匿閃避</button>
      </div>
    </div>`;

  body.innerHTML = `${stepBar}${stepContent}${evadePanel}`;

  body.querySelectorAll("[data-wiz-step]").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.detectWizardStep = Number(btn.getAttribute("data-wiz-step"));
      renderWorkCard();
    });
  });

  $("radRangeMode")?.addEventListener("change", (e) => { drafts.radarDraft.rangeMode = Number(e.target.value); });
  $("radMinTier")?.addEventListener("change", (e) => { drafts.radarDraft.minTier = Number(e.target.value); });

  $("btnRunScan")?.addEventListener("click", () => {
    runGuardedAction("雷達掃描", {
      liveFn: async () => {
        const res = await sendScanSector({ provider: state.provider, from: state.account, combatRadar: modAddr("COMBAT_RADAR"), fleetId: state.fleetId, scanCenter: state.coord, rangeMode: drafts.radarDraft.rangeMode, minTier: drafts.radarDraft.minTier });
        state.detectWizardStep = 2;
        return res;
      },
      demoFn: async () => {
        state.resources[0] = Math.max(0, state.resources[0] - scanCost);
        state.radarEscalation = Math.min(16, state.radarEscalation * 2);
        state.detectWizardStep = 2;
        logTx(`完成星區 ${fmtSector(state.coord)} 掃描，已進入挑戰階段`);
      },
    });
  });

  body.querySelectorAll("[data-challenge-scanned]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const fid = Number(btn.getAttribute("data-challenge-scanned"));
      runGuardedAction("發起交戰挑戰", {
        liveFn: async () => {
          const res = await sendChallengeScannedTarget({ provider: state.provider, from: state.account, combatRadar: modAddr("COMBAT_RADAR"), fleetId: state.fleetId, targetFleetId: fid });
          if (res.challengeId) drafts.combatDraft.activeChallengeId = res.challengeId;
          state.detectWizardStep = 3;
          openBattleOverlay();
          return res;
        },
        demoFn: async () => { state.detectWizardStep = 3; logTx(`已對目標艦隊 #${fid} 發起交戰`); openBattleOverlay(); },
      });
    });
  });

  $("btnDirectChallenge")?.addEventListener("click", () => {
    const addr = assertValidAddress($("dirTargetAddr").value, "targetAddr");
    const targetCoord = assertValidCoord([$("dirTx").value, $("dirTy").value, $("dirTz").value], "targetCoord");
    drafts.radarDraft.targetAddr = addr;
    drafts.radarDraft.targetCoord = targetCoord;
    requireAutopilotConfirm(`動作：對座標 (${targetCoord.join(",")}) 發起指定直襲。`, () => {
      runGuardedAction("指定座標直襲", {
        liveFn: async () => {
          const res = await sendChallengeTarget({
            provider: state.provider,
            from: state.account,
            combatRadar: modAddr("COMBAT_RADAR"),
            fleetId: state.fleetId,
            targetAddr: addr,
            scannerCoord: state.coord,
            scannerSalt: state.salt,
            targetCoord,
          });
          markCoordExposed("指定座標直襲");
          state.detectWizardStep = 3;
          openBattleOverlay();
          return res;
        },
        demoFn: async () => { markCoordExposed("指定座標直襲"); state.detectWizardStep = 3; logTx("已發起指定直襲"); openBattleOverlay(); },
      });
    });
  });

  ["btnOpenBattleStep3", "btnOpenBattleStep4", "btnOpenBattleStep5"].forEach((id) => {
    $(id)?.addEventListener("click", () => openBattleOverlay());
  });

  $("btnRespondRadarPing")?.addEventListener("click", () => {
    const cid = assertPositiveInt($("evadeChallengeId")?.value, "challengeId");
    runGuardedAction("隱匿閃避", {
      proveFn: async () => {
        const params = await fetchRadarChallengeParams({
          provider: state.provider,
          combatRadar: modAddr("COMBAT_RADAR"),
          challengeId: cid,
        });
        const coordHash = state.rawCoordHash || params.targetCoordHashSnapshot;
        const inputs = buildRadarEvadeCircuitInputs({
          coordHash,
          scanCenter: params.scanCenter,
          radiusSq: params.radiusSq,
          challengeId: cid,
          coord: state.coord,
          salt: state.salt,
        });
        logTx(`[隱匿計算] 正在產生戰役 #${cid} 隱匿閃避驗證…`);
        const proofOut = await proveCircuitWasm({ circuitName: "radar_evade", inputs, timeoutMs: 120_000 });
        return { proofHex: proofOut.proofHex, challengeId: cid };
      },
      liveFn: async (proofCtx) => sendRespondRadarPing({
        provider: state.provider,
        from: state.account,
        combatRadar: modAddr("COMBAT_RADAR"),
        challengeId: proofCtx.challengeId,
        proof: proofCtx.proofHex,
      }),
      demoFn: async () => {
        state.incomingChallenge = null;
        logTx(`已送出戰役 #${cid} 隱匿閃避回應`);
      },
    });
  });
}

function renderAllianceEmblem(body) {
  body.innerHTML = `
    <div class="notice-box">無預設陣營設定：聯盟紋章與識別為玩家自組組織之離鏈協定設定。</div>
    <div class="sec-box">
      <div class="sec-head"><span>組織識別與紋章</span><span class="mono">${state.alliance.tag} · ${state.alliance.members} 成員</span></div>
      <div class="emblem-grid">
        ${[1, 2, 3, 4].map((i) => `<div class="emblem-card ${state.alliance.emblemId === i ? "selected" : ""}" data-emblem="${i}"><img src="${getEmblemSprite(i)}" alt="" /><span class="mono" style="font-size:10px;">紋章 0${i}</span></div>`).join("")}
      </div>
    </div>`;
  body.querySelectorAll("[data-emblem]").forEach((el) => el.addEventListener("click", () => { state.alliance.emblemId = Number(el.getAttribute("data-emblem")); renderWorkCard(); }));
}

function renderAllianceGov(body) {
  body.innerHTML = `
    <div class="sec-box">
      <div class="sec-head"><span>聯盟治理提案</span><span class="mono">${state.alliance.name}</span></div>
      <div class="item-list">
        ${state.alliance.proposals.map((p) => `<div class="item-row"><div class="item-info"><div class="item-title">${p.id} · ${p.title}</div><div class="item-sub">贊成 ${p.yes} / 反對 ${p.no} · ${p.status}</div></div><button class="primary" data-vote="${p.id}" ${p.status !== "表決中" ? "disabled" : ""}>贊成</button></div>`).join("")}
      </div>
    </div>`;
  body.querySelectorAll("[data-vote]").forEach((btn) => btn.addEventListener("click", () => { const prop = state.alliance.proposals.find((x) => x.id === btn.getAttribute("data-vote")); if (prop) { prop.yes += 1; prop.status = "已投票"; } renderWorkCard(); }));
}

function renderSysPrefs(body) {
  body.innerHTML = `
    <div class="sec-box">
      <div class="sec-head"><span>星圖顯示偏好</span><span class="mono">DISPLAY</span></div>
      <div class="form-row"><label>艦隊標記</label><select id="prefFleetMode"><option value="flagship" ${state.prefs.fleetRenderMode === "flagship" ? "selected" : ""}>主艦圖像</option><option value="dot" ${state.prefs.fleetRenderMode === "dot" ? "selected" : ""}>純圓點標記</option></select></div>
      <div class="form-row"><label>動態特效</label><select id="prefMotion"><option value="normal" ${!state.prefs.reducedMotion ? "selected" : ""}>標準</option><option value="reduced" ${state.prefs.reducedMotion ? "selected" : ""}>低動態模式</option></select></div>
    </div>`;
  $("prefFleetMode")?.addEventListener("change", (e) => { state.prefs.fleetRenderMode = e.target.value; });
  $("prefMotion")?.addEventListener("change", (e) => { state.prefs.reducedMotion = e.target.value === "reduced"; document.body.classList.toggle("reduced-motion", state.prefs.reducedMotion); });
}

function renderSysKeys(body) {
  const passSource = state.vaultPassphrase ? "本機記憶體已輸入密碼" : "尚未輸入（已鎖定）";
  const vaultStatus = state.secretVerified ? "已解鎖且與星網同步" : state.vaultPassphrase ? "已解鎖／待同步" : "已鎖定";
  body.innerHTML = `
    <div class="sec-box">
      <div class="sec-head"><span>艦隊座標保險箱</span><span class="mono" style="color:${state.secretVerified ? "var(--accent-emerald)" : "var(--accent-amber)"};">${vaultStatus}</span></div>
      <div class="notice-box" style="margin-bottom:8px;line-height:1.6;">
        <b>用途說明：</b>艦隊在深空的真實座標僅以高強度加密保存於你的裝置中，星網不會公開你的位置。每次躍遷或更換裝置前，請務必牢記保險箱密碼並妥善匯出備份檔，避免座標遺失導致艦隊受困。
      </div>
      <div class="kv-grid">
        <div class="kv"><span class="k">隱匿狀態</span><span class="v" style="color:${state.coordExposed ? "var(--accent-crimson)" : "var(--accent-emerald)"};">${state.coordExposed ? "座標已公開" : "隱匿保護中"}</span></div>
        <div class="kv"><span class="k">密碼來源</span><span class="v">${passSource}</span></div>
        <div class="kv"><span class="k">自動閃避副官</span><span class="v">${state.radarDelegateActive ? "啟用中" : "已停用"}</span></div>
        <div class="kv"><span class="k">儲存環境</span><span class="v">${isTauriRuntime() ? "桌面端安全金庫" : "瀏覽器加密儲存"}</span></div>
      </div>
      <div class="form-row">
        <label>保險箱密碼</label>
        <input type="password" id="vaultPassphraseInput" placeholder="輸入至少 4 字元密碼（僅暫存於本機記憶體）" value="" />
        <button class="primary" id="btnUnlockVault" title="輸入密碼解鎖既有座標紀錄，或將目前座標加密存入保險箱">解鎖／存檔</button>
      </div>
      <div style="display:flex;gap:6px;margin-bottom:6px;">
        <button class="emerald" id="btnExportFleetSecret" style="flex:1;" title="匯出加密後的座標備份檔，可用於其他裝置還原">匯出加密備份</button>
        <button class="amber" id="btnImportFleetSecret" style="flex:1;" title="貼上加密備份並以密碼還原艦隊座標">匯入還原座標</button>
      </div>
      <textarea id="fleetSecretJsonBox" rows="3" placeholder="在此貼上加密備份文字（絕不顯示明文座標）…" style="width:100%;font-family:monospace;font-size:11px;background:rgba(0,0,0,0.35);color:var(--text-primary);border:1px solid var(--border);border-radius:4px;padding:6px;"></textarea>
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>自動閃避副官設定</span><span class="mono">${state.radarDelegateActive ? "ON" : "OFF"}</span></div>
      <div class="form-row"><label>副官識別碼</label><input type="text" id="delegateAddrInput" value="${state.delegateAddr}" /></div>
      <div style="display:flex;gap:6px;">
        <button class="primary" id="btnSetDelegate" style="flex:1;" title="授權副官帳號在離線時協助發送雷達隱匿閃避">啟用副官委託</button>
        <button id="btnClearDelegate" title="撤銷目前的副官自動閃避授權">撤銷委託</button>
      </div>
    </div>`;

  $("btnSetDelegate")?.addEventListener("click", () => {
    const addr = assertValidAddress($("delegateAddrInput").value, "delegateAddr");
    state.delegateAddr = addr;
    runGuardedAction("設定自動閃避副官", {
      liveFn: () => sendSetRadarDelegate({ provider: state.provider, from: state.account, fleetRegistry: modAddr("FLEET_REGISTRY"), fleetId: state.fleetId, delegateAddr: addr }),
      demoFn: async () => { state.radarDelegateActive = true; logTx("已啟用自動閃避副官"); },
    });
  });
  $("btnClearDelegate")?.addEventListener("click", () => {
    runGuardedAction("撤銷自動閃避副官", {
      liveFn: () => sendSetRadarDelegate({ provider: state.provider, from: state.account, fleetRegistry: modAddr("FLEET_REGISTRY"), fleetId: state.fleetId, delegateAddr: "0x0000000000000000000000000000000000000000" }),
      demoFn: async () => { state.radarDelegateActive = false; logTx("已撤銷自動閃避副官"); },
    });
  });

  $("btnUnlockVault")?.addEventListener("click", async () => {
    try {
      const pass = ($("vaultPassphraseInput")?.value || "").trim();
      if (pass.length < 4) throw new Error("保險箱密碼至少需 4 字元");
      state.vaultPassphrase = pass;
      if (state.fleetId > 0 && hasEncryptedFleetSecret({ chainId: state.chainId, account: state.account, fleetId: state.fleetId })) {
        const rec = await loadFleetSecretEncrypted({ chainId: state.chainId, account: state.account, fleetId: state.fleetId, passphrase: pass });
        state.coord = [...rec.coord];
        state.salt = rec.salt;
        usedSalts.add(rec.salt);
        logTx(`[保險箱] 已解密載入艦隊 #${rec.fleetId} 座標紀錄。`);
      } else if (state.fleetId > 0) {
        await saveFleetSecretEncrypted({ chainId: state.chainId, account: state.account, fleetId: state.fleetId, coord: state.coord, salt: state.salt, coordHash: state.rawCoordHash || "", passphrase: pass });
        logTx(`[保險箱] 已加密保存艦隊 #${state.fleetId} 座標紀錄。`);
      }
      if (isLive()) await refreshLiveChainState();
      renderAll();
    } catch (e) {
      state.vaultPassphrase = null;
      logTx(`[保險箱失敗] ${e.message}`);
      renderAll();
    }
  });

  $("btnExportFleetSecret")?.addEventListener("click", async () => {
    try {
      const pass = ($("vaultPassphraseInput")?.value || "").trim() || state.vaultPassphrase || ensureVaultPassphrase();
      state.vaultPassphrase = pass;
      if (state.fleetId > 0 && !hasEncryptedFleetSecret({ chainId: state.chainId, account: state.account, fleetId: state.fleetId })) {
        await saveFleetSecretEncrypted({ chainId: state.chainId, account: state.account, fleetId: state.fleetId, coord: state.coord, salt: state.salt, coordHash: state.rawCoordHash || "", passphrase: pass });
      }
      const json = exportFleetSecretBackup({ chainId: state.chainId, account: state.account, fleetId: state.fleetId });
      const box = $("fleetSecretJsonBox");
      if (box) box.value = json;
      logTx("[保險箱] 已匯出加密備份（不含明文座標）。");
    } catch (e) {
      logTx(`[保險箱匯出失敗] ${e.message}`);
    }
  });

  $("btnImportFleetSecret")?.addEventListener("click", async () => {
    try {
      const raw = ($("fleetSecretJsonBox")?.value || "").trim();
      const pass = ($("vaultPassphraseInput")?.value || "").trim() || state.vaultPassphrase || ensureVaultPassphrase("請輸入此備份檔的保險箱密碼：");
      const rec = await importFleetSecretBackup(raw, pass);
      state.vaultPassphrase = pass;
      state.coord = [...rec.coord];
      state.salt = rec.salt;
      usedSalts.add(rec.salt);
      logTx(`[保險箱] 已還原艦隊 #${rec.fleetId} 座標，正在同步星網狀態…`);
      if (isLive()) await refreshLiveChainState();
      renderAll();
    } catch (e) {
      logTx(`[保險箱匯入失敗] ${e.message}`);
    }
  });
}

function renderSysDiag(body) {
  const showGmConsole = Boolean(state.isGM || (!isLive() && state.devMode));
  const gmPanel = showGmConsole ? `
    <div class="sec-box" style="border-color:rgba(251,191,36,0.45);">
      <div class="sec-head"><span>GM 救援控制台</span><span class="mono" style="color:var(--accent-amber);">管理員權限</span></div>
      <div class="notice-box warn" style="margin-bottom:8px;">僅限 GM 主管理員使用：用於救援座標遺失、FUEL 歸零受困、躍遷或交易鎖定卡死之艦隊。</div>
      <div class="form-row">
        <label>補充 FUEL</label>
        <input type="text" id="gmFuelTo" placeholder="受援指揮官地址 0x..." value="${state.account}" />
        <input type="number" id="gmFuelAmt" min="1" value="500" style="max-width:80px;" />
        <button class="emerald" id="btnGmGrantFuel" title="[GM] 直接發放 FUEL 給指定受困帳號">發放</button>
      </div>
      <div class="form-row">
        <label>重置艦隊座標</label>
        <input type="number" id="gmResetFleetId" min="1" value="${state.fleetId || 1}" style="max-width:72px;" />
        <input type="number" id="gmResetX" min="0" max="65535" value="32768" style="max-width:72px;" />
        <input type="number" id="gmResetY" min="0" max="65535" value="32768" style="max-width:72px;" />
        <input type="number" id="gmResetZ" min="0" max="65535" value="32768" style="max-width:72px;" />
        <button class="amber" id="btnGmResetCoord" title="[GM] 重置遺失座標艦隊的位置至指定座標（預設回寂靜港）">重置座標</button>
      </div>
      <div class="form-row">
        <label>強制結算躍遷</label>
        <input type="number" id="gmMoveFleetId" min="1" value="${state.fleetId || 1}" style="max-width:90px;" />
        <button id="btnGmForceMove" title="[GM] 強制結算卡死的空間躍遷">結算躍遷</button>
        <button id="btnGmForceTow" title="[GM] 強制完成卡死的拖曳返港">完成拖曳</button>
      </div>
      <div class="form-row">
        <label>解除鎖定</label>
        <input type="number" id="gmUnlockId" min="1" value="1" style="max-width:90px;" />
        <button id="btnGmRefundBattle" title="[GM] 強制結束異常戰役並退還雙方保證金">退戰鬥保證金</button>
        <button id="btnGmUnstakeShip" title="[GM] 強制解除卡死的採礦艦隻鎖定">解採礦鎖</button>
        <button id="btnGmRecallPort" title="[GM] 強制召回寂靜港派遣艦隻並結算 FUEL">召回派遣</button>
      </div>
      <div class="form-row">
        <label>解鎖市場託管</label>
        <input type="number" id="gmOrderId" min="1" value="1" style="max-width:90px;" />
        <select id="gmOrderMode"><option value="sector">星區掛單</option><option value="deepspace">深空掛單</option></select>
        <button id="btnGmCancelOrder" title="[GM] 強制撤銷卡死的市場託管掛單並退還物資">退還託管</button>
      </div>
    </div>` : "";

  const devPanels = state.devMode ? `
    <div class="sec-box">
      <div class="sec-head"><span>[工程] 連線診斷與自檢</span><span class="mono">${state.connectionMode}</span></div>
      <div class="kv-grid">
        <div class="kv"><span class="k">介面校驗</span><span class="v" style="color:${state.abiOk ? "var(--accent-emerald)" : "var(--accent-crimson)"};">${state.abiOk ? `OK (${state.abiCount})` : "FAIL"}</span></div>
        <div class="kv"><span class="k">座標校驗</span><span class="v" style="color:${state.poseidon2LiveVerified ? "var(--accent-emerald)" : "var(--accent-crimson)"};">${isLive() ? (state.poseidon2LiveVerified ? "通過" : "阻斷") : "待連線"}</span></div>
        <div class="kv"><span class="k">節點編號</span><span class="v">#${state.chainId}</span></div>
        <div class="kv"><span class="k">GM 身分</span><span class="v">${state.isGM ? "是" : "否"}</span></div>
      </div>
      <div class="form-row"><label>節點網址</label><input type="text" id="diagRpcUrl" value="${state.rpcUrl}" /><button id="btnConnectRpc" title="[工程] 以唯讀節點網址連線">連線節點</button></div>
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>[測試] 模擬演練工具</span><span class="mono">QA ONLY</span></div>
      <div style="display:flex;gap:6px;flex-wrap:wrap;">
        <button class="amber" id="btnTriggerChallenge" title="[測試] 模擬遭遇敵方艦隊挑戰" ${isLive() ? "disabled" : ""}>[測試] 模擬遭受挑戰</button>
        <button id="btnTogglePause" title="[測試] 切換星域全域暫停狀態" ${isLive() ? "disabled" : ""}>[測試] ${state.worldPaused ? "解除暫停" : "模擬世界暫停"}</button>
      </div>
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>[工程] 指令鎖恢復</span><span class="mono">${txLock.state}</span></div>
      <div style="display:flex;gap:6px;flex-wrap:wrap;">
        <button class="cyan" id="btnReconcileTxLock" title="[工程] 查詢回執以解除未確認狀態" ${txLock.state === "BROADCAST_UNKNOWN" ? "" : "disabled"}>查詢回執恢復</button>
        <button class="amber" id="btnForceUnlockTxLock" title="[工程] 人工確認完成後強制解鎖" ${txLock.state === "BROADCAST_UNKNOWN" ? "" : "disabled"}>強制解除鎖定</button>
      </div>
    </div>
    <div class="sec-box">
      <div class="sec-head"><span>[工程] 系統日誌</span><span class="mono">${state.txLogs.length} 筆</span></div>
      <div class="diag-log" id="diagLogBox">${state.txLogs.join("\n") || "尚無紀錄"}</div>
    </div>` : "";

  body.innerHTML = `
    <div class="sec-box">
      <div class="sec-head"><span>[正式] 帳號與星網連線</span><span class="mono">${isLive() ? "已連線" : "模擬演練"}</span></div>
      <div class="kv-grid">
        <div class="kv"><span class="k">指揮官帳號</span><span class="v">${isReadOnly() ? "唯讀觀測模式" : `${state.account.slice(0, 8)}…${state.account.slice(-4)}`}</span></div>
        <div class="kv"><span class="k">星網狀態</span><span class="v">${isLive() ? "已連線至深空星網" : "離線模擬演練"}</span></div>
      </div>
      <div style="display:flex;gap:6px;flex-wrap:wrap;">
        <button class="primary" id="btnConnectWallet" title="[正式] 連結瀏覽器登入外掛以進入正式星域">登入指揮官帳號</button>
        <button class="emerald" id="btnConnectWalletConnect" title="[正式] 使用行動裝置掃描 QR Code 登入">行動裝置掃碼登入</button>
        <button id="btnDisconnectWalletConnect" title="[正式] 中斷目前的行動裝置登入連線" ${getActiveWcProvider() ? "" : "disabled"}>中斷掃碼連線</button>
        <button id="btnRefreshLive" title="[正式] 立即與星網重新同步艦隊與資源狀態" ${!isLive() ? "disabled" : ""}>同步最新狀態</button>
      </div>
    </div>
    ${gmPanel}
    <div style="display:flex;justify-content:flex-end;margin-bottom:6px;">
      <button id="btnToggleDevMode" style="font-size:11px;opacity:0.75;" title="顯示或隱藏開發者工程診斷與測試工具">${state.devMode ? "隱藏工程／測試介面" : "開啟工程／測試介面"}</button>
    </div>
    ${devPanels}`;

  $("btnToggleDevMode")?.addEventListener("click", () => {
    state.devMode = !state.devMode;
    renderWorkCard();
  });
  $("btnConnectRpc")?.addEventListener("click", () => {
    state.rpcUrl = $("diagRpcUrl")?.value.trim() || "http://127.0.0.1:8545";
    connectProvider(createJsonRpcProvider(state.rpcUrl), `節點 ${state.rpcUrl}`);
  });
  $("btnConnectWallet")?.addEventListener("click", () => {
    if (!window.ethereum) { logTx("偵測不到瀏覽器登入外掛，請改用行動裝置掃碼登入"); renderWorkCard(); return; }
    connectProvider(window.ethereum, "瀏覽器帳號");
  });
  $("btnConnectWalletConnect")?.addEventListener("click", async () => {
    try {
      let pid = getSavedWcProjectId();
      if (!pid) {
        pid = (window.prompt("請輸入行動掃碼連線 Project ID：", "") || "").trim();
      }
      if (!pid) { logTx("已取消掃碼連線"); return; }
      const rpcUrl = ($("diagRpcUrl")?.value || "").trim() || DEFAULT_BASE_SEPOLIA_RPC;
      logTx("正在開啟行動裝置掃碼視窗…");
      const wc = await connectWalletConnect({ projectId: pid, rpcUrl });
      await connectProvider(wc, "行動裝置掃碼");
    } catch (e) {
      logTx(`[連線失敗] ${e.message}`);
      renderAll();
    }
  });
  $("btnDisconnectWalletConnect")?.addEventListener("click", async () => {
    await disconnectWalletConnect();
    invalidateLiveSession("已手動中斷行動裝置連線");
  });
  $("btnReconcileTxLock")?.addEventListener("click", async () => {
    try {
      const r = await txLock.reconcileBroadcastUnknown(state.provider);
      logTx(`[恢復] 結果=${r.status}`);
      if (r.resolved && isLive()) await refreshLiveChainState().catch(() => {});
    } catch (e) {
      logTx(`[恢復失敗] ${e.message}`);
    }
    renderAll();
  });
  $("btnForceUnlockTxLock")?.addEventListener("click", () => {
    txLock.forceResetAfterAudit();
    logTx("[工程] 已強制解除指令鎖定");
    renderAll();
  });
  $("btnRefreshLive")?.addEventListener("click", async () => {
    try { await refreshLiveChainState(); logTx("已完成最新星網狀態同步"); } catch (e) { logTx(`[同步失敗] ${e.message}`); }
    renderAll();
  });
  $("btnTriggerChallenge")?.addEventListener("click", () => {
    const winSec = computeEscapeWindowSec(3);
    state.incomingChallenge = { challengeId: 42, attackerShips: 3, escapeWindowSec: winSec, remainingSec: winSec, stage: "ESCAPE" };
    renderAll();
  });
  $("btnTogglePause")?.addEventListener("click", () => {
    state.worldPaused = !state.worldPaused;
    logTx(`星域暫停狀態：${state.worldPaused ? "已暫停" : "正常運行"}`);
    renderAll();
  });

  // GM Rescue Console handlers (#10, #17)
  $("btnGmGrantFuel")?.addEventListener("click", () => {
    const to = assertValidAddress($("gmFuelTo")?.value, "gmFuelTo");
    const amt = assertPositiveInt($("gmFuelAmt")?.value, "gmFuelAmt");
    runGuardedAction("GM 發放 FUEL", {
      liveFn: () => sendGMGrantFuel({ provider: state.provider, from: state.account, resourceVault: modAddr("RESOURCE_VAULT"), to, amountUnits: amt }),
      demoFn: async () => { state.resources[0] = Number(state.resources[0] || 0) + amt; logTx(`[GM] 已發放 +${amt} FUEL 給 ${to.slice(0, 10)}…`); },
    });
  });
  $("btnGmResetCoord")?.addEventListener("click", () => {
    const fid = assertPositiveInt($("gmResetFleetId")?.value, "gmResetFleetId");
    const coord = assertValidCoord([$("gmResetX")?.value, $("gmResetY")?.value, $("gmResetZ")?.value], "gmResetCoord");
    const newSectorId = coordToSector(coord);
    runGuardedAction("GM 重置艦隊座標", {
      liveFn: async () => {
        const rescueSalt = generateBrowserFreshSalt(usedSalts);
        const newCoordHash = await hashCoordOnChain({ provider: state.provider, poseidon2Hasher: modAddr("POSEIDON2_HASHER"), coord, salt: rescueSalt });
        return sendGMResetFleetCoord({ provider: state.provider, from: state.account, fleetRegistry: modAddr("FLEET_REGISTRY"), fleetId: fid, newCoordHash, newSectorId });
      },
      demoFn: async () => { rotateSaltAfterMove(coord); logTx(`[GM] 已將艦隊 #${fid} 重置至 (${coord.join(",")})`); },
    });
  });
  $("btnGmForceMove")?.addEventListener("click", () => {
    const fid = assertPositiveInt($("gmMoveFleetId")?.value, "gmMoveFleetId");
    runGuardedAction("GM 強制結算躍遷", {
      liveFn: () => sendGMForceFinalizePendingMove({ provider: state.provider, from: state.account, navigationEngine: modAddr("NAVIGATION_ENGINE"), fleetId: fid }),
      demoFn: async () => { state.hasPendingMove = false; state.pendingMove = null; logTx(`[GM] 已強制結算艦隊 #${fid} 的卡死躍遷`); },
    });
  });
  $("btnGmForceTow")?.addEventListener("click", () => {
    const fid = assertPositiveInt($("gmMoveFleetId")?.value, "gmMoveFleetId");
    runGuardedAction("GM 強制完成拖曳", {
      liveFn: () => sendGMForceCompleteTow({ provider: state.provider, from: state.account, combatRadar: modAddr("COMBAT_RADAR"), fleetId: fid }),
      demoFn: async () => { logTx(`[GM] 已強制完成艦隊 #${fid} 的拖曳`); },
    });
  });
  $("btnGmRefundBattle")?.addEventListener("click", () => {
    const cid = assertPositiveInt($("gmUnlockId")?.value, "gmUnlockId");
    runGuardedAction("GM 退還戰鬥保證金", {
      liveFn: () => sendGMForceRefundBattle({ provider: state.provider, from: state.account, combatEngine: modAddr("COMBAT_ENGINE"), challengeId: cid }),
      demoFn: async () => { state.incomingChallenge = null; logTx(`[GM] 已退還戰役 #${cid} 保證金並解鎖艦隻`); },
    });
  });
  $("btnGmUnstakeShip")?.addEventListener("click", () => {
    const sid = assertPositiveInt($("gmUnlockId")?.value, "gmUnlockId");
    runGuardedAction("GM 解除採礦鎖定", {
      liveFn: () => sendGMForceUnstakeShip({ provider: state.provider, from: state.account, miningStakeManager: modAddr("MINING_STAKE_MANAGER"), shipId: sid }),
      demoFn: async () => { logTx(`[GM] 已強制解除艦隻 #${sid} 的採礦鎖定`); },
    });
  });
  $("btnGmRecallPort")?.addEventListener("click", () => {
    const sid = assertPositiveInt($("gmUnlockId")?.value, "gmUnlockId");
    runGuardedAction("GM 強制召回派遣", {
      liveFn: () => sendGMForceRecallPortDispatch({ provider: state.provider, from: state.account, fuelEconomy: modAddr("FUEL_ECONOMY"), shipId: sid }),
      demoFn: async () => { logTx(`[GM] 已強制召回寂靜港派遣艦隻 #${sid}`); },
    });
  });
  $("btnGmCancelOrder")?.addEventListener("click", () => {
    const oid = assertPositiveInt($("gmOrderId")?.value, "gmOrderId");
    const mode = $("gmOrderMode")?.value || "sector";
    runGuardedAction("GM 解鎖市場託管", {
      liveFn: () => sendGMForceCancelOrder({ provider: state.provider, from: state.account, marketExchange: modAddr("MARKET_EXCHANGE"), orderId: oid, mode }),
      demoFn: async () => { logTx(`[GM] 已強制撤銷 ${mode} 掛單 #${oid} 並退還託管`); },
    });
  });
}

// ─── DIAGONAL DEPTH BATTLE OVERLAY (活俠傳風格 · ZERO TEXT/EMOJI IN STAGE) ───
function openBattleOverlay() {
  state.battleOpen = true;
  $("battleOverlay").classList.add("open");
  $("battleHeaderId").textContent = drafts.combatDraft.activeChallengeId ? `CHALLENGE #${drafts.combatDraft.activeChallengeId}` : "NO ACTIVE CHALLENGE";
  renderBattleView();
  updateMenuHighlights();
}
function closeBattleOverlay() { state.battleOpen = false; $("battleOverlay").classList.remove("open"); updateMenuHighlights(); }

function renderBattleView() {
  const orderedAllies = drafts.combatDraft.orderShipIds.map((id) => state.ships.find((s) => s.shipId === id)).filter(Boolean);

  $("enemyFormation").innerHTML = state.enemyRoster.map((e, idx) => {
    const disabled = isDisabledShip(e.durability, e.maxDurability);
    const st = state.battle.enemyStates[e.shipId] || (disabled ? "low_hp" : "base");
    return `
      <div class="enemy-slot" id="enemySlot_${e.shipId}">
        <div class="slot-leds"><span class="led-dot ${e.shield > 0 ? "cyan" : ""}"></span><span class="led-dot ${disabled ? "danger" : e.durability < e.maxDurability * 0.5 ? "warn" : "on"}"></span></div>
        <img class="ship-sprite" src="${getShipSprite(e.shipType, st)}" alt="" />
        <span class="slot-idx">E${idx + 1}</span>
      </div>`;
  }).join("");

  $("allyFormation").innerHTML = [0, 1, 2, 3].map((slotIdx) => {
    const ship = orderedAllies[slotIdx];
    const isSel = state.battle.selectedAllySlot === slotIdx;
    if (!ship) return `<div class="ally-slot empty ${isSel ? "selected" : ""}" data-ally-slot="${slotIdx}"><span class="slot-idx">+${slotIdx + 1}</span></div>`;
    const disabled = isDisabledShip(ship.durability, ship.maxDurability);
    const st = state.battle.allyStates[ship.shipId] || (disabled ? "low_hp" : "base");
    return `
      <div class="ally-slot ${isSel ? "selected" : ""}" id="allySlot_${ship.shipId}" data-ally-slot="${slotIdx}">
        <div class="slot-leds"><span class="led-dot ${ship.shield > 0 ? "cyan" : ""}"></span><span class="led-dot ${disabled ? "danger" : ship.durability < ship.maxDurability * 0.5 ? "warn" : "on"}"></span></div>
        <img class="ship-sprite" src="${getShipSprite(ship.shipType, st)}" alt="" />
        <span class="slot-idx">A${slotIdx + 1}</span>
      </div>`;
  }).join("");

  $("allyFormation").querySelectorAll("[data-ally-slot]").forEach((el) => {
    el.addEventListener("click", () => {
      const idx = Number(el.getAttribute("data-ally-slot"));
      const curOrder = drafts.combatDraft.orderShipIds;
      if (idx >= curOrder.length) {
        const nextShip = state.ships.find((s) => !curOrder.includes(s.shipId));
        if (nextShip) { curOrder.push(nextShip.shipId); state.battle.selectedAllySlot = curOrder.length - 1; }
      } else if (state.battle.selectedAllySlot !== null && state.battle.selectedAllySlot !== idx && state.battle.selectedAllySlot < curOrder.length) {
        const a = state.battle.selectedAllySlot;
        [curOrder[a], curOrder[idx]] = [curOrder[idx], curOrder[a]];
        state.battle.selectedAllySlot = idx;
      } else {
        state.battle.selectedAllySlot = idx;
      }
      renderBattleView();
    });
  });

  const deposit = Number(computeDepositFuel(orderedAllies));
  const selShip = orderedAllies[state.battle.selectedAllySlot] || orderedAllies[0];
  const sim = state.battle.lastSim;
  const lootPct = sim ? (sim.lootBps / 100).toFixed(1) : "0.0";
  const hasCommit = Boolean(drafts.combatDraft.commitSaltHex);
  const walLabel = drafts.combatDraft.commitSaltWalSaved
    ? "Tauri Vault WAL 已寫入"
    : hasCommit
      ? "僅存於記憶體（重整將遺失，請備份 Salt）"
      : "尚未提交";

  $("battleHud").innerHTML = `
    <div class="sec-box">
      <div class="sec-head"><span>戰局關鍵數值（L1）</span><span class="mono">CHALLENGE #${drafts.combatDraft.activeChallengeId || 0}</span></div>
      <div class="form-row"><label>挑戰 ID</label><input type="number" id="battleChallengeIdInput" min="0" value="${drafts.combatDraft.activeChallengeId || 0}" /></div>
      <div class="kv-grid">
        <div class="kv"><span class="k">FUEL 押金</span><span class="v" style="color:var(--accent-amber);">${deposit} FUEL</span></div>
        <div class="kv"><span class="k">非 FUEL 掠奪</span><span class="v">${lootPct}% (0–50%)</span></div>
        <div class="kv"><span class="k">FUEL 掠奪風險</span><span class="v" style="color:var(--accent-emerald);">0%</span></div>
        <div class="kv"><span class="k">Salt 持久化</span><span class="v" style="color:${drafts.combatDraft.commitSaltWalSaved ? "var(--accent-emerald)" : "var(--accent-amber)"};font-size:10px;">${walLabel}</span></div>
      </div>
    </div>

    <div class="sec-box">
      <div class="sec-head"><span>兵種克制羅盤</span><span class="mono">1.4× 傷害</span></div>
      <div class="counter-box">
        <img src="${getUiSprite("counter_compass")}" alt="" />
        <div class="mono" style="font-size:11px;color:var(--text-secondary);line-height:1.6;">
          101 突擊 → 克 201 護盾<br/>201 護盾 → 克 301 干擾<br/>301 干擾 → 克 101 突擊
        </div>
      </div>
    </div>

    ${selShip ? `
      <div class="sec-box">
        <div class="sec-head"><span>選中艦隻 #${selShip.shipId}</span><span class="mono">${(SHIP_SPECS[selShip.shipType] || { name: "Ship" }).name}</span></div>
        <div class="kv-grid">
          <div class="kv"><span class="k">船體</span><span class="v">${selShip.durability}/${selShip.maxDurability}</span></div>
          <div class="kv"><span class="k">護盾</span><span class="v">${selShip.shield}/${selShip.maxShield}</span></div>
        </div>
        <div class="bar-track"><div class="bar-fill" style="width:${selShip.maxDurability ? Math.round((selShip.durability / selShip.maxDurability) * 100) : 0}%"></div></div>
        <div class="bar-track"><div class="bar-fill shield" style="width:${selShip.maxShield ? Math.round((selShip.shield / selShip.maxShield) * 100) : 0}%"></div></div>
      </div>` : ""}

    <div style="display:grid;grid-template-columns:1fr 1fr;gap:6px;">
      <button class="primary" id="btnCommitBattle">1. 提交排陣 Commit</button>
      <button class="amber" id="btnRevealBattle" ${!hasCommit ? "disabled" : ""}>2. 揭示排陣 Reveal</button>
      <button class="emerald" id="btnSettleBattle">3. 鏈上結算 Settle</button>
      <button class="amber" id="btnResolveTimeout">4. 逾時判定 Timeout</button>
      <button class="danger" id="btnSimulateBattle" style="grid-column:span 2;">格放戰況推演</button>
    </div>

    <div class="sec-box">
      <div class="sec-head"><span>數值戰報紀錄</span><span class="mono">DETERMINISTIC</span></div>
      <div class="diag-log" style="max-height:126px;">${state.battle.logLines.join("\n") || "依序執行 Commit → Reveal → Settle 或格放推演"}</div>
    </div>`;

  $("battleChallengeIdInput")?.addEventListener("change", (e) => {
    drafts.combatDraft.activeChallengeId = Math.max(0, Number(e.target.value || 0));
    $("battleHeaderId").textContent = `CHALLENGE #${drafts.combatDraft.activeChallengeId}`;
  });

  $("btnCommitBattle")?.addEventListener("click", () => {
    const commitSalt = generateBrowserFreshSalt(usedSalts);
    usedSalts.add(commitSalt);
    const bundle = buildFormationCommit(drafts.combatDraft.orderShipIds, commitSalt);
    const cid = assertPositiveInt(drafts.combatDraft.activeChallengeId, "challengeId");
    const ce = modAddr("COMBAT_ENGINE") || "0x0000000000000000000000000000000000000000";

    // H6: Reset stale previous-battle WAL/commit state BEFORE attempting new commit
    drafts.combatDraft.commitSaltWalSaved = false;
    drafts.combatDraft.commitSaltHex = null;

    runGuardedAction("CombatEngine.commitFormation", {
      liveFn: async () => {
        let walPersisted = false;
        if (isTauriRuntime()) {
          const walRes = await tauriVaultSaveCombatSalt({ chainId: state.chainId, combatEngine: ce, challengeId: cid, sideOwner: state.account, payloadJson: JSON.stringify(bundle) });
          walPersisted = Boolean(walRes && (walRes.ok === true || walRes.saved === true || (typeof walRes.path === "string" && walRes.path.trim().length > 0) || (typeof walRes.id === "string" && walRes.id.trim().length > 0)));
          if (!walPersisted) {
            throw new Error("TAURI_VAULT_WAL_UNCONFIRMED: Tauri 保險庫未回傳有效落盤確認，已阻斷 Commit 以免遺失 Salt");
          }
        }
        const res = await sendCommitFormation({ provider: state.provider, from: state.account, combatEngine: ce, challengeId: cid, sortedShipIds: bundle.sortedShipIds, saltHex: commitSalt });
        // Only persist reveal-eligible salt record AFTER on-chain commit confirmation!
        saltStore.save(state.chainId, ce, cid, state.account, { ...bundle, confirmedOnChain: true, commitTxHash: res.txHash });
        drafts.combatDraft.commitSaltHex = commitSalt;
        drafts.combatDraft.commitSaltWalSaved = walPersisted;
        $("battlePhaseLabel").textContent = walPersisted ? "階段：REVEAL（已寫入 Tauri Vault WAL）" : "階段：REVEAL（警告：Salt 僅存於瀏覽器記憶體）";
        return res;
      },
      demoFn: async () => {
        const existing = saltStore.load(state.chainId, ce, cid, state.account);
        if (!existing || existing.confirmedOnChain !== true) {
          saltStore.save(state.chainId, ce, cid, state.account, { ...bundle, confirmedOnChain: false });
        }
        drafts.combatDraft.commitSaltHex = commitSalt;
        drafts.combatDraft.commitSaltWalSaved = false;
        $("battlePhaseLabel").textContent = "階段：REVEAL（DEMO · Salt 僅存於記憶體）";
        logTx(`已建立排陣 Commit（Salt 僅存於瀏覽器記憶體，重整將遺失）`);
      },
    });
  });

  $("btnRevealBattle")?.addEventListener("click", () => {
    const cid = assertPositiveInt(drafts.combatDraft.activeChallengeId, "challengeId");
    const ce = modAddr("COMBAT_ENGINE") || "0x0000000000000000000000000000000000000000";
    const saved = saltStore.load(state.chainId, ce, cid, state.account);
    if (!saved) { logTx("[FAIL] 找不到本地排陣 Salt 紀錄"); return; }
    if (isLive() && saved.confirmedOnChain !== true) {
      logTx("[FAIL] 本地 Salt 尚未於鏈上確認 Commit，已阻斷 Reveal 避免送出未上鏈鹽值");
      return;
    }
    runGuardedAction("CombatEngine.revealFormation", {
      liveFn: () => sendRevealFormation({ provider: state.provider, from: state.account, combatEngine: ce, challengeId: cid, permIndices: saved.permIndices, saltHex: saved.saltHex }),
      demoFn: async () => { $("battlePhaseLabel").textContent = "階段：SETTLE（已完成排陣揭示）"; logTx(`已揭示排陣順序 [${saved.permIndices.join(",")}]`); },
    });
  });

  $("btnSettleBattle")?.addEventListener("click", () => {
    const cid = assertPositiveInt(drafts.combatDraft.activeChallengeId, "challengeId");
    runGuardedAction("CombatEngine.settleCombatBatch", {
      liveFn: () => sendSettleCombatBatch({ provider: state.provider, from: state.account, combatEngine: modAddr("COMBAT_ENGINE"), challengeId: cid, maxSteps: 16 }),
      demoFn: async () => { await playDiagonalBattleSequence(); state.incomingChallenge = null; $("battlePhaseLabel").textContent = "階段：DONE"; logTx(`挑戰 #${cid} 結算完成`); },
    });
  });

  $("btnResolveTimeout")?.addEventListener("click", () => {
    const cid = assertPositiveInt(drafts.combatDraft.activeChallengeId, "challengeId");
    runGuardedAction("CombatEngine.resolveTimeout", {
      liveFn: () => sendResolveTimeout({ provider: state.provider, from: state.account, combatEngine: modAddr("COMBAT_ENGINE"), challengeId: cid }),
      demoFn: async () => { state.incomingChallenge = null; $("battlePhaseLabel").textContent = "階段：TIMEOUT_RESOLVED"; logTx(`挑戰 #${cid} 已完成逾時判勝結算`); },
    });
  });

  $("btnSimulateBattle")?.addEventListener("click", () => playDiagonalBattleSequence());
}

function triggerVfx(imgEl, src, animClass) {
  imgEl.src = src; imgEl.className = "vfx-sprite"; void imgEl.offsetWidth; imgEl.classList.add(animClass);
}

async function playDiagonalBattleSequence() {
  if (state.battle.replaying) return;
  const allies = drafts.combatDraft.orderShipIds.map((id) => state.ships.find((s) => s.shipId === id)).filter(Boolean);
  if (!allies.length) return;
  state.battle.replaying = true;
  const sim = simulateBattlePreview(allies, state.enemyRoster);
  state.battle.lastSim = sim;
  state.battle.logLines = [];
  const vfxAtk = $("vfxAtkImg");
  const vfxHit = $("vfxHitImg");

  for (const pair of sim.pairLogs) {
    const aShip = allies.find((s) => s.shipId === pair.attShipId);
    const eShip = state.enemyRoster.find((s) => s.shipId === pair.defShipId);
    if (!aShip || !eShip) continue;
    state.battle.allyStates[aShip.shipId] = "attack"; renderBattleView();
    $("allySlot_" + aShip.shipId)?.classList.add("lunge-ally");
    triggerVfx(vfxAtk, getVfxSprite(aShip.shipType === 101 ? "atk_101" : aShip.shipType === 201 ? "atk_201" : "atk_301"), "active-atk-ally");
    await new Promise((r) => setTimeout(r, 340));

    state.battle.enemyStates[eShip.shipId] = pair.defAfter.shd > 0 ? "hit_shield" : "hit_hull"; renderBattleView();
    $("enemySlot_" + eShip.shipId)?.classList.add("recoil-hit");
    triggerVfx(vfxHit, getVfxSprite(pair.defAfter.shd > 0 ? "hit_shield" : "hit_hull"), "active-hit-enemy");
    state.battle.logLines.unshift(`[對位 ${pair.pairIndex + 1}] 我方 #${pair.attShipId} → 敵 #${pair.defShipId} 傷 ${pair.dmgA}${pair.attCounter ? " (1.4×)" : ""} | 敵餘 體${pair.defAfter.dur}/盾${pair.defAfter.shd}`);
    await new Promise((r) => setTimeout(r, 380));

    state.battle.allyStates[aShip.shipId] = "base"; state.battle.enemyStates[eShip.shipId] = "attack"; renderBattleView();
    $("enemySlot_" + eShip.shipId)?.classList.add("lunge-enemy");
    triggerVfx(vfxAtk, getVfxSprite(eShip.shipType === 101 ? "atk_101" : eShip.shipType === 201 ? "atk_201" : "atk_301"), "active-atk-enemy");
    await new Promise((r) => setTimeout(r, 340));

    state.battle.allyStates[aShip.shipId] = pair.attAfter.shd > 0 ? "hit_shield" : "hit_hull"; renderBattleView();
    $("allySlot_" + aShip.shipId)?.classList.add("recoil-hit");
    triggerVfx(vfxHit, getVfxSprite(pair.attAfter.shd > 0 ? "hit_shield" : "hit_hull"), "active-hit-ally");
    state.battle.logLines.unshift(`[反擊 ${pair.pairIndex + 1}] 敵方 #${pair.defShipId} → 我 #${pair.attShipId} 傷 ${pair.dmgD}${pair.defCounter ? " (1.4×)" : ""} | 我餘 體${pair.attAfter.dur}/盾${pair.attAfter.shd}`);
    await new Promise((r) => setTimeout(r, 380));
    state.battle.allyStates[aShip.shipId] = "base"; state.battle.enemyStates[eShip.shipId] = "base";
  }
  state.battle.logLines.unshift(`[結算] ${sim.attackerWon ? "我方勝" : "敵方勝"} · 我餘 ${sim.attRem}/${sim.attMax} · 敵餘 ${sim.defRem}/${sim.defMax} · 非FUEL掠奪 ${(sim.lootBps / 100).toFixed(1)}%`);
  state.battle.replaying = false;
  renderBattleView();
}

// ─── EVENT WIRING & BOOTSTRAP ────────────────────────────────────────────────
function renderAll() {
  renderTopHud();
  renderPinnedDock();
  renderWorkCard();
  if (state.battleOpen) renderBattleView();
  updateMenuHighlights();
}

function wireEvents() {
  document.querySelectorAll(".l1-btn").forEach((btn) => btn.addEventListener("click", (e) => { e.stopPropagation(); toggleMenuGroup(btn.getAttribute("data-l1")); }));
  document.querySelectorAll(".l2-item").forEach((btn) => btn.addEventListener("click", (e) => { e.stopPropagation(); openL2(btn.getAttribute("data-l2")); }));
  document.addEventListener("keydown", (e) => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    if (e.target?.closest?.("input, textarea, select, [contenteditable]")) return;
    if (String(e.code || "").startsWith("Numpad")) return;
    const mapKeys = { "1": "fleet", "2": "cargo", "3": "sector", "4": "detect", "5": "alliance", "6": "system" };
    if (mapKeys[e.key]) toggleMenuGroup(mapKeys[e.key]);
    else if (e.key === "Escape") { closeAllMenus(); hideMapCallout(); closeAutopilotModal(); }
  });
  document.addEventListener("click", (e) => { if (!e.target.closest("#menuDock")) closeAllMenus(); });

  $("wcLedChip").addEventListener("click", () => openL2("sys_keys"));
  $("delegateLedChip").addEventListener("click", () => openL2("sys_keys"));
  $("modeLedChip").addEventListener("click", () => openL2("sys_diag"));
  $("chainStateSlot").addEventListener("click", () => openL2("sys_diag"));
  $("btnLodTactical").addEventListener("click", () => { state.mapLod = "tactical"; renderTopHud(); });
  $("btnLodOverview").addEventListener("click", () => { state.mapLod = "overview"; renderTopHud(); });

  $("btnCloseCallout").addEventListener("click", hideMapCallout);
  $("btnCalloutPin").addEventListener("click", () => {
    const ent = state.selectedEntity; if (!ent) return;
    const idx = state.pinned.findIndex((p) => p.key === ent.key);
    if (idx >= 0) state.pinned.splice(idx, 1);
    else state.pinned.push({ key: ent.key, category: ent.category, name: ent.name, coord: ent.coord, icon: () => ent.iconUrl, action: () => openL2(ent.entityType === "planet" ? "sector_planets" : "fleet_nav") });
    $("btnCalloutPin").textContent = idx >= 0 ? "釘選" : "取消釘選";
    renderPinnedDock();
  });
  $("btnCalloutNav").addEventListener("click", () => {
    if (!state.selectedEntity) return;
    const [x, y, z] = state.selectedEntity.coord;
    drafts.navDraft.tx = x; drafts.navDraft.ty = y; drafts.navDraft.tz = z;
    hideMapCallout(); openL2("fleet_nav");
  });
  $("btnCalloutExpand").addEventListener("click", () => { const ent = state.selectedEntity; hideMapCallout(); openL2(ent?.entityType === "planet" ? "sector_ops" : "fleet_nav"); });

  $("btnCloseWorkCard").addEventListener("click", closeWorkCard);
  $("btnExitBattle").addEventListener("click", closeBattleOverlay);
  $("btnReplayStep").addEventListener("click", () => playDiagonalBattleSequence());
  $("btnEmEvade").addEventListener("click", () => {
    if (isLive() && state.incomingChallenge) {
      runGuardedAction("CombatRadar.escapeChallenge", {
        liveFn: () => sendEscapeChallenge({ provider: state.provider, from: state.account, combatRadar: modAddr("COMBAT_RADAR"), challengeId: state.incomingChallenge.challengeId }),
        demoFn: async () => {},
      });
    } else openL2("fleet_nav");
  });
  $("btnEmEnterBattle").addEventListener("click", () => openBattleOverlay());
  $("btnExposureMove").addEventListener("click", () => openL2("fleet_nav"));
  $("btnAutopilotCancel").addEventListener("click", closeAutopilotModal);
  $("btnAutopilotConfirm").addEventListener("click", () => { const fn = pendingAutopilotAction; closeAutopilotModal(); if (typeof fn === "function") fn(); });
}

setInterval(() => {
  if (!state.worldPaused) {
    state.gameTime += 1;
    if (state.portRepair && state.portRepair.epochEndsInSec > 0) {
      state.portRepair.epochEndsInSec = Math.max(0, state.portRepair.epochEndsInSec - 1);
    }
    if (!isLive() && state.incomingChallenge) {
      state.incomingChallenge.remainingSec = Math.max(0, state.incomingChallenge.remainingSec - 1);
      if (state.incomingChallenge.remainingSec === 0 && state.incomingChallenge.stage === "ESCAPE") {
        state.incomingChallenge.stage = "LOCKED";
        state.incomingChallenge.remainingSec = 900;
        logTx("逃逸窗口已歸零，艦隊進入空間鎖定 SPATIAL LOCKED");
      }
    }
    if (!isLive() || state.pendingMove?.active) {
      renderTopHud();
    } else if ($("hudGameTime")) {
      $("hudGameTime").textContent = state.gameTime.toLocaleString("en-US");
    }
    if (isLive() && state.pendingMove?.active && state.activeL2 === "fleet_nav") {
      const pm = state.pendingMove;
      const etaRem = Math.max(0, pm.arrivalGameTime - state.gameTime);
      const graceRem = Math.max(0, (pm.arrivalGameTime + 3600) - state.gameTime);
      const bComp = $("btnCompleteMove");
      if (bComp) {
        bComp.disabled = !(pm && !pm.moveCompleted && etaRem === 0);
        bComp.textContent = pm && !pm.moveCompleted && etaRem > 0 ? `完成航行 (${fmtEtaSec(etaRem)})` : "完成航行";
      }
      const bSelf = $("btnSelfFinalize");
      if (bSelf) {
        bSelf.disabled = !(pm && graceRem === 0);
        bSelf.textContent = pm && graceRem > 0 ? `結算探索 (${fmtEtaSec(graceRem)})` : "結算探索 (selfFinalize)";
      }
    }
  }
}, 1000);

async function bootstrap() {
  await initAssetBase();
  preloadCoreAssets();
  $("mainViewport").style.backgroundImage = `url("${getUiSprite("starfield_tile")}")`;
  try {
    const abiRes = verifyV234AbiSignatures();
    state.abiOk = abiRes.ok;
    state.abiCount = abiRes.verifiedCount;
    logTx(`啟動自檢完成 · ABI ${abiRes.verifiedCount} 項簽章已驗證 · 64 張正式美術資產已載入`);
  } catch (err) {
    state.abiOk = false;
    logTx(`[ABI-FAIL] ${err.message}`);
  }
  wireEvents();
  initStarMap();
  renderAll();
}

bootstrap();

// WO-3: Auto-restore existing WalletConnect v2 session on app restart (if Project ID & session persisted)
if (typeof window !== "undefined") {
  restoreWalletConnectSession({ rpcUrl: state.rpcUrl || DEFAULT_BASE_SEPOLIA_RPC })
    .then((wc) => {
      if (wc) return connectProvider(wc, "WalletConnect v2 (已自動復原)");
    })
    .catch((err) => {
      logTx(`[WC-RESTORE-SKIP] ${err?.message || err}`);
    });
}
