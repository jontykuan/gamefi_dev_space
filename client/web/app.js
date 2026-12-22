import {
  t,
  formatCopilotNotice,
  formatSystemNotice,
  formatPlaintextExposureNotice,
  formatRollingWindowNotice,
  formatTutorialStep3,
  formatTutorialStep4,
  formatResourceName,
  computeNewbieOrbitRemainingHours,
} from "../src/s16/strings.js";
import {
  EXPLORATION_ABI,
  SHIPYARD_ABI,
  FLEET_ROSTER_ABI,
  RECIPE_ENGINE_ABI,
  CARGO_LEDGER_ABI,
  ORDERBOOK_MARKET_ABI,
  PLANET_MARKET_ABI,
  PLANET_DEED_MARKET_ABI,
  PLANET_DEED_NFT_ABI,
  PAYMENT_ESCROW_ABI as GENERATED_PAYMENT_ESCROW_ABI,
  PLANET_DOCKING_ABI,
  MAIN_PLANET_POOL_ABI,
  FLEET_STATE_MACHINE_ABI,
  PLANET_INFRA_ABI,
  PLANET_NFT_ABI,
  FUEL_TOKEN_ABI,
  GRAVITY_WAVE_RADAR_ABI,
  PIONEER_SHIP_NFT_ABI,
  POSEIDON2_COORD_HASHER_ABI,
  GAME_LENS_ABI,
} from "../src/generated/abis.js";
import {
  guardCoordVisibilityToggle,
  guardShipyardBuildOrUpgrade,
  guardShipyardBuildShip,
  guardDismantleShip,
  guardMothballFleet,
  guardUnmothballFleet,
  guardOrderbookPlace,
  guardOrderbookFill,
  guardShipMarketList,
  guardShipMarketBuy,
  guardPlanetMarketList,
  guardPlanetMarketBuy,
} from "../src/u08/action-guards.ts";
import { formatFuel, parseFuel } from "../src/u08/fuel-units.ts";
import { estimateQuickFlight } from "../src/u08/economy-radar-controller.ts";
import {
  loadDeploymentsManifest,
  selectNetworkDeployment,
  validateDeploymentConfig,
  verifyDeploymentRpcChainId,
  verifyDeploymentOnChain,
  UnifiedEip712SaltSession,
  DEFAULT_TUTORIAL_COORDS,
  TACTICAL_HINTS_ZH,
} from "../src/u08/deployments-config.ts";
import {
  buildEip712SaltTypedData,
  deriveDeterministicSaltFromSignature,
  exportEncryptedCoordSnapshotB64,
  importEncryptedCoordSnapshotB64,
} from "../src/u01/eip712-vault.ts";
import { PendingCoordWal, EncryptedIndexedDbWal } from "../src/u01/pending-wal.ts";
import { translateContractError as translateU01ContractError } from "../src/u01/error-translator.ts";
import { BridgeShellController } from "../src/u02/shell-controller.ts";
import { RadarZkFlightLoop } from "../src/u03/radar-zk-loop.ts";
import {
  buildNewbieOrbitView,
  buildRollingDockingView,
  evaluateSplitBalanceSpend,
  quoteRec04Refining,
  buildDualLayerDurabilityView,
} from "../src/u04/economy-durability.ts";
import {
  buildCoordVisibilityModal,
  IndustrialFacilitiesController,
} from "../src/u05/industrial-facilities.ts";
import {
  buildOrderbookTaxWarning,
  evaluateShipMarketListing,
  PlanetMarketFlow,
  buildTowModalView,
} from "../src/u06/markets-combat.ts";
import {
  VisualAssetRegistry,
  LowAngleSpriteStackRenderer,
  runTPingBenchmark,
  buildCliDaemonExport,
} from "../src/u07/sprite-stacking.ts";

import {
  toEventSelector,
  encodeFunctionData,
  decodeFunctionResult,
  decodeEventLog,
  parseAbi,
  keccak256,
  toHex,
} from "viem";
import { DRAND_QUICKNET_ENDPOINTS, waitForDrandProof } from "../src/drand.ts";
import { DEFAULT_LOCAL_RPC_URL } from "../src/rpc-config.ts";
import { calculateThreeAxisMove } from "../src/axis-calculator.ts";
import {
  exportEncryptedSaltVault,
  importEncryptedSaltVault,
  collectAetherSecretsFromStorage,
  clearAetherSecretsFromStorage,
  restoreAetherSecretsToStorage,
} from "../src/salt-vault.ts";
import {
  parseIdList,
  formatFuelWei,
  formatDeedValuation,
  formatPendingYieldEstimates,
  formatFacilityMaintenanceViews,
  formatFleetDurabilityOverviews,
  formatEscrowStatus,
  computeTutorialStepStates,
  getSaltBackupStatus,
  markSaltBackupCompleted,
  buildSaltBackupFilename,
} from "../src/s09-lens.ts";

// U-10: All contract ABIs are auto-generated from Forge build artifacts via scripts/sync-abis.mjs
const RADAR_ABI = GRAVITY_WAVE_RADAR_ABI;
const PIONEER_ABI = PIONEER_SHIP_NFT_ABI;
const HASHER_ABI = POSEIDON2_COORD_HASHER_ABI;
const FSM_ABI = FLEET_STATE_MACHINE_ABI;
const FSM_HOVER_ABI = FLEET_STATE_MACHINE_ABI;
const FUEL_ABI = FUEL_TOKEN_ABI;
const INFRA_ABI = PLANET_INFRA_ABI;
const PLANETS_ABI = PLANET_NFT_ABI;
const MARKET_ABI = ORDERBOOK_MARKET_ABI;
const GAME_LENS_S09_ABI = GAME_LENS_ABI;
const DEED_MARKET_ABI = PLANET_DEED_MARKET_ABI;
const DEED_NFT_ABI = PLANET_DEED_NFT_ABI;
const PAYMENT_ESCROW_ABI = GENERATED_PAYMENT_ESCROW_ABI;

export const PRESETS = {
  baseSepolia: {
    rpc: "https://sepolia.base.org",
    radar: "0x1aA0558d85a0D734fd051e17eD0d29c6e01ac09c",
    fsm: "0x78a70e1ca4Bf68284bc616ebCf34a6A06fA8274e",
    pioneer: "",
    hasher: "0x608fC878F19Cd281509339DF37aA607036E4d4b8",
    exploration: "0x8F8058cFae2FA14b16620e3d130445390C1CF1c1",
    fuel: "0x47B1CA340C2c932E20091BD382e80989501091e2",
    infra: "0xbc9337c815525C89EbB5b7990E7422ba17EB40f2",
    market: "0x8Fc705522756cFD4e1e72A83C770b31bc9EDb497",
    planets: "0xe0B6600F5FBb44c7f4E1Ef3FbE32e88A233f9Df3",
  },
  anvilOsaka: {
    rpc: DEFAULT_LOCAL_RPC_URL,
    radar: "",
    fsm: "",
    exploration: "",
    fuel: "",
    infra: "",
    market: "",
    planets: "",
  },
};

const ERROR_TRANSLATIONS = [
  { sig: "DailyCargoQuotaExceeded(uint256,address,uint256,uint256)", msg: "每日貨物配額不足：該星球目前基建等級配額已滿（Lv.0 配額為 0），請先請星球主升級基建。" },
  { sig: "UnauthorizedPlanetOwner()", msg: "只有星球 NFT 擁有者可調整基建等級或稅率。" },
  { sig: "BlacklistedByPlanet(uint256,address)", msg: "此地址已被該星球列入封鎖名單，無法於此市場掛單。" },
  { sig: "InvalidOrderParams()", msg: "掛單參數無效（數量、單價須大於 0 且到期區塊須高於目前區塊）。" },
  { sig: "InsufficientOrderAmount(uint256,uint256)", msg: "吃單數量超過掛單剩餘數量。" },
  { sig: "BuyerTaxExceedsMax(uint16,uint16)", msg: "星球買方稅率高於你設定的上限。" },
  { sig: "ChunkAlreadyExplored(bytes32)", msg: "此座標區塊（Chunk）已被探索過，請移動至其他座標。" },
  { sig: "InvalidCoordHash()", msg: "輸入座標與鹽值驗證與鏈上艦隊位置不一致。" },
  { sig: "RoundInFuture(uint64)", msg: "drand 隨機數輪次尚未到達，請稍候再試。" },
  { sig: "AlreadyFinalized(bytes32)", msg: "此探索已結算完成。" },
  { sig: "StarterPackAlreadyClaimed(address)", msg: "此地址已領取過新手起始資源包（一地址終身限領一次）。" },
  { sig: "StarterPackNotClaimed(address)", msg: "請先完成 Step 1 領取起始資源包，再鑄造開拓者號。" },
  { sig: "PioneerAlreadyMinted(address,uint256)", msg: "此地址已鑄造過「開拓者號」NFT（一地址終身限鑄一次）；後續請以 FUEL 擴編新艦隊。" },
  { sig: "PioneerNonTransferable()", msg: "「開拓者號」為靈魂綁定新手艦 NFT，禁止轉移。" },
  { sig: "FuelTokenNotConfigured()", msg: "FleetStateMachine 尚未設定 FUEL 代幣地址。" },
  { sig: "ERC20InsufficientAllowance(address,uint256,uint256)", msg: "報價或稅額已更新，燃料核准額度不足，請重新點擊操作以核准最新報價。" },
  { sig: "ERC20InsufficientBalance(address,uint256,uint256)", msg: "FUEL 餘額不足。" },
  { sig: "ERC1155InsufficientBalance(address,uint256,uint256,uint256)", msg: "錢包資源代幣（DirectionTokens）餘額不足。" },
  { sig: "ListingNotActive(uint256)", msg: "此星球開發特許狀掛單已成交或已撤銷。" },
  { sig: "NotListingSeller(address,address)", msg: "只有掛單賣方本人可撤銷此星球開發特許狀掛單。" },
  { sig: "InvalidPrice()", msg: "掛單售價必須大於 0 FUEL。" },
  { sig: "EscrowNotPending(uint256)", msg: "此結算單已釋放或已退款，無法重複操作。" },
  { sig: "PayeeNotDockedAtTargetPlanet(uint256,uint256,uint256)", msg: "收款方艦隊尚未停泊於結算單指定的目標星球，無法釋放款項。" },
  { sig: "DeadlineNotReached(uint64,uint64)", msg: "尚未到達結算單逾期 deadline，付款方尚無法退款。" },
  { sig: "OnlyPayerCanRefund(address,address)", msg: "只有結算單付款方可執行逾期退款。" },
  { sig: "UnauthorizedPayeeFleet(address,address)", msg: "指定艦隊並非收款方所有，無法以此艦隊領取結算單。" },
  { sig: "DeepSpaceTradeForbiddenInMainSector(uint32)", msg: "寂靜港星域禁止深空點對點交易，請改用物資市場掛單。" },
  { sig: "CargoTransferForbiddenInMainSector(uint32)", msg: "寂靜港星域禁止艦隊間直接貨艙轉帳。" },
  { sig: "CentrifugeFacilityRequired(uint256)", msg: "REC-04 原液轉 FUEL 限於建有中子離心廠的星球執行。" },
  { sig: "HarvestShipSlotsFull(uint256,uint256,uint256,uint256)", msg: "該星球艦數採集槽已滿，無法新增採集艦隊。" },
  { sig: "ActiveFleetsStillExist()", msg: "尚有存活艦隊，請先放棄所有艦隊後再執行帳號保底重置。" },
  { sig: "UnauthorizedOnboardingReset()", msg: "無權執行帳號重置，請由主池棄船流程觸發。" },
  { sig: "CannotTransferBoundFirstPurchaseShip(uint256)", msg: "此船艦動用過配給資源建造或為首購配給船，禁止移轉給他人或拆隊轉出。" },
  { sig: "FirstPurchaseShipNonTransferable(uint256)", msg: "此船艦屬配給建造或首購綁定船，禁止上架至船艦市場販售，拆船回收將全數退回配給帳本。" },
  { sig: "BoundAssetForbiddenForOrder(address,uint16)", msg: "配給物資僅限自用，禁止於此星球掛單出售。" },
  { sig: "BoundAssetForbiddenForPayment(address,uint16)", msg: "配給 FUEL 僅限自用（造船、精煉、探索、停泊費與維護費），禁止用於市場吃單付款。" },
  { sig: "OrderAmountBelowMin(uint256,uint256)", msg: "掛單或吃單數量低於最小成交門檻（至少 5 單位），請提高數量後重試。" },
  { sig: "OrderInactiveOrExpired(uint256)", msg: "此掛單已成交、撤銷或超過有效區塊期限，請重新整理掛單簿。" },
  { sig: "MainPlanetTradeDisabled()", msg: "寂靜港目前未開放配給物資掛單，請直接自用精煉或造船。" },
  { sig: "PartyNotDockedAtMainPlanet(address,uint256)", msg: "買賣雙方艦隊皆須停泊於寂靜港才可於此交易。" },
  { sig: "PlanetNotPublic(uint256)", msg: "目標星球目前為隱藏星球，尚未開放外部停泊或市場交易。" },
  { sig: "InsufficientFleetCargo(uint256,uint16,uint256,uint256)", msg: "艦隊貨艙內指定物資不足，請先領取主池產出或調低卸貨數量。" },
  { sig: "InsufficientBoundBalance(address,uint16,uint256,uint256)", msg: "配給餘額不足，請先停泊寂靜港領取主池產出或補充可交易餘額。" },
  { sig: "FleetMustBeDocked(uint256)", msg: "艦隊必須先停泊於星球才可執行此操作。" },
  { sig: "FleetNotDocked(uint256)", msg: "艦隊目前未停泊，請先執行停泊寂靜港或公開星球。" },
  { sig: "FleetNotDockedAtMainPlanet(uint256,uint256)", msg: "此操作僅限艦隊停泊於寂靜港時執行。" },
  { sig: "FleetNotDerelict(uint256)", msg: "該艦隊目前並非廢棄飛船狀態。" },
  { sig: "NoActiveMiningSession(address)", msg: "目前尚未啟動寂靜港主池採集，請先點擊「開始主池採礦」。" },
  { sig: "ShipUnitListedForSale(uint256)", msg: "該艦船正於船艦市場掛單中，請先撤單後再操作。" },
  { sig: "InvalidHullModel(uint16)", msg: "無效的船體型號編號，請從下拉選單重新選擇。" },
];

export function translateContractError(err) {
  const raw = err instanceof Error ? err.message : String(err);
  for (const item of ERROR_TRANSLATIONS) {
    const name = item.sig.split("(")[0];
    const selector = keccak256(toHex(item.sig)).slice(0, 10).toLowerCase();
    if (raw.includes(name) || raw.toLowerCase().includes(selector)) {
      debugLog("contract-error", { selector, raw });
      return item.msg;
    }
  }
  if (raw.toLowerCase().includes("insufficient allowance")) {
    debugLog("contract-error", { raw });
    return "授權額度不足，請先核准代幣花費。";
  }
  if (raw.toLowerCase().includes("insufficient balance")) {
    debugLog("contract-error", { raw });
    return "餘額不足，無法完成交易。";
  }
  return raw;
}

let activeAccount = null;
let activeChainId = null;
let srsReady = false;
let srsLoading = false;

let worker = null;
const pendingProofs = new Map();
let currentProofRequestId = 0;

function el(id) {
  return document.getElementById(id);
}

const DEBUG_LOG_RING = [];
function debugLog(category, payload) {
  const ts = new Date().toISOString();
  try {
    console.debug("[lastmoor-debug]", category, payload);
  } catch {}
  const line = `[${ts}] [${category}] ${typeof payload === "string" ? payload : JSON.stringify(payload, (_, v) => (typeof v === "bigint" ? v.toString() : v))}`;
  DEBUG_LOG_RING.push(line);
  if (DEBUG_LOG_RING.length > 40) DEBUG_LOG_RING.shift();
  const box = el("systemDebugLog");
  if (box) box.textContent = DEBUG_LOG_RING.join("\n");
}

function playerLog(target, lines) {
  const node = typeof target === "string" ? el(target) : target;
  if (!node) return;
  const list = Array.isArray(lines) ? lines : [lines];
  const sysPrefix = t("prefix.system");
  const copPrefix = t("prefix.copilot");
  const normalized = list
    .filter((s) => Boolean(s && String(s).trim()))
    .map((s) => {
      const str = String(s).trim();
      if (str.startsWith(sysPrefix) || str.startsWith(copPrefix)) return str;
      return `${sysPrefix} ${str}`;
    });
  node.textContent = normalized.join("\n");
}

// Plaintext exposure A-H routing ([輔助駕駛])
export const EXPOSURE_ACTION_CODES = ["A", "B", "C", "D", "E", "F", "G", "H"];
export function notifyExposureAction(code, logTarget) {
  const notice = formatPlaintextExposureNotice(code);
  if (logTarget) playerLog(logTarget, notice);
  debugLog("plaintext-exposure", { code, notice });
  return notice;
}

const bridgeHudState = {
  fleetId: "--",
  dockStatus: "未連線",
  boundFuelText: "-- FUEL",
  tradableFuelText: "-- FUEL",
};

function renderBridgeHud() {
  if (el("hudFleetId")) el("hudFleetId").textContent = bridgeHudState.fleetId;
  if (el("hudDockStatus")) el("hudDockStatus").textContent = bridgeHudState.dockStatus;
  if (el("hudBoundFuel")) el("hudBoundFuel").textContent = bridgeHudState.boundFuelText;
  if (el("hudTradableFuel")) el("hudTradableFuel").textContent = bridgeHudState.tradableFuelText;
}

function updateBridgeHud(partial = {}) {
  if (partial.fleetId !== undefined) bridgeHudState.fleetId = String(partial.fleetId);
  if (partial.dockStatus !== undefined) bridgeHudState.dockStatus = String(partial.dockStatus);
  if (partial.boundFuelWei !== undefined) bridgeHudState.boundFuelText = formatFuel(partial.boundFuelWei);
  if (partial.tradableFuelWei !== undefined) bridgeHudState.tradableFuelText = formatFuel(partial.tradableFuelWei);
  renderBridgeHud();
}

function describeDockStatusFromFleetInfo(info) {
  const dockedId = BigInt(info?.dockedPlanetId ?? 0n);
  const stateNum = Number(info?.state ?? 0);
  if (dockedId === 1n) return "停泊寂靜港";
  if (dockedId > 1n) return `停泊星球 #${dockedId}`;
  if (stateNum === 1) return "靜默深空";
  return "深空航行";
}

const ACCOUNT_SCOPED_FLEET_INPUTS = [
  "econFleetId",
  "fleetId",
  "abandonFleetId",
  "shipBuildFleetId",
  "dismantleFleetId",
  "mothballFleetId",
  "shipListFleetId",
  "shipBuyTargetFleetId",
];

function resetAccountSession(nextAccount = null) {
  activeAccount = nextAccount || null;
  if (typeof inMemoryFleetSecrets !== "undefined" && inMemoryFleetSecrets?.clear) {
    inMemoryFleetSecrets.clear();
  }
  if (typeof eip712SaltSession !== "undefined" && eip712SaltSession?.clearSession) {
    eip712SaltSession.clearSession();
  }
  if (typeof coordWal !== "undefined" && coordWal?.clearMemory) {
    coordWal.clearMemory();
  }
  for (const fieldId of [
    "osalt", "esalt", "nsalt", "ox", "oy", "oz", "nx", "ny", "nz",
    "ex", "ey", "ez", "exploreFleetId", "fleetId", "econFleetId", "lensFleetIds",
    "recoverFleetId", "recoverNonce", "mothballFleetId", "abandonFleetId",
    "shipBuildFleetId", "dismantleFleetId", "shipListFleetId", "shipBuyTargetFleetId",
    "orderFillId", "orderFillAmount", "saltBackupJson",
  ]) {
    if (el(fieldId)) el(fieldId).value = "";
  }
  for (const logId of [
    "tutorialLog", "exploreLog", "proveLog", "economyLog", "saltVaultLog",
    "industryLog", "marketLog", "combatLog", "dockLog",
  ]) {
    if (el(logId)) el(logId).textContent = "";
  }
  if (typeof cachedMothballState !== "undefined") {
    cachedMothballState = { fleetId: "", isFleetOwner: true, isMothballed: false, remainingLockSec: 0, isLockedOrInTransit: false };
  }
  // U-24 Invariant #2: NEVER clear inFlightActions or txContextByHash on account switch!
  // Both are scoped by (chainId, account, actionKey) / txHash so active in-flight txs remain protected across A->B->A switches.
  try {
    for (let i = window.sessionStorage.length - 1; i >= 0; i--) {
      const k = window.sessionStorage.key(i);
      if (k && /salt|aether|fleet/i.test(k)) window.sessionStorage.removeItem(k);
    }
  } catch {}
  bridgeHudState.fleetId = "--";
  bridgeHudState.dockStatus = activeAccount ? "同步中..." : "未連線";
  bridgeHudState.boundFuelText = "--";
  bridgeHudState.tradableFuelText = "--";
  renderBridgeHud();
  newbieOrbitRemainingSeconds = DEFAULT_NEWBIE_ORBIT_SECONDS;
  for (const id of ACCOUNT_SCOPED_FLEET_INPUTS) {
    if (el(id)) el(id).value = "";
  }
  if (el("splitFuelSummary")) el("splitFuelSummary").textContent = "--";
  if (el("newbieOrbitText")) el("newbieOrbitText").textContent = "新手軌道：等待同步...";
  if (el("newbieOrbitBar")) el("newbieOrbitBar").style.width = "0%";
  if (typeof cachedMarketOrders !== "undefined" && cachedMarketOrders?.clear) {
    cachedMarketOrders.clear();
  }
  if (typeof renderWalLog === "function") renderWalLog();
  if (typeof transitCountdownTimer !== "undefined" && transitCountdownTimer) {
    clearInterval(transitCountdownTimer);
    transitCountdownTimer = null;
  }
  if (typeof cachedTransitState !== "undefined") {
    cachedTransitState = { fleetId: "", inTransit: false, active: false, arrivalTimestamp: 0, targetSectorId: 0, remainingSec: 0, ready: false };
  }
  if (typeof cachedFleetLocationState !== "undefined") {
    cachedFleetLocationState = { fleetId: "", isAtSilentHarbor: false };
  }
  if (typeof cachedShipListState !== "undefined") {
    cachedShipListState = { fleetId: "", isFleetOwner: false, isPioneer: false, isBoundFirstPurchase: false, isScrapped: false, isListed: false };
  }
  if (typeof cachedOrderbookGuardState !== "undefined") {
    cachedOrderbookGuardState = { isPlanetPublic: false, infraLevel: 0, resourceAvail: 0n, remainingAmount: 0n, buyerFuelWei: 0n, totalCostWei: 0n };
  }
  if (typeof lockedReturnToSilentHarborSalt !== "undefined") {
    lockedReturnToSilentHarborSalt = false;
  }
  for (const bannerId of [
    "transitStatusBanner", "explorePendingBanner", "newbieOrbitWarn", "economyStatus", "moveCoordWarn", "reasonExplore",
  ]) {
    if (el(bannerId)) {
      el(bannerId).textContent = "";
      if (bannerId !== "transitStatusBanner" && bannerId !== "economyStatus" && bannerId !== "reasonExplore") {
        el(bannerId).style.display = "none";
      }
    }
  }
  if (typeof expiredUnrefundedExplores !== "undefined") {
    expiredUnrefundedExplores = [];
  }
  for (const btnId of ["btnClearExpiredExplore", "btnClaimExpiredExploreRefund", "btnRetryExploreRefundQuery"]) {
    const b = el(btnId);
    if (b) {
      b.style.display = "none";
      b.disabled = false;
      if (b.dataset) b.dataset.chunkId = "";
    }
  }
  // U-22b Gate #6: Thoroughly reset all action buttons' disabled state, labels, and guard caches on account switch
  if (typeof actionButtonRegistry !== "undefined" && actionButtonRegistry?.forEach) {
    actionButtonRegistry.forEach((btn) => {
      if (!btn) return;
      btn.disabled = false;
      if (btn.dataset?.origLabel) btn.textContent = btn.dataset.origLabel;
      else if (btn.dataset?.originalText) btn.textContent = btn.dataset.originalText;
    });
  }
  if (typeof document !== "undefined" && typeof document.querySelectorAll === "function") {
    document.querySelectorAll('button[id^="btn"]').forEach((btn) => {
      if (["btnConnect", "btnConnectTop", "btnSwitchTargetChain", "btnSwitchChain", "btnClearWal", "btnForceUnlockTx", "btnManualReconcileUnlock"].includes(btn.id)) return;
      btn.disabled = false;
      if (btn.dataset?.origLabel) btn.textContent = btn.dataset.origLabel;
      else if (btn.dataset?.originalText) btn.textContent = btn.dataset.originalText;
    });
  }
  if (el("dockCostPreview")) {
    el("dockCostPreview").textContent = "停泊費預覽：點擊「停泊寂靜港」前將即時查詢新手軌道資格與扣款明細。";
  }
  if (el("tutProgressText")) el("tutProgressText").textContent = "教學進度：0 / 4（0%）";
  if (el("tutProgressBar")) el("tutProgressBar").style.width = "0%";
  for (const bId of ["tutBadge1", "tutBadge2", "tutBadge3", "tutBadge4"]) {
    if (el(bId)) {
      el(bId).textContent = "待解鎖";
      el(bId).className = "badge";
    }
  }
  if (el("btnTutReturnHarbor")) el("btnTutReturnHarbor").disabled = true;
  if (el("btnCompleteMove")) el("btnCompleteMove").disabled = true;
  if (el("walletStatusBadge")) {
    el("walletStatusBadge").textContent = activeAccount
      ? `${activeAccount.slice(0, 6)}...${activeAccount.slice(-4)}`
      : "未連線";
    el("walletStatusBadge").className = activeAccount ? "badge done" : "badge";
  }
}
const resetAccountScopedState = resetAccountSession;

let walletProviderEventsBound = false;
function bindWalletProviderEvents() {
  if (walletProviderEventsBound || !window.ethereum || typeof window.ethereum.on !== "function") return;
  walletProviderEventsBound = true;
  window.ethereum.on("accountsChanged", async (accounts) => {
    const nextAcc = Array.isArray(accounts) && accounts.length > 0 ? accounts[0] : null;
    debugLog("wallet-accounts-changed", { previous: activeAccount, next: nextAcc });
    resetAccountScopedState(nextAcc);
    if (!nextAcc) {
      if (el("btnConnect")) el("btnConnect").disabled = false;
      if (el("btnConnectTop")) el("btnConnectTop").disabled = false;
      updateChainMismatchBanner(null);
      playerLog("connLog", t("copilot.accountDisconnected"));
      refreshAllActionGuards();
      return;
    }
    playerLog("connLog", t("copilot.accountSwitched", { account: `${nextAcc.slice(0, 6)}...${nextAcc.slice(-4)}` }));
    stopTxLockPoller();
    reconcilePendingTxLocksOnLoad().catch(() => {});
    await syncBridgeHudFromChain().catch(() => {});
    await checkPendingExploreStatus().catch(() => {});
    await refreshTutorialProgress().catch(() => {});
    refreshAllActionGuards();
  });
  window.ethereum.on("chainChanged", async (chainHex) => {
    const parsedChain = typeof chainHex === "string" && chainHex.startsWith("0x")
      ? parseInt(chainHex, 16)
      : Number(chainHex || 0);
    debugLog("wallet-chain-changed", { chainId: parsedChain });
    stopTxLockPoller();
    if (parsedChain > 0) {
      activeChainId = parsedChain;
      let matchedValid = false;
      if (deploymentsManifest) {
        const matched = Object.values(deploymentsManifest.networks || {}).find(
          (n) => Number(n.chainId) === Number(activeChainId)
        );
        if (matched) {
          const candidate = selectNetworkDeployment(deploymentsManifest, activeChainId);
          const check = validateDeploymentConfig(candidate, activeChainId);
          if (check.ok) {
            activeDeployment = candidate;
            lastValidDeployment = candidate;
            deploymentsConfigValid = true;
            deploymentsConfigErrors = [];
            if (el("networkSelect")) el("networkSelect").value = String(activeDeployment.chainId);
            renderDeploymentsTable();
            matchedValid = true;
            if (candidate.rpc && typeof fetch === "function") {
              ensureRpcMatchesDeployment(candidate).catch((err) => {
                debugLog("chain-switch-onchain-verify-failed", String(err));
                deploymentsConfigValid = false;
                deploymentsConfigErrors = [String(err?.message || err)];
                const errMsg = `【網路阻斷】鏈上合約驗證失敗：${deploymentsConfigErrors.join("；")}`;
                if (el("deploymentsAddressTable")) el("deploymentsAddressTable").textContent = errMsg;
                if (el("chainMismatchBanner")) {
                  el("chainMismatchBanner").style.display = "flex";
                  if (el("chainMismatchText")) el("chainMismatchText").textContent = errMsg;
                }
                document.querySelectorAll("button").forEach((b) => {
                  if (b.id && !["btnConnect", "btnConnectTop", "btnSwitchTargetChain", "btnSwitchChain", "btnClearWal", "btnForceUnlockTx", "btnManualReconcileUnlock"].includes(b.id) && b.id.startsWith("btn")) {
                    b.disabled = true;
                  }
                });
              });
            }
          } else {
            activeDeployment = null;
            deploymentsConfigValid = false;
            deploymentsConfigErrors = check.errors;
          }
        } else {
          activeDeployment = null;
          deploymentsConfigValid = false;
          deploymentsConfigErrors = [`目前錢包鏈 (${activeChainId}) 不在 deployments.json 支援清單中`];
        }
      }
      if (!matchedValid) {
        const msg = `【網路阻斷】${deploymentsConfigErrors.join("；")}`;
        if (el("deploymentsAddressTable")) el("deploymentsAddressTable").textContent = msg;
        if (el("chainMismatchBanner")) {
          el("chainMismatchBanner").style.display = "flex";
          if (el("chainMismatchText")) el("chainMismatchText").textContent = msg;
        }
        document.querySelectorAll("button").forEach((b) => {
          if (b.id && !["btnConnect", "btnConnectTop", "btnSwitchTargetChain", "btnSwitchChain", "btnClearWal"].includes(b.id) && b.id.startsWith("btn")) {
            b.disabled = true;
          }
        });
        if (el("btnSwitchTargetChain")) el("btnSwitchTargetChain").disabled = false;
      }
      if (matchedValid) {
        document.querySelectorAll("button").forEach((b) => {
          if (b.id && b.id.startsWith("btn")) b.disabled = false;
        });
      }
      updateChainMismatchBanner(activeChainId);
    }
    resetAccountScopedState(activeAccount);
    await syncBridgeHudFromChain().catch(() => {});
    refreshTutorialProgress().catch(() => {});
    refreshAllActionGuards();
  });
  window.ethereum.on("disconnect", () => {
    debugLog("wallet-disconnected", { previous: activeAccount });
    resetAccountScopedState(null);
    if (el("btnConnect")) el("btnConnect").disabled = false;
    if (el("btnConnectTop")) el("btnConnectTop").disabled = false;
    updateChainMismatchBanner(null);
    playerLog("connLog", t("copilot.accountDisconnected"));
    refreshAllActionGuards();
  });
}

async function syncBridgeHudFromChain() {
  const queryAccount = activeAccount;
  if (!queryAccount) {
    bridgeHudState.fleetId = "--";
    bridgeHudState.dockStatus = "未連線";
    bridgeHudState.boundFuelText = "--";
    bridgeHudState.tradableFuelText = "--";
    renderBridgeHud();
    return;
  }
  const updates = {};
  try {
    const ledgerAddr = getContract("ledger");
    if (ledgerAddr) {
      const boundRaw = await ethCall(
        ledgerAddr,
        encodeFunctionData({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", args: [queryAccount, 0] })
      );
      updates.boundFuelWei = decodeFunctionResult({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", data: boundRaw });
    }
  } catch {}
  try {
    const fuelAddr = getContract("fuel");
    if (fuelAddr) {
      const tradRaw = await ethCall(
        fuelAddr,
        encodeFunctionData({ abi: FUEL_ABI, functionName: "balanceOf", args: [queryAccount] })
      );
      updates.tradableFuelWei = decodeFunctionResult({ abi: FUEL_ABI, functionName: "balanceOf", data: tradRaw });
    }
  } catch {}
  try {
    const fsmAddr = getContract("fsm");
    const pioneerAddr = getContract("pioneer");
    let fleetVal = el("econFleetId")?.value?.trim() || el("fleetId")?.value?.trim() || "";
    if (!fleetVal && pioneerAddr) {
      try {
        const pfRaw = await ethCall(
          pioneerAddr,
          encodeFunctionData({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", args: [queryAccount] })
        );
        const pfId = decodeFunctionResult({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", data: pfRaw });
        if (pfId && pfId > 0n) {
          fleetVal = pfId.toString();
        }
      } catch {}
    }
    if (fsmAddr && fleetVal && /^\d+$/.test(fleetVal) && BigInt(fleetVal) > 0n) {
      const fid = BigInt(fleetVal);
      const infoRaw = await ethCall(
        fsmAddr,
        encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fid] })
      );
      const info = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: infoRaw });
      const isOwnedByMe = Boolean(
        info?.owner &&
        queryAccount &&
        String(info.owner).toLowerCase() === String(queryAccount).toLowerCase()
      );
      if (isOwnedByMe) {
        updates.fleetId = `#${fid}`;
        updates.dockStatus = describeDockStatusFromFleetInfo(info);
        updates._ownedFleetIdStr = fid.toString();
      } else {
        updates.fleetId = t("ui.hud.noOwnedFleet");
        updates.dockStatus = t("ui.hud.notOwnedFleet");
      }
    } else {
      updates.fleetId = t("ui.hud.noOwnedFleet");
      updates.dockStatus = "--";
    }
  } catch {
    updates.fleetId = t("ui.hud.noOwnedFleet");
    updates.dockStatus = "--";
  }
  // Ignore stale async response if account changed mid-flight
  if (String(activeAccount || "").toLowerCase() !== String(queryAccount).toLowerCase()) return;
  if (updates._ownedFleetIdStr) {
    if (el("econFleetId") && !el("econFleetId").value.trim()) el("econFleetId").value = updates._ownedFleetIdStr;
    if (el("fleetId") && !el("fleetId").value.trim()) el("fleetId").value = updates._ownedFleetIdStr;
    delete updates._ownedFleetIdStr;
  }
  updateBridgeHud(updates);
  syncMothballGuardFromChain().catch(() => {});
  syncAbandonAvailabilityFromChain().catch(() => {});
  const bf = updates.boundFuelWei ?? 0n;
  const tf = updates.tradableFuelWei ?? 0n;
  if (el("splitFuelSummary")) {
    el("splitFuelSummary").textContent =
      `配給餘額：${formatFuel(bf)}｜可交易餘額：${formatFuel(tf)}（優先扣配給燃料）`;
  }
  let cumClaimed = bf;
  try {
    const mpAddr = getContract("mainPool");
    if (mpAddr) {
      const cRaw = await ethCall(
        mpAddr,
        encodeFunctionData({ abi: MAIN_PLANET_POOL_ABI, functionName: "cumulativeClaimed", args: [queryAccount] })
      );
      cumClaimed = decodeFunctionResult({ abi: MAIN_PLANET_POOL_ABI, functionName: "cumulativeClaimed", data: cRaw });
    }
  } catch {}
  const pct = Math.min(100, Math.round(Number((cumClaimed * 100n) / (800n * 10n ** 18n))));
  if (el("newbieOrbitBar")) el("newbieOrbitBar").style.width = `${pct}%`;
  if (el("newbieOrbitText")) {
    el("newbieOrbitText").textContent = `新手軌道：已領 ${formatFuel(cumClaimed)} / 800 FUEL（${pct}%）`;
  }
  if (typeof syncUnloadAndRefineHints === "function") {
    syncUnloadAndRefineHints().catch(() => {});
  }
}

async function refreshAllHuds() {
  await syncBridgeHudFromChain().catch(() => {});
  if (typeof refreshTutorialProgress === "function") {
    await refreshTutorialProgress().catch(() => {});
  }
  if (typeof refreshAllActionGuards === "function") {
    refreshAllActionGuards();
  }
}

const DEFAULT_NEWBIE_ORBIT_SECONDS = 14 * 24 * 3600;
let newbieOrbitRemainingSeconds = DEFAULT_NEWBIE_ORBIT_SECONDS;

function renderTutorialNarrative(remainingSec = newbieOrbitRemainingSeconds) {
  newbieOrbitRemainingSeconds = remainingSec;
  if (el("tutStep1System")) el("tutStep1System").textContent = t("tutorial.step1.system");
  if (el("tutStep1Monologue")) el("tutStep1Monologue").textContent = t("tutorial.step1.monologue");
  if (el("tutStep2System")) el("tutStep2System").textContent = t("tutorial.step2.system");
  if (el("tutStep2TaxNotice")) el("tutStep2TaxNotice").textContent = t("tutorial.step2.taxNotice");
  if (el("tutStep3System")) el("tutStep3System").textContent = formatTutorialStep3(remainingSec);
  const step4 = formatTutorialStep4();
  if (el("tutStep4System")) el("tutStep4System").textContent = step4.system;
  if (el("tutStep4Copilot")) el("tutStep4Copilot").textContent = step4.copilot;
  if (el("tutStep4PlainEffect")) el("tutStep4PlainEffect").textContent = step4.plainEffect;
}

function formatNextRollingWindowTime(baseMs = Date.now()) {
  const nextReset = new Date(baseMs + 72 * 3600 * 1000);
  const pad = (n) => String(n).padStart(2, "0");
  return `${nextReset.getFullYear()}-${pad(nextReset.getMonth() + 1)}-${pad(nextReset.getDate())} ${pad(nextReset.getHours())}:${pad(nextReset.getMinutes())}`;
}

function setSrsStatus(ready, loading, text, failed = false) {
  srsReady = ready;
  srsLoading = loading;
  if (el("srsStatus")) el("srsStatus").textContent = text;
  for (const id of ["btnProve", "btnInitiateMove"]) {
    const btn = el(id);
    if (btn) {
      btn.disabled = !ready || !activeAccount;
      btn.title = ready ? "" : "航行證明參數載入完成後即可產生證明";
    }
  }
  const retryBtn = el("btnRetrySrs");
  if (retryBtn) {
    retryBtn.style.display = failed ? "inline-block" : "none";
    retryBtn.disabled = loading;
  }
}

function storageKey(chainId, fsmAddr, fleetId, account = activeAccount) {
  const acc = String(account || "anon").toLowerCase();
  return `aether:fleet:${acc}:${chainId}:${String(fsmAddr || "").toLowerCase()}:${fleetId}`;
}

const inMemoryFleetSecrets = new Map();

function purgeLegacyLocalStorageSecrets() {
  try {
    const toRemove = [];
    for (let i = 0; i < window.localStorage.length; i++) {
      const k = window.localStorage.key(i);
      if (k && (k.startsWith("aether:fleet:") || k === "aether:u01:pending_wal:v1")) {
        toRemove.push(k);
      }
    }
    for (const k of toRemove) window.localStorage.removeItem(k);
  } catch {}
}
purgeLegacyLocalStorageSecrets();

export function loadLocalFleetSecret(chainId, fsmAddr, fleetId) {
  const key = storageKey(chainId, fsmAddr, fleetId);
  return inMemoryFleetSecrets.get(key) || null;
}

export function saveLocalFleetSecret(chainId, fsmAddr, fleetId, data) {
  const key = storageKey(chainId, fsmAddr, fleetId);
  const acc = String(data?.account || activeAccount || "").toLowerCase();
  inMemoryFleetSecrets.set(key, { ...data, account: acc, chainId: Number(data?.chainId || chainId || 0) });
  try { window.localStorage.removeItem(key); } catch {}
}

// U-08a: Auto-loaded deployments.json + Unified EIP-712 Salt Session + Pending WAL (zero random salt)
let deploymentsManifest = null;
let activeDeployment = null;
let lastValidDeployment = null;
let deploymentsConfigValid = false;
let deploymentsConfigErrors = [];
const eip712SaltSession = new UnifiedEip712SaltSession();
const coordWal = new EncryptedIndexedDbWal();
try { window.localStorage.removeItem("aether:u01:pending_wal:v1"); } catch {}

function renderWalLog() {
  const box = el("walLog");
  if (!box) return;
  const entries = coordWal.getAll();
  if (!entries.length) {
    box.textContent = "Pending WAL 尚無紀錄";
    return;
  }
  const masked = entries.slice(-5).map((e) => ({
    id: e.id,
    fleetId: e.fleetId,
    action: e.action,
    status: e.status,
    txHash: e.txHash || null,
    updatedAt: e.updatedAt,
    secret: "***已加密遮罩***",
  }));
  box.textContent = JSON.stringify(masked, null, 2);
}

function renderDeploymentsTable() {
  if (!activeDeployment) return;
  if (el("netBadge")) {
    el("netBadge").textContent = `${activeDeployment.name} (Chain ${activeDeployment.chainId})`;
  }
  if (el("networkSelect")) {
    el("networkSelect").value = String(activeDeployment.chainId);
  }
  if (el("deploymentsAddressTable")) {
    const lines = [
      `網路：${activeDeployment.name} (ChainId: ${activeDeployment.chainId})`,
      `RPC：${activeDeployment.rpc}`,
      "--- 自動載入合約地址（唯讀）---",
      ...Object.entries(activeDeployment.contracts).map(([k, v]) => `${k.padEnd(18, " ")} ${v}`),
    ];
    el("deploymentsAddressTable").textContent = lines.join("\n");
  }
}

const verifiedRpcChains = new Set();

function applyDeploymentsValidation(dep, expectedChainId = null, validationOptions = undefined) {
  const res = validateDeploymentConfig(dep, expectedChainId, validationOptions);
  deploymentsConfigValid = res.ok;
  deploymentsConfigErrors = res.ok ? [] : res.errors;
  if (!res.ok) {
    const msg = `【啟動阻斷】deployments.json 合約設定驗證失敗：\n- ${res.errors.join("\n- ")}`;
    if (el("deploymentsAddressTable")) el("deploymentsAddressTable").textContent = msg;
    if (el("chainMismatchBanner")) {
      el("chainMismatchBanner").style.display = "flex";
      if (el("chainMismatchText")) el("chainMismatchText").textContent = msg;
    }
    document.querySelectorAll("button").forEach((b) => {
      if (b.id && !["btnConnect", "btnConnectTop", "btnSwitchTargetChain", "btnClearWal"].includes(b.id) && b.id.startsWith("btn")) {
        b.disabled = true;
      }
    });
    throw new Error(msg);
  }
  if (el("chainMismatchBanner") && (!activeAccount || Number(activeChainId) === Number(dep.chainId))) {
    el("chainMismatchBanner").style.display = "none";
  }
  return true;
}

async function ensureRpcMatchesDeployment(dep, options = {}) {
  if (!dep) throw new Error("找不到目標網路部署設定");
  const cacheKey = `${dep.chainId}:${dep.rpc}`;
  if (verifiedRpcChains.has(cacheKey)) return true;
  const signal = options?.signal;
  const res = await verifyDeploymentRpcChainId(dep, undefined, signal);
  if (!res.ok) {
    if (signal?.aborted || res.aborted) {
      const ab = new Error(res.error || "RPC 鏈編號驗證已中止（暫時性逾時）");
      ab.name = "AbortError";
      ab.isDefinitePreBroadcast = true;
      ab.isPreBroadcastTimeout = true;
      throw ab;
    }
    deploymentsConfigValid = false;
    deploymentsConfigErrors = [res.error];
    throw new Error(res.error);
  }
  const codeRes = await verifyDeploymentOnChain(dep, undefined, signal);
  if (!codeRes.ok) {
    if (signal?.aborted || codeRes.aborted) {
      const ab = new Error(codeRes.error || "RPC 鏈上合約驗證已中止（暫時性逾時）");
      ab.name = "AbortError";
      ab.isDefinitePreBroadcast = true;
      ab.isPreBroadcastTimeout = true;
      throw ab;
    }
    deploymentsConfigValid = false;
    deploymentsConfigErrors = [codeRes.error];
    throw new Error(codeRes.error);
  }
  verifiedRpcChains.add(cacheKey);
  return true;
}

export async function initDeploymentsConfig(preferredChainId = undefined) {
  deploymentsManifest = await loadDeploymentsManifest();
  // U-24g: Strictly distinguish omitted (undefined) from explicit null or ""
  const isExplicitNullPreferred = preferredChainId === null;
  const isExplicitEmptyPreferred =
    typeof preferredChainId === "string" && preferredChainId.trim() === "";
  const isInvalidExplicitPreferred = isExplicitNullPreferred || isExplicitEmptyPreferred;
  let resolvedPreferred = preferredChainId;
  if (
    !isInvalidExplicitPreferred &&
    resolvedPreferred === undefined &&
    typeof window !== "undefined" &&
    window.ethereum?.request
  ) {
    try {
      const chainHex = await Promise.race([
        window.ethereum.request({ method: "eth_chainId" }),
        new Promise((resolve) => setTimeout(() => resolve(null), 1200)),
      ]);
      if (typeof chainHex === "string" && chainHex.startsWith("0x")) {
        const walletCid = parseInt(chainHex, 16);
        if (walletCid > 0) {
          activeChainId = walletCid;
          if (deploymentsManifest?.networks?.[String(walletCid)]) {
            resolvedPreferred = walletCid;
          }
        }
      }
    } catch {}
  }
  const rawDefaultCid = deploymentsManifest?.defaultChainId;
  const resolvedManifestKey = isExplicitNullPreferred
    ? "null"
    : isExplicitEmptyPreferred
      ? ""
      : resolvedPreferred !== undefined && String(resolvedPreferred).trim() !== ""
        ? String(resolvedPreferred).trim()
        : rawDefaultCid === null
          ? "null"
          : rawDefaultCid === undefined
            ? "undefined"
            : String(rawDefaultCid).trim();
  const isProductionBundle =
    typeof globalThis !== "undefined" && globalThis.__AETHER_RELEASE_MODE__ === "PRODUCTION";
  const candidateDeployment = isInvalidExplicitPreferred
    ? null
    : selectNetworkDeployment(deploymentsManifest, resolvedPreferred);
  const observedExpectedCid = activeChainId || (isInvalidExplicitPreferred ? null : preferredChainId);
  // U-24g: Atomic assignment — validate FIRST, assign activeDeployment ONLY after all checks pass
  applyDeploymentsValidation(candidateDeployment, observedExpectedCid, {
    manifestKey: resolvedManifestKey,
    defaultChainId: deploymentsManifest?.defaultChainId,
    isProductionBundle,
  });
  activeDeployment = candidateDeployment;
  if (activeDeployment) lastValidDeployment = activeDeployment;
  renderDeploymentsTable();
  renderWalLog();
  reconcilePendingTxLocksOnLoad().catch(() => {});
  if (activeDeployment?.rpc && typeof fetch === "function") {
    ensureRpcMatchesDeployment(activeDeployment).catch((err) => {
      debugLog("boot-onchain-deployment-verify-warn", String(err));
      if (!deploymentsConfigValid) {
        const errMsg = `【鏈上合約驗證失敗】${String(err?.message || err)}`;
        if (el("deploymentsAddressTable")) {
          el("deploymentsAddressTable").textContent = errMsg;
        }
        if (el("chainMismatchBanner")) {
          el("chainMismatchBanner").style.display = "flex";
          if (el("chainMismatchText")) el("chainMismatchText").textContent = errMsg;
        }
        document.querySelectorAll("button").forEach((b) => {
          if (b.id && !["btnConnect", "btnConnectTop", "btnSwitchTargetChain", "btnClearWal", "btnForceUnlockTx", "btnManualReconcileUnlock"].includes(b.id) && b.id.startsWith("btn")) {
            b.disabled = true;
          }
        });
      }
      updateChainMismatchBanner(activeChainId || activeDeployment?.chainId);
    });
  }
  return activeDeployment;
}

export function requireActiveChainId() {
  const cid = Number(activeChainId || activeDeployment?.chainId || 0);
  if (!cid) throw new Error(t("error.noActiveChainId"));
  return cid;
}

export function getRpcUrl() {
  return activeDeployment?.rpc || "";
}

export function getContract(key) {
  const addr = activeDeployment?.contracts?.[key] || "";
  if (!addr) throw new Error(t("error.contractNotDeployed", { name: key }));
  return addr;
}

function createWalletEip712Signer() {
  return {
    async signTypedData(typedData) {
      if (!window.ethereum || !activeAccount) {
        throw new Error("請先連線錢包，才能以 EIP-712 派生確定性鹽值。");
      }
      const payload = JSON.stringify({
        domain: typedData.domain,
        types: {
          EIP712Domain: [
            { name: "name", type: "string" },
            { name: "version", type: "string" },
            { name: "chainId", type: "uint256" },
            { name: "verifyingContract", type: "address" },
          ],
          SaltDerivation: typedData.types.SaltDerivation,
        },
        primaryType: typedData.primaryType,
        message: typedData.message,
      });
      return window.ethereum.request({
        method: "eth_signTypedData_v4",
        params: [activeAccount, payload],
      });
    },
  };
}

export function switchBridgeTab(tabId) {
  document.querySelectorAll(".u08-tab-btn").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.tab === tabId);
  });
  document.querySelectorAll(".u08-panel").forEach((panel) => {
    panel.classList.toggle("active", panel.id === tabId);
  });
}

function toBytes32Hex(val) {
  const trimmed = String(val).trim();
  const bn = trimmed.startsWith("0x") ? BigInt(trimmed) : BigInt(trimmed);
  return `0x${bn.toString(16).padStart(64, "0")}`;
}

async function rpc(method, params = [], options = {}) {
  const url = getRpcUrl();
  const res = await fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params }),
    ...(options?.signal ? { signal: options.signal } : {}),
  });
  const json = await res.json();
  if (json.error) throw new Error(json.error.message || JSON.stringify(json.error));
  return json.result;
}

async function ethCall(to, data) {
  return rpc("eth_call", [{ to, data }, "latest"]);
}

async function getLatestBlock() {
  const b = await rpc("eth_getBlockByNumber", ["latest", false]);
  return {
    number: BigInt(b.number),
    timestamp: BigInt(b.timestamp),
  };
}

function updateChainMismatchBanner(walletChainId) {
  const banner = el("chainMismatchBanner");
  const textEl = el("chainMismatchText");
  if (!banner) return;
  if (!deploymentsConfigValid) {
    banner.style.display = "flex";
    if (textEl) textEl.textContent = `【網路阻斷】${deploymentsConfigErrors.join("；") || "部署設定無效"}`;
    return;
  }
  const targetChainId = Number(activeDeployment?.chainId || 0);
  if (!activeAccount || !walletChainId || !targetChainId) {
    banner.style.display = "none";
    return;
  }
  if (Number(walletChainId) !== targetChainId) {
    banner.style.display = "flex";
    if (textEl) {
      textEl.textContent = t("error.chainMismatch", {
        walletChainId: Number(walletChainId),
        targetName: activeDeployment?.name || "目標鏈",
        targetChainId,
      });
    }
  } else {
    banner.style.display = "none";
  }
}

async function ensureWalletChainMatchesDeployment(options = {}) {
  const targetChainId = Number(activeDeployment?.chainId || 0);
  if (!targetChainId) return;
  let chainHex = null;
  if (window.ethereum) {
    chainHex = await window.ethereum.request({ method: "eth_chainId" });
  } else {
    chainHex = await rpc("eth_chainId", [], options);
  }
  const walletChainId = parseInt(chainHex, 16);
  activeChainId = walletChainId;
  updateChainMismatchBanner(walletChainId);
  if (walletChainId !== targetChainId) {
    throw new Error(
      t("error.chainMismatch", {
        walletChainId,
        targetName: activeDeployment?.name || "目標鏈",
        targetChainId,
      })
    );
  }
  if (activeDeployment?.rpc) {
    await ensureRpcMatchesDeployment(activeDeployment, options);
  }
}

if (el("btnSwitchTargetChain")) {
  el("btnSwitchTargetChain").onclick = async () => {
    try {
      const targetDep =
        activeDeployment ||
        lastValidDeployment ||
        (deploymentsManifest ? selectNetworkDeployment(deploymentsManifest, deploymentsManifest.defaultChainId) : null);
      const targetChainId = Number(targetDep?.chainId || 0);
      if (!window.ethereum || !targetChainId) return;
      const chainIdHex = `0x${targetChainId.toString(16)}`;
      try {
        await window.ethereum.request({
          method: "wallet_switchEthereumChain",
          params: [{ chainId: chainIdHex }],
        });
      } catch (switchErr) {
        if (switchErr?.code === 4902 && targetDep?.rpc) {
          await window.ethereum.request({
            method: "wallet_addEthereumChain",
            params: [{
              chainId: chainIdHex,
              chainName: targetDep.name || `Chain ${targetChainId}`,
              rpcUrls: [targetDep.rpc],
              nativeCurrency: { name: "ETH", symbol: "ETH", decimals: 18 },
            }],
          });
        } else {
          throw switchErr;
        }
      }
      activeDeployment = targetDep;
      lastValidDeployment = targetDep;
      activeChainId = targetChainId;
      applyDeploymentsValidation(targetDep, targetChainId);
      await ensureRpcMatchesDeployment(targetDep);
      renderDeploymentsTable();
      updateChainMismatchBanner(targetChainId);
      document.querySelectorAll("button").forEach((b) => {
        if (b.id && b.id.startsWith("btn")) b.disabled = false;
      });
      await syncBridgeHudFromChain().catch(() => {});
      refreshTutorialProgress().catch(() => {});
      refreshAllActionGuards();
      playerLog("connLog", t("copilot.chainSwitched", { network: targetDep.name, chainId: targetChainId }));
    } catch (err) {
      debugLog("chain-switch-error", String(err));
      playerLog("connLog", t("error.chainSwitchFailed", { reason: translateContractError(err) }));
    }
  };
}

// U-11 #8 / U-16c: Cross-tab transaction lock strictly bound to (chainId, account, actionKey)
// with dropped-tx detection, strict nonce > check (no false replacement double-spend), and generation-guarded poller.
const TX_LOCK_PREFIX = "aether:u11:tx_lock:";
const TX_LOCK_DROPPED_MS = 10 * 60 * 1000;
const TX_LOCK_STALE_MS = 180_000;
const TX_LOCK_TAB_ID = `tab_${Math.random().toString(36).slice(2, 10)}_${Date.now()}`;
const MAX_PENDING_RELOAD_NOTICES = 5;
const inFlightActions = new Set();
const memoryTxLocks = new Map();
const actionButtonRegistry = new Map();
const txContextByHash = new Map();
const txTargetByHash = new Map();

function inFlightScopeKey(actionKey, account = activeAccount, chainId = activeChainId) {
  return `${txLockScopeChainId(chainId)}:${txLockScopeAccount(account)}:${actionKey}`;
}

function hasInFlightAction(actionKey, account = activeAccount, chainId = activeChainId) {
  return inFlightActions.has(inFlightScopeKey(actionKey, account, chainId)) || inFlightActions.has(actionKey);
}

function hasAnyInFlightForScope(account = activeAccount, chainId = activeChainId) {
  if (inFlightActions.size === 0) return false;
  const prefix = `${txLockScopeChainId(chainId)}:${txLockScopeAccount(account)}:`;
  for (const k of inFlightActions) {
    if (String(k).startsWith(prefix) || !String(k).includes(":")) return true;
  }
  return false;
}

function countInFlightForScope(account = activeAccount, chainId = activeChainId) {
  const prefix = `${txLockScopeChainId(chainId)}:${txLockScopeAccount(account)}:`;
  let n = 0;
  for (const k of inFlightActions) {
    if (String(k).startsWith(prefix) || !String(k).includes(":")) n++;
  }
  return n;
}

function addInFlightAction(actionKey, account = activeAccount, chainId = activeChainId) {
  inFlightActions.add(inFlightScopeKey(actionKey, account, chainId));
}

function deleteInFlightAction(actionKey, account = activeAccount, chainId = activeChainId) {
  inFlightActions.delete(inFlightScopeKey(actionKey, account, chainId));
  inFlightActions.delete(actionKey);
}

function listAllTxLockKeys() {
  const keySet = new Set();
  for (const k of memoryTxLocks.keys()) {
    if (k && k.startsWith(TX_LOCK_PREFIX)) keySet.add(k);
  }
  let storageError = null;
  try {
    for (let i = 0; i < window.localStorage.length; i++) {
      const k = window.localStorage.key(i);
      if (k && k.startsWith(TX_LOCK_PREFIX)) keySet.add(k);
    }
  } catch (err) {
    storageError = err;
  }
  return { keys: Array.from(keySet), storageError };
}

function updateForceUnlockButtonVisibility() {
  const btn = el("btnForceUnlockTx");
  const btnReconcile = el("btnManualReconcileUnlock");
  if ((!btn && !btnReconcile) || typeof window === "undefined") return;
  if (!activeAccount) {
    if (btn) btn.style.display = "none";
    if (btnReconcile) btnReconcile.style.display = "none";
    return;
  }
  let hasLock = false;
  const acc = txLockScopeAccount(activeAccount);
  const cid = Number(activeChainId || activeDeployment?.chainId || 0);
  const { keys } = listAllTxLockKeys();
  for (const k of keys) {
    const meta = parseTxLockStorageKey(k || "");
    if (!meta) continue;
    if (!meta.account || meta.account !== acc) continue;
    if (meta.chainId && cid && meta.chainId !== cid) continue;
    if (readTxLock(meta.actionKey, acc, cid)) {
      hasLock = true;
      break;
    }
  }
  if (btn) btn.style.display = hasLock ? "inline-flex" : "none";
  if (btnReconcile) btnReconcile.style.display = hasLock ? "inline-flex" : "none";
}

async function manualReconcileUnlockPendingTxLocks() {
  if (!activeAccount) {
    playerLog("connLog", "尚未連接錢包，無法執行手動對帳解鎖。");
    return { unlocked: 0, rpcFailed: 0, stillPending: 0 };
  }
  const activeInFlightCount = countInFlightForScope(activeAccount, activeChainId);
  if (activeInFlightCount > 0) {
    playerLog("connLog", `目前仍有 ${activeInFlightCount} 筆交易正在錢包簽章或廣播中，禁止對帳解除執行中的鎖定。`);
    return { unlocked: 0, rpcFailed: 0, stillPending: activeInFlightCount };
  }
  const acc = txLockScopeAccount(activeAccount);
  const cid = Number(activeChainId || activeDeployment?.chainId || 0);
  const { keys, storageError } = listAllTxLockKeys();
  if (storageError && keys.length === 0) {
    playerLog("connLog", "無法讀取瀏覽器本機儲存（localStorage 異常），維持鎖定狀態（fail-closed）。");
    return { unlocked: 0, rpcFailed: 1, stillPending: 0 };
  }

  let unlocked = 0;
  let rpcFailed = 0;
  let stillPending = 0;
  const messages = [];

  for (const k of keys) {
    const meta = parseTxLockStorageKey(k);
    if (!meta || !meta.account || meta.account !== acc) continue;
    if (meta.chainId && cid && meta.chainId !== cid) continue;
    if (hasInFlightAction(meta.actionKey, acc, cid)) continue;
    const lock = readTxLock(meta.actionKey, meta.account, meta.chainId || cid);
    if (!lock) continue;

    if (!lock.txHash && !lock.broadcastUnknown) {
      const res = await tryResolvePendingTxLock(lock);
      if (res.resolved) {
        syncButtonLockFromCrossTab(meta.actionKey, false);
        unlocked++;
      } else {
        stillPending++;
      }
      continue;
    }

    // Live RPC queries (strict fail-closed on RPC error)
    let receipt = null;
    let txObj = null;
    let chainNonce = null;
    try {
      if (lock.txHash) {
        receipt = window.ethereum
          ? await window.ethereum.request({ method: "eth_getTransactionReceipt", params: [lock.txHash] })
          : await rpc("eth_getTransactionReceipt", [lock.txHash]);
        txObj = window.ethereum
          ? await window.ethereum.request({ method: "eth_getTransactionByHash", params: [lock.txHash] })
          : await rpc("eth_getTransactionByHash", [lock.txHash]);
      }
      const nonceHex = window.ethereum
        ? await window.ethereum.request({ method: "eth_getTransactionCount", params: [lock.account || activeAccount, "latest"] })
        : await rpc("eth_getTransactionCount", [lock.account || activeAccount, "latest"]);
      if (nonceHex !== null && nonceHex !== undefined) {
        chainNonce = parseInt(String(nonceHex), 16);
      }
    } catch {
      rpcFailed++;
      const label = lock.txHash ? `交易 ${lock.txHash.slice(0, 10)}...` : `操作 ${meta.actionKey}（廣播結果未知）`;
      messages.push(`${label} 無法連線 RPC 完成對帳，維持鎖定（fail-closed）。`);
      continue;
    }

    if (receipt) {
      const ok = isReceiptSuccess(receipt);
      clearTxLock(lock.actionKey, ok ? "confirmed" : "failed", lock.account || activeAccount, lock.chainId || cid, lock.ownerToken || null);
      syncButtonLockFromCrossTab(meta.actionKey, false);
      unlocked++;
      messages.push(`交易 ${lock.txHash.slice(0, 10)}... 已查得鏈上回執（${ok ? "成功" : "失敗"}），已解鎖。`);
      continue;
    }

    const txNonce = typeof lock.nonce === "number" ? lock.nonce : Number.isFinite(Number(lock.nonce)) && lock.nonce !== null && lock.nonce !== "" ? Number(lock.nonce) : null;
    const isReplaced = receipt === null && txNonce !== null && typeof chainNonce === "number" && !Number.isNaN(chainNonce) && chainNonce > txNonce;
    const lockAgeMs = Date.now() - Number(lock.timestamp || 0);
    const isDropped = receipt === null && txObj === null && lockAgeMs > TX_LOCK_DROPPED_MS;

    if (isReplaced || isDropped) {
      const reasonText = isReplaced
        ? `鏈上最新 nonce（${chainNonce}）已大於此筆交易 nonce（${txNonce}），判定為已被較新交易取代`
        : `此筆交易已超過 10 分鐘且鏈上／記憶體池查無紀錄，判定為已逾時未入鏈`;
      let confirmed = true;
      if (typeof window !== "undefined" && typeof window.confirm === "function") {
        const c1 = window.confirm(`手動對帳結果：${reasonText}。確定要解鎖操作 ${meta.actionKey} 嗎？（第 1/2 次確認）`);
        const c2 = c1 ? window.confirm(`再次確認（第 2/2 次確認）：您已確認操作 ${meta.actionKey} 不再待確認，立即解鎖？`) : false;
        confirmed = Boolean(c1 && c2);
      }
      if (confirmed) {
        clearTxLock(lock.actionKey, "failed", lock.account || activeAccount, lock.chainId || cid, lock.ownerToken || null);
        syncButtonLockFromCrossTab(meta.actionKey, false);
        unlocked++;
        messages.push(`操作 ${meta.actionKey} ${isReplaced ? "已確認被較新交易取代" : "已確認逾時未入鏈"}，經雙重確認已解鎖。`);
      } else {
        stillPending++;
      }
    } else {
      stillPending++;
      const label = lock.txHash ? `交易 ${lock.txHash.slice(0, 10)}...` : `操作 ${meta.actionKey}（廣播結果未知）`;
      messages.push(`${label} 仍在鏈上待確認（未滿 10 分鐘或 nonce 尚未推進），維持鎖定。`);
    }
  }

  updateForceUnlockButtonVisibility();
  if (unlocked > 0) refreshAllHuds().catch(() => {});
  playerLog("connLog", messages.length > 0 ? messages : "目前沒有可對帳的待確認交易鎖定。");
  return { unlocked, rpcFailed, stillPending };
}

function forceUnlockAllPendingTxLocks() {
  if (!activeAccount) {
    playerLog("connLog", "尚未連接錢包，禁止解除其他帳號的交易鎖定。");
    return false;
  }
  // U-21a / U-24 Invariant #2: Never clear active in-flight Promises!
  const activeInFlightCount = countInFlightForScope(activeAccount, activeChainId);
  if (activeInFlightCount > 0) {
    playerLog("connLog", `目前仍有 ${activeInFlightCount} 筆交易正在錢包簽章或廣播中，禁止強制解除執行中的鎖定。`);
    return false;
  }
  if (typeof window !== "undefined" && typeof window.confirm === "function") {
    const ok1 = window.confirm("警告：強制解除交易鎖定可能導致重複送出交易。請先確認錢包內無待確認交易，確定要繼續嗎？（第 1/2 次確認）");
    if (!ok1) return false;
    const ok2 = window.confirm("再次確認（第 2/2 次確認）：您已確認鏈上沒有卡住的待確認交易，仍要強制解除本帳號的交易鎖定嗎？");
    if (!ok2) return false;
  }
  stopTxLockPoller();
  const acc = txLockScopeAccount(activeAccount);
  const cid = Number(activeChainId || activeDeployment?.chainId || 0);
  let cleared = 0;
  if (typeof window !== "undefined") {
    const { keys } = listAllTxLockKeys();
    for (const k of keys) {
      const meta = parseTxLockStorageKey(k);
      if (!meta) continue;
      if (!meta.account || meta.account !== acc) continue;
      if (!meta.chainId || (cid && meta.chainId !== cid)) continue;
      if (hasInFlightAction(meta.actionKey, meta.account, meta.chainId)) continue;
      const existing = readTxLock(meta.actionKey, meta.account, meta.chainId);
      if (!existing) continue;
      const lockFreshTs = Math.max(Number(existing.updatedAt || 0), Number(existing.timestamp || 0));
      if (existing.tabId && existing.tabId !== TX_LOCK_TAB_ID && Date.now() - lockFreshTs < TX_LOCK_STALE_MS) {
        continue;
      }
      if (clearTxLock(meta.actionKey, "failed", meta.account, meta.chainId, existing.ownerToken || null, { requireTabId: existing.tabId && existing.tabId === TX_LOCK_TAB_ID ? TX_LOCK_TAB_ID : null })) {
        syncButtonLockFromCrossTab(meta.actionKey, false);
        cleared++;
      }
    }
  }
  for (const [actionKey, btn] of actionButtonRegistry.entries()) {
    if (btn && !hasInFlightAction(actionKey, activeAccount, activeChainId)) btn.disabled = false;
  }
  updateForceUnlockButtonVisibility();
  playerLog("connLog", cleared > 0 ? `已透過雙重確認手動解除 ${cleared} 筆卡住的交易鎖定。` : "目前沒有可解除的交易鎖定。");
  return cleared > 0;
}
const txLockChannel = typeof BroadcastChannel !== "undefined" ? new BroadcastChannel("aether_u11_tx_locks") : null;

let txLockPollTimer = null;
let txLockPollInFlight = false;
let txLockPollerGen = 0;

function txLockScopeAccount(account = activeAccount) {
  return String(account || "anon").toLowerCase();
}

function txLockScopeChainId(chainId = activeChainId) {
  const cid = Number(chainId || activeDeployment?.chainId || 0);
  return cid > 0 ? String(cid) : "0";
}

function txLockStorageKey(actionKey, account = activeAccount, chainId = activeChainId) {
  return `${TX_LOCK_PREFIX}${txLockScopeChainId(chainId)}:${txLockScopeAccount(account)}:${actionKey}`;
}

function parseTxLockStorageKey(fullKey) {
  if (!fullKey || !fullKey.startsWith(TX_LOCK_PREFIX)) return null;
  const rest = fullKey.slice(TX_LOCK_PREFIX.length);
  const parts = rest.split(":");
  if (parts.length >= 3 && /^\d+$/.test(parts[0])) {
    return { chainId: Number(parts[0]), account: parts[1].toLowerCase(), actionKey: parts.slice(2).join(":") };
  }
  if (parts.length >= 2) {
    return { chainId: 0, account: parts[0].toLowerCase(), actionKey: parts.slice(1).join(":") };
  }
  return { chainId: 0, account: "", actionKey: rest };
}

function stopTxLockPoller() {
  txLockPollerGen++;
  txLockPollInFlight = false;
  if (txLockPollTimer && typeof window !== "undefined") {
    window.clearInterval(txLockPollTimer);
    txLockPollTimer = null;
  }
}

function filterValidPendingLock(parsed, account, chainId) {
  if (!parsed || typeof parsed !== "object") return null;
  const targetAcc = account ? String(account).toLowerCase() : (activeAccount ? String(activeAccount).toLowerCase() : null);
  if (parsed.account && targetAcc && parsed.account.toLowerCase() !== targetAcc) {
    return null;
  }
  const targetChain = Number(chainId || activeChainId || 0);
  if (parsed.chainId && targetChain && Number(parsed.chainId) !== targetChain) {
    return null;
  }
  if (parsed.status === "confirmed" || parsed.status === "failed") {
    return null;
  }
  return parsed;
}

function readTxLock(actionKey, account = activeAccount, chainId = activeChainId, options = null) {
  const scopedKey = txLockStorageKey(actionKey, account, chainId);
  const memCandidate = filterValidPendingLock(memoryTxLocks.get(scopedKey) || null, account, chainId);
  let raw = null;
  try {
    raw = window.localStorage.getItem(scopedKey);
  } catch (storageErr) {
    playerLog("connLog", "讀取瀏覽器本機儲存（localStorage 異常）失敗，已改用記憶體交易鎖並維持阻擋保護（fail-closed）。");
    if (options?.failClosed) {
      const err = new Error("無法讀取瀏覽器本機儲存（localStorage 異常），為防重複送出交易已阻擋本次操作。");
      err.isTxLockStorageError = true;
      err.cause = storageErr;
      throw err;
    }
    return memCandidate;
  }
  let lsCandidate = null;
  if (raw) {
    try {
      lsCandidate = filterValidPendingLock(JSON.parse(raw), account, chainId);
    } catch {
      lsCandidate = null;
    }
  }
  if (memCandidate && lsCandidate) {
    const memVer = Number(memCandidate.lockVersion || 0);
    const lsVer = Number(lsCandidate.lockVersion || 0);
    if (memVer > lsVer) return memCandidate;
    if (lsVer > memVer) return lsCandidate;
    return Number(memCandidate.updatedAt || 0) >= Number(lsCandidate.updatedAt || 0) ? memCandidate : lsCandidate;
  }
  return lsCandidate || memCandidate || null;
}

function writeTxLock(record, options = null) {
  const scopedChain = Number(record.chainId || activeChainId || activeDeployment?.chainId || 0);
  const scopedAcc = (record.account || activeAccount || "").toLowerCase();
  if (!scopedAcc) return false;
  const storageKeyStr = txLockStorageKey(record.actionKey, scopedAcc, scopedChain);
  let rawExisting = null;
  let storageReadFailed = null;
  try {
    rawExisting = window.localStorage.getItem(storageKeyStr);
  } catch (storageErr) {
    storageReadFailed = storageErr;
  }
  let lsExisting = null;
  if (rawExisting) {
    try {
      lsExisting = JSON.parse(rawExisting);
    } catch {}
  }
  const memExisting = memoryTxLocks.get(storageKeyStr) || null;
  let existing = lsExisting;
  if (memExisting && (!existing || Number(memExisting.lockVersion || 0) >= Number(existing.lockVersion || 0))) {
    existing = memExisting;
  }
  if (storageReadFailed && options?.failClosed) {
    // U-24 P0 #4: Preserve existing memory lock & explicitly report storage error (fail-closed)
    playerLog("connLog", "無法存取瀏覽器本機儲存（localStorage 異常），已保留記憶體交易鎖定並阻擋新交易。");
    const err = new Error("無法存取瀏覽器本機儲存（localStorage 異常），為防重複送出交易已阻擋本次操作。");
    err.isTxLockStorageError = true;
    err.cause = storageReadFailed;
    throw err;
  }
  // U-23a Invariant #2: Re-read existing lock before every write and enforce monotonic lockVersion & timestamp guard
  if (existing && existing.status === "pending") {
    const existingVer = Number(existing.lockVersion || 0);
    const incomingVer = Number(record.lockVersion || 0);
    const existingTs = Math.max(Number(existing.updatedAt || 0), Number(existing.timestamp || 0));
    const incomingTs = Math.max(Number(record.updatedAt || 0), Number(record.timestamp || 0));
    if (incomingVer > 0 && existingVer > incomingVer) {
      return false;
    }
    if (typeof record.expectedLockVersion === "number" && existingVer > record.expectedLockVersion) {
      return false;
    }
    if (
      existing.ownerToken &&
      record.ownerToken &&
      existing.ownerToken !== record.ownerToken &&
      (existingVer > incomingVer || (existingTs >= incomingTs && incomingVer <= existingVer))
    ) {
      return false;
    }
    if (
      !record.ownerToken &&
      existing.ownerToken &&
      (existingVer > incomingVer || existingTs > incomingTs)
    ) {
      return false;
    }
  }
  const nextVersion = Math.max(Number(existing?.lockVersion || 0) + 1, Number(record.lockVersion || 1));
  const nowTs = Date.now();
  const scoped = {
    ...record,
    chainId: scopedChain,
    account: scopedAcc,
    tabId: record.tabId || existing?.tabId || TX_LOCK_TAB_ID,
    lockVersion: nextVersion,
    timestamp: Number(record.timestamp || existing?.timestamp || nowTs),
    updatedAt: Math.max(nowTs, Number(existing?.updatedAt || 0) + 1),
    status: record.status === "confirmed" || record.status === "failed" ? record.status : "pending",
  };
  delete scoped.expectedLockVersion;
  // U-24 P0 #4: ALWAYS persist in memoryTxLocks first so a localStorage write failure NEVER drops the lock!
  if (scoped.status === "pending") {
    memoryTxLocks.set(storageKeyStr, scoped);
  } else {
    memoryTxLocks.delete(storageKeyStr);
  }
  record.lockVersion = nextVersion;
  try {
    window.localStorage.setItem(storageKeyStr, JSON.stringify(scoped));
  } catch (storageErr) {
    playerLog("connLog", "瀏覽器本機儲存（localStorage 異常）寫入失敗，已改由記憶體保留交易鎖定並報錯（fail-closed），請勿重新整理。");
    updateForceUnlockButtonVisibility();
    if (scoped.status === "pending" && (scoped.txHash || scoped.broadcastUnknown)) {
      startTxLockPoller();
    }
    if (options?.failClosed) {
      // Remove tentative pre-broadcast memory lock ONLY if caller has not broadcast anything yet (no txHash & not broadcastUnknown)
      if (!scoped.txHash && !scoped.broadcastUnknown && !existing) {
        memoryTxLocks.delete(storageKeyStr);
      } else if (existing) {
        memoryTxLocks.set(storageKeyStr, existing);
      }
      const err = new Error("無法寫入交易鎖定至瀏覽器本機儲存（localStorage 異常），已保留既有記憶體鎖定並阻擋本次操作。");
      err.isTxLockStorageError = true;
      err.cause = storageErr;
      throw err;
    }
    return true;
  }
  txLockChannel?.postMessage({ type: "lock", record: scoped });
  if (scoped.status === "pending" && (scoped.txHash || scoped.broadcastUnknown)) {
    startTxLockPoller();
  }
  updateForceUnlockButtonVisibility();
  return true;
}

function clearTxLock(
  actionKey,
  finalStatus = "confirmed",
  account = activeAccount,
  chainId = activeChainId,
  expectedOwnerToken = null,
  options = null
) {
  try {
    const acc = txLockScopeAccount(account);
    const cid = Number(chainId || activeChainId || activeDeployment?.chainId || 0);
    const scopedKey = txLockStorageKey(actionKey, acc, cid);
    const existing = readTxLock(actionKey, acc, cid);
    if (expectedOwnerToken && existing && existing.ownerToken && existing.ownerToken !== expectedOwnerToken) {
      debugLog("tx-lock-clear-owner-mismatch", { actionKey, expectedOwnerToken, actualOwnerToken: existing.ownerToken });
      return false;
    }
    if (options?.requireTabId && existing && existing.tabId && existing.tabId !== options.requireTabId) {
      debugLog("tx-lock-clear-tab-mismatch", { actionKey, expectedTabId: options.requireTabId, actualTabId: existing.tabId });
      return false;
    }
    memoryTxLocks.delete(scopedKey);
    try {
      window.localStorage.removeItem(scopedKey);
    } catch {}
    txLockChannel?.postMessage({
      type: "unlock",
      actionKey,
      account: acc,
      chainId: cid,
      status: finalStatus,
      ownerToken: expectedOwnerToken || undefined,
      tabId: options?.requireTabId || TX_LOCK_TAB_ID,
    });
    updateForceUnlockButtonVisibility();
    return true;
  } catch {
    return false;
  }
}

function startTxLockPoller() {
  if (txLockPollTimer || typeof window === "undefined" || !activeAccount) return;
  const boundGen = ++txLockPollerGen;
  txLockPollTimer = window.setInterval(async () => {
    if (txLockPollInFlight || boundGen !== txLockPollerGen) return;
    txLockPollInFlight = true;
    const snapAccount = txLockScopeAccount(activeAccount);
    const snapChainId = Number(activeChainId || activeDeployment?.chainId || 0);
    try {
      const { keys } = listAllTxLockKeys();
      let pendingRemaining = 0;
      for (const k of keys) {
        if (boundGen !== txLockPollerGen) return;
        if (txLockScopeAccount(activeAccount) !== snapAccount) return;
        if (Number(activeChainId || activeDeployment?.chainId || 0) !== snapChainId) return;
        const meta = parseTxLockStorageKey(k);
        if (!meta) continue;
        if (meta.account && meta.account !== snapAccount) continue;
        if (meta.chainId && snapChainId && meta.chainId !== snapChainId) continue;
        const lock = readTxLock(meta.actionKey, snapAccount, snapChainId);
        if (!lock) continue;
        const res = await tryResolvePendingTxLock(lock);
        if (boundGen !== txLockPollerGen || txLockScopeAccount(activeAccount) !== snapAccount || Number(activeChainId || activeDeployment?.chainId || 0) !== snapChainId) {
          return;
        }
        if (res.resolved) {
          syncButtonLockFromCrossTab(meta.actionKey, false);
          if (res.outcome === "reverted" && lock.txHash) {
            playerLog("connLog", `待確認交易（${lock.txHash.slice(0, 10)}...）已在鏈上執行失敗，已解除鎖定。`);
          } else if (res.outcome === "replaced" && lock.txHash) {
            playerLog("connLog", `待確認交易（${lock.txHash.slice(0, 10)}...）已被較新交易取代，已解除鎖定。`);
          } else if (res.outcome === "dropped" && lock.txHash) {
            playerLog("connLog", `待確認交易（${lock.txHash.slice(0, 10)}...）已確認未上鏈且離開記憶體池，已解除鎖定。`);
          }
          refreshAllHuds().catch(() => {});
        } else {
          pendingRemaining++;
        }
      }
      if (pendingRemaining === 0 && boundGen === txLockPollerGen) {
        stopTxLockPoller();
      }
    } catch {
    } finally {
      txLockPollInFlight = false;
    }
  }, 3000);
}

function syncButtonLockFromCrossTab(actionKey, locked) {
  const btn = actionButtonRegistry.get(actionKey);
  if (btn) btn.disabled = Boolean(locked);
}

if (typeof window !== "undefined") {
  window.addEventListener("storage", (ev) => {
    const meta = parseTxLockStorageKey(ev.key || "");
    if (!meta) return;
    if (meta.account && activeAccount && meta.account !== activeAccount.toLowerCase()) return;
    if (meta.chainId && activeChainId && meta.chainId !== Number(activeChainId)) return;
    syncButtonLockFromCrossTab(meta.actionKey, Boolean(ev.newValue));
  });
}
if (txLockChannel) {
  txLockChannel.onmessage = (ev) => {
    const msg = ev?.data;
    if (!msg) return;
    if (msg.type === "lock" && msg.record?.actionKey) {
      if (msg.record.account && activeAccount && msg.record.account.toLowerCase() !== activeAccount.toLowerCase()) return;
      if (msg.record.chainId && activeChainId && Number(msg.record.chainId) !== Number(activeChainId)) return;
      syncButtonLockFromCrossTab(msg.record.actionKey, msg.record.status === "pending");
    } else if (msg.type === "unlock" && msg.actionKey) {
      if (msg.account && activeAccount && msg.account.toLowerCase() !== activeAccount.toLowerCase()) return;
      if (msg.chainId && activeChainId && Number(msg.chainId) !== Number(activeChainId)) return;
      syncButtonLockFromCrossTab(msg.actionKey, false);
    }
  };
}

async function fetchAccountNonce(account, options = {}) {
  if (!account) return null;
  try {
    const hex = window.ethereum
      ? await window.ethereum.request({ method: "eth_getTransactionCount", params: [account, "pending"] })
      : await rpc("eth_getTransactionCount", [account, "pending"], options);
    return parseInt(hex, 16);
  } catch {
    return null;
  }
}

async function reconcilePendingTxLocksOnLoad() {
  // U-21a Invariant #2: Disconnected boot MUST NEVER inspect or clear other accounts' tx_locks
  if (!activeAccount) return;
  const snapAccount = txLockScopeAccount(activeAccount);
  const snapChainId = Number(activeChainId || activeDeployment?.chainId || 0);
  try {
    const { keys } = listAllTxLockKeys();
    let resolvedAnyCount = 0;
    let stillPendingCount = 0;
    const notices = [];
    for (const k of keys) {
      if (txLockScopeAccount(activeAccount) !== snapAccount) return;
      if (Number(activeChainId || activeDeployment?.chainId || 0) !== snapChainId) return;
      const meta = parseTxLockStorageKey(k);
      if (!meta) continue;
      if (!meta.account || meta.account !== snapAccount) continue;
      if (meta.chainId && snapChainId && meta.chainId !== snapChainId) continue;
      const lock = readTxLock(meta.actionKey, meta.account || activeAccount, meta.chainId || snapChainId);
      if (!lock) continue;
      if (lock.account && activeAccount && lock.account.toLowerCase() !== activeAccount.toLowerCase()) continue;
      if (lock.chainId && snapChainId && Number(lock.chainId) !== snapChainId) continue;
      const res = await tryResolvePendingTxLock(lock);
      if (txLockScopeAccount(activeAccount) !== snapAccount || Number(activeChainId || activeDeployment?.chainId || 0) !== snapChainId) {
        return;
      }
      if (res.resolved) {
        resolvedAnyCount++;
        syncButtonLockFromCrossTab(meta.actionKey, false);
        if (lock.txHash) {
          if (res.outcome === "confirmed") {
            notices.push(`重新整理前送出的交易（${lock.txHash.slice(0, 10)}...）已在鏈上確認入帳，已自動同步狀態。`);
          } else if (res.outcome === "reverted") {
            notices.push(`重新整理前送出的交易（${lock.txHash.slice(0, 10)}...）已在鏈上執行失敗，未入帳並已解除鎖定。`);
          } else if (res.outcome === "replaced") {
            notices.push(`重新整理前送出的交易（${lock.txHash.slice(0, 10)}...）已被較新交易取代，已解除鎖定。`);
          } else if (res.outcome === "dropped") {
            notices.push(`重新整理前送出的交易（${lock.txHash.slice(0, 10)}...）已從記憶體池消失且未入鏈，已解除鎖定。`);
          }
        }
      } else {
        stillPendingCount++;
        syncButtonLockFromCrossTab(meta.actionKey, true);
      }
    }
    if (resolvedAnyCount > 0) {
      refreshAllHuds().catch(() => {});
    }
    if (stillPendingCount > 0) {
      startTxLockPoller();
      notices.push(`偵測到 ${stillPendingCount} 筆待確認交易仍在鏈上處理中，已啟動自動追蹤並將於確認後解除鎖定。`);
    }
    if (notices.length > 0) {
      const shown = notices.slice(0, MAX_PENDING_RELOAD_NOTICES);
      const hiddenCount = notices.length - shown.length;
      if (hiddenCount > 0) {
        shown.push(`（另有 ${hiddenCount} 筆待確認或已結算交易通知已折疊截斷顯示）`);
      }
      const prevConn = el("connLog")?.textContent?.trim();
      playerLog("connLog", prevConn ? [prevConn, ...shown] : shown);
    }
  } catch {}
}

async function tryResolvePendingTxLock(lock) {
  if (!lock) return { resolved: true, outcome: "stale" };
  const lockAccount = lock.account || activeAccount;
  const lockChainId = Number(lock.chainId || 0);
  const curChainId = Number(activeChainId || activeDeployment?.chainId || 0);
  // U-16c: Strictly block cross-chain resolution/unlock
  if (lockChainId > 0 && curChainId > 0 && lockChainId !== curChainId) {
    return { resolved: false, outcome: "wrong_chain" };
  }
  if (lock.txHash) {
    let receiptRpcOk = false;
    try {
      const receipt = window.ethereum
        ? await window.ethereum.request({ method: "eth_getTransactionReceipt", params: [lock.txHash] })
        : await rpc("eth_getTransactionReceipt", [lock.txHash]);
      receiptRpcOk = true;
      if (receipt) {
        if (isReceiptSuccess(receipt)) {
          clearTxLock(lock.actionKey, "confirmed", lockAccount, lockChainId || curChainId, lock.ownerToken || null);
          return { resolved: true, outcome: "confirmed" };
        }
        clearTxLock(lock.actionKey, "failed", lockAccount, lockChainId || curChainId, lock.ownerToken || null);
        return { resolved: true, outcome: "reverted" };
      }
    } catch {}
    // U-22a Invariant #2: Fail-closed when RPC is unreachable — NEVER unlock or claim safe unlock!
    if (!receiptRpcOk) {
      return { resolved: false, outcome: "rpc_unavailable" };
    }
    // U-22a Invariant #2: Unlock ONLY on confirmed receipt, positive replacement tx verification, or double-confirmed manual reconcile/force-unlock.
    if (lock.replacementTxHash && lock.replacementTxHash.toLowerCase() !== lock.txHash.toLowerCase() && typeof lock.nonce === "number") {
      try {
        const replReceipt = window.ethereum
          ? await window.ethereum.request({ method: "eth_getTransactionReceipt", params: [lock.replacementTxHash] })
          : await rpc("eth_getTransactionReceipt", [lock.replacementTxHash]);
        const replTx = replReceipt
          ? (window.ethereum
              ? await window.ethereum.request({ method: "eth_getTransactionByHash", params: [lock.replacementTxHash] })
              : await rpc("eth_getTransactionByHash", [lock.replacementTxHash]))
          : null;
        if (
          replReceipt &&
          replTx &&
          String(replTx.from || "").toLowerCase() === String(lockAccount || "").toLowerCase() &&
          Number(replTx.nonce) === Number(lock.nonce)
        ) {
          clearTxLock(lock.actionKey, "failed", lockAccount, lockChainId || curChainId, lock.ownerToken || null);
          return { resolved: true, outcome: "replaced" };
        }
      } catch {}
    }
    return { resolved: false, outcome: "pending" };
  }
  // U-24 P0 #1: Broadcast outcome unknown (no txHash) MUST NEVER auto-expire on stale timer!
  if (lock.broadcastUnknown) {
    return { resolved: false, outcome: "broadcast_unknown" };
  }
  // Pre-broadcast lock without txHash: only expire if owned by this tab (or missing tabId), not inFlight, and past stale threshold
  if (
    !hasInFlightAction(lock.actionKey, lockAccount, lockChainId || curChainId) &&
    (!lock.tabId || lock.tabId === TX_LOCK_TAB_ID) &&
    Date.now() - Number(lock.timestamp || 0) > TX_LOCK_STALE_MS
  ) {
    clearTxLock(lock.actionKey, "failed", lockAccount, lockChainId || curChainId, lock.ownerToken || null, {
      requireTabId: lock.tabId || null,
    });
    return { resolved: true, outcome: "stale" };
  }
  return { resolved: false, outcome: "pending" };
}

async function estimateGasWithBuffer(from, to, data, fallbackGasHex = "0x186a00", options = {}) {
  try {
    const rawEst = window.ethereum
      ? await window.ethereum.request({ method: "eth_estimateGas", params: [{ from, to, data }] })
      : await rpc("eth_estimateGas", [{ from, to, data }], options);
    if (rawEst) {
      const est = BigInt(rawEst);
      if (est > 0n) {
        const buffered = (est * 125n) / 100n + 20_000n;
        const minGas = 21_000n;
        const finalGas = buffered > minGas ? buffered : minGas;
        return "0x" + finalGas.toString(16);
      }
    }
  } catch (err) {
    debugLog("estimate-gas-fallback", { to, fallbackGasHex, err: String(err) });
  }
  return fallbackGasHex;
}

const PRE_BROADCAST_QUERY_TIMEOUT_MS = 12_000;

function resolvePreBroadcastTimeoutMs(parentCtx = null) {
  const ctxMs = parentCtx?.preBroadcastTimeoutMs;
  if (typeof ctxMs === "number" && Number.isFinite(ctxMs) && ctxMs > 0) return ctxMs;
  const globalMs = typeof globalThis !== "undefined" ? globalThis.__PRE_BROADCAST_QUERY_TIMEOUT_MS__ : undefined;
  if (typeof globalMs === "number" && Number.isFinite(globalMs) && globalMs > 0) return globalMs;
  return PRE_BROADCAST_QUERY_TIMEOUT_MS;
}

function withPreBroadcastTimeout(promise, label, timeoutMs) {
  let timerId = null;
  const timeoutPromise = new Promise((_, reject) => {
    timerId = setTimeout(() => {
      const tErr = new Error(`廣播前查詢（${label}）逾時（${timeoutMs}ms），確定尚未送出交易，已釋放鎖定，請重試。`);
      tErr.isDefinitePreBroadcast = true;
      tErr.isPreBroadcastTimeout = true;
      reject(tErr);
    }, timeoutMs);
  });
  return Promise.race([
    Promise.resolve(promise).finally(() => {
      if (timerId !== null) clearTimeout(timerId);
    }),
    timeoutPromise,
  ]);
}

function isDefinitePreBroadcastError(err) {
  if (!err) return false;
  if (err.isDefinitePreBroadcast === true || err.isAccountSwitched === true || err.isChainSwitched === true) {
    return true;
  }
  const code = err.code ?? err.cause?.code;
  if (code === 4001 || code === 4100 || code === 4901 || code === "ACTION_REJECTED") return true;
  const msg = String(err.message || err.shortMessage || err || "");
  if (/user rejected|user denied|rejected the request|denied transaction signature/i.test(msg)) {
    return true;
  }
  if (/from\s*(?:address\s*)?mismatch|chain\s*(?:id\s*)?mismatch|account\s*mismatch|unauthorized|requested method and\/or account has not been authorized/i.test(msg)) {
    return true;
  }
  if (/execution reverted|insufficient funds|nonce too low|intrinsic gas too low|gas required exceeds allowance/i.test(msg)) {
    return true;
  }
  return false;
}

async function sendTx(to, data, gasLimit = "0x186a00", explicitTxCtx = null) {
  // U-24 P0 #2: Strictly local explicitTxCtx — ZERO global shared-map fallback!
  const parentCtx = explicitTxCtx || null;
  const expectedAccount = parentCtx?.account ? String(parentCtx.account).trim().toLowerCase() : null;
  const expectedChainId = parentCtx?.chainId != null ? Number(parentCtx.chainId) : null;

  let senderAccount = activeAccount || parentCtx?.account || null;
  let targetChainId = expectedChainId || Number(activeChainId || activeDeployment?.chainId || 0);

  const releasePreBroadcastLock = () => {
    if (parentCtx?.actionKey) {
      const lockAcc = parentCtx.account || senderAccount || activeAccount;
      const lockCid = expectedChainId || targetChainId || activeChainId;
      clearTxLock(
        parentCtx.actionKey,
        "failed",
        lockAcc,
        lockCid,
        parentCtx.ownerToken || null
      );
      if (typeof deleteInFlightAction === "function") {
        deleteInFlightAction(parentCtx.actionKey, lockAcc, lockCid);
      }
    }
    if (parentCtx?.btnEl) {
      parentCtx.btnEl.disabled = Boolean(parentCtx.prevDisabled);
    }
  };

  // U-24b P0 #3: Reset per-tx flags on parentCtx at the start of every new tx in a multi-tx action
  // so a previously confirmed approve tx NEVER masks a subsequent main tx's broadcastUnknown/timedOut!
  if (parentCtx) {
    parentCtx.confirmedOnChain = false;
    parentCtx.broadcastUnknown = false;
    parentCtx.timedOut = false;
    parentCtx.txHash = null;
  }

  // U-24f: Single unified pre-broadcast timeout + AbortController + preBroadcastAborted gate
  // Covers ALL async steps BEFORE eth_sendTransaction (early eth_chainId, ensureWalletChainMatchesDeployment,
  // ensureRpcMatchesDeployment fetch, eth_requestAccounts, eth_accounts, nonce, gas estimation).
  // Strictly cancelled BEFORE eth_sendTransaction so slow signing NEVER auto-releases tx_lock!
  const preTimeoutMs = resolvePreBroadcastTimeoutMs(parentCtx);
  const preAbortController = typeof AbortController !== "undefined" ? new AbortController() : null;
  let preBroadcastAborted = false;
  let preTimerId = null;

  const abortErr = () => {
    const e = new Error(`廣播前準備階段逾時（${preTimeoutMs}ms），確定尚未送出交易，已釋放鎖定，請重試。`);
    e.isDefinitePreBroadcast = true;
    e.isPreBroadcastTimeout = true;
    return e;
  };

  let chainIdHex;
  let nonceBeforeSend;
  let resolvedGas;

  const preparePreBroadcast = async () => {
    if (!deploymentsConfigValid) {
      const cfgErr = new Error(`合約部署設定尚未通過校驗：${deploymentsConfigErrors.join("；")}`);
      cfgErr.isDefinitePreBroadcast = true;
      throw cfgErr;
    }
    const reqOpts = preAbortController ? { signal: preAbortController.signal } : {};

    await ensureWalletChainMatchesDeployment(reqOpts);
    if (preBroadcastAborted) throw abortErr();

    targetChainId = requireActiveChainId();
    chainIdHex = `0x${targetChainId.toString(16)}`;

    if (window.ethereum) {
      const accounts = await window.ethereum.request({ method: "eth_requestAccounts" });
      if (preBroadcastAborted) throw abortErr();
      activeAccount = accounts[0];
    } else if (!activeAccount) {
      const accs = await rpc("eth_accounts", [], reqOpts);
      if (preBroadcastAborted) throw abortErr();
      activeAccount = accs[0];
    }
    if (!activeAccount) {
      const noAccErr = new Error("無可用簽名帳戶（請連接錢包或使用已解鎖帳戶的本地網路）");
      noAccErr.isDefinitePreBroadcast = true;
      throw noAccErr;
    }

    senderAccount = activeAccount;
    if (expectedChainId && Number(targetChainId) !== expectedChainId) {
      const chainSwErr = new Error(`偵測到網路已切換（預期鏈 ${expectedChainId}，目前 ${targetChainId}），已中止廣播以防誤送至錯誤網路。`);
      chainSwErr.isChainSwitched = true;
      chainSwErr.isDefinitePreBroadcast = true;
      throw chainSwErr;
    }
    if (expectedAccount && String(senderAccount).trim().toLowerCase() !== expectedAccount) {
      const accSwErr = new Error(`偵測到錢包帳號已切換，為防誤用新帳號廣播交易，已立即中止本次操作。`);
      accSwErr.isAccountSwitched = true;
      accSwErr.isDefinitePreBroadcast = true;
      throw accSwErr;
    }

    nonceBeforeSend = await fetchAccountNonce(senderAccount, reqOpts);
    if (preBroadcastAborted) throw abortErr();

    resolvedGas =
      !gasLimit || gasLimit === "auto"
        ? await estimateGasWithBuffer(senderAccount, to, data, "0x186a00", reqOpts)
        : gasLimit;
    if (preBroadcastAborted) throw abortErr();

    // U-24d / U-24f: Live wallet eth_accounts & eth_chainId re-check before eth_sendTransaction
    if (window.ethereum?.request && (expectedAccount || expectedChainId)) {
      const [liveAccs, liveChainHex] = await Promise.all([
        window.ethereum.request({ method: "eth_accounts" }),
        window.ethereum.request({ method: "eth_chainId" }),
      ]);
      if (preBroadcastAborted) throw abortErr();
      const liveWalletChain =
        typeof liveChainHex === "string" && liveChainHex.startsWith("0x")
          ? parseInt(liveChainHex, 16)
          : Number(liveChainHex);
      const liveWalletAcc = Array.isArray(liveAccs) && liveAccs[0] ? String(liveAccs[0]).trim().toLowerCase() : "";
      if (expectedChainId && (!Number.isFinite(liveWalletChain) || liveWalletChain !== expectedChainId)) {
        const chainSwErr = new Error(`廣播前即時核對偵測到錢包網路已切換（預期鏈 ${expectedChainId}，目前 ${String(liveChainHex)}），已中止廣播並釋放鎖定。`);
        chainSwErr.isChainSwitched = true;
        chainSwErr.isDefinitePreBroadcast = true;
        throw chainSwErr;
      }
      if (expectedAccount && liveWalletAcc !== expectedAccount) {
        const accSwErr = new Error(`廣播前即時核對偵測到錢包帳號已切換或中斷（確定未送出），已立即中止並釋放鎖定。`);
        accSwErr.isAccountSwitched = true;
        accSwErr.isDefinitePreBroadcast = true;
        throw accSwErr;
      }
    }

    // Re-check global account/chain synchronously right before invoking wallet/RPC eth_sendTransaction
    const liveAccCheck = String(activeAccount || "").trim().toLowerCase();
    const liveChainCheck = Number(activeChainId || targetChainId);
    if (expectedChainId && liveChainCheck !== expectedChainId) {
      const chainSwErr = new Error(`簽名前偵測到網路已切換（預期鏈 ${expectedChainId}，目前 ${liveChainCheck}），已中止廣播並釋放鎖定。`);
      chainSwErr.isChainSwitched = true;
      chainSwErr.isDefinitePreBroadcast = true;
      throw chainSwErr;
    }
    if (expectedAccount && liveAccCheck !== expectedAccount) {
      const accSwErr = new Error(`簽名前偵測到錢包帳號已切換，為防誤用新帳號廣播交易，已立即中止本次操作並釋放鎖定。`);
      accSwErr.isAccountSwitched = true;
      accSwErr.isDefinitePreBroadcast = true;
      throw accSwErr;
    }
  };

  try {
    const preTimeoutPromise = new Promise((_, reject) => {
      preTimerId = setTimeout(() => {
        preBroadcastAborted = true;
        try {
          preAbortController?.abort();
        } catch {}
        reject(abortErr());
      }, preTimeoutMs);
    });
    await Promise.race([preparePreBroadcast(), preTimeoutPromise]);
  } catch (preErr) {
    preBroadcastAborted = true;
    try {
      preAbortController?.abort();
    } catch {}
    releasePreBroadcastLock();
    if (preErr && typeof preErr === "object") {
      preErr.isDefinitePreBroadcast = true;
    }
    const errMsg = preErr instanceof Error ? preErr.message : String(preErr);
    playerLog("connLog", `廣播前準備中止（確定未送出），已釋放鎖定：${errMsg}`);
    throw preErr;
  } finally {
    if (preTimerId !== null) {
      clearTimeout(preTimerId);
      preTimerId = null;
    }
  }

  // U-24f: Hard gate immediately before eth_sendTransaction — late responses can NEVER trigger broadcast
  if (preBroadcastAborted) {
    releasePreBroadcastLock();
    throw abortErr();
  }

  let txHash;
  try {
    txHash = window.ethereum
      ? await window.ethereum.request({
          method: "eth_sendTransaction",
          params: [{ from: senderAccount, to, data, gas: resolvedGas, chainId: chainIdHex }],
        })
      : await rpc("eth_sendTransaction", [{ from: senderAccount, to, data, gas: resolvedGas, chainId: chainIdHex }]);
    if (!txHash || typeof txHash !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(txHash)) {
      throw new Error(`交易廣播回傳無效雜湊（結果未知）：${String(txHash)}`);
    }
  } catch (sendErr) {
    // U-24 P0 #1: If broadcast outcome is ambiguous/unknown (timeout, network error, RPC drop, etc.),
    // KEEP tx_lock locked with broadcastUnknown=true so duplicate txs cannot be sent!
    if (!isDefinitePreBroadcastError(sendErr)) {
      if (sendErr && typeof sendErr === "object") {
        sendErr.txBroadcastUnknown = true;
        sendErr.txPendingLocked = true;
        sendErr.nonce = nonceBeforeSend;
      }
      const lockActionKey =
        parentCtx?.actionKey ||
        `tx:${String(to || "0x").toLowerCase().slice(0, 10)}:${String(data || "0x").slice(0, 10)}:unknown`;
      const lockOwnerToken = parentCtx?.ownerToken || `tx-unk-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
      if (parentCtx) {
        parentCtx.broadcastUnknown = true;
        parentCtx.nonce = nonceBeforeSend;
        parentCtx.account = senderAccount;
        parentCtx.chainId = targetChainId;
      }
      writeTxLock({
        actionKey: lockActionKey,
        ownerToken: lockOwnerToken,
        txHash: null,
        broadcastUnknown: true,
        nonce: nonceBeforeSend,
        account: senderAccount,
        chainId: targetChainId,
        timestamp: Date.now(),
        status: "pending",
      });
      startTxLockPoller();
      playerLog("connLog", "交易廣播結果未知（RPC 逾時或連線中斷），已維持交易鎖定（fail-closed）防止重複送出；請待確認後使用手動對帳解鎖。");
    } else {
      releasePreBroadcastLock();
      const errCode = sendErr?.code ?? sendErr?.cause?.code;
      const errMsg = String(sendErr?.message || sendErr?.shortMessage || sendErr || "");
      if (errCode === 4100 || errCode === 4901 || /from\s*(?:address\s*)?mismatch|chain\s*(?:id\s*)?mismatch|account\s*mismatch/i.test(errMsg)) {
        if (sendErr && typeof sendErr === "object") {
          sendErr.isDefinitePreBroadcast = true;
        }
        playerLog("connLog", "偵測到帳號或網路已切換／未授權，確定未廣播交易，已立即釋放鎖定。");
      }
    }
    throw sendErr;
  }

  if (txHash && to) {
    txTargetByHash.set(String(txHash).toLowerCase(), String(to).toLowerCase());
  }
  const resolvedActionKey =
    parentCtx?.actionKey ||
    `tx:${String(to || "0x").toLowerCase().slice(0, 10)}:${String(data || "0x").slice(0, 10)}:${String(txHash).slice(0, 14)}`;
  const resolvedOwnerToken = parentCtx?.ownerToken || `tx-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
  const txBound = {
    actionKey: resolvedActionKey,
    ownerToken: resolvedOwnerToken,
    txHash,
    nonce: nonceBeforeSend,
    account: senderAccount,
    chainId: targetChainId,
    timedOut: false,
    confirmedOnChain: false,
    broadcastUnknown: false,
    parentCtx,
  };
  if (parentCtx) {
    parentCtx.txHash = txHash;
    parentCtx.nonce = nonceBeforeSend;
    parentCtx.account = senderAccount;
    parentCtx.chainId = targetChainId;
    parentCtx.txCtx = txBound;
    if (!Array.isArray(parentCtx.txHashes)) parentCtx.txHashes = [];
    parentCtx.txHashes.push(txHash);
  }
  txContextByHash.set(txHash, txBound);
  writeTxLock({
    actionKey: txBound.actionKey,
    ownerToken: txBound.ownerToken,
    txHash,
    nonce: nonceBeforeSend,
    account: senderAccount,
    chainId: targetChainId,
    timestamp: Date.now(),
    status: "pending",
  });
  return txHash;
}

function isReceiptSuccess(receipt) {
  if (!receipt) return false;
  return (
    receipt.status === "0x1" ||
    receipt.status === "success" ||
    receipt.status === 1 ||
    receipt.status === 1n
  );
}

function abiEventTopic(abi, eventName) {
  const ev = Array.isArray(abi) ? abi.find((x) => x.type === "event" && x.name === eventName) : null;
  return ev ? toEventSelector(ev) : undefined;
}

async function waitForReceipt(txHash, timeoutMs = 45000, options = {}) {
  const targetCtx = options.txCtx || txContextByHash.get(txHash);
  const markPendingAndStartPoller = (err) => {
    if (targetCtx) {
      targetCtx.timedOut = true;
      targetCtx.txHash = txHash;
      if (targetCtx.parentCtx) {
        targetCtx.parentCtx.timedOut = true;
        targetCtx.parentCtx.txHash = targetCtx.parentCtx.txHash || txHash;
      }
      writeTxLock({
        actionKey: targetCtx.actionKey,
        ownerToken: targetCtx.ownerToken,
        txHash,
        nonce: targetCtx.nonce,
        account: targetCtx.account || activeAccount,
        chainId: targetCtx.chainId || activeChainId,
        timestamp: Date.now(),
        status: "pending",
      });
    }
    startTxLockPoller();
    if (err && typeof err === "object") {
      err.txPendingLocked = true;
      err.txHash = txHash;
    }
  };

  try {
    await ensureWalletChainMatchesDeployment();
  } catch (chainErr) {
    markPendingAndStartPoller(chainErr);
    throw chainErr;
  }
  const effectiveTimeout = Number(window.__AETHER_TEST_RECEIPT_TIMEOUT_MS__ || timeoutMs);
  const deadline = Date.now() + effectiveTimeout;
  while (Date.now() < deadline) {
    let receipt;
    try {
      receipt = window.ethereum
        ? await window.ethereum.request({ method: "eth_getTransactionReceipt", params: [txHash] })
        : await rpc("eth_getTransactionReceipt", [txHash]);
    } catch (rpcErr) {
      // U-18b: Never clear tx_lock when waitForReceipt throws; delegate unlock strictly to reconcile poller
      markPendingAndStartPoller(rpcErr);
      throw rpcErr;
    }
    if (receipt) {
      if (targetCtx) {
        targetCtx.confirmedOnChain = true;
        if (targetCtx.parentCtx) targetCtx.parentCtx.confirmedOnChain = true;
      }
      if (!options.allowReverted && !isReceiptSuccess(receipt)) {
        debugLog("tx-receipt-reverted", { txHash, status: receipt.status });
        const revErr = new Error(t("error.txRevertedOnChain"));
        revErr.isOnChainReceipt = true;
        revErr.isOnChainRevert = true;
        throw revErr;
      }
      if (!options.allowEmptyLogs && isReceiptSuccess(receipt)) {
        const logs = Array.isArray(receipt.logs) ? receipt.logs : [];
        if (logs.length === 0) {
          debugLog("tx-receipt-empty-logs", { txHash });
          const e = new Error("交易回執未產生任何鏈上事件日誌，請確認目標合約已正確部署");
          e.isOnChainReceipt = true;
          throw e;
        }
        const expectedTo = String(options.expectedTo || txTargetByHash.get(String(txHash).toLowerCase()) || "").toLowerCase();
        if (expectedTo && receipt.to && String(receipt.to).toLowerCase() !== expectedTo) {
          debugLog("tx-receipt-target-mismatch", { txHash, expectedTo, actualTo: receipt.to });
          const e = new Error("交易回執目標合約位址不符，請確認部署清單與鏈上合約狀態");
          e.isOnChainReceipt = true;
          throw e;
        }
        const expectedTopics = Array.isArray(options.expectedTopics)
          ? options.expectedTopics.map((x) => String(x).toLowerCase())
          : (options.expectedTopic ? [String(options.expectedTopic).toLowerCase()] : []);
        const validLogs = logs.filter((l) => l && Array.isArray(l.topics) && l.topics.length > 0);
        if (validLogs.length === 0) {
          debugLog("tx-receipt-missing-topics", { txHash });
          const e = new Error("交易回執缺少有效事件主題，請確認目標合約已正確部署");
          e.isOnChainReceipt = true;
          throw e;
        }
        if (expectedTopics.length > 0 && !validLogs.some((l) => expectedTopics.includes(String(l.topics[0]).toLowerCase()))) {
          debugLog("tx-receipt-topic-mismatch", { txHash, expectedTopics });
          const e = new Error("交易回執未包含預期合約事件，請確認交易結果與合約介面");
          e.isOnChainReceipt = true;
          throw e;
        }
        if (expectedTo && !options.skipLogAddressCheck) {
          const logsWithAddr = validLogs.filter((l) => typeof l.address === "string" && l.address.startsWith("0x"));
          if (logsWithAddr.length > 0) {
            const allowedAddrs = new Set([expectedTo, ...(options.allowedLogAddresses || []).map((a) => String(a).toLowerCase())]);
            if (!logsWithAddr.some((l) => allowedAddrs.has(String(l.address).toLowerCase()))) {
              debugLog("tx-receipt-log-address-mismatch", { txHash, expectedTo });
              const e = new Error("交易回執事件來源合約不符，請確認目標合約部署位址");
              e.isOnChainReceipt = true;
              throw e;
            }
          }
        }
      }
      return receipt;
    }
    await new Promise((r) => setTimeout(r, Math.min(400, Math.max(25, effectiveTimeout / 4))));
  }
  const err = new Error(`等待交易回執逾時（已鎖定防重送，請待鏈上確認或取代）: ${txHash}`);
  err.isReceiptTimeout = true;
  markPendingAndStartPoller(err);
  throw err;
}

async function runExecuteTxCore(actionKey, btnEl, fn, ownerToken = null, scopeAccount = activeAccount, scopeChainId = activeChainId, prevDisabledOverride = undefined) {
  const prevDisabled = prevDisabledOverride !== undefined ? Boolean(prevDisabledOverride) : (btnEl ? btnEl.disabled : false);
  const resolvedOwnerToken = ownerToken || `core-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
  const cleanupEarlyReject = () => {
    deleteInFlightAction(actionKey, scopeAccount, scopeChainId);
    clearTxLock(actionKey, "failed", scopeAccount, scopeChainId, resolvedOwnerToken);
    const sameContext =
      txLockScopeAccount(scopeAccount) === txLockScopeAccount(activeAccount) &&
      Number(scopeChainId || 0) === Number(activeChainId || 0);
    if (btnEl && sameContext) btnEl.disabled = prevDisabled;
  };
  if (!activeDeployment || !deploymentsConfigValid) {
    cleanupEarlyReject();
    const msg = `合約部署設定無效或尚未通過校驗：${deploymentsConfigErrors.join("；") || "請切換至正確網路"}`;
    debugLog("tx-blocked-invalid-deployment", { actionKey, msg });
    throw new Error(msg);
  }
  const liveCheck = validateDeploymentConfig(activeDeployment, scopeChainId || activeDeployment.chainId);
  if (!liveCheck.ok) {
    deploymentsConfigValid = false;
    deploymentsConfigErrors = liveCheck.errors;
    cleanupEarlyReject();
    const msg = `合約部署設定校驗失敗：${liveCheck.errors.join("；")}`;
    throw new Error(msg);
  }
  addInFlightAction(actionKey, scopeAccount, scopeChainId);
  // U-24 P0 #2: Strictly local ctx — never stored in any shared/global map by actionKey
  const ctx = {
    actionKey,
    ownerToken: resolvedOwnerToken,
    txHash: null,
    txHashes: [],
    nonce: null,
    account: scopeAccount,
    chainId: scopeChainId,
    btnEl,
    prevDisabled: prevDisabledOverride !== undefined ? Boolean(prevDisabledOverride) : (btnEl ? btnEl.disabled : false),
    timedOut: false,
    broadcastUnknown: false,
    confirmedOnChain: false,
    sendTx: (to, data, gasLimit = "0x186a00") => sendTx(to, data, gasLimit, ctx),
    waitForReceipt: (txHash, timeoutMs = 45000, options = {}) => waitForReceipt(txHash, timeoutMs, { ...options, txCtx: ctx }),
  };
  const coreLockRec = {
    actionKey,
    ownerToken: resolvedOwnerToken,
    txHash: null,
    nonce: null,
    account: scopeAccount,
    chainId: scopeChainId,
    timestamp: Date.now(),
    status: "pending",
  };
  let coreLockOk = false;
  try {
    coreLockOk = writeTxLock(coreLockRec, { failClosed: true });
  } catch (storageErr) {
    cleanupEarlyReject();
    throw storageErr;
  }
  if (!coreLockOk) {
    deleteInFlightAction(actionKey, scopeAccount, scopeChainId);
    if (btnEl) btnEl.disabled = prevDisabled;
    const msg = "偵測到較新的交易鎖定或本機儲存衝突，為防重複送出已阻擋本次操作。";
    playerLog("connLog", msg);
    throw new Error(msg);
  }
  ctx.lockVersion = coreLockRec.lockVersion;
  if (btnEl) btnEl.disabled = true;
  let succeeded = false;
  try {
    const result = await fn(ctx);
    succeeded = !ctx.timedOut && !ctx.broadcastUnknown;
    return result;
  } catch (err) {
    if (err?.isReceiptTimeout || err?.txPendingLocked) {
      ctx.timedOut = true;
      if (err.txHash && !ctx.txHash) ctx.txHash = err.txHash;
    }
    if (err?.txBroadcastUnknown) {
      ctx.broadcastUnknown = true;
      if (err.nonce !== undefined && ctx.nonce === null) ctx.nonce = err.nonce;
    }
    if (err?.isOnChainReceipt) {
      ctx.confirmedOnChain = true;
    }
    throw err;
  } finally {
    if (ctx.txHash) txContextByHash.delete(ctx.txHash);
    if (Array.isArray(ctx.txHashes)) {
      for (const h of ctx.txHashes) txContextByHash.delete(h);
    }
    deleteInFlightAction(actionKey, scopeAccount, scopeChainId);
    // U-18b / U-24 P0 #1: If a txHash was broadcast OR broadcast outcome is unknown and not confirmed on-chain,
    // NEVER clear tx_lock — keep locked (in localStorage AND memoryTxLocks) and delegate unlock to reconcile!
    const mustKeepLocked = Boolean(ctx.broadcastUnknown || ctx.timedOut || (ctx.txHash && !succeeded && !ctx.confirmedOnChain));
    if (mustKeepLocked) {
      writeTxLock({
        actionKey,
        ownerToken: ctx.ownerToken,
        txHash: ctx.txHash || null,
        broadcastUnknown: Boolean(ctx.broadcastUnknown),
        nonce: ctx.nonce,
        account: ctx.account || scopeAccount,
        chainId: ctx.chainId || scopeChainId,
        timestamp: Date.now(),
        status: "pending",
      });
      startTxLockPoller();
      if (btnEl) btnEl.disabled = true;
    } else {
      clearTxLock(actionKey, succeeded ? "confirmed" : "failed", ctx.account || scopeAccount, ctx.chainId || scopeChainId, ctx.ownerToken);
      const sameContext =
        txLockScopeAccount(ctx.account) === txLockScopeAccount(activeAccount) &&
        Number(ctx.chainId || 0) === Number(activeChainId || 0);
      if (btnEl && sameContext) btnEl.disabled = prevDisabled;
      if (succeeded && sameContext) {
        refreshAllHuds().catch(() => {});
      }
    }
  }
}

async function executeTx(actionKey, btnEl, fn) {
  if (btnEl) actionButtonRegistry.set(actionKey, btnEl);
  const scopeAccount = activeAccount;
  const scopeChainId = activeChainId;
  if (hasInFlightAction(actionKey, scopeAccount, scopeChainId)) {
    debugLog("tx-reentrancy-blocked", { actionKey, scopeAccount, scopeChainId });
    return null;
  }
  // U-19b / U-24: Acquire BOTH synchronous scoped inFlightActions AND tx_lock BEFORE the first await
  addInFlightAction(actionKey, scopeAccount, scopeChainId);
  const preDisabled = btnEl ? btnEl.disabled : false;
  if (btnEl) btnEl.disabled = true;
  let syncExistingLock = null;
  try {
    syncExistingLock = readTxLock(actionKey, scopeAccount, scopeChainId, { failClosed: true });
  } catch (storageErr) {
    deleteInFlightAction(actionKey, scopeAccount, scopeChainId);
    if (btnEl) btnEl.disabled = preDisabled;
    playerLog("connLog", storageErr.message || "本機儲存異常，為防重複送出已阻擋操作。");
    throw storageErr;
  }
  const syncLockToken = `${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
  let wroteSyncLock = false;
  if (!syncExistingLock) {
    try {
      const syncRec = {
        actionKey,
        txHash: null,
        nonce: null,
        account: scopeAccount,
        chainId: scopeChainId,
        timestamp: Date.now(),
        status: "pending",
        ownerToken: syncLockToken,
      };
      const wrote = writeTxLock(syncRec, { failClosed: true });
      if (!wrote) {
        deleteInFlightAction(actionKey, scopeAccount, scopeChainId);
        if (btnEl) btnEl.disabled = preDisabled;
        playerLog("connLog", "偵測到其他分頁已鎖定此操作，已阻擋重複送出。");
        return null;
      }
      // U-23a: Post-write ownerToken re-verification (guards double-broadcast when navigator.locks is unavailable)
      const verifiedLock = readTxLock(actionKey, scopeAccount, scopeChainId, { failClosed: true });
      if (!verifiedLock || verifiedLock.ownerToken !== syncLockToken) {
        deleteInFlightAction(actionKey, scopeAccount, scopeChainId);
        if (btnEl) btnEl.disabled = preDisabled;
        playerLog("connLog", "交易鎖定擁有權驗證失敗（其他分頁搶先寫入），已阻擋重複送出。");
        return null;
      }
      wroteSyncLock = true;
    } catch (storageErr) {
      deleteInFlightAction(actionKey, scopeAccount, scopeChainId);
      if (btnEl) btnEl.disabled = preDisabled;
      playerLog("connLog", storageErr.message || "本機儲存寫入失敗，為防重複送出已阻擋操作。");
      throw storageErr;
    }
  }
  let handedOffToCore = false;
  let keepDisabledOnExit = false;
  try {
    const useWebLocks = typeof navigator !== "undefined" && navigator.locks && typeof navigator.locks.request === "function";
    const webLockName = `aether:tx:${txLockScopeChainId(scopeChainId)}:${txLockScopeAccount(scopeAccount)}:${actionKey}`;
    const checkExistingAndRun = async () => {
      const existingLock = readTxLock(actionKey, scopeAccount, scopeChainId, { failClosed: true });
      if (existingLock && (!wroteSyncLock || existingLock.ownerToken !== syncLockToken)) {
        const res = await tryResolvePendingTxLock(existingLock);
        if (!res.resolved) {
          debugLog("tx-cross-tab-locked", { actionKey, existingLock });
          keepDisabledOnExit = true;
          startTxLockPoller();
          const shortHash = existingLock.txHash ? `（${existingLock.txHash.slice(0, 10)}...）` : (existingLock.broadcastUnknown ? "（廣播結果未知）" : "");
          playerLog("connLog", `上一筆操作${shortHash}仍在鏈上確認中，已暫時鎖定防止重送；確認後將自動解鎖。`);
          return null;
        }
      }
      // U-23a: When navigator.locks is unavailable, ensure our lock is written and re-verified before handoff
      if (!useWebLocks) {
        const fallbackRec = {
          actionKey,
          txHash: null,
          nonce: null,
          account: scopeAccount,
          chainId: scopeChainId,
          timestamp: Date.now(),
          status: "pending",
          ownerToken: syncLockToken,
        };
        const fbWrote = writeTxLock(fallbackRec, { failClosed: true });
        const fbVerified = fbWrote ? readTxLock(actionKey, scopeAccount, scopeChainId, { failClosed: true }) : null;
        if (!fbWrote || !fbVerified || fbVerified.ownerToken !== syncLockToken) {
          keepDisabledOnExit = true;
          playerLog("connLog", "跨分頁交易鎖驗證未通過，已阻擋重複廣播。");
          return null;
        }
        wroteSyncLock = true;
      }
      handedOffToCore = true;
      return await runExecuteTxCore(actionKey, btnEl, fn, syncLockToken, scopeAccount, scopeChainId, preDisabled);
    };
    if (useWebLocks) {
      return await navigator.locks.request(webLockName, { ifAvailable: true }, async (lock) => {
        if (!lock) {
          debugLog("tx-cross-tab-web-lock-busy", { actionKey, webLockName });
          keepDisabledOnExit = true;
          return null;
        }
        return await checkExistingAndRun();
      });
    }
    return await checkExistingAndRun();
  } finally {
    if (!handedOffToCore) {
      deleteInFlightAction(actionKey, scopeAccount, scopeChainId);
      if (wroteSyncLock) {
        const cur = readTxLock(actionKey, scopeAccount, scopeChainId);
        if (cur && cur.ownerToken === syncLockToken && !cur.txHash && !cur.broadcastUnknown) {
          clearTxLock(actionKey, "failed", scopeAccount, scopeChainId, syncLockToken);
        }
      }
      if (btnEl && !keepDisabledOnExit) btnEl.disabled = preDisabled;
      updateForceUnlockButtonVisibility();
    }
  }
}

function parseStrictSignedInt(raw, fieldLabel) {
  const s = typeof raw === "string" ? raw.trim() : String(raw ?? "").trim();
  if (!s || !/^-?\d+$/.test(s)) {
    throw new Error(`${fieldLabel} 必須為有效整數（不可留空）。`);
  }
  return BigInt(s);
}

function parseStrictPositiveInt(raw, fieldLabel) {
  const s = typeof raw === "string" ? raw.trim() : String(raw ?? "").trim();
  if (!s || !/^\d+$/.test(s)) {
    throw new Error(t("error.inputPositiveIntRequired", { field: fieldLabel }));
  }
  const v = BigInt(s);
  if (v <= 0n || v > 1_000_000_000_000n) {
    throw new Error(t("error.inputPositiveIntRequired", { field: fieldLabel }));
  }
  return v;
}

function parseStrictNonNegativeInt(raw, fieldLabel) {
  const s = typeof raw === "string" ? raw.trim() : String(raw ?? "").trim();
  if (!s || !/^\d+$/.test(s)) {
    throw new Error(t("error.inputNonNegativeIntRequired", { field: fieldLabel }));
  }
  const v = BigInt(s);
  if (v < -1_000_000_000n || v > 1_000_000_000n) {
    throw new Error(`${fieldLabel} 超出合理座標範圍（-1,000,000,000 至 1,000,000,000）`);
  }
  return v;
}

function parseStrictPositiveFuel(raw, fieldLabel) {
  const s = typeof raw === "string" ? raw.trim() : String(raw ?? "").trim();
  if (!s) {
    throw new Error(t("error.inputPositiveFuelRequired", { field: fieldLabel }));
  }
  let v;
  try {
    v = parseFuel(s);
  } catch {
    throw new Error(t("error.inputPositiveFuelRequired", { field: fieldLabel }));
  }
  if (v <= 0n || v > 1_000_000_000n * 10n ** 18n) {
    throw new Error(t("error.inputPositiveFuelRequired", { field: fieldLabel }));
  }
  return v;
}

function decodeNamedResult(abi, functionName, data) {
  const decoded = decodeFunctionResult({ abi, functionName, data });
  if (decoded && !Array.isArray(decoded) && typeof decoded === "object") {
    return decoded;
  }
  const fn = Array.isArray(abi) ? abi.find((x) => x && x.type === "function" && x.name === functionName) : null;
  if (!fn || !Array.isArray(fn.outputs) || !Array.isArray(decoded)) {
    return decoded;
  }
  const out = {};
  fn.outputs.forEach((o, i) => {
    if (o && o.name) out[o.name] = decoded[i];
  });
  return out;
}

function safeParseNonNegBigInt(raw, fallback = 0n) {
  const s = typeof raw === "string" ? raw.trim() : String(raw ?? "").trim();
  if (!s || !/^\d+$/.test(s)) return fallback;
  try {
    return BigInt(s);
  } catch {
    return fallback;
  }
}

async function ensureFuelAllowance(fuelAddr, owner, spender, neededWei, txCtx = null) {
  const allowData = encodeFunctionData({
    abi: FUEL_ABI,
    functionName: "allowance",
    args: [owner, spender],
  });
  const raw = await ethCall(fuelAddr, allowData);
  const current = decodeFunctionResult({ abi: FUEL_ABI, functionName: "allowance", data: raw });
  if (current >= neededWei) return null;

  const approveData = encodeFunctionData({
    abi: FUEL_ABI,
    functionName: "approve",
    args: [spender, neededWei],
  });
  const txHash = await sendTx(fuelAddr, approveData, "0x30d40", txCtx);
  const receipt = await waitForReceipt(txHash, 45000, { expectedTopic: abiEventTopic(FUEL_ABI, "Approval"), txCtx });
  if (!isReceiptSuccess(receipt)) throw new Error("燃料核准交易失敗，請重試");
  const recheckRaw = await ethCall(fuelAddr, allowData);
  const rechecked = decodeFunctionResult({ abi: FUEL_ABI, functionName: "allowance", data: recheckRaw });
  if (BigInt(rechecked ?? 0n) < neededWei) {
    throw new Error("燃料核准交易已上鏈，但最新核准額度仍不足，請稍候重試");
  }
  return txHash;
}

function computeSectorIdLocal(x, y, z) {
  const OFFSET_2_31 = 2147483648n;
  const SECTOR_WIDTH = 20000n;
  const sx = (BigInt(x) + OFFSET_2_31) / SECTOR_WIDTH;
  const sy = (BigInt(y) + OFFSET_2_31) / SECTOR_WIDTH;
  const sz = (BigInt(z) + OFFSET_2_31) / SECTOR_WIDTH;
  return 1n + ((sx * 73856093n + sy * 19349663n + sz * 83492791n) % 999999999n);
}

function rejectAllPendingProofs(err) {
  for (const [reqId, entry] of Array.from(pendingProofs.entries())) {
    if (entry.timer) clearTimeout(entry.timer);
    pendingProofs.delete(reqId);
    entry.reject(err);
  }
}

function attachZkWorkerHandlers(w) {
  w.onerror = (errEv) => {
    if (w !== worker) return;
    const msg = errEv?.message || "航行證明工作執行緒異常中止";
    debugLog("zk-worker-onerror", { message: msg });
    if (srsInitTimer) { clearTimeout(srsInitTimer); srsInitTimer = null; }
    setSrsStatus(false, false, `證明模組發生錯誤（${msg}），請點「重試載入證明參數」。`, true);
    rejectAllPendingProofs(new Error(`航行證明執行緒錯誤：${msg}`));
  };

  w.onmessageerror = () => {
    if (w !== worker) return;
    debugLog("zk-worker-onmessageerror", {});
    rejectAllPendingProofs(new Error("航行證明執行緒訊息序列化失敗，請重試。"));
  };

  w.onmessage = (e) => {
    if (w !== worker) return;
    const msg = e.data || {};
    if (msg.type === "ready") {
      if (srsInitTimer) { clearTimeout(srsInitTimer); srsInitTimer = null; }
      setSrsStatus(true, false, `SRS 狀態：已就緒（冷啟動初始化 ${msg.initMs} ms）`);
      return;
    }
    if (msg.type === "proof") {
      // U-19b: Strict monotonic requestId match; discard any stale/out-of-order response
      const respId = msg.requestId ?? msg.reqId;
      if (respId === undefined || respId !== currentProofRequestId || !pendingProofs.has(respId)) {
        debugLog("zk-worker-stale-proof-discarded", { respId, currentProofRequestId });
        return;
      }
      const entry = pendingProofs.get(respId);
      if (entry.timer) clearTimeout(entry.timer);
      pendingProofs.delete(respId);
      entry.resolve(msg);
      return;
    }
    if (msg.type === "error") {
      if (msg.stage === "init") {
        if (srsInitTimer) { clearTimeout(srsInitTimer); srsInitTimer = null; }
        setSrsStatus(false, false, `證明參數載入失敗（${msg.message || "網路不穩或來源逾時"}），請點「重試載入證明參數」再試一次。`, true);
        rejectAllPendingProofs(new Error(`證明參數初始化失敗：${msg.message || "未知錯誤"}`));
        return;
      }
      const respId = msg.requestId ?? msg.reqId;
      if (respId === undefined || respId !== currentProofRequestId || !pendingProofs.has(respId)) {
        debugLog("zk-worker-stale-error-discarded", { respId, currentProofRequestId });
        return;
      }
      const entry = pendingProofs.get(respId);
      if (entry.timer) clearTimeout(entry.timer);
      pendingProofs.delete(respId);
      entry.reject(new Error(msg.message || "航行證明產生失敗"));
    }
  };
}

function createZkWorker() {
  const w = new Worker("./dist/worker.js", { type: "module" });
  worker = w;
  attachZkWorkerHandlers(w);
  return w;
}

function terminateAndRecreateZkWorker(reason = "timeout") {
  debugLog("zk-worker-recreate", { reason, currentProofRequestId });
  if (srsInitTimer) { clearTimeout(srsInitTimer); srsInitTimer = null; }
  if (worker) {
    try { worker.terminate(); } catch {}
    worker = null;
  }
  srsReady = false;
  srsLoading = false;
  createZkWorker();
  startSrsPreload();
}

createZkWorker();

function proveInWorker(payload) {
  return new Promise((resolve, reject) => {
    if (!worker) createZkWorker();
    const requestId = ++currentProofRequestId;
    const timeoutMs = Number((typeof window !== "undefined" && window.__AETHER_PROVE_TIMEOUT_MS__) || 60000);
    const timer = setTimeout(() => {
      if (pendingProofs.has(requestId)) {
        pendingProofs.delete(requestId);
        // U-19b: Immediately terminate hung worker and recreate fresh instance on timeout
        terminateAndRecreateZkWorker("prove-timeout");
        reject(new Error(`航行證明運算逾時（超過 ${Math.round(timeoutMs / 1000)} 秒），已終止並重建證明執行緒，請重試。`));
      }
    }, timeoutMs);
    pendingProofs.set(requestId, { resolve, reject, timer });
    try {
      worker.postMessage({ type: "prove", reqId: requestId, requestId, payload });
    } catch (postErr) {
      clearTimeout(timer);
      pendingProofs.delete(requestId);
      reject(postErr);
    }
  });
}

let srsInitTimer = null;

if (el("btnRetrySrs")) {
  el("btnRetrySrs").onclick = () => startSrsPreload();
}
if (el("btnManualReconcileUnlock")) {
  el("btnManualReconcileUnlock").onclick = () => manualReconcileUnlockPendingTxLocks();
}
if (el("btnForceUnlockTx")) {
  el("btnForceUnlockTx").onclick = () => forceUnlockAllPendingTxLocks();
  updateForceUnlockButtonVisibility();
}

function startSrsPreload() {
  if (srsReady || srsLoading) return;
  setSrsStatus(false, true, "SRS 狀態：載入中（正在初始化 Noir / Barretenberg WASM 與 CRS）...");
  if (srsInitTimer) clearTimeout(srsInitTimer);
  const timeoutMs = Number(window.__AETHER_SRS_TIMEOUT_MS__ || 30000);
  srsInitTimer = setTimeout(() => {
    if (!srsReady && srsLoading) {
      setSrsStatus(false, false, "證明參數載入逾時，請點「重試載入證明參數」重新載入。", true);
    }
  }, timeoutMs);
  worker.postMessage({ type: "init", circuitUrl: "../artifacts/move_circuit.json" });
}

async function fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId) {
  const fleetCalldata = encodeFunctionData({
    abi: FSM_ABI,
    functionName: "getFleetInfo",
    args: [fleetId],
  });
  const fleetRaw = await ethCall(fsmAddr, fleetCalldata);
  const fleetInfo = decodeFunctionResult({
    abi: FSM_ABI,
    functionName: "getFleetInfo",
    data: fleetRaw,
  });

  const pingCalldata = encodeFunctionData({
    abi: RADAR_ABI,
    functionName: "pings",
    args: [pingId],
  });
  const pingRaw = await ethCall(radarAddr, pingCalldata);
  const [pinger, pingSectorId, targetFleetId, deadline, resolved] = decodeFunctionResult({
    abi: RADAR_ABI,
    functionName: "pings",
    data: pingRaw,
  });

  return { fleetInfo, ping: { pinger, sectorId: pingSectorId, targetFleetId, deadline, resolved } };
}

function hydrateLocalFleetFields() {
  const fsmAddr = getContract("fsm");
  const fleetId = el("fleetId")?.value?.trim();
  if (!activeChainId || !fsmAddr || !fleetId) return false;
  const saved = loadLocalFleetSecret(activeChainId, fsmAddr, fleetId);
  if (!saved) return false;
  el("ox").value = saved.x;
  el("oy").value = saved.y;
  el("oz").value = saved.z;
  el("osalt").value = saved.salt;
  if (!el("ex").value) el("ex").value = saved.x;
  if (!el("ey").value) el("ey").value = saved.y;
  if (!el("ez").value) el("ez").value = saved.z;
  if (!el("esalt").value) el("esalt").value = saved.salt;
  return true;
}

// U-08a: Legacy manual preset buttons replaced by deployments.json auto-loader & #networkSelect

bindWalletProviderEvents();

el("btnConnect").onclick = async () => {
  bindWalletProviderEvents();
  try {
    let chainHex;
    let nextAcc = null;
    if (window.ethereum) {
      const accs = await window.ethereum.request({ method: "eth_requestAccounts" });
      nextAcc = accs[0] || null;
      chainHex = await window.ethereum.request({ method: "eth_chainId" });
    } else {
      chainHex = await rpc("eth_chainId");
      const accs = await rpc("eth_accounts");
      nextAcc = accs[0] || null;
    }
    if (String(activeAccount || "").toLowerCase() !== String(nextAcc || "").toLowerCase()) {
      resetAccountSession(nextAcc);
    } else {
      activeAccount = nextAcc;
    }
    activeChainId = parseInt(chainHex, 16);
    if (deploymentsManifest && activeChainId) {
      const candidate = selectNetworkDeployment(deploymentsManifest, activeChainId);
      if (candidate) {
        applyDeploymentsValidation(candidate, activeChainId);
        activeDeployment = candidate;
        await ensureRpcMatchesDeployment(activeDeployment);
        if (el("networkSelect")) el("networkSelect").value = String(activeDeployment.chainId);
        renderDeploymentsTable();
        document.querySelectorAll("button").forEach((b) => {
          if (b.id && b.id.startsWith("btn")) b.disabled = false;
        });
      }
      updateChainMismatchBanner(activeChainId);
      if (!activeDeployment || Number(activeDeployment.chainId) !== Number(activeChainId)) {
        const msg = activeDeployment
          ? t("error.chainMismatch", {
              walletChainId: activeChainId,
              targetName: activeDeployment.name,
              targetChainId: activeDeployment.chainId,
            })
          : `目前錢包鏈 (${activeChainId}) 不在支援清單中，請切換至目標網路。`;
        playerLog("connLog", msg);
        return;
      }
    }
    const blockNum = await rpc("eth_blockNumber");
    if (el("walletStatusBadge")) {
      el("walletStatusBadge").textContent = activeAccount
        ? `${activeAccount.slice(0, 6)}...${activeAccount.slice(-4)}`
        : "唯讀模式";
      el("walletStatusBadge").className = "badge done";
    }
    debugLog("connect", { network: activeDeployment?.name, chainId: activeChainId, blockNumber: parseInt(blockNum, 16), account: activeAccount });
    playerLog("connLog", t("copilot.connected", { network: activeDeployment?.name ?? "Base Sepolia", blockNumber: parseInt(blockNum, 16) }));
    hydrateLocalFleetFields();
    refreshSaltBackupUi();
    reconcilePendingTxLocksOnLoad().catch(() => {});
    refreshTutorialProgress().catch(() => {});
    syncBridgeHudFromChain().catch(() => {});
    syncShipyardGuardFromChain().catch(() => {});
    refreshAllActionGuards();
    startSrsPreload();
  } catch (err) {
    debugLog("connect-error", String(err));
    playerLog("connLog", t("error.connectFailed", { reason: translateContractError(err) }));
  }
};

el("btnSyncFleet").onclick = async () => {
  const log = el("proveLog");
  let moveWalEntry = null;
  try {
    const radarAddr = getContract("radar");
    const fsmAddr = getContract("fsm");
    const fleetId = BigInt(el("fleetId").value.trim());
    const pingId = BigInt(el("pingId").value.trim());
    const { fleetInfo, ping } = await fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId);
    hydrateLocalFleetFields();
    await Promise.allSettled([syncTransitStateFromChain(), checkPendingExploreStatus()]);
    debugLog("sync-fleet", {
      fleetId: fleetId.toString(),
      owner: fleetInfo.owner,
      state: Number(fleetInfo.state),
      sectorId: Number(fleetInfo.sectorId),
      moveNonce: fleetInfo.moveNonce.toString(),
      lastActionAt: fleetInfo.lastActionAt.toString(),
      coordHash: fleetInfo.coordHash,
      ping: {
        pingId: pingId.toString(),
        targetFleetId: ping.targetFleetId.toString(),
        deadline: ping.deadline.toString(),
        resolved: ping.resolved,
      },
    });
    playerLog(log, [
      formatPlaintextExposureNotice("C"),
      t("copilot.pingSynced", { fleetId: fleetId.toString(), pingId: pingId.toString() }),
    ]);
  } catch (err) {
    debugLog("sync-fleet-error", String(err));
    playerLog(log, t("error.syncFleetFailed", { reason: translateContractError(err) }));
  }
};

const WORLD_COORD_MIN = -10000n;
const WORLD_COORD_MAX = 10000n;
let lockedReturnToSilentHarborSalt = false;
let cachedShipListState = { fleetId: "", isFleetOwner: false, isPioneer: false, isBoundFirstPurchase: false, isScrapped: false, isListed: false };
let cachedOrderbookGuardState = { isPlanetPublic: false, infraLevel: 0, resourceAvail: 0n, remainingAmount: 0n, buyerFuelWei: 0n, totalCostWei: 0n };

function validateWorldCoordBounds(x, y, z) {
  const bx = BigInt(x);
  const by = BigInt(y);
  const bz = BigInt(z);
  if (
    bx < WORLD_COORD_MIN || bx > WORLD_COORD_MAX ||
    by < WORLD_COORD_MIN || by > WORLD_COORD_MAX ||
    bz < WORLD_COORD_MIN || bz > WORLD_COORD_MAX
  ) {
    throw new Error("座標超出世界邊界（合法範圍為 -10000 ～ 10000），請重新輸入目標座標。");
  }
}

function checkMoveCoordInputsBounds() {
  const warnEl = el("moveCoordWarn");
  const rawX = el("nx")?.value?.trim() ?? "";
  const rawY = el("ny")?.value?.trim() ?? "";
  const rawZ = el("nz")?.value?.trim() ?? "";
  if (rawX === "" && rawY === "" && rawZ === "") {
    if (warnEl) { warnEl.textContent = ""; warnEl.style.display = "none"; }
    return true;
  }
  const vals = [rawX, rawY, rawZ];
  for (const v of vals) {
    if (v === "") continue;
    if (!/^-?\d+$/.test(v)) continue;
    const n = BigInt(v);
    if (n < WORLD_COORD_MIN || n > WORLD_COORD_MAX) {
      if (warnEl) {
        warnEl.textContent = "目標座標超出世界邊界（-10000 ～ 10000），已阻擋出航送出。";
        warnEl.style.display = "block";
      }
      return false;
    }
  }
  if (warnEl) { warnEl.textContent = ""; warnEl.style.display = "none"; }
  return true;
}

function prefillReturnToSilentHarbor() {
  switchBridgeTab("tab-radar");
  if (el("nx")) el("nx").value = "0";
  if (el("ny")) el("ny").value = "0";
  if (el("nz")) el("nz").value = "0";
  if (el("nsalt")) el("nsalt").value = "0";
  lockedReturnToSilentHarborSalt = true;
  autoRestoreDeepSpaceCoordsFromWal().catch(() => {});
  checkMoveCoordInputsBounds();
  refreshAllActionGuards();
  el("btnInitiateMove")?.scrollIntoView({ behavior: "smooth", block: "center" });
  playerLog("proveLog", "已帶入返航寂靜港目標 (0, 0, 0) 並鎖定目標鹽值為 0（對應寂靜港 Poseidon2 雜湊）。請點擊「發起深空移動」，抵達後點擊「完成航行」，即可重新停泊寂靜港。");
}

let walAutoUnlockInFlight = false;
async function autoRestoreDeepSpaceCoordsFromWal(explicitFleetId = null) {
  if (!activeAccount || !deploymentsConfigValid) return false;
  const fidStr = String(explicitFleetId || el("fleetId")?.value?.trim() || el("exploreFleetId")?.value?.trim() || "").trim();
  if (!fidStr || !/^\d+$/.test(fidStr)) return false;
  const hasOrigin = Boolean(el("ox")?.value?.trim() !== "" && el("osalt")?.value?.trim());
  const hasExplore = Boolean(el("ex")?.value?.trim() !== "" && el("esalt")?.value?.trim());
  if (hasOrigin && hasExplore) return true;
  try {
    let entries = typeof coordWal?.getAll === "function" ? coordWal.getAll() : [];
    // U-21b Gate #6: After reload, auto-unlock encrypted IndexedDB WAL via EIP-712 once so deep-space coords & salt restore seamlessly
    if (entries.length === 0 && !walAutoUnlockInFlight && typeof window !== "undefined" && window.ethereum) {
      walAutoUnlockInFlight = true;
      try {
        const snapAcc = String(activeAccount || "").toLowerCase();
        const chainId = requireActiveChainId();
        const fsmAddr = getContract("fsm");
        if (snapAcc && fsmAddr) {
          const { walKey } = await eip712SaltSession.ensureMasterSignature(
            createWalletEip712Signer(),
            chainId,
            fsmAddr,
            activeAccount
          );
          if (activeAccount && activeAccount.toLowerCase() === snapAcc && walKey) {
            coordWal.setSessionKey(activeAccount, walKey, chainId);
            entries = await coordWal.reloadFromIdb();
            renderWalLog();
          }
        }
      } catch (unlockErr) {
        debugLog("auto-restore-wal-unlock-skip", String(unlockErr));
      } finally {
        walAutoUnlockInFlight = false;
      }
    }
    const matching = [...entries]
      .reverse()
      .find((e) => String(e.fleetId) === fidStr && e.toX != null && e.salt != null && String(e.salt).trim() !== "");
    if (matching) {
      const rx = String(matching.toX);
      const ry = String(matching.toY ?? "0");
      const rz = String(matching.toZ ?? "0");
      const rs = String(matching.salt);
      const fsmAddr = getContract("fsm");
      if (fsmAddr) {
        saveLocalFleetSecret(requireActiveChainId(), fsmAddr, fidStr, {
          x: rx,
          y: ry,
          z: rz,
          salt: rs,
          coordHash: matching.targetCoordHash || undefined,
        });
      }
      if (el("ox") && el("ox").value.trim() === "") el("ox").value = rx;
      if (el("oy") && el("oy").value.trim() === "") el("oy").value = ry;
      if (el("oz") && el("oz").value.trim() === "") el("oz").value = rz;
      if (el("osalt") && !el("osalt").value.trim()) {
        el("osalt").value = rs;
        el("osalt").type = "password";
      }
      if (el("ex") && el("ex").value.trim() === "") el("ex").value = rx;
      if (el("ey") && el("ey").value.trim() === "") el("ey").value = ry;
      if (el("ez") && el("ez").value.trim() === "") el("ez").value = rz;
      if (el("esalt") && !el("esalt").value.trim()) {
        el("esalt").value = rs;
        el("esalt").type = "password";
      }
      const maskedSalt = rs.length > 10 ? `${rs.slice(0, 6)}***${rs.slice(-4)}` : "***";
      playerLog("connLog", `已從加密日誌自動還原艦隊 #${fidStr} 深空座標（鹽值已遮罩：${maskedSalt}）。`);
      return true;
    }
  } catch {}
  return false;
}

for (const cid of ["nx", "ny", "nz"]) {
  el(cid)?.addEventListener("input", () => {
    const isHarbor =
      String(el("nx")?.value?.trim() ?? "") === "0" &&
      String(el("ny")?.value?.trim() ?? "") === "0" &&
      String(el("nz")?.value?.trim() ?? "") === "0";
    if (!isHarbor) {
      lockedReturnToSilentHarborSalt = false;
    }
    checkMoveCoordInputsBounds();
    refreshAllActionGuards();
  });
}
if (el("btnReturnSilentHarbor")) {
  el("btnReturnSilentHarbor").onclick = () => prefillReturnToSilentHarbor();
}
if (el("btnTutReturnHarbor")) {
  el("btnTutReturnHarbor").onclick = () => prefillReturnToSilentHarbor();
}

if (el("btnInitiateMove")) {
  el("btnInitiateMove").onclick = () => executeTx("initiateMove", el("btnInitiateMove"), async (ctx) => {
    const log = el("proveLog");
    if (!srsReady) {
      playerLog(log, t("error.srsNotReady"));
      return;
    }
    let moveWalEntry = null;
    try {
      const fsmAddr = getContract("fsm");
      const fleetId = parseStrictPositiveInt(el("fleetId")?.value, "艦隊編號");
      const newX = BigInt(parseStrictSignedInt(el("nx")?.value, "目標 X"));
      const newY = BigInt(parseStrictSignedInt(el("ny")?.value, "目標 Y"));
      const newZ = BigInt(parseStrictSignedInt(el("nz")?.value, "目標 Z"));
      validateWorldCoordBounds(newX, newY, newZ);

      playerLog(log, "正在同步艦隊鏈上座標與狀態...");
      const [fRaw, spawnRaw] = await Promise.all([
        ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fleetId] })),
        ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "spawnCoordHash" })),
      ]);
      const fleetInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fRaw });
      const spawnHash = decodeFunctionResult({ abi: FSM_ABI, functionName: "spawnCoordHash", data: spawnRaw });
      const isAtSpawn =
        fleetInfo?.coordHash &&
        spawnHash &&
        String(fleetInfo.coordHash).toLowerCase() === String(spawnHash).toLowerCase();

      let oldX;
      let oldY;
      let oldZ;
      let oldSalt;
      if (isAtSpawn) {
        oldX = 0n;
        oldY = 0n;
        oldZ = 0n;
        oldSalt = "0";
        if (el("ox")) el("ox").value = "0";
        if (el("oy")) el("oy").value = "0";
        if (el("oz")) el("oz").value = "0";
        if (el("osalt")) el("osalt").value = "0";
      } else {
        oldX = BigInt(parseStrictSignedInt(el("ox")?.value, "目前 X"));
        oldY = BigInt(parseStrictSignedInt(el("oy")?.value, "目前 Y"));
        oldZ = BigInt(parseStrictSignedInt(el("oz")?.value, "目前 Z"));
        oldSalt = String(el("osalt")?.value || "").trim();
        if (!oldSalt) throw new Error("找不到目前座標鹽值，請先還原或同步艦隊金鑰。");
      }

      const targetSectorId = computeSectorIdLocal(newX, newY, newZ);
      const oldNonce = BigInt(fleetInfo.moveNonce ?? 0n);
      const chainIdForSalt = requireActiveChainId();

      const isReturningToSilentHarbor = newX === 0n && newY === 0n && newZ === 0n;
      let newSalt = "0";
      if (isReturningToSilentHarbor) {
        lockedReturnToSilentHarborSalt = true;
        newSalt = "0";
        if (el("nsalt")) el("nsalt").value = "0";
        playerLog(log, "偵測到返航寂靜港座標 (0, 0, 0)，已鎖定目標鹽值為 0（對應寂靜港標準 Poseidon2 雜湊）...");
        try {
          if (typeof coordWal?.appendPendingAsync === "function") {
            const returnWalSession = { account: activeAccount, sessionGeneration: coordWal.getSessionGeneration() };
            moveWalEntry = await coordWal.appendPendingAsync({
              fleetId: fleetId.toString(),
              action: "move",
              fromX: oldX.toString(),
              fromY: oldY.toString(),
              fromZ: oldZ.toString(),
              toX: "0",
              toY: "0",
              toZ: "0",
              salt: "0",
              targetCoordHash: String(spawnHash || "0x0"),
            }, returnWalSession);
            renderWalLog();
          }
        } catch {}
      } else {
        playerLog(log, "正在派生新座標安全鹽值並寫入本機加密日誌...");
        const walDerived = await eip712SaltSession.deriveAndRecordWal({
          signer: createWalletEip712Signer(),
          chainId: chainIdForSalt,
          verifyingContract: fsmAddr,
          account: activeAccount,
          wal: coordWal,
          getCurrentAccount: () => activeAccount,
          expectedSessionGeneration: coordWal.getSessionGeneration(),
          fleetId,
          nonce: oldNonce + 1n,
          action: "move",
          from: { x: oldX.toString(), y: oldY.toString(), z: oldZ.toString() },
          to: { x: newX.toString(), y: newY.toString(), z: newZ.toString() },
          computeCoordHash: async (cx, cy, cz, sh) => {
            const hRaw = await ethCall(
              getContract("hasher"),
              encodeFunctionData({ abi: HASHER_ABI, functionName: "hashCoord", args: [cx, cy, cz, sh] })
            );
            return decodeFunctionResult({ abi: HASHER_ABI, functionName: "hashCoord", data: hRaw });
          },
        });
        newSalt = walDerived.saltDecimal;
        moveWalEntry = walDerived.walEntry;
        if (el("nsalt")) el("nsalt").value = newSalt;
        renderWalLog();
      }

      playerLog(log, `正在產生深空航行零知識證明（目標星區 #${targetSectorId.toString()}）...`);
      const proofRes = await proveInWorker({
        expectedOldCoordHash: fleetInfo.coordHash,
        sectorId: targetSectorId.toString(),
        oldNonce: oldNonce.toString(),
        oldX: oldX.toString(),
        oldY: oldY.toString(),
        oldZ: oldZ.toString(),
        oldSalt,
        newX: newX.toString(),
        newY: newY.toString(),
        newZ: newZ.toString(),
        newSalt,
      });

      playerLog(log, "證明已產生，正在送出深空出航交易...");
      const calldata = encodeFunctionData({
        abi: FSM_ABI,
        functionName: "initiateMove",
        args: [
          fleetId,
          Number(targetSectorId),
          proofRes.newCoordHash,
          BigInt(proofRes.dx),
          BigInt(proofRes.dy),
          BigInt(proofRes.dz),
          proofRes.proofHex,
        ],
      });
      const txHash = await ctx.sendTx(fsmAddr, calldata, "0x2dc6c0");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") {
        throw new Error("深空移動交易未通過，請檢查燃料、三軸代幣與停泊狀態。");
      }
      saveLocalFleetSecret(chainIdForSalt, fsmAddr, fleetId.toString(), {
        x: newX.toString(),
        y: newY.toString(),
        z: newZ.toString(),
        salt: newSalt,
      });
      if (moveWalEntry) {
        await coordWal.markConfirmedAsync(moveWalEntry.id, { account: activeAccount, sessionGeneration: coordWal.getSessionGeneration() }).catch(() => {});
        renderWalLog();
      }
      debugLog("initiate-move-success", {
        fleetId: fleetId.toString(),
        targetSectorId: targetSectorId.toString(),
        txHash,
        proveMs: proofRes.proveMs,
      });
      playerLog(log, `艦隊 #${fleetId.toString()} 已成功啟航前往星區 #${targetSectorId.toString()}（證明耗時 ${proofRes.proveMs} ms）。`);
      syncBridgeHudFromChain().catch(() => {});
      refreshTutorialProgress().catch(() => {});
    } catch (err) {
      if (moveWalEntry) {
        await coordWal.markRevertedAsync(moveWalEntry.id, translateContractError(err), { account: activeAccount, sessionGeneration: coordWal.getSessionGeneration() }).catch(() => {});
        renderWalLog();
      }
      debugLog("initiate-move-error", String(err));
      playerLog(log, `深空移動失敗：${translateContractError(err)}`);
    }
  });
}

el("btnProve").onclick = () => executeTx("provePing", el("btnProve"), async (ctx) => {
  const log = el("proveLog");
  if (!srsReady) {
    playerLog(log, t("error.srsNotReady"));
    return;
  }
  let moveWalEntry = null;

  try {
    const radarAddr = getContract("radar");
    const fsmAddr = getContract("fsm");
    const fleetId = BigInt(el("fleetId").value.trim());
    const pingId = BigInt(el("pingId").value.trim());
    const oldX = BigInt(el("ox").value.trim());
    const oldY = BigInt(el("oy").value.trim());
    const oldZ = BigInt(el("oz").value.trim());
    const oldSalt = el("osalt").value.trim();
    const newX = BigInt(el("nx").value.trim());
    const newY = BigInt(el("ny").value.trim());
    const newZ = BigInt(el("nz").value.trim());
    const { fleetInfo, ping } = await fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId);
    const chainIdForSalt = requireActiveChainId();
    const walDerived =
      await eip712SaltSession.deriveAndRecordWal({
        signer: createWalletEip712Signer(),
        chainId: chainIdForSalt,
        verifyingContract: getContract("fsm"),
        account: activeAccount,
        wal: coordWal,
        fleetId,
        nonce: BigInt(fleetInfo.moveNonce) + 1n,
        action: "move",
        from: { x: oldX.toString(), y: oldY.toString(), z: oldZ.toString() },
        to: { x: newX.toString(), y: newY.toString(), z: newZ.toString() },
        computeCoordHash: async (cx, cy, cz, sh) => {
          const hRaw = await ethCall(
            getContract("hasher"),
            encodeFunctionData({ abi: HASHER_ABI, functionName: "hashCoord", args: [cx, cy, cz, sh] })
          );
          return decodeFunctionResult({ abi: HASHER_ABI, functionName: "hashCoord", data: hRaw });
        },
      });
    const derivedSaltHex = walDerived.saltHex;
    const newSalt = walDerived.saltDecimal;
    moveWalEntry = walDerived.walEntry;
    el("nsalt").value = newSalt;
    renderWalLog();
    if (ping.resolved) {
      throw new Error(t("error.pingAlreadyResolved", { pingId: pingId.toString() }));
    }
    if (ping.targetFleetId !== fleetId) {
      throw new Error(t("error.pingTargetMismatch", { pingId: pingId.toString(), actualFleetId: ping.targetFleetId.toString(), fleetId: fleetId.toString() }));
    }

    const lastActionAt = BigInt(fleetInfo.lastActionAt);
    const sectorId = computeSectorIdLocal(newX, newY, newZ);
    const oldNonce = BigInt(fleetInfo.moveNonce);

    async function proveAndSend(attempt) {
      const latestBefore = await getLatestBlock();
      let targetTs = latestBefore.timestamp + 1n;
      let elapsedSec = targetTs - lastActionAt;
      if (elapsedSec <= 0n) elapsedSec = 1n;

      debugLog("zk-prove", { engine: "UltraHonk", attempt, targetTs: targetTs.toString(), elapsedSec: elapsedSec.toString() });
      playerLog(log, t("copilot.pingProving", { attempt }));
      let proofRes = await proveInWorker({
        expectedOldCoordHash: fleetInfo.coordHash,
        sectorId: sectorId.toString(),
        oldNonce: oldNonce.toString(),
        elapsedSec: elapsedSec.toString(),
        oldX: oldX.toString(),
        oldY: oldY.toString(),
        oldZ: oldZ.toString(),
        oldSalt,
        newX: newX.toString(),
        newY: newY.toString(),
        newZ: newZ.toString(),
        newSalt,
      });

      const latestCheck = await getLatestBlock();
      if (latestCheck.timestamp > targetTs) {
        targetTs = latestCheck.timestamp + 1n;
        elapsedSec = targetTs - lastActionAt;
        debugLog("zk-prove-retry", { attempt, targetTs: targetTs.toString(), elapsedSec: elapsedSec.toString() });
        playerLog(log, t("copilot.pingProvingRetry", { attempt }));
        proofRes = await proveInWorker({
          expectedOldCoordHash: fleetInfo.coordHash,
          sectorId: sectorId.toString(),
          oldNonce: oldNonce.toString(),
          elapsedSec: elapsedSec.toString(),
          oldX: oldX.toString(),
          oldY: oldY.toString(),
          oldZ: oldZ.toString(),
          oldSalt,
          newX: newX.toString(),
          newY: newY.toString(),
          newZ: newZ.toString(),
          newSalt,
        });
      }

      const calldata = encodeFunctionData({
        abi: RADAR_ABI,
        functionName: "respondToPing",
        args: [pingId, proofRes.proofHex, proofRes.newCoordHash, BigInt(proofRes.dx), BigInt(proofRes.dy), BigInt(proofRes.dz)],
      });

      const txHash = await ctx.sendTx(radarAddr, calldata);
      const receipt = await waitForReceipt(txHash);
      const txBlock = await rpc("eth_getBlockByNumber", [receipt.blockNumber, false]);
      const actualTs = BigInt(txBlock.timestamp);

      return { receipt, txHash, actualTs, targetTs, elapsedSec, proofRes };
    }

    let outcome = await proveAndSend(1);
    let retried = false;
    if (outcome.receipt.status === "0x0" && outcome.actualTs !== outcome.targetTs) {
      retried = true;
      outcome = await proveAndSend(2);
    }

    if (outcome.receipt.status === "0x1") {
      const chainId = activeChainId ?? parseInt(await rpc("eth_chainId"), 16);
      saveLocalFleetSecret(chainId, fsmAddr, fleetId.toString(), {
        x: newX.toString(),
        y: newY.toString(),
        z: newZ.toString(),
        salt: newSalt,
      });
    }

    debugLog("zk-prove-result", {
      status: outcome.receipt.status,
      txHash: outcome.txHash,
      blockNumber: parseInt(outcome.receipt.blockNumber, 16),
      gasUsed: parseInt(outcome.receipt.gasUsed, 16),
      retriedOnDrift: retried,
      targetTs: outcome.targetTs.toString(),
      actualTs: outcome.actualTs.toString(),
      elapsedSec: outcome.elapsedSec.toString(),
      witnessMs: outcome.proofRes.witnessMs,
      proveMs: outcome.proofRes.proveMs,
      totalMs: outcome.proofRes.totalMs,
      newCoordHash: outcome.proofRes.newCoordHash,
    });
    if (moveWalEntry) {
      await coordWal.markConfirmedAsync(moveWalEntry.id).catch(() => {});
      renderWalLog();
    }
    playerLog(log, [
      formatPlaintextExposureNotice("C"),
      t("copilot.pingResponded", { pingId: pingId.toString() }),
    ]);
  } catch (err) {
    if (moveWalEntry) {
      await coordWal.markRevertedAsync(moveWalEntry.id, translateContractError(err)).catch(() => {});
      renderWalLog();
    }
    debugLog("zk-prove-error", String(err));
    playerLog(log, t("error.proveFailed", { reason: translateContractError(err) }));
  }
});

// 2. Exploration + drand Quicknet instant relay
function confirmDockedExploreIfNeeded(fleetInfo) {
  if (!fleetInfo || BigInt(fleetInfo.dockedPlanetId ?? 0n) <= 0n) return true;
  if (typeof window === "undefined" || typeof window.confirm !== "function" || window.__AETHER_SKIP_CONFIRM__) {
    return true;
  }
  return window.confirm("艦隊目前停泊中，發起探索將消耗 55 FUEL 並揭露探索區塊，確定要繼續嗎？");
}

// U-18a: Transit countdown, completeMove UI button, and expired pending explore commit recovery
const BEACON_ROUND_ABI = [
  { type: "function", name: "currentRound", inputs: [], outputs: [{ name: "", type: "uint64" }], stateMutability: "view" },
];
let cachedTransitState = {
  fleetId: "",
  inTransit: false,
  active: false,
  arrivalTimestamp: 0,
  targetSectorId: 0,
  remainingSec: 0,
  ready: false,
};
let transitCountdownTimer = null;

function renderTransitStatusUi() {
  const btn = el("btnCompleteMove");
  const banner = el("transitStatusBanner");
  if (!cachedTransitState.inTransit || !cachedTransitState.active) {
    if (btn) {
      btn.disabled = true;
      btn.title = "艦隊目前不在航行中";
    }
    if (banner) banner.textContent = "";
    return;
  }
  if (cachedTransitState.ready) {
    if (btn) {
      btn.disabled = !activeAccount || !deploymentsConfigValid || hasInFlightAction("completeMove");
      btn.title = "艦隊已抵達目標星區，點擊完成航行結算";
    }
    if (banner) {
      banner.textContent = `艦隊 #${cachedTransitState.fleetId} 已抵達目標星區，請點擊「完成航行」完成著陸結算。`;
    }
  } else {
    if (btn) {
      btn.disabled = true;
      btn.title = `尚餘 ${cachedTransitState.remainingSec} 秒抵達目標星區`;
    }
    if (banner) {
      banner.textContent = `艦隊 #${cachedTransitState.fleetId} 航行中，預計剩餘 ${cachedTransitState.remainingSec} 秒抵達目標星區...`;
    }
  }
}

function scheduleTransitCountdownTick() {
  if (transitCountdownTimer) {
    clearInterval(transitCountdownTimer);
    transitCountdownTimer = null;
  }
  if (!cachedTransitState.inTransit || !cachedTransitState.active || cachedTransitState.ready) return;
  transitCountdownTimer = setInterval(() => {
    if (!cachedTransitState.inTransit || !cachedTransitState.active) {
      clearInterval(transitCountdownTimer);
      transitCountdownTimer = null;
      return;
    }
    cachedTransitState.remainingSec = Math.max(0, cachedTransitState.remainingSec - 1);
    if (cachedTransitState.remainingSec === 0) {
      cachedTransitState.ready = true;
      clearInterval(transitCountdownTimer);
      transitCountdownTimer = null;
      renderTransitStatusUi();
      syncTransitStateFromChain().catch(() => {});
    } else {
      renderTransitStatusUi();
    }
  }, 1000);
}

export async function syncTransitStateFromChain() {
  if (!activeAccount || !deploymentsConfigValid) {
    cachedTransitState = { fleetId: "", inTransit: false, active: false, arrivalTimestamp: 0, targetSectorId: 0, remainingSec: 0, ready: false };
    renderTransitStatusUi();
    return cachedTransitState;
  }
  const fidStr = el("fleetId")?.value?.trim() || el("exploreFleetId")?.value?.trim() || "";
  if (!fidStr || !/^\d+$/.test(fidStr) || BigInt(fidStr) <= 0n) {
    cachedTransitState = { fleetId: "", inTransit: false, active: false, arrivalTimestamp: 0, targetSectorId: 0, remainingSec: 0, ready: false };
    renderTransitStatusUi();
    return cachedTransitState;
  }
  try {
    const fsmAddr = getContract("fsm");
    const fid = BigInt(fidStr);
    const [infoRaw, transitRaw, latestBlk] = await Promise.all([
      ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fid] })),
      ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getTransitInfo", args: [fid] })),
      rpc("eth_getBlockByNumber", ["latest", false]).catch(() => null),
    ]);
    const info = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: infoRaw });
    const tr = decodeFunctionResult({ abi: FSM_ABI, functionName: "getTransitInfo", data: transitRaw });
    const stateNum = Number(info?.state ?? 0);
    const isOwner = String(info?.owner || "").toLowerCase() === activeAccount.toLowerCase();
    const active = Boolean(tr?.active);
    const arrivalTs = Number(tr?.arrivalTimestamp ?? 0);
    const nowSec = latestBlk?.timestamp ? parseInt(latestBlk.timestamp, 16) : Math.floor(Date.now() / 1000);
    const remainingSec = active ? Math.max(0, arrivalTs - nowSec) : 0;
    cachedTransitState = {
      fleetId: fidStr,
      inTransit: isOwner && stateNum === 2,
      active: isOwner && stateNum === 2 && active,
      arrivalTimestamp: arrivalTs,
      targetSectorId: Number(tr?.targetSectorId ?? 0),
      remainingSec,
      ready: isOwner && stateNum === 2 && active && remainingSec === 0,
    };
    renderTransitStatusUi();
    scheduleTransitCountdownTick();
  } catch (err) {
    cachedTransitState = { fleetId: "", inTransit: false, active: false, arrivalTimestamp: 0, targetSectorId: 0, remainingSec: 0, ready: false };
    renderTransitStatusUi();
    debugLog("sync-transit-warn", String(err));
  }
  return cachedTransitState;
}

if (el("btnCompleteMove")) {
  el("btnCompleteMove").onclick = () => executeTx("completeMove", el("btnCompleteMove"), async (ctx) => {
    const log = el("proveLog");
    try {
      const fsmAddr = getContract("fsm");
      const rawFid = el("fleetId")?.value?.trim() || el("exploreFleetId")?.value?.trim() || "";
      if (!rawFid || !/^\d+$/.test(rawFid) || BigInt(rawFid) <= 0n) {
        renderTransitStatusUi();
        playerLog(log, "尚未指定有效艦隊或艦隊不在航行中。");
        return;
      }
      const fleetId = parseStrictPositiveInt(rawFid, "艦隊編號");
      await syncTransitStateFromChain();
      if (!cachedTransitState.inTransit || !cachedTransitState.ready) {
        playerLog(log, "艦隊目前不在可結算之航行狀態，已取消送出。");
        return;
      }
      const data = encodeFunctionData({ abi: FSM_ABI, functionName: "completeMove", args: [fleetId] });
      playerLog(log, `正在送出艦隊 #${fleetId} 完成航行結算交易...`);
      const txHash = await ctx.sendTx(fsmAddr, data, "0x927c0");
      await waitForReceipt(txHash, 45000, { expectedTopic: abiEventTopic(FSM_ABI, "FleetTransitCompleted") });
      // U-19a: Sync new coordinates & salt immediately from coordWal (or move inputs) into memory, WAL, and UI fields
      try {
        const entries = typeof coordWal?.getAll === "function" ? coordWal.getAll() : [];
        const latestMove = [...entries]
          .reverse()
          .find((e) => String(e.fleetId) === String(fleetId) && (e.action === "move" || e.action === "initiateMove"));
        const syncedX = latestMove?.toX != null ? String(latestMove.toX) : String(el("nx")?.value ?? "").trim();
        const syncedY = latestMove?.toY != null ? String(latestMove.toY) : String(el("ny")?.value ?? "").trim();
        const syncedZ = latestMove?.toZ != null ? String(latestMove.toZ) : String(el("nz")?.value ?? "").trim();
        const syncedSalt = latestMove?.salt ? String(latestMove.salt) : String(el("nsalt")?.value ?? "").trim();
        if (syncedX !== "" && syncedY !== "" && syncedZ !== "") {
          if (el("ox")) el("ox").value = syncedX;
          if (el("oy")) el("oy").value = syncedY;
          if (el("oz")) el("oz").value = syncedZ;
          if (el("ex")) el("ex").value = syncedX;
          if (el("ey")) el("ey").value = syncedY;
          if (el("ez")) el("ez").value = syncedZ;
        }
        if (syncedSalt) {
          if (el("osalt")) el("osalt").value = syncedSalt;
          if (el("esalt")) el("esalt").value = syncedSalt;
        }
        if (syncedX !== "" && syncedY !== "" && syncedZ !== "" && syncedSalt) {
          saveLocalFleetSecret(requireActiveChainId(), fsmAddr, fleetId.toString(), {
            x: syncedX,
            y: syncedY,
            z: syncedZ,
            salt: syncedSalt,
            coordHash: latestMove?.targetCoordHash || undefined,
            updatedAt: Date.now(),
          });
        }
        if (latestMove && latestMove.status !== "confirmed" && typeof coordWal?.markConfirmed === "function") {
          await coordWal.markConfirmed(latestMove.id, { account: activeAccount, sessionGeneration: coordWal.getSessionGeneration() });
          renderWalLog();
        }
        cachedFleetLocationState = {
          ...cachedFleetLocationState,
          fleetId: String(fleetId),
          isAtSilentHarbor: false,
          dockedPlanetId: 0n,
        };
      } catch (syncErr) {
        debugLog("complete-move-coord-sync-warn", String(syncErr));
      }
      cachedTransitState = { fleetId: String(fleetId), inTransit: false, active: false, arrivalTimestamp: 0, targetSectorId: 0, remainingSec: 0, ready: false };
      renderTransitStatusUi();
      await Promise.allSettled([syncMothballGuardFromChain(), syncTransitStateFromChain(), refreshAllHuds()]);
      playerLog(log, `艦隊 #${fleetId} 已完成航行結算並解除航行鎖定，現在可立即進行星域探索或再次移動。`);
    } catch (err) {
      playerLog(log, `完成航行失敗：${formatUserFacingError(err)}`);
      throw err;
    }
  });
}

function getPendingExploreStorageKey() {
  return `aether:u14:pending_explore:${(activeAccount || "").toLowerCase()}:${requireActiveChainId()}`;
}

let expiredUnrefundedExplores = [];

// U-22b Gate #6: Shared chunked eth_getLogs helper that ALWAYS uses deployments[chainId].fromBlock (>= 1n) — NEVER fromBlock: 0
export async function fetchLogsChunked({ address, topics, fromBlock = null, chunkSize = 9500n, throwOnError = false }) {
  if (!address) return [];
  let latestBlock = 0n;
  try {
    const latestHex = await rpc("eth_blockNumber", []);
    latestBlock = BigInt(latestHex || "0x1");
  } catch (err) {
    if (throwOnError) throw err;
    latestBlock = 0n;
  }
  const depFromRaw = fromBlock != null ? BigInt(fromBlock) : BigInt(activeDeployment?.fromBlock || 0);
  let startBlock = depFromRaw > 0n ? depFromRaw : (latestBlock > chunkSize ? latestBlock - chunkSize : 1n);
  if (startBlock < 1n) startBlock = 1n;
  if (latestBlock > 0n && startBlock > latestBlock) {
    startBlock = latestBlock;
  }
  if (latestBlock === 0n || latestBlock - startBlock <= chunkSize) {
    const req = rpc("eth_getLogs", [{
      address,
      fromBlock: "0x" + startBlock.toString(16),
      toBlock: latestBlock > 0n ? "0x" + latestBlock.toString(16) : "latest",
      topics,
    }]);
    const res = throwOnError ? await req : await req.catch(() => []);
    return Array.isArray(res) ? res : [];
  }
  const allLogs = [];
  for (let cur = startBlock; cur <= latestBlock; cur += chunkSize + 1n) {
    const end = cur + chunkSize < latestBlock ? cur + chunkSize : latestBlock;
    const req = rpc("eth_getLogs", [{
      address,
      fromBlock: "0x" + cur.toString(16),
      toBlock: "0x" + end.toString(16),
      topics,
    }]);
    const part = throwOnError ? await req : await req.catch(() => []);
    if (Array.isArray(part) && part.length > 0) allLogs.push(...part);
  }
  return allLogs;
}

export async function checkPendingExploreStatus() {
  const banner = el("explorePendingBanner");
  const clearBtn = el("btnClearExpiredExplore");
  const refundBtn = el("btnClaimExpiredExploreRefund");
  const retryBtn = el("btnRetryExploreRefundQuery");
  const hideBanner = (keepRefundVisible = false) => {
    if (!keepRefundVisible) {
      if (banner) { banner.style.display = "none"; banner.textContent = ""; }
      if (refundBtn) { refundBtn.style.display = "none"; refundBtn.dataset.chunkId = ""; }
    }
    if (retryBtn) { retryBtn.style.display = "none"; }
    if (clearBtn) { clearBtn.style.display = "none"; }
  };
  const showRpcError = (err) => {
    const msg = `查詢過期退款失敗：無法連線鏈上節點（${String(err?.message || err || "RPC 異常").slice(0, 80)}），請點擊「重試查詢」再次確認。`;
    if (banner) {
      banner.textContent = msg;
      banner.style.display = "block";
    }
    if (retryBtn) {
      retryBtn.style.display = "";
      retryBtn.disabled = false;
    }
    return { status: "rpc_error", error: String(err?.message || err || "RPC error"), message: msg };
  };
  if (!activeAccount || !deploymentsConfigValid) {
    expiredUnrefundedExplores = [];
    hideBanner(false);
    return { status: "none" };
  }
  if (retryBtn) retryBtn.style.display = "none";
  let pendingKey = "";
  let savedPending = null;
  try {
    pendingKey = getPendingExploreStorageKey();
    savedPending = JSON.parse(window.localStorage.getItem(pendingKey) || "null");
  } catch {
    savedPending = null;
  }
  const explorationAddr = getContract("exploration");
  let curRound = 0n;
  let queryRpcError = null;
  if (explorationAddr) {
    try {
      const beaconAddrRaw = await ethCall(explorationAddr, encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "beacon" }));
      if (beaconAddrRaw) {
        const beaconAddr = decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "beacon", data: beaconAddrRaw });
        if (beaconAddr && /^0x[0-9a-fA-F]{40}$/.test(beaconAddr)) {
          const curRaw = await ethCall(beaconAddr, encodeFunctionData({ abi: BEACON_ROUND_ABI, functionName: "currentRound" }));
          curRound = BigInt(decodeFunctionResult({ abi: BEACON_ROUND_ABI, functionName: "currentRound", data: curRaw }) ?? 0n);
        }
      }
    } catch (beaconErr) {
      queryRpcError = beaconErr;
      debugLog("explore-beacon-rpc-error", String(beaconErr));
    }
  }

  // U-22b / U-23b Gate #6: ALWAYS scan on-chain ChunkExploreStarted logs (via chunked fromBlock >= 1) to track
  // expired unrefunded commits INDEPENDENTLY from active explore commits.
  // On RPC failure, NEVER silently hide the banner — render explicit error + retry button.
  const discoveredExpired = [];
  let discoveredActive = null;
  if (explorationAddr && !queryRpcError) {
    try {
      const topic0 = abiEventTopic(EXPLORATION_ABI, "ChunkExploreStarted");
      const explorerTopic = "0x" + activeAccount.toLowerCase().replace(/^0x/, "").padStart(64, "0");
      const logs = await fetchLogsChunked({
        address: explorationAddr,
        topics: [topic0, null, null, explorerTopic],
        throwOnError: true,
      });
      const seenChunks = new Set();
      for (let i = logs.length - 1; i >= 0; i--) {
        const decoded = decodeEventLog({ abi: EXPLORATION_ABI, data: logs[i].data, topics: logs[i].topics });
        const candChunkId = String(decoded.args?.chunkId || "");
        if (!candChunkId || seenChunks.has(candChunkId)) continue;
        seenChunks.add(candChunkId);
        const [cRawProbe, refRawProbe] = await Promise.all([
          ethCall(explorationAddr, encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "commits", args: [candChunkId] })),
          ethCall(explorationAddr, encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "commitRefunded", args: [candChunkId] })),
        ]);
        const cProbe = decodeNamedResult(EXPLORATION_ABI, "commits", cRawProbe);
        const alreadyRef = refRawProbe ? Boolean(decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "commitRefunded", data: refRawProbe })) : false;
        if (String(cProbe.explorer || "").toLowerCase() !== activeAccount.toLowerCase() || cProbe.finalized || alreadyRef) {
          continue;
        }
        const dl = BigInt(cProbe.deadlineRound ?? 0);
        const tr = BigInt(cProbe.targetRound ?? decoded.args?.targetRound ?? 0);
        if (dl > 0n && curRound > dl) {
          discoveredExpired.push({ chunkId: candChunkId, deadlineRound: dl, targetRound: tr });
        } else if (!discoveredActive) {
          discoveredActive = { chunkId: candChunkId, targetRound: String(tr), deadlineRound: dl, discoveredOnChain: true };
        }
      }
    } catch (scanErr) {
      queryRpcError = scanErr;
      debugLog("fresh-profile-explore-scan-error", String(scanErr));
    }
  }
  if (queryRpcError) {
    return showRpcError(queryRpcError);
  }
  expiredUnrefundedExplores = discoveredExpired;

  // Render independent expired refund UI whenever ANY expired unrefunded commit exists (even if a newer explore is active!)
  const renderExpiredRefundBanner = (expiredItem, hasActiveExplore) => {
    const countSuffix = expiredUnrefundedExplores.length > 1 ? `（共 ${expiredUnrefundedExplores.length} 筆待領）` : "";
    const activeNote = hasActiveExplore ? "（不影響目前進行中的新探索）" : "";
    const msg = `有過期未結算探索（${String(expiredItem.chunkId).slice(0, 10)}...）已超過截止輪次（截止 ${expiredItem.deadlineRound.toString()}，目前 ${curRound.toString()}）${countSuffix}${activeNote}；可點擊「領回 25 配給 FUEL」領回燃料。`;
    if (banner) {
      banner.textContent = msg;
      banner.style.display = "block";
    }
    if (refundBtn) {
      refundBtn.style.display = "";
      refundBtn.disabled = false;
      refundBtn.dataset.chunkId = String(expiredItem.chunkId);
    }
    return msg;
  };

  if ((!savedPending || !savedPending.chunkId) && discoveredActive) {
    savedPending = discoveredActive;
  }

  if (!savedPending || !savedPending.chunkId || !savedPending.targetRound) {
    if (expiredUnrefundedExplores.length > 0) {
      const topExp = expiredUnrefundedExplores[0];
      const msg = renderExpiredRefundBanner(topExp, false);
      if (clearBtn) { clearBtn.style.display = "none"; }
      return { status: "expired", chunkId: topExp.chunkId, deadlineRound: topExp.deadlineRound, curRound, message: msg, expiredCount: expiredUnrefundedExplores.length };
    }
    hideBanner(false);
    return { status: "none" };
  }

  try {
    const [cRaw, refundedRaw] = await Promise.all([
      ethCall(explorationAddr, encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "commits", args: [savedPending.chunkId] })),
      ethCall(explorationAddr, encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "commitRefunded", args: [savedPending.chunkId] })).catch(() => null),
    ]);
    const cVal = decodeNamedResult(EXPLORATION_ABI, "commits", cRaw);
    const cExplorer = String(cVal.explorer || "").toLowerCase();
    const cFinalized = Boolean(cVal.finalized);
    const cRefunded = refundedRaw ? Boolean(decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "commitRefunded", data: refundedRaw })) : false;
    const deadlineRound = BigInt(cVal.deadlineRound ?? 0);
    if (cExplorer !== activeAccount.toLowerCase() || cFinalized || cRefunded) {
      try { window.localStorage.removeItem(pendingKey); } catch {}
      if (expiredUnrefundedExplores.length > 0) {
        const topExp = expiredUnrefundedExplores[0];
        const msg = renderExpiredRefundBanner(topExp, false);
        if (clearBtn) { clearBtn.style.display = "none"; }
        return { status: "expired", chunkId: topExp.chunkId, deadlineRound: topExp.deadlineRound, curRound, message: msg, expiredCount: expiredUnrefundedExplores.length };
      }
      hideBanner(false);
      return { status: "none" };
    }
    if (deadlineRound > 0n && curRound > deadlineRound) {
      const targetExp = expiredUnrefundedExplores.find((e) => e.chunkId === savedPending.chunkId) || {
        chunkId: savedPending.chunkId,
        deadlineRound,
      };
      if (!expiredUnrefundedExplores.some((e) => e.chunkId === savedPending.chunkId)) {
        expiredUnrefundedExplores.unshift(targetExp);
      }
      const msg = renderExpiredRefundBanner(targetExp, false);
      if (clearBtn) {
        clearBtn.style.display = "";
        clearBtn.disabled = false;
      }
      return { status: "expired", chunkId: savedPending.chunkId, deadlineRound, curRound, message: msg, expiredCount: expiredUnrefundedExplores.length };
    }
    // Active explore exists — STILL keep expired refund button visible if any older expired unrefunded commit exists!
    if (expiredUnrefundedExplores.length > 0) {
      const topExp = expiredUnrefundedExplores[0];
      renderExpiredRefundBanner(topExp, true);
      if (clearBtn) { clearBtn.style.display = "none"; }
      return {
        status: "active",
        chunkId: savedPending.chunkId,
        targetRound: BigInt(savedPending.targetRound),
        deadlineRound,
        hasExpiredRefund: true,
        expiredChunkId: topExp.chunkId,
        expiredCount: expiredUnrefundedExplores.length,
      };
    }
    hideBanner(false);
    return { status: "active", chunkId: savedPending.chunkId, targetRound: BigInt(savedPending.targetRound), deadlineRound };
  } catch (err) {
    debugLog("check-pending-explore-warn", String(err));
    return showRpcError(err);
  }
}

if (el("btnRetryExploreRefundQuery")) {
  el("btnRetryExploreRefundQuery").onclick = () => {
    checkPendingExploreStatus().catch(() => {});
  };
}

if (el("btnClaimExpiredExploreRefund")) {
  el("btnClaimExpiredExploreRefund").onclick = () => executeTx("claimExpiredExploreRefund", el("btnClaimExpiredExploreRefund"), async (ctx) => {
    const log = el("exploreLog");
    try {
      const pendingKey = getPendingExploreStorageKey();
      const saved = JSON.parse(window.localStorage.getItem(pendingKey) || "null");
      const chunkId = el("btnClaimExpiredExploreRefund")?.dataset?.chunkId || saved?.chunkId;
      if (!chunkId) {
        playerLog(log, "找不到可申請退款之過期探索紀錄。");
        return;
      }
      const explorationAddr = getContract("exploration");
      const data = encodeFunctionData({
        abi: EXPLORATION_ABI,
        functionName: "claimExpiredExploreRefund",
        args: [chunkId],
      });
      playerLog(log, "正在領取過期探索退款（25 配給 FUEL）...");
      const txHash = await ctx.sendTx(explorationAddr, data, "auto");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") {
        throw new Error("過期探索退款交易未通過，請確認該探索是否尚未領取過退款。");
      }
      if (saved?.chunkId && String(saved.chunkId) === String(chunkId)) {
        try { window.localStorage.removeItem(pendingKey); } catch {}
      }
      expiredUnrefundedExplores = expiredUnrefundedExplores.filter((e) => String(e.chunkId) !== String(chunkId));
      await checkPendingExploreStatus().catch(() => {});
      syncBridgeHudFromChain().catch(() => {});
      // U-20b: Strictly preserve ex/ey/ez/esalt coord inputs after refund
      playerLog(log, "已成功領回 25 配給 FUEL（不可交易；已保留目前探索座標與鹽值，可直接重新發起探索）。");
    } catch (err) {
      debugLog("claim-expired-explore-refund-error", String(err));
      playerLog(log, `過期探索退款失敗：${translateContractError(err)}`);
    }
  });
}

if (el("btnClearExpiredExplore")) {
  el("btnClearExpiredExplore").onclick = () => {
    if (typeof window !== "undefined" && typeof window.confirm === "function") {
      const ok = window.confirm("警告：清除本機過期探索暫存不會退還燃料。若尚未領回 25 配給 FUEL，建議先點擊「領回 25 配給 FUEL」。確定仍要僅清除本機紀錄嗎？");
      if (!ok) return;
    }
    try {
      const key = getPendingExploreStorageKey();
      window.localStorage.removeItem(key);
    } catch {}
    if (el("explorePendingBanner")) {
      el("explorePendingBanner").style.display = "none";
      el("explorePendingBanner").textContent = "";
    }
    if (el("btnClaimExpiredExploreRefund")) {
      el("btnClaimExpiredExploreRefund").style.display = "none";
    }
    if (el("btnClearExpiredExplore")) {
      el("btnClearExpiredExplore").style.display = "none";
    }
    // U-20b: Preserve ex/ey/ez/esalt coord inputs when clearing expired explore
    playerLog(el("exploreLog"), "已清除過期的本機待結算探索紀錄（已保留目前探索座標與鹽值），您現在可重新發起探索。");
  };
}

el("btnExplore").onclick = () => executeTx("explore", el("btnExplore"), async (ctx) => {
  const log = el("exploreLog");
  try {
    const explorationAddr = getContract("exploration");
    const fuelAddr = getContract("fuel");
    const fleetId = parseStrictPositiveInt(el("exploreFleetId")?.value, "艦隊編號");
    const ZERO_HASH = "0x0000000000000000000000000000000000000000000000000000000000000000";

    if (!activeAccount) {
      const accs = await rpc("eth_accounts");
      activeAccount = accs[0];
    }

    // U-19a / S-31: Exploration at Silent Harbor (planet #1 or spawnCoordHash) is blocked on-chain.
    let isAtSilentHarbor = false;
    try {
      const fsmAddr = getContract("fsm");
      const [fRaw, spawnRaw] = await Promise.all([
        ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fleetId] })),
        ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "spawnCoordHash" })),
      ]);
      const fInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fRaw });
      const spawnHash = decodeFunctionResult({ abi: FSM_ABI, functionName: "spawnCoordHash", data: spawnRaw });
      const dockedId = BigInt(fInfo?.dockedPlanetId ?? 0n);
      if (
        dockedId === 1n ||
        (fInfo?.coordHash && spawnHash && String(fInfo.coordHash).toLowerCase() === String(spawnHash).toLowerCase())
      ) {
        isAtSilentHarbor = true;
      }
    } catch {}

    if (isAtSilentHarbor) {
      cachedFleetLocationState = { ...cachedFleetLocationState, fleetId: String(fleetId), isAtSilentHarbor: true };
      refreshAllActionGuards();
      playerLog(log, "請先離港移動至深空座標再執行探索");
      return;
    }

    const x = Number(parseStrictSignedInt(el("ex")?.value, "座標 X"));
    const y = Number(parseStrictSignedInt(el("ey")?.value, "座標 Y"));
    const z = Number(parseStrictSignedInt(el("ez")?.value, "座標 Z"));
    validateWorldCoordBounds(x, y, z);
    const rawSalt = el("esalt")?.value?.trim();
    if (!rawSalt) throw new Error("請先填入或透過 EIP-712 還原鹽值。");
    const saltHex = toBytes32Hex(rawSalt);
    const hashRaw = await ethCall(
      getContract("hasher"),
      encodeFunctionData({ abi: HASHER_ABI, functionName: "hashCoord", args: [x, y, z, saltHex] })
    );
    const exploreCoordHash = decodeFunctionResult({ abi: HASHER_ABI, functionName: "hashCoord", data: hashRaw });

    const pendingExploreKey = getPendingExploreStorageKey();
    let resumedCommit = null;
    const pendingStatus = await checkPendingExploreStatus();
    if (pendingStatus.status === "expired") {
      playerLog(log, pendingStatus.message);
      return;
    }
    if (pendingStatus.status === "active") {
      resumedCommit = { chunkId: pendingStatus.chunkId, targetRound: pendingStatus.targetRound };
    }

    let exploreTxHash = null;
    let exploreReceipt = null;
    let chunkId = resumedCommit ? resumedCommit.chunkId : null;
    let targetRound = resumedCommit ? resumedCommit.targetRound : null;

    if (!resumedCommit) {
      const fCheckRaw = await ethCall(
        getContract("fsm"),
        encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fleetId] })
      );
      const fCheck = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fCheckRaw });
      if (String(fCheck.owner || "").toLowerCase() !== activeAccount.toLowerCase()) {
        throw new Error(`艦隊 #${fleetId} 不屬於目前連線帳戶，已取消探索與授權。`);
      }
      if (Number(fCheck.state) === 2 || Number(fCheck.state) === 4) {
        throw new Error("艦隊目前處於航行中或報廢狀態，無法發起探索。");
      }

      if (!confirmDockedExploreIfNeeded(fCheck)) {
        return;
      }
      const exploreCost = 55n * 10n ** 18n;
      playerLog(log, [formatPlaintextExposureNotice("B"), t("copilot.exploreCheckingAuth")]);
      await ensureFuelAllowance(fuelAddr, activeAccount, explorationAddr, exploreCost, ctx);

      const exploreData = encodeFunctionData({
        abi: EXPLORATION_ABI,
        functionName: "exploreChunk",
        args: [fleetId, exploreCoordHash],
      });
      exploreTxHash = await ctx.sendTx(explorationAddr, exploreData, "0x927c0");
      exploreReceipt = await waitForReceipt(exploreTxHash, 45000, { expectedTopic: abiEventTopic(EXPLORATION_ABI, "ChunkExploreStarted") });
      if (exploreReceipt.status !== "0x1") {
        debugLog("explore-reverted", { txHash: exploreTxHash });
        throw new Error(t("error.exploreTxReverted"));
      }

      for (const l of exploreReceipt.logs || []) {
        if (l.address?.toLowerCase() === explorationAddr.toLowerCase()) {
          try {
            const decoded = decodeEventLog({
              abi: EXPLORATION_ABI,
              data: l.data,
              topics: l.topics,
            });
            if (decoded.eventName === "ChunkExploreStarted") {
              chunkId = decoded.args.chunkId;
              targetRound = decoded.args.targetRound;
            }
          } catch {}
        }
      }

      if (!chunkId || targetRound === null) {
        const chunkRaw = await ethCall(
          explorationAddr,
          encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "computeChunkIdFromHash", args: [exploreCoordHash] })
        );
        chunkId = decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "computeChunkIdFromHash", data: chunkRaw });
        const commitRaw = await ethCall(
          explorationAddr,
          encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "commits", args: [chunkId] })
        );
        const commit = decodeNamedResult(EXPLORATION_ABI, "commits", commitRaw);
        targetRound = commit.targetRound;
      }
      try {
        window.localStorage.setItem(pendingExploreKey, JSON.stringify({
          chunkId,
          targetRound: targetRound.toString(),
          fleetId: fleetId.toString(),
          savedAt: Date.now(),
        }));
      } catch {}
    }

    debugLog("explore-submitted", { txHash: exploreTxHash, chunkId, targetRound: targetRound.toString(), resumed: Boolean(resumedCommit) });
    playerLog(log, [formatPlaintextExposureNotice("B"), t("copilot.exploreWaitingBeacon", { remainingSec: 3 })]);
    const { beaconProof } = await waitForDrandProof(targetRound, {
      endpoints: DRAND_QUICKNET_ENDPOINTS,
      pollIntervalMs: 1000,
      timeoutMs: 120_000,
      onTick: ({ targetRound: r, remainingSec }) => {
        playerLog(log, [formatPlaintextExposureNotice("B"), t("copilot.exploreWaitingBeacon", { remainingSec })]);
      },
    });

    // U-20b: Wait until on-chain beacon.currentRound() >= targetRound (+ safety buffer) before sending finalizeExplore
    try {
      const beaconAddrRaw = await ethCall(explorationAddr, encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "beacon" }));
      const beaconAddr = decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "beacon", data: beaconAddrRaw });
      if (beaconAddr && /^0x[0-9a-fA-F]{40}$/.test(beaconAddr)) {
        // U-21b Gate #6: Avoid 90s idle stall on local chains (31337) or when wall-clock drand round is already ready
        const isLocalChain = Number(activeChainId || activeDeployment?.chainId || 0) === 31337;
        const maxWaitMs = isLocalChain ? 3_000 : 15_000;
        const deadlineWaitMs = Date.now() + maxWaitMs;
        let onChainRound = 0n;
        let lastRound = -1n;
        let stagnantPolls = 0;
        while (Date.now() < deadlineWaitMs) {
          const curRaw = await ethCall(beaconAddr, encodeFunctionData({ abi: BEACON_ROUND_ABI, functionName: "currentRound" }));
          onChainRound = BigInt(decodeFunctionResult({ abi: BEACON_ROUND_ABI, functionName: "currentRound", data: curRaw }) ?? 0n);
          if (onChainRound >= BigInt(targetRound)) {
            break;
          }
          if (onChainRound === lastRound) {
            stagnantPolls++;
            // If block.timestamp is idle (e.g., Anvil waiting for next tx) and drand proof is already fetched, submit immediately
            if (isLocalChain || stagnantPolls >= 2) break;
          } else {
            lastRound = onChainRound;
            stagnantPolls = 0;
          }
          playerLog(log, `等待鏈上隨機數信標同步至輪次 ${targetRound.toString()}（目前鏈上輪次 ${onChainRound.toString()}）...`);
          await new Promise((r) => setTimeout(r, 1000));
        }
      }
    } catch (bErr) {
      if (String(bErr?.message || "").includes("鏈上隨機數信標尚未到達")) throw bErr;
    }

    debugLog("explore-beacon-ready", { targetRound: targetRound.toString() });
    playerLog(log, t("copilot.exploreFinalizing"));
    const finalizeData = encodeFunctionData({
      abi: EXPLORATION_ABI,
      functionName: "finalizeExplore",
      args: [chunkId, beaconProof],
    });
    const finalizeTxHash = await ctx.sendTx(explorationAddr, finalizeData, "0x124f80");
    const finalizeReceipt = await waitForReceipt(finalizeTxHash);

    let spawned = false;
    let planetId = 0n;
    for (const l of finalizeReceipt.logs || []) {
      if (l.address?.toLowerCase() === explorationAddr.toLowerCase()) {
        try {
          const decoded = decodeEventLog({
            abi: EXPLORATION_ABI,
            data: l.data,
            topics: l.topics,
          });
          if (decoded.eventName === "ChunkExploreFinalized") {
            spawned = decoded.args.spawned;
            planetId = decoded.args.planetId;
          }
        } catch {
          // ignore
        }
      }
    }

    if (finalizeReceipt.status === "0x1" && activeAccount && activeChainId) {
      try { window.localStorage.removeItem(pendingExploreKey); } catch {}
      localStorage.setItem(`aether:tut:explored:${activeChainId}:${activeAccount.toLowerCase()}`, "1");
      refreshTutorialProgress().catch(() => {});
    }
    debugLog("explore-finalized", {
      chunkId,
      targetRound: targetRound.toString(),
      exploreTxHash,
      exploreGasUsed: exploreReceipt ? parseInt(exploreReceipt.gasUsed, 16) : 0,
      finalizeTxHash,
      finalizeStatus: finalizeReceipt.status,
      finalizeGasUsed: parseInt(finalizeReceipt.gasUsed, 16),
      spawned,
      planetId: planetId.toString(),
    });
    const outcomeLine = spawned
      ? t("copilot.step3ExploredSpawned", { planetId: planetId.toString() })
      : t("copilot.step3ExploredEmpty");
    playerLog(log, [formatPlaintextExposureNotice("B"), outcomeLine]);
  } catch (err) {
    debugLog("explore-error", String(err));
    playerLog(log, t("error.exploreFailed", { reason: translateContractError(err) }));
  }
});

// 3. PlanetInfra Lv.0 Guidance & OrderbookMarket
async function checkPlanetInfra() {
  const log = el("marketLog");
  const guide = el("infraGuide");
  const btnUpgrade = el("btnUpgradeInfra");
  const btnOrder = el("btnPlaceOrder");
  try {
    const infraAddr = getContract("infra");
    const planetsAddr = getContract("planets");
    const planetId = BigInt(el("marketPlanetId").value.trim());

    if (!activeAccount) {
      const accs = await rpc("eth_accounts");
      activeAccount = accs[0] || null;
    }

    const levelRaw = await ethCall(
      infraAddr,
      encodeFunctionData({ abi: INFRA_ABI, functionName: "infraLevel", args: [planetId] })
    );
    const level = Number(decodeFunctionResult({ abi: INFRA_ABI, functionName: "infraLevel", data: levelRaw }));

    const limitRaw = await ethCall(
      infraAddr,
      encodeFunctionData({ abi: INFRA_ABI, functionName: "dailyQuotaLimit", args: [level] })
    );
    const limit = decodeFunctionResult({ abi: INFRA_ABI, functionName: "dailyQuotaLimit", data: limitRaw });

    const ownerRaw = await ethCall(
      planetsAddr,
      encodeFunctionData({ abi: PLANETS_ABI, functionName: "ownerOf", args: [planetId] })
    );
    const planetOwner = decodeFunctionResult({ abi: PLANETS_ABI, functionName: "ownerOf", data: ownerRaw });

    const latest = await getLatestBlock();
    const today = latest.timestamp / 86400n;
    let used = 0n;
    if (activeAccount) {
      const usedRaw = await ethCall(
        infraAddr,
        encodeFunctionData({
          abi: INFRA_ABI,
          functionName: "dailyQuotaUsed",
          args: [planetId, today, activeAccount],
        })
      );
      used = decodeFunctionResult({ abi: INFRA_ABI, functionName: "dailyQuotaUsed", data: usedRaw });
    }

    const isOwner = activeAccount && planetOwner.toLowerCase() === activeAccount.toLowerCase();

    if (level === 0) {
      guide.style.display = "block";
      guide.textContent = isOwner
        ? `警告：星球 #${planetId} 基建等級為 Lv.0（每日配額上限 = 0），直接掛單必會失敗。你是星球主，請先點擊下方按鈕升級基建至 Lv.1。`
        : `警告：星球 #${planetId} 基建等級為 Lv.0（每日配額上限 = 0），目前無法掛單，需由星球主（${planetOwner}）先升級基建。`;
      btnOrder.disabled = true;
      btnUpgrade.style.display = isOwner ? "block" : "none";
    } else {
      guide.style.display = "none";
      btnUpgrade.style.display = "none";
      btnOrder.disabled = false;
    }

    debugLog("check-infra", {
      planetId: planetId.toString(),
      planetOwner,
      isPlanetOwner: Boolean(isOwner),
      infraLevel: level,
      dailyQuotaLimit: limit.toString(),
      dailyQuotaUsedToday: used.toString(),
    });
    playerLog(log, t("copilot.infraChecked", {
      planetId: planetId.toString(),
      level,
      used: used.toString(),
      limit: limit.toString(),
    }));
  } catch (err) {
    guide.style.display = "none";
    btnUpgrade.style.display = "none";
    debugLog("check-infra-error", String(err));
    playerLog(log, t("error.infraCheckFailed", { reason: translateContractError(err) }));
  }
}

el("btnCheckInfra").onclick = checkPlanetInfra;

el("btnUpgradeInfra").onclick = () => executeTx("upgradeInfra", el("btnUpgradeInfra"), async (ctx) => {
  const log = el("marketLog");
  try {
    const infraAddr = getContract("infra");
    const planetId = parseStrictPositiveInt(el("marketPlanetId")?.value, "星球編號");
    const data = encodeFunctionData({
      abi: INFRA_ABI,
      functionName: "setInfraLevel",
      args: [planetId, 1],
    });
    const txHash = await ctx.sendTx(infraAddr, data, "0x30d40");
    const receipt = await waitForReceipt(txHash);
    debugLog("upgrade-infra", { planetId: planetId.toString(), txHash, status: receipt.status });
    playerLog(log, t("copilot.infraUpgraded", { planetId: planetId.toString() }));
    await checkPlanetInfra();
  } catch (err) {
    debugLog("upgrade-infra-error", String(err));
    playerLog(log, t("error.infraUpgradeFailed", { reason: translateContractError(err) }));
  }
});

el("btnPlaceOrder").onclick = () => executeTx("placeOrder", el("btnPlaceOrder"), async (ctx) => {
  const log = el("marketLog");
  try {
    const marketAddr = getContract("market");
    const fuelAddr = getContract("fuel");
    const planetId = parseStrictPositiveInt(el("marketPlanetId")?.value, "星球編號");
    const resourceId = Number(parseStrictPositiveInt(el("orderResourceId")?.value, "物資種類"));
    const amount = parseStrictPositiveInt(el("orderAmount")?.value, "掛單數量");
    const pricePerUnitFuel = parseStrictPositiveFuel(el("orderPriceFuel")?.value, "單價");
    const offset = parseStrictPositiveInt(el("orderExpiryOffset")?.value, "有效區塊數");

    if (!activeAccount) {
      const accs = await rpc("eth_accounts");
      activeAccount = accs[0];
    }

    if (amount < 5n) {
      throw new Error("掛單數量不得少於最小成交量 5 單位。");
    }
    const infraAddr = getContract("infra");
    if (infraAddr) {
      const pubRaw = await ethCall(
        infraAddr,
        encodeFunctionData({ abi: INFRA_ABI, functionName: "isPlanetCoordsPublic", args: [planetId] })
      );
      const isPub = Boolean(decodeFunctionResult({ abi: INFRA_ABI, functionName: "isPlanetCoordsPublic", data: pubRaw }));
      if (!isPub) {
        throw new Error(`星球 #${planetId} 座標尚未公開，無法上架掛單（已中止授權以節省 Gas）。`);
      }
    }
    await fetchPlanetTaxBps(planetId, true).catch(() => 0n);
    updateOrderTaxPreview();
    const listingFeeWei = 5n * 10n ** 18n;
    let boundFuelWei = 0n;
    try {
      const ledgerAddr = getContract("ledger");
      if (ledgerAddr) {
        const bfRaw = await ethCall(
          ledgerAddr,
          encodeFunctionData({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", args: [activeAccount, 0] })
        );
        boundFuelWei = BigInt(decodeFunctionResult({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", data: bfRaw }) ?? 0n);
      }
    } catch {}
    const needTradableFeeWei = boundFuelWei >= listingFeeWei ? 0n : listingFeeWei - boundFuelWei;
    if (needTradableFeeWei > 0n) {
      const tfRaw = await ethCall(
        fuelAddr,
        encodeFunctionData({ abi: FUEL_ABI, functionName: "balanceOf", args: [activeAccount] })
      );
      const tradableFuelWei = BigInt(decodeFunctionResult({ abi: FUEL_ABI, functionName: "balanceOf", data: tfRaw }) ?? 0n);
      if (tradableFuelWei < needTradableFeeWei) {
        throw new Error(`燃料餘額不足以支付 5 FUEL 上架費（配給 ${formatFuel(boundFuelWei)}，可交易 ${formatFuel(tradableFuelWei)}）。`);
      }
    }
    const latest = await getLatestBlock();
    const expiryBlock = latest.number + offset;
    const data = encodeFunctionData({
      abi: MARKET_ABI,
      functionName: "placeOrder",
      args: [planetId, resourceId, amount, pricePerUnitFuel, expiryBlock],
    });
    if (needTradableFeeWei > 0n) {
      await ensureFuelAllowance(fuelAddr, activeAccount, marketAddr, needTradableFeeWei, ctx);
    }
    // Preflight eth_call simulation before sending tx so bound/missing resources fail cleanly without wasted tx
    try {
      await rpc("eth_call", [{ from: activeAccount, to: marketAddr, data }, "latest"]);
    } catch (simErr) {
      throw new Error(`掛單前置檢查未通過（請確認持有足夠可交易 ERC-1155 物資，不可掛單配給物資）：${translateContractError(simErr)}`);
    }
    const txHash = await ctx.sendTx(marketAddr, data, "0x927c0");
    const receipt = await waitForReceipt(txHash, 45000, { expectedTopic: abiEventTopic(ORDERBOOK_U08_ABI, "OrderPlaced") });
    debugLog("place-order", { txHash, status: receipt.status, gasUsed: parseInt(receipt.gasUsed, 16) });
    playerLog(log, t("copilot.orderPlaced", {
      planetId: planetId.toString(),
      resourceName: formatResourceName(resourceId),
      amount: amount.toString(),
      price: formatFuel(pricePerUnitFuel),
    }));
    syncBridgeHudFromChain().catch(() => {});
  } catch (err) {
    debugLog("place-order-error", String(err));
    playerLog(log, t("error.orderPlaceFailed", { reason: translateContractError(err) }));
  }
});


// 0. New-Player Tutorial Skeleton (PioneerShipNFT onboarding)
function setBadge(id, text, cls) {
  const b = el(id);
  if (!b) return;
  b.textContent = text;
  b.className = cls ? `badge ${cls}` : "badge";
}

async function refreshTutorialProgress(options = {}) {
  const preserveLog = options?.preserveLog !== false;
  const log = el("tutorialLog");
  const pioneerAddr = getContract("pioneer");
  const fsmAddr = getContract("fsm");

  if (!activeAccount) {
    try {
      const accs = await rpc("eth_accounts");
      activeAccount = accs[0] || null;
    } catch {}
  }
  if (!activeAccount || !pioneerAddr) {
    playerLog(log, t("error.walletOrContractMissing"));
    return;
  }

  try {
    const claimedRaw = await ethCall(
      pioneerAddr,
      encodeFunctionData({ abi: PIONEER_ABI, functionName: "starterClaimed", args: [activeAccount] })
    );
    const step1Done = decodeFunctionResult({ abi: PIONEER_ABI, functionName: "starterClaimed", data: claimedRaw });

    const fleetRaw = await ethCall(
      pioneerAddr,
      encodeFunctionData({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", args: [activeAccount] })
    );
    const pioneerFleetId = decodeFunctionResult({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", data: fleetRaw });
    const step2Done = pioneerFleetId > 0n;

    const exploredKey = activeChainId ? `aether:tut:explored:${activeChainId}:${activeAccount.toLowerCase()}` : "";
    let step3Done = Boolean(exploredKey && localStorage.getItem(exploredKey) === "1");

    let step4Done = false;
    let fleetStateNum = null;
    let fleetMoveNonce = 0n;
    let onChainExploreNonce = 0n;
    if (step2Done && fsmAddr) {
      const fStr = pioneerFleetId.toString();
      for (const fid of [
        "fleetId", "exploreFleetId", "econFleetId", "mothballFleetId",
        "recoverFleetId", "outerHarvestFleetId", "unloadFleetId", "shipListFleetId", "shipBuildFleetId",
      ]) {
        const inp = el(fid);
        if (inp && (!inp.value.trim() || inp.value.trim() === "1" || fid === "fleetId" || fid === "exploreFleetId" || fid === "econFleetId")) {
          inp.value = fStr;
        }
      }
      const infoRaw = await ethCall(
        fsmAddr,
        encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [pioneerFleetId] })
      );
      const info = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: infoRaw });
      fleetStateNum = Number(info.state);
      fleetMoveNonce = BigInt(info.moveNonce);
      try {
        const expAddr = getContract("exploration");
        if (expAddr) {
          const enRaw = await ethCall(
            expAddr,
            encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "fleetExploreNonce", args: [pioneerFleetId] })
          );
          onChainExploreNonce = BigInt(decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "fleetExploreNonce", data: enRaw }) ?? 0n);
        }
      } catch {}
      // U-21b Gate #6: Step 3 requires finalized exploration (not merely an unfinalized/expired commit)
      if (!step3Done && onChainExploreNonce > 0n) {
        const expAddr = getContract("exploration");
        let hasFinalizedLog = false;
        if (expAddr) {
          try {
            const finTopic = abiEventTopic(EXPLORATION_ABI, "ChunkExploreFinalized");
            const explorerTopic = "0x" + activeAccount.toLowerCase().replace(/^0x/, "").padStart(64, "0");
            const finLogs = await fetchLogsChunked({
              address: expAddr,
              topics: [finTopic, null, explorerTopic],
            });
            hasFinalizedLog = Array.isArray(finLogs) && finLogs.length > 0;
          } catch {}
        }
        if (hasFinalizedLog) {
          step3Done = true;
          if (exploredKey) {
            try { localStorage.setItem(exploredKey, "1"); } catch {}
          }
        }
      }
      const step4Key = activeChainId ? `aether:tut:step4:${activeChainId}:${activeAccount.toLowerCase()}` : "";
      const wasStep4Sticky = Boolean(step4Key && localStorage.getItem(step4Key) === "1");
      // U-20b: Step 4 strictly requires on-chain stealth registration (fleetStateNum === 1), never auto-completed by moveNonce
      const rawStep4Done = fleetStateNum === 1 || wasStep4Sticky;
      step4Done = step3Done && rawStep4Done;
      const isAtSpawnOnChain = Boolean(
        info?.dockedPlanetId === 1n ||
        (cachedFleetLocationState.isAtSilentHarbor && cachedFleetLocationState.fleetId === fStr)
      );
      if (!isAtSpawnOnChain) {
        autoRestoreDeepSpaceCoordsFromWal(fStr).catch(() => {});
      }
      if (step4Done && step4Key) {
        try { localStorage.setItem(step4Key, "1"); } catch {}
      }
      syncMothballGuardFromChain().catch(() => {});
      updateBridgeHud({ fleetId: `#${pioneerFleetId}`, dockStatus: describeDockStatusFromFleetInfo(info) });
    }

    const tut = computeTutorialStepStates({
      starterClaimed: step1Done,
      pioneerFleetId,
      firstExploreDone: step3Done,
      stealthOrResponded: step4Done,
    });
    const labelOf = (st) => (st === "done" ? "已完成" : st === "active" ? "進行中" : "待解鎖");
    const clsOf = (st) => (st === "done" ? "done" : st === "active" ? "active" : "");

    setBadge("tutBadge1", labelOf(tut.steps.step1), clsOf(tut.steps.step1));
    setBadge("tutBadge2", labelOf(tut.steps.step2), clsOf(tut.steps.step2));
    setBadge("tutBadge3", labelOf(tut.steps.step3), clsOf(tut.steps.step3));
    setBadge("tutBadge4", labelOf(tut.steps.step4), clsOf(tut.steps.step4));

    if (el("tutProgressText")) {
      el("tutProgressText").textContent = `教學進度：${tut.completedCount} / ${tut.totalSteps}（${tut.percent}%）`;
    }
    if (el("tutProgressBar")) {
      el("tutProgressBar").style.width = `${tut.percent}%`;
    }

    el("btnClaimStarter").disabled = step1Done;
    el("btnMintPioneer").disabled = !step1Done || step2Done;
    if (el("btnTutGoExplore")) el("btnTutGoExplore").disabled = !step2Done;
    if (el("btnTutReturnHarbor")) el("btnTutReturnHarbor").disabled = !step2Done;
    el("btnEnterStealth").disabled = !step3Done || step4Done;
    if (step2Done && el("lensFleetIds") && !el("lensFleetIds").value.trim()) {
      el("lensFleetIds").value = pioneerFleetId.toString();
    }
    refreshSaltBackupUi();

    renderTutorialNarrative(newbieOrbitRemainingSeconds);
    debugLog("tutorial-sync", {
      account: activeAccount,
      step1_starterClaimed: step1Done,
      step2_pioneerFleetId: pioneerFleetId.toString(),
      step3_firstExploreDone: step3Done,
      step4_stealthOrResponded: step4Done,
      fleetState: fleetStateNum,
      moveNonce: fleetMoveNonce.toString(),
      step3Hours: computeNewbieOrbitRemainingHours(newbieOrbitRemainingSeconds),
    });
    if (!preserveLog || !log?.textContent?.trim()) {
      playerLog(log, t("copilot.tutorialSynced", { completed: tut.completedCount, total: tut.totalSteps, percent: tut.percent }));
    }
  } catch (err) {
    debugLog("tutorial-sync-error", String(err));
    playerLog(log, t("error.tutorialSyncFailed", { reason: translateContractError(err) }));
  }
}

el("btnRefreshTutorial").onclick = () => refreshTutorialProgress({ preserveLog: false });

el("btnClaimStarter").onclick = () => executeTx("claimStarter", el("btnClaimStarter"), async (ctx) => {
  const log = el("tutorialLog");
  try {
    const pioneerAddr = getContract("pioneer");
    const data = encodeFunctionData({ abi: PIONEER_ABI, functionName: "claimStarterPack" });
    const txHash = await ctx.sendTx(pioneerAddr, data, "0x493e0");
    const receipt = await waitForReceipt(txHash, 45000, { expectedTopic: abiEventTopic(PIONEER_ABI, "StarterPackClaimed") });
    debugLog("claim-starter", { txHash, status: receipt.status });
    await refreshTutorialProgress();
    playerLog(log, [t("tutorial.step1.system"), t("copilot.step1Claimed")]);
  } catch (err) {
    debugLog("claim-starter-error", String(err));
    playerLog(log, t("error.claimStarterFailed", { reason: translateContractError(err) }));
  }
});


if (el("btnClearWal")) {
  el("btnClearWal").onclick = async () => {
    const ok = typeof window.confirm === "function"
      ? window.confirm("確定要清除目前帳號的本機加密 WAL 暫存紀錄嗎？（僅限當前帳號，不影響其他帳號）")
      : true;
    if (!ok) return;
    const removed = await coordWal.clearAllAsync(activeAccount || undefined);
    renderWalLog();
    playerLog("connLog", `[系統] 已清除目前帳號之本機暫存 WAL（共 ${removed} 筆）。`);
  };
}

el("btnMintPioneer").onclick = () => executeTx("mintPioneer", el("btnMintPioneer"), async (ctx) => {
  const log = el("tutorialLog");
  try {
    const pioneerAddr = getContract("pioneer");
    const hasherAddr = getContract("hasher");
    const fsmAddr = getContract("fsm");
    // U-16a: On-chain Silent Harbor spawn is fixed at Poseidon2(0, 0, 0, salt=0)
    const x = 0;
    const y = 0;
    const z = 0;
    const ZERO_HASH = "0x0000000000000000000000000000000000000000000000000000000000000000";
    const chainIdForMint = requireActiveChainId();
    let predictedFleetId = 1n;
    try {
      const nfRaw = await ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "nextFleetId" }));
      const nfVal = decodeFunctionResult({ abi: FSM_ABI, functionName: "nextFleetId", data: nfRaw });
      if (BigInt(nfVal) > 0n) predictedFleetId = BigInt(nfVal);
    } catch {}
    let coordHash = ZERO_HASH;
    try {
      const hRaw = await ethCall(
        hasherAddr,
        encodeFunctionData({ abi: HASHER_ABI, functionName: "hashCoord", args: [0, 0, 0, ZERO_HASH] })
      );
      coordHash = decodeFunctionResult({ abi: HASHER_ABI, functionName: "hashCoord", data: hRaw });
    } catch {}
    const mintSignerAccount = String(activeAccount || "").toLowerCase();
    const { walKey: mintWalKey } = await eip712SaltSession.ensureMasterSignature(
      createWalletEip712Signer(),
      chainIdForMint,
      fsmAddr,
      activeAccount
    );
    if (!activeAccount || activeAccount.toLowerCase() !== mintSignerAccount) {
      throw new Error("簽章期間帳號已切換，已中止鑄造與 WAL 寫入。");
    }
    if (activeAccount && mintWalKey) {
      coordWal.setSessionKey(activeAccount, mintWalKey, chainIdForMint);
    }
    const mintWalSession = { account: mintSignerAccount, sessionGeneration: coordWal.getSessionGeneration() };
    const mintWalEntry = await coordWal.appendAsync({
      fleetId: predictedFleetId.toString(),
      action: "stealth_register",
      fromX: "0",
      fromY: "0",
      fromZ: "0",
      toX: "0",
      toY: "0",
      toZ: "0",
      salt: ZERO_HASH,
      coordHash,
      account: activeAccount,
      chainId: chainIdForMint,
    }, mintWalSession);
    renderWalLog();

    const data = encodeFunctionData({
      abi: PIONEER_ABI,
      functionName: "mintPioneerShip",
      args: [0, ZERO_HASH],
    });
    const txHash = await ctx.sendTx(pioneerAddr, data, "0x927c0");
    coordWal.markSubmitted(mintWalEntry.id, txHash, mintWalSession);
    renderWalLog();
    const receipt = await waitForReceipt(txHash, 45000, {
      allowReverted: true,
      expectedTopic: abiEventTopic(PIONEER_ABI, "PioneerShipMinted"),
    });
    if (isReceiptSuccess(receipt)) {
      coordWal.markConfirmed(mintWalEntry.id, mintWalSession);
    } else {
      coordWal.markReverted(mintWalEntry.id, "鑄造開拓者號交易失敗", mintWalSession);
      renderWalLog();
      throw new Error(t("error.txRevertedOnChain"));
    }
    renderWalLog();
    if (receipt.status === "0x1") {
      const fleetRaw = await ethCall(
        pioneerAddr,
        encodeFunctionData({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", args: [activeAccount] })
      );
      const pioneerFleetId = decodeFunctionResult({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", data: fleetRaw });
      if (BigInt(pioneerFleetId) <= 0n) {
        throw new Error("鏈上狀態驗證失敗：未查到新鑄造的開拓者號艦隊編號");
      }
      const chainId = activeChainId ?? parseInt(await rpc("eth_chainId"), 16);
      saveLocalFleetSecret(chainId, fsmAddr, pioneerFleetId.toString(), {
        x: "0",
        y: "0",
        z: "0",
        salt: "0",
      });
      el("fleetId").value = pioneerFleetId.toString();
      el("exploreFleetId").value = pioneerFleetId.toString();
      if (el("recoverFleetId")) el("recoverFleetId").value = pioneerFleetId.toString();
      if (el("mothballFleetId")) el("mothballFleetId").value = pioneerFleetId.toString();
      hydrateLocalFleetFields();
    }
    debugLog("mint-pioneer", { txHash, status: receipt.status, coordHash, walId: mintWalEntry.id });
    const mintedFleetId = el("fleetId")?.value || "1";
    await refreshTutorialProgress();
    playerLog(log, [t("tutorial.step2.system"), t("tutorial.step2.taxNotice"), t("copilot.step2Minted", { fleetId: mintedFleetId })]);
  } catch (err) {
    debugLog("mint-pioneer-error", String(err));
    playerLog(log, t("error.mintPioneerFailed", { reason: translateContractError(err) }));
  }
});

el("btnEnterStealth").onclick = () => executeTx("enterStealth", el("btnEnterStealth"), async (ctx) => {
  const log = el("tutorialLog");
  try {
    const radarAddr = getContract("radar");
    const fsmAddr = getContract("fsm");
    const fleetId = parseStrictPositiveInt(el("fleetId")?.value, "艦隊編號");
    const infoRaw = await ethCall(
      fsmAddr,
      encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fleetId] })
    );
    const fleetInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: infoRaw });
    const sectorId = Number(fleetInfo.sectorId);
    if (el("pioneerSector")) el("pioneerSector").value = String(sectorId);
    const data = encodeFunctionData({
      abi: RADAR_ABI,
      functionName: "registerStealth",
      args: [sectorId, fleetId],
    });
    const txHash = await ctx.sendTx(radarAddr, data, "0x493e0");
    const receipt = await waitForReceipt(txHash, 45000, { expectedTopic: abiEventTopic(RADAR_ABI, "StealthRegistered") });
    debugLog("enter-stealth", { txHash, status: receipt.status, fleetId: fleetId.toString() });
    await refreshTutorialProgress();
    const s4 = formatTutorialStep4();
    playerLog(log, [s4.system, s4.copilot, t("copilot.step4Stealth", { fleetId: fleetId.toString() })]);
  } catch (err) {
    debugLog("enter-stealth-error", String(err));
    playerLog(log, t("error.enterStealthFailed", { reason: translateContractError(err) }));
  }
});


// --- G-07b: 3-Axis Calculator & Encrypted Salt Backup ---
function renderThreeAxisCalc() {
  const log = el("calcLog");
  if (!log) return;
  try {
    const est = calculateThreeAxisMove(
      {
        x: Number(el("calcFx").value || 0),
        y: Number(el("calcFy").value || 0),
        z: Number(el("calcFz").value || 0),
      },
      {
        x: Number(el("calcTx").value || 0),
        y: Number(el("calcTy").value || 0),
        z: Number(el("calcTz").value || 0),
      }
    );
    const mins = (Number(est.travelTimeSeconds) / 60).toFixed(2);
    log.textContent = [
      `位移：dx=${est.dx}, dy=${est.dy}, dz=${est.dz} (distSq=${est.distSq}, distance=${est.distance})`,
      `預估航行時間：${est.travelTimeSeconds} 秒（約 ${mins} 分鐘，timeFactor=${est.timeFactorSec}s）`,
      `FUEL 消耗：${est.fuelCostFormatted} FUEL`,
      `三軸代幣銷毀：X=${est.axisCostXFormatted} / Y=${est.axisCostYFormatted} / Z=${est.axisCostZFormatted}`,
      fx === 0 && fy === 0 && fz === 0 ? "提示：自寂靜港（0,0,0）首次離港享鏈上出生座標特例，免附舊靜默鹽值證明。" : "",
    ].filter(Boolean).join("\n");
  } catch (err) {
    log.textContent = "計算失敗: " + (err instanceof Error ? err.message : String(err));
  }
}

if (el("btnCalcMove")) {
  el("btnCalcMove").onclick = renderThreeAxisCalc;
  for (const id of ["calcFx", "calcFy", "calcFz", "calcTx", "calcTy", "calcTz"]) {
    el(id)?.addEventListener("input", renderThreeAxisCalc);
  }
  renderThreeAxisCalc();
}

// --- U-13c2 / U-15c: In-memory encrypted backup helpers (zero plaintext localStorage + strict account match) ---
function extractAccountFromFleetSecretKey(k) {
  if (typeof k !== "string" || !k.startsWith("aether:fleet:")) return "";
  const parts = k.split(":");
  if (parts.length >= 6 && /^0x[0-9a-fA-F]{40}$/.test(parts[2])) return parts[2].toLowerCase();
  return "";
}

function collectInMemoryFleetSecrets() {
  const out = {};
  const normActive = activeAccount ? activeAccount.toLowerCase() : "";
  for (const [k, rec] of inMemoryFleetSecrets.entries()) {
    if (rec && rec.salt !== undefined) {
      const acc =
        (typeof rec.account === "string" && /^0x[0-9a-fA-F]{40}$/.test(rec.account) ? rec.account.toLowerCase() : "") ||
        extractAccountFromFleetSecretKey(k);
      // U-22a Invariant #5a: Strictly reject anonymous or cross-account entries
      if (!acc) continue;
      if (normActive && acc !== normActive) continue;
      out[k] = {
        x: String(rec.x ?? "0"),
        y: String(rec.y ?? "0"),
        z: String(rec.z ?? "0"),
        salt: String(rec.salt),
        account: acc,
      };
    }
  }
  return out;
}

function extractChainIdFromFleetSecretKey(k) {
  if (typeof k !== "string" || !k.startsWith("aether:fleet:")) return 0;
  const parts = k.split(":");
  // aether:fleet:<account>:<chainId>:<fsmAddr>:<fleetId>
  if (parts.length >= 6 && /^0x[0-9a-fA-F]{40}$/.test(parts[2]) && /^\d+$/.test(parts[3])) {
    return Number(parts[3]);
  }
  // legacy aether:fleet:<chainId>:<fsmAddr>:<fleetId>
  if (parts.length >= 5 && /^\d+$/.test(parts[2])) {
    return Number(parts[2]);
  }
  return 0;
}

function restoreInMemoryFleetSecrets(entries, expectedAccount = activeAccount, outerAccount = undefined) {
  const normExpected =
    expectedAccount && /^0x[0-9a-fA-F]{40}$/.test(String(expectedAccount).trim())
      ? String(expectedAccount).trim().toLowerCase()
      : null;
  if (!normExpected) {
    throw new Error("尚未連線有效錢包帳號，無法還原艦隊金鑰備份。");
  }
  if (outerAccount !== undefined) {
    const normOuter =
      typeof outerAccount === "string" && /^0x[0-9a-fA-F]{40}$/.test(outerAccount.trim())
        ? outerAccount.trim().toLowerCase()
        : null;
    if (!normOuter || normOuter !== normExpected) {
      throw new Error("備份檔外層帳號缺失或與目前連線錢包帳號不符，已拒絕還原。");
    }
  }

  // U-23b Invariant #5: Strictly verify EVERY inner record's account === activeAccount (reject mismatch or missing account; NEVER re-bind!)
  const validRows = [];
  for (const [k, rec] of Object.entries(entries || {})) {
    if (!k.startsWith("aether:fleet:") || !rec || rec.salt === undefined) continue;
    const parts = k.split(":");
    const embeddedAcc = parts.length >= 6 && /^0x[0-9a-fA-F]{40}$/.test(parts[2]) ? parts[2].toLowerCase() : null;
    const innerAcc =
      typeof rec.account === "string" && /^0x[0-9a-fA-F]{40}$/.test(rec.account.trim())
        ? rec.account.trim().toLowerCase()
        : null;
    if (!innerAcc || innerAcc !== normExpected) {
      throw new Error("備份檔內層帳號缺失或與目前連線錢包帳號不符，已拒絕還原（禁止重新綁定跨帳號金鑰）。");
    }
    if (embeddedAcc && embeddedAcc !== normExpected) {
      throw new Error("備份檔鍵名所屬帳號與目前連線錢包帳號不符，已拒絕還原以避免跨帳號污染。");
    }
    validRows.push([k, rec, parts, innerAcc]);
  }

  let count = 0;
  for (const [k, rec, parts, innerAcc] of validRows) {
    const recChainId = Number(rec.chainId || 0) || extractChainIdFromFleetSecretKey(k);
    const normalizedRec = {
      x: String(rec.x ?? "0"),
      y: String(rec.y ?? "0"),
      z: String(rec.z ?? "0"),
      salt: String(rec.salt),
      account: innerAcc,
      ...(recChainId > 0 ? { chainId: recChainId } : {}),
    };
    inMemoryFleetSecrets.set(k, normalizedRec);
    const fleetIdPart = parts[parts.length - 1];
    const chainId = activeChainId || activeDeployment?.chainId;
    const fsmAddr = getContract("fsm");
    if (chainId && fsmAddr && fleetIdPart && (!recChainId || recChainId === Number(chainId))) {
      inMemoryFleetSecrets.set(storageKey(chainId, fsmAddr, fleetIdPart), { ...normalizedRec, chainId: Number(chainId) });
    }
    count++;
  }
  return count;
}

// --- S-09 / U-13c2 UX: Salt Backup Status, File Download / Import & Tutorial Step 3 Link ---
function refreshSaltBackupUi() {
  const st = {
    secretCount: inMemoryFleetSecrets.size,
    needsBackup: inMemoryFleetSecrets.size > 0 && Number(localStorage.getItem("aether:salt:backed_up_count") || "0") < inMemoryFleetSecrets.size,
  };
  const badge = el("saltStatusBadge");
  const tutBadge = el("tutSaltBadge");
  const tutWarn = el("tutSaltWarn");

  if (st.secretCount === 0) {
    if (badge) { badge.textContent = "尚無本地 Salt"; badge.className = "badge"; }
    if (tutBadge) { tutBadge.textContent = "Salt：尚無紀錄"; tutBadge.className = "badge"; }
    if (tutWarn) tutWarn.style.display = "none";
  } else if (st.needsBackup) {
    if (badge) { badge.textContent = `尚未備份（${st.secretCount} 筆）`; badge.className = "badge warn-badge"; }
    if (tutBadge) { tutBadge.textContent = `Salt 未備份（${st.secretCount}）`; tutBadge.className = "badge warn-badge"; }
    if (tutWarn) tutWarn.style.display = "block";
  } else {
    if (badge) { badge.textContent = `已備份（${st.secretCount} 筆）`; badge.className = "badge done"; }
    if (tutBadge) { tutBadge.textContent = `Salt 已備份（${st.secretCount}）`; tutBadge.className = "badge done"; }
    if (tutWarn) tutWarn.style.display = "none";
  }
}

function triggerJsonDownload(filename, content) {
  const blob = new Blob([content], { type: "application/json" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  URL.revokeObjectURL(url);
}

if (el("btnJumpSaltBackup")) {
  el("btnJumpSaltBackup").onclick = () => {
    el("cardSaltVault")?.scrollIntoView({ behavior: "smooth", block: "start" });
    el("saltPassphrase")?.focus();
  };
}

if (el("btnTutGoExplore")) {
  el("btnTutGoExplore").onclick = () => {
    const hydrated = hydrateLocalFleetFields();
    if (cachedFleetLocationState.isAtSilentHarbor) {
      if (el("ox")) el("ox").value = "0";
      if (el("oy")) el("oy").value = "0";
      if (el("oz")) el("oz").value = "0";
      if (el("osalt")) el("osalt").value = "0";
      if (el("nx")) el("nx").value = "1";
      if (el("ny")) el("ny").value = "0";
      if (el("nz")) el("nz").value = "0";
      el("btnInitiateMove")?.scrollIntoView({ behavior: "smooth", block: "center" });
      playerLog("proveLog", "艦隊目前位於寂靜港，已帶入短距離港目標 (1, 0, 0)。請先點擊「發起深空移動」，抵達後點擊「完成航行」，即可發起第一次星域探索。");
      return;
    }
    el("cardExplore")?.scrollIntoView({ behavior: "smooth", block: "start" });
    if (hydrated) {
      playerLog("exploreLog", t("copilot.step3Ready"));
    } else {
      playerLog("exploreLog", "請先確認艦隊已離港並完成航行結算，或匯入加密備份還原深空座標後再發起探索。");
    }
  };
}

// Override Salt Export to also download .json file and mark backed-up status
if (el("btnExportSalt")) {
  el("btnExportSalt").onclick = async () => {
    const log = el("saltVaultLog");
    try {
      if (!activeAccount || !/^0x[0-9a-fA-F]{40}$/.test(activeAccount)) {
        throw new Error("未連線有效錢包帳號，禁止匯出任何艦隊金鑰或座標備份。");
      }
      const pass = el("saltPassphrase").value;
      const entries = collectInMemoryFleetSecrets();
      const count = Object.keys(entries).length;
      if (count === 0) {
        log.textContent = "目前本地沒有可匯出的艦隊 salt 資料。";
        return;
      }
      const backup = await exportEncryptedSaltVault(entries, pass, activeAccount);
      el("saltBackupJson").value = backup;
      const filename = buildSaltBackupFilename(activeChainId);
      triggerJsonDownload(filename, backup);
      markSaltBackupCompleted(localStorage, count);
      refreshSaltBackupUi();
      log.textContent = `已加密匯出 ${count} 筆艦隊座標/salt 並下載 ${filename}（PBKDF2-SHA256 + AES-256-GCM）。`;
    } catch (err) {
      log.textContent = "匯出失敗: " + (err instanceof Error ? err.message : String(err));
    }
  };
}

if (el("btnCopySalt")) {
  el("btnCopySalt").onclick = async () => {
    const normActive = activeAccount ? String(activeAccount).trim() : "";
    if (
      !normActive ||
      !/^0x[0-9a-fA-F]{40}$/.test(normActive) ||
      normActive.toLowerCase() === "0x0000000000000000000000000000000000000000"
    ) {
      el("saltVaultLog").textContent = "未連線有效錢包帳號（禁止零地址），禁止複製或匯出任何金鑰備份。";
      return;
    }
    const text = el("saltBackupJson")?.value?.trim();
    if (!text) {
      el("saltVaultLog").textContent = "尚未產生備份 JSON，請先點擊「匯出並下載備份檔」。";
      return;
    }
    // U-24d: Verify backup JSON belongs strictly to activeAccount before copying
    let parsedBackup = null;
    try {
      parsedBackup = JSON.parse(text);
    } catch {
      el("saltVaultLog").textContent = "備份 JSON 格式無效，禁止複製。";
      return;
    }
    const backupAcc = parsedBackup?.account ? String(parsedBackup.account).trim() : "";
    if (
      !backupAcc ||
      !/^0x[0-9a-fA-F]{40}$/.test(backupAcc) ||
      backupAcc.toLowerCase() === "0x0000000000000000000000000000000000000000"
    ) {
      el("saltVaultLog").textContent = "備份內容缺少有效帳號欄位（禁止零地址或匿名備份），禁止複製。";
      return;
    }
    if (backupAcc.toLowerCase() !== normActive.toLowerCase()) {
      el("saltVaultLog").textContent = "備份內容所屬帳號與目前連線錢包不符，禁止複製其他帳號的備份。";
      return;
    }
    try {
      await navigator.clipboard.writeText(text);
      el("saltVaultLog").textContent = "已複製加密 Salt 備份 JSON 至剪貼簿。";
    } catch {
      el("saltVaultLog").textContent = "瀏覽器限制剪貼簿存取，請手動全選下方 JSON 複製。";
    }
  };
}

if (el("btnImportSaltFile") && el("saltFileInput")) {
  el("btnImportSaltFile").onclick = () => el("saltFileInput").click();
  el("saltFileInput").onchange = async (e) => {
    const file = e.target?.files?.[0];
    if (!file) return;
    try {
      const text = await file.text();
      el("saltBackupJson").value = text;
      el("saltVaultLog").textContent = `已載入備份檔 ${file.name}，請輸入加密密碼後點擊「從下方 JSON 還原」。`;
    } catch (err) {
      el("saltVaultLog").textContent = "讀取備份檔失敗: " + (err instanceof Error ? err.message : String(err));
    }
  };
}

if (el("btnClearSaltCache")) {
  el("btnClearSaltCache").onclick = async () => {
    const memCount = inMemoryFleetSecrets.size;
    inMemoryFleetSecrets.clear();
    eip712SaltSession.clearSession();
    const walRemoved = await coordWal.clearAllAsync(activeAccount || undefined).catch(() => 0);
    coordWal.clearMemory();
    for (const id of ["osalt", "esalt", "nsalt"]) {
      if (el(id)) el(id).value = "";
    }
    const lsRemoved = clearAetherSecretsFromStorage(localStorage);
    markSaltBackupCompleted(localStorage, 0);
    refreshSaltBackupUi();
    renderWalLog();
    if (el("saltVaultLog")) {
      el("saltVaultLog").textContent = `已清除本機記憶體（${memCount} 筆）、加密 WAL（${walRemoved} 筆）與快取（${lsRemoved} 筆）艦隊金鑰。`;
    }
  };
}

if (el("btnImportSalt")) {
  el("btnImportSalt").onclick = async () => {
    const log = el("saltVaultLog");
    try {
      const pass = el("saltPassphrase").value;
      const backup = el("saltBackupJson").value.trim();
      if (!activeAccount || !/^0x[0-9a-fA-F]{40}$/.test(activeAccount)) {
        throw new Error("請先連線錢包帳號後再還原加密備份。");
      }
      let outerAcc;
      try {
        outerAcc = JSON.parse(backup)?.account;
      } catch {
        throw new Error("備份 JSON 格式無效，無法驗證外層帳號。");
      }
      const entries = await importEncryptedSaltVault(backup, pass, activeAccount);
      const restored = restoreInMemoryFleetSecrets(entries, activeAccount, outerAcc);
      hydrateLocalFleetFields();
      markSaltBackupCompleted(localStorage, restored);
      refreshSaltBackupUi();
      log.textContent = `已成功解密並還原 ${restored} 筆艦隊座標/金鑰至本機記憶體（未寫入明文 localStorage）。`;
    } catch (err) {
      log.textContent = "匯入失敗: " + (err instanceof Error ? err.message : String(err));
    }
  };
}

refreshSaltBackupUi();

// --- 5. GameLens S-09 Batch Queries (DeedValuation / PendingYield & Hover / Maintenance / Durability) ---
async function queryLensDeedValuation() {
  const log = el("lensDeedValLog");
  try {
    const lensAddr = getContract("lens");
    if (!lensAddr) throw new Error("請先填入 GameLens 合約地址");
    const raw = await ethCall(
      lensAddr,
      encodeFunctionData({ abi: GAME_LENS_S09_ABI, functionName: "getDeedValuation" })
    );
    const dv = decodeFunctionResult({ abi: GAME_LENS_S09_ABI, functionName: "getDeedValuation", data: raw });
    log.textContent = formatDeedValuation(dv);
  } catch (err) {
    debugLog("lens-deed-val-error", String(err));
    playerLog(log, t("error.deedValFailed", { reason: translateContractError(err) }));
  }
}

async function queryLensPendingYields() {
  const log = el("lensYieldLog");
  try {
    const lensAddr = getContract("lens");
    if (!lensAddr) throw new Error("請先填入 GameLens 合約地址");
    const fleetIds = parseIdList(el("lensFleetIds").value);
    const raw = await ethCall(
      lensAddr,
      encodeFunctionData({ abi: GAME_LENS_S09_ABI, functionName: "getPendingYieldEstimates", args: [fleetIds] })
    );
    const items = decodeFunctionResult({ abi: GAME_LENS_S09_ABI, functionName: "getPendingYieldEstimates", data: raw });
    log.textContent = formatPendingYieldEstimates(items);
  } catch (err) {
    debugLog("lens-yield-error", String(err));
    playerLog(log, t("error.yieldCheckFailed", { reason: translateContractError(err) }));
  }
}

async function queryLensMaintenance() {
  const log = el("lensMaintLog");
  try {
    const lensAddr = getContract("lens");
    if (!lensAddr) throw new Error("請先填入 GameLens 合約地址");
    const instanceIds = parseIdList(el("lensInstanceIds").value);
    const raw = await ethCall(
      lensAddr,
      encodeFunctionData({ abi: GAME_LENS_S09_ABI, functionName: "getFacilityMaintenanceViews", args: [instanceIds] })
    );
    const items = decodeFunctionResult({ abi: GAME_LENS_S09_ABI, functionName: "getFacilityMaintenanceViews", data: raw });
    log.textContent = formatFacilityMaintenanceViews(items);
  } catch (err) {
    debugLog("lens-maint-error", String(err));
    playerLog(log, t("error.maintCheckFailed", { reason: translateContractError(err) }));
  }
}

async function queryLensDurability() {
  const log = el("lensDurabilityLog");
  try {
    const lensAddr = getContract("lens");
    if (!lensAddr) throw new Error("請先填入 GameLens 合約地址");
    const fleetIds = parseIdList(el("lensFleetIds").value);
    const raw = await ethCall(
      lensAddr,
      encodeFunctionData({ abi: GAME_LENS_S09_ABI, functionName: "getFleetDurabilityOverviews", args: [fleetIds] })
    );
    const items = decodeFunctionResult({ abi: GAME_LENS_S09_ABI, functionName: "getFleetDurabilityOverviews", data: raw });
    log.textContent = formatFleetDurabilityOverviews(items);
  } catch (err) {
    debugLog("lens-durability-error", String(err));
    playerLog(log, t("error.durabilityCheckFailed", { reason: translateContractError(err) }));
  }
}

if (el("btnLensDeedVal")) el("btnLensDeedVal").onclick = queryLensDeedValuation;
if (el("btnLensYield")) el("btnLensYield").onclick = queryLensPendingYields;
if (el("btnLensMaint")) el("btnLensMaint").onclick = queryLensMaintenance;
if (el("btnLensDurability")) el("btnLensDurability").onclick = queryLensDurability;

if (el("btnSyncGameLens")) {
  el("btnSyncGameLens").onclick = async () => {
    await Promise.all([
      queryLensDeedValuation(),
      queryLensPendingYields(),
      queryLensMaintenance(),
      queryLensDurability(),
    ]);
  };
}

if (el("btnSettleHover")) {
  el("btnSettleHover").onclick = () => executeTx("settleHover", el("btnSettleHover"), async (ctx) => {
    const log = el("lensYieldLog");
    try {
      const fsmAddr = getContract("fsm");
      const fleetIds = parseIdList(el("lensFleetIds").value);
      if (!fsmAddr || fleetIds.length === 0) throw new Error("請填入 FleetStateMachine 地址與至少一個 Fleet ID");
      const targetFleet = fleetIds[0];
      const data = encodeFunctionData({
        abi: FSM_HOVER_ABI,
        functionName: "settleHoverFuel",
        args: [targetFleet],
      });
      const txHash = await ctx.sendTx(fsmAddr, data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("settle-hover", { fleetId: targetFleet.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.hoverSettled", { fleetId: targetFleet.toString() }));
      await queryLensPendingYields();
    } catch (err) {
      debugLog("settle-hover-error", String(err));
      playerLog(log, t("error.hoverSettleFailed", { reason: translateContractError(err) }));
    }
  });
}

// --- 6. PlanetDeedMarket (S-09d: listDeed / buyDeed / cancelListing / getListing) ---
if (el("btnListDeed")) {
  el("btnListDeed").onclick = () => executeTx("listDeed", el("btnListDeed"), async (ctx) => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = getContract("deedMarket");
      const deedNftAddr = getContract("deedNft");
      const deedTokenId = parseStrictPositiveInt(el("deedTokenId")?.value, "星球開發特許狀編號");
      const rawDeedPrice = el("deedPriceFuel") ? el("deedPriceFuel").value : (el("deedPriceWei")?.value ?? "");
      const priceFuel = parseStrictPositiveFuel(rawDeedPrice, "星球開發特許狀售價");
      if (!deedMarketAddr || !deedNftAddr) throw new Error("請先填入 PlanetDeedMarket 與 PlanetDeedNFT 合約地址");

      playerLog(log, t("copilot.deedApproving", { tokenId: deedTokenId.toString() }));
      const approveData = encodeFunctionData({
        abi: DEED_NFT_ABI,
        functionName: "approve",
        args: [deedMarketAddr, deedTokenId],
      });
      const appTx = await ctx.sendTx(deedNftAddr, approveData, "0x30d40");
      const appRec = await waitForReceipt(appTx);
      if (appRec.status !== "0x1") throw new Error("星球開發特許狀授權失敗");

      playerLog(log, t("copilot.deedListingSubmitting", { tokenId: deedTokenId.toString(), price: formatFuelWei(priceFuel) }));
      const listData = encodeFunctionData({
        abi: DEED_MARKET_ABI,
        functionName: "listDeed",
        args: [deedTokenId, priceFuel],
      });
      const txHash = await ctx.sendTx(deedMarketAddr, listData, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      debugLog("list-deed", { deedTokenId: deedTokenId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.charterListed", { tokenId: deedTokenId.toString() }));
    } catch (err) {
      debugLog("list-deed-error", String(err));
      playerLog(log, t("error.charterListFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnGetDeedListing")) {
  el("btnGetDeedListing").onclick = async () => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = getContract("deedMarket");
      const listingId = BigInt(el("deedListingId").value.trim());
      if (!deedMarketAddr) throw new Error("請先填入 PlanetDeedMarket 合約地址");
      const raw = await ethCall(
        deedMarketAddr,
        encodeFunctionData({ abi: DEED_MARKET_ABI, functionName: "getListing", args: [listingId] })
      );
      const l = decodeFunctionResult({ abi: DEED_MARKET_ABI, functionName: "getListing", data: raw });
      log.textContent = JSON.stringify(
        {
          listingId: l.listingId.toString(),
          deedTokenId: l.deedTokenId.toString(),
          seller: l.seller,
          priceFuel: formatFuelWei(l.priceFuel),
          priceWei: l.priceFuel.toString(),
          listedAt: l.listedAt.toString(),
          active: l.active,
        },
        null,
        2
      );
    } catch (err) {
      debugLog("get-deed-listing-error", String(err));
      playerLog(log, t("error.charterGetFailed", { reason: translateContractError(err) }));
    }
  };
}

if (el("btnBuyDeed")) {
  el("btnBuyDeed").onclick = () => executeTx("buyDeed", el("btnBuyDeed"), async (ctx) => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = getContract("deedMarket");
      const fuelAddr = getContract("fuel");
      const listingId = parseStrictPositiveInt(el("deedListingId")?.value, "特許狀掛單編號");
      if (!deedMarketAddr || !fuelAddr) throw new Error("請先填入 PlanetDeedMarket 與 FuelToken 合約地址");
      if (!activeAccount) {
        const accs = await rpc("eth_accounts");
        activeAccount = accs[0];
      }

      const raw = await ethCall(
        deedMarketAddr,
        encodeFunctionData({ abi: DEED_MARKET_ABI, functionName: "getListing", args: [listingId] })
      );
      const l = decodeFunctionResult({ abi: DEED_MARKET_ABI, functionName: "getListing", data: raw });
      if (!l.active) throw new Error(`掛單 #${listingId} 非有效狀態`);
      if (String(l.seller || "").toLowerCase() === (activeAccount || "").toLowerCase()) {
        throw new Error("不可購買自己的星球開發特許狀掛單。");
      }

      playerLog(log, t("copilot.deedBuying", { price: formatFuelWei(l.priceFuel), listingId: listingId.toString() }));
      await ensureFuelAllowance(fuelAddr, activeAccount, deedMarketAddr, l.priceFuel, ctx);
      const buyData = encodeFunctionData({
        abi: DEED_MARKET_ABI,
        functionName: "buyDeed",
        args: [listingId],
      });
      const txHash = await ctx.sendTx(deedMarketAddr, buyData, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      debugLog("buy-deed", { listingId: listingId.toString(), deedTokenId: l.deedTokenId.toString(), txHash, status: receipt.status });
      playerLog(log, [formatPlaintextExposureNotice("H"), t("copilot.charterBought", { tokenId: l.deedTokenId.toString() })]);
      queryLensDeedValuation().catch(() => {});
    } catch (err) {
      debugLog("buy-deed-error", String(err));
      playerLog(log, t("error.charterBuyFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnCancelDeed")) {
  el("btnCancelDeed").onclick = () => executeTx("cancelDeed", el("btnCancelDeed"), async (ctx) => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = getContract("deedMarket");
      const listingId = parseStrictPositiveInt(el("deedListingId")?.value, "特許狀掛單編號");
      if (!deedMarketAddr) throw new Error("請先填入 PlanetDeedMarket 合約地址");
      const data = encodeFunctionData({
        abi: DEED_MARKET_ABI,
        functionName: "cancelListing",
        args: [listingId],
      });
      const txHash = await ctx.sendTx(deedMarketAddr, data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("cancel-deed", { listingId: listingId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.charterCanceled", { listingId: listingId.toString() }));
    } catch (err) {
      debugLog("cancel-deed-error", String(err));
      playerLog(log, t("error.charterCancelFailed", { reason: translateContractError(err) }));
    }
  });
}

// --- 7. PaymentEscrow (S-09h: createEscrow / releaseEscrow / refundEscrow / getEscrow) ---
if (el("btnCreateEscrow")) {
  el("btnCreateEscrow").onclick = () => executeTx("createEscrow", el("btnCreateEscrow"), async (ctx) => {
    const log = el("escrowLog");
    try {
      const escrowAddr = getContract("escrow");
      const fuelAddr = getContract("fuel");
      const payee = el("escrowPayee")?.value?.trim() || "";
      const targetPlanetId = parseStrictPositiveInt(el("escrowTargetPlanet")?.value, "目標星球編號");
      const rawEscrowAmt = el("escrowAmountFuel") ? el("escrowAmountFuel").value : (el("escrowAmountWei")?.value ?? "");
      const amountFuel = parseStrictPositiveFuel(rawEscrowAmt, "結算金額");
      const deadlineOffsetSec = parseStrictPositiveInt(el("escrowDeadlineSec")?.value, "逾期秒數");
      if (!escrowAddr || !fuelAddr || !payee) throw new Error("請填入 PaymentEscrow、FuelToken 與收款方地址");
      if (!activeAccount) {
        const accs = await rpc("eth_accounts");
        activeAccount = accs[0];
      }

      const latest = await getLatestBlock();
      const deadline = latest.timestamp + deadlineOffsetSec;

      playerLog(log, t("copilot.escrowCreating", { price: formatFuelWei(amountFuel), planetId: targetPlanetId.toString() }));
      await ensureFuelAllowance(fuelAddr, activeAccount, escrowAddr, amountFuel, ctx);
      const data = encodeFunctionData({
        abi: PAYMENT_ESCROW_ABI,
        functionName: "createEscrow",
        args: [payee, targetPlanetId, amountFuel, deadline],
      });
      const txHash = await ctx.sendTx(escrowAddr, data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      debugLog("create-escrow", { targetPlanetId: targetPlanetId.toString(), txHash, status: receipt.status, deadline: deadline.toString() });
      playerLog(log, [formatPlaintextExposureNotice("E"), t("copilot.escrowCreated", { planetId: targetPlanetId.toString() })]);
    } catch (err) {
      debugLog("create-escrow-error", String(err));
      playerLog(log, t("error.escrowCreateFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnGetEscrow")) {
  el("btnGetEscrow").onclick = async () => {
    const log = el("escrowLog");
    try {
      const escrowAddr = getContract("escrow");
      const escrowId = BigInt(el("escrowIdInput").value.trim());
      if (!escrowAddr) throw new Error("請先填入 PaymentEscrow 合約地址");
      const raw = await ethCall(
        escrowAddr,
        encodeFunctionData({ abi: PAYMENT_ESCROW_ABI, functionName: "getEscrow", args: [escrowId] })
      );
      const o = decodeFunctionResult({ abi: PAYMENT_ESCROW_ABI, functionName: "getEscrow", data: raw });
      log.textContent = JSON.stringify(
        {
          escrowId: o.escrowId.toString(),
          payer: o.payer,
          payee: o.payee,
          targetPlanetId: o.targetPlanetId.toString(),
          amountFuel: formatFuelWei(o.amountFuel),
          deadline: o.deadline.toString(),
          status: formatEscrowStatus(Number(o.status)),
        },
        null,
        2
      );
    } catch (err) {
      debugLog("get-escrow-error", String(err));
      playerLog(log, t("error.escrowGetFailed", { reason: translateContractError(err) }));
    }
  };
}

if (el("btnReleaseEscrow")) {
  el("btnReleaseEscrow").onclick = () => executeTx("releaseEscrow", el("btnReleaseEscrow"), async (ctx) => {
    const log = el("escrowLog");
    try {
      const escrowAddr = getContract("escrow");
      const escrowId = parseStrictPositiveInt(el("escrowIdInput")?.value, "託管編號");
      const payeeFleetId = parseStrictPositiveInt(el("escrowPayeeFleetId")?.value, "收款艦隊編號");
      if (!escrowAddr) throw new Error("請先填入 PaymentEscrow 合約地址");
      const data = encodeFunctionData({
        abi: PAYMENT_ESCROW_ABI,
        functionName: "releaseEscrow",
        args: [escrowId, payeeFleetId],
      });
      const txHash = await ctx.sendTx(escrowAddr, data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("release-escrow", { escrowId: escrowId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.escrowReleased", { escrowId: escrowId.toString() }));
    } catch (err) {
      debugLog("release-escrow-error", String(err));
      playerLog(log, t("error.escrowReleaseFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnRefundEscrow")) {
  el("btnRefundEscrow").onclick = () => executeTx("refundEscrow", el("btnRefundEscrow"), async (ctx) => {
    const log = el("escrowLog");
    try {
      const escrowAddr = getContract("escrow");
      const escrowId = parseStrictPositiveInt(el("escrowIdInput")?.value, "託管編號");
      if (!escrowAddr) throw new Error("請先填入 PaymentEscrow 合約地址");
      const data = encodeFunctionData({
        abi: PAYMENT_ESCROW_ABI,
        functionName: "refundEscrow",
        args: [escrowId],
      });
      const txHash = await ctx.sendTx(escrowAddr, data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("refund-escrow", { escrowId: escrowId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.escrowRefunded", { escrowId: escrowId.toString() }));
    } catch (err) {
      debugLog("refund-escrow-error", String(err));
      playerLog(log, t("error.escrowRefundFailed", { reason: translateContractError(err) }));
    }
  });
}


// --- U-01..U-07 Live Bridge & Sprite Stacking Wiring ---
const u02Shell = new BridgeShellController();
const u07Registry = new VisualAssetRegistry();
const u07Canvas = el("u07SpriteCanvas");
const u07Ctx = u07Canvas && u07Canvas.getContext ? u07Canvas.getContext("2d") : null;
const u07Renderer = new LowAngleSpriteStackRenderer({
  registry: u07Registry,
  ctx: u07Ctx,
  width: 640,
  height: 140,
  rafHost: {
    requestAnimationFrame: (cb) => window.requestAnimationFrame(cb),
    cancelAnimationFrame: (h) => window.cancelAnimationFrame(h),
    isDocumentHidden: () => Boolean(document.hidden),
  },
});
u07Renderer.setEntities([
  { id: "main-planet", assetId: "planet:main", x: 120, y: 72, angleRad: 0 },
  { id: "pioneer-1", assetId: "ship:pioneer", x: 260, y: 72, angleRad: 0.35 },
  { id: "port-1", assetId: "planet:public_port", x: 420, y: 72, angleRad: 0 },
  { id: "shipyard-3", assetId: "facility:shipyard_lv3", x: 540, y: 72, angleRad: -0.2 },
]);
u07Renderer.start();

function refreshU07RafBadge() {
  const badge = el("u07RafStatus");
  if (!badge) return;
  const reason = u07Renderer.getPauseReason();
  badge.textContent = reason
    ? `rAF 已暫停（${reason === "terminal_mode" ? "純終端模式" : "背景分頁"}）`
    : "rAF 運行中（戰術模式）";
}

document.addEventListener("visibilitychange", () => {
  u07Renderer.onVisibilityChange();
  refreshU07RafBadge();
});

if (el("btnModeTactical")) {
  el("btnModeTactical").onclick = () => {
    u02Shell.setCenterMode("tactical");
    u07Renderer.setBridgeMode("tactical");
    refreshU07RafBadge();
  };
}
if (el("btnModeTerminal")) {
  el("btnModeTerminal").onclick = () => {
    u02Shell.setCenterMode("terminal");
    u07Renderer.setBridgeMode("terminal");
    refreshU07RafBadge();
  };
}
if (el("btnRunTPing")) {
  el("btnRunTPing").onclick = async () => {
    const out = el("u07BenchLog");
    const rpcUrl = getRpcUrl() || "https://sepolia.base.org";
    const res = await runTPingBenchmark(async () => {
      await fetch(rpcUrl, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_blockNumber", params: [] }),
      }).catch(() => {});
    }, 3, 1500);
    if (out) {
      out.textContent = `T_ping 完成：median=${res.medianMs}ms, p95=${res.p95Ms}ms, max=${res.maxMs}ms (${res.withinSla ? "達標" : "超標"})`;
    }
  };
}
if (el("btnExportCliDaemon")) {
  el("btnExportCliDaemon").onclick = async () => {
    const out = el("u07BenchLog");
    const pass = el("saltPassphrase")?.value?.trim();
    if (!pass || pass.length < 4) {
      if (out) out.textContent = "請先於備份密碼欄位輸入至少 4 字元密碼（禁止使用預設密碼）。";
      return;
    }
    if (!activeAccount || !/^0x[0-9a-fA-F]{40}$/.test(activeAccount)) {
      if (out) out.textContent = "未連線有效錢包帳號，禁止匯出 CLI 快照（需綁定目前連線帳號）。";
      return;
    }
    const normActiveAcc = activeAccount.toLowerCase();
    const activeCid = Number(requireActiveChainId());
    const rawSecrets = {
      ...collectAetherSecretsFromStorage(window.localStorage),
      ...collectInMemoryFleetSecrets(),
    };
    const secrets = {};
    for (const [k, rec] of Object.entries(rawSecrets)) {
      if (!rec || typeof rec !== "object") continue;
      const recAcc =
        (typeof rec.account === "string" && /^0x[0-9a-fA-F]{40}$/.test(rec.account) ? rec.account.toLowerCase() : "") ||
        extractAccountFromFleetSecretKey(k);
      const recCid = Number(rec.chainId || 0) || extractChainIdFromFleetSecretKey(k);
      // U-23b Invariant #5: Strictly filter BOTH account === activeAccount AND chainId === activeChainId (no cross-chain mix)
      if (!recAcc || recAcc !== normActiveAcc) continue;
      if (!recCid || recCid !== activeCid) continue;
      secrets[k] = { ...rec, account: normActiveAcc, chainId: activeCid };
    }
    if (Object.keys(secrets).length === 0) {
      if (out) out.textContent = "警告：目前本機尚無任何艦隊座標／鹽值紀錄（CLI 快照為空），已中止匯出。請先完成鑄造、航行或匯入加密備份。";
      return;
    }
    const snapB64 = await exportEncryptedCoordSnapshotB64(secrets, pass, activeAccount);
    const payload = buildCliDaemonExport({
      chainId: requireActiveChainId(),
      rpcUrls: [getRpcUrl() || "https://sepolia.base.org"],
      account: activeAccount,
      playerAddress: activeAccount,
      watchedFleetIds: [BigInt(el("fleetId")?.value?.trim() || "1")],
      encryptedCoordSnapshotB64: snapB64,
    });
    if (out) out.textContent = JSON.stringify(payload, null, 2);
  };
}

// U-13c1: Global debug hook window.__AETHER_U__ removed from production bundle.

// ==================== U-08a: Tab Switcher, Deployments Auto-Load, EIP-712 Salt Recovery ====================
document.querySelectorAll(".u08-tab-btn").forEach((btn) => {
  btn.addEventListener("click", () => switchBridgeTab(btn.dataset.tab));
});

if (el("btnConnectTop")) {
  el("btnConnectTop").onclick = () => el("btnConnect")?.click();
}

if (el("networkSelect")) {
  el("networkSelect").onchange = async () => {
    if (!deploymentsManifest) return;
    const targetId = Number(el("networkSelect").value);
    const candidate = selectNetworkDeployment(deploymentsManifest, targetId);
    try {
      applyDeploymentsValidation(candidate, targetId);
      // U-20a: Force live on-chain bytecode verification on every network switch
      if (candidate?.rpc) {
        verifiedRpcChains.delete(`${candidate.chainId}:${candidate.rpc}`);
        await ensureRpcMatchesDeployment(candidate);
      }
      activeDeployment = candidate;
      resetAccountSession(activeAccount);
      renderDeploymentsTable();
      updateChainMismatchBanner(activeChainId);
      reconcilePendingTxLocksOnLoad().catch(() => {});
    } catch (err) {
      activeDeployment = null;
      deploymentsConfigValid = false;
      deploymentsConfigErrors = [String(err?.message || err)];
      const errMsg = `【網路切換驗證失敗】${deploymentsConfigErrors.join("；")}`;
      if (el("deploymentsAddressTable")) el("deploymentsAddressTable").textContent = errMsg;
      if (el("chainMismatchBanner")) {
        el("chainMismatchBanner").style.display = "flex";
        if (el("chainMismatchText")) el("chainMismatchText").textContent = errMsg;
      }
      document.querySelectorAll("button").forEach((b) => {
        if (b.id && !["btnConnect", "btnConnectTop", "btnSwitchTargetChain", "btnSwitchChain", "btnClearWal", "btnForceUnlockTx", "btnManualReconcileUnlock"].includes(b.id) && b.id.startsWith("btn")) {
          b.disabled = true;
        }
      });
      playerLog("connLog", translateContractError(err));
    }
    refreshAllActionGuards();
  };
}

if (el("btnJumpSaltBackup")) {
  el("btnJumpSaltBackup").onclick = () => {
    switchBridgeTab("tab-system");
    el("cardSaltVault")?.scrollIntoView({ behavior: "smooth" });
  };
}

if (el("btnTutGoExplore")) {
  const prevGoExplore = el("btnTutGoExplore").onclick;
  el("btnTutGoExplore").onclick = async () => {
    try {
      const fsmAddr = getContract("fsm");
      const fidVal = el("exploreFleetId")?.value?.trim() || el("fleetId")?.value?.trim();
      if (fsmAddr && fidVal && /^\d+$/.test(fidVal)) {
        const fRaw = await ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [BigInt(fidVal)] }));
        const fInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fRaw });
        if (BigInt(fInfo?.dockedPlanetId ?? 0n) !== 1n && !confirmDockedExploreIfNeeded(fInfo)) return;
      }
    } catch {}
    switchBridgeTab("tab-radar");
    if (typeof prevGoExplore === "function") await prevGoExplore();
  };
}

if (el("btnRecoverEip712Salt")) {
  el("btnRecoverEip712Salt").onclick = async () => {
    const out = el("saltVaultLog");
    try {
      const fleetId = BigInt(el("recoverFleetId")?.value?.trim() || el("fleetId")?.value?.trim() || "1");
      if (el("recoverFleetId")) el("recoverFleetId").value = fleetId.toString();
      if (el("fleetId")) el("fleetId").value = fleetId.toString();
      const nonce = BigInt(el("recoverNonce")?.value?.trim() || "0");
      const chainId = requireActiveChainId();
      const recoverSignerAccount = String(activeAccount || "").toLowerCase();
      eip712SaltSession.clearSession();
      const { masterSignature, walKey, boundaryNoticeZh } = await eip712SaltSession.ensureMasterSignature(
        createWalletEip712Signer(),
        chainId,
        getContract("fsm"),
        activeAccount
      );
      if (!activeAccount || activeAccount.toLowerCase() !== recoverSignerAccount) {
        throw new Error("簽章期間帳號已切換，已中止加密座標恢復。");
      }
      if (activeAccount && walKey) {
        coordWal.setSessionKey(activeAccount, walKey, chainId);
        let restoredWal = [];
        try {
          restoredWal = await coordWal.reloadFromIdb();
        } catch (walErr) {
          const walErrMsg = String(walErr?.message || walErr);
          if (out) out.textContent = `【快取安全拒絕】${walErrMsg}`;
          playerLog("connLog", `【快取安全拒絕】${walErrMsg}`);
          restoredWal = coordWal.getAll();
        }
        const latestForFleet = [...restoredWal].reverse().find((e) => String(e.fleetId) === String(fleetId));
        if (latestForFleet) {
          saveLocalFleetSecret(chainId, getContract("fsm"), fleetId.toString(), {
            x: latestForFleet.toX,
            y: latestForFleet.toY,
            z: latestForFleet.toZ,
            salt: BigInt(latestForFleet.salt).toString(),
          });
          hydrateLocalFleetFields();
        }
        renderWalLog();
      }
      const ZERO_HASH = "0x0000000000000000000000000000000000000000000000000000000000000000";
      let isSpawnPoseidonZero = nonce === 0n;
      try {
        const fsmAddr = getContract("fsm");
        const hasherAddr = getContract("hasher");
        if (fsmAddr && hasherAddr) {
          const [infoRaw, spawnHashRaw] = await Promise.all([
            ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fleetId] })),
            ethCall(hasherAddr, encodeFunctionData({ abi: HASHER_ABI, functionName: "hashCoord", args: [0, 0, 0, ZERO_HASH] })),
          ]);
          const fInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: infoRaw });
          const spawnHash = decodeFunctionResult({ abi: HASHER_ABI, functionName: "hashCoord", data: spawnHashRaw });
          if (String(fInfo?.coordHash || "").toLowerCase() === String(spawnHash || "").toLowerCase()) {
            isSpawnPoseidonZero = true;
          }
        }
      } catch {}
      if (isSpawnPoseidonZero) {
        saveLocalFleetSecret(chainId, getContract("fsm"), fleetId.toString(), {
          x: "0",
          y: "0",
          z: "0",
          salt: "0",
        });
        if (el("ox")) el("ox").value = "0";
        if (el("oy")) el("oy").value = "0";
        if (el("oz")) el("oz").value = "0";
        if (el("osalt")) el("osalt").value = "0";
        if (el("esalt")) el("esalt").value = "0";
        if (out) {
          out.textContent = `寂靜港出生座標與鹽值還原成功（艦隊 #${fleetId}，(0, 0, 0)，salt=0，對應 Poseidon2(0,0,0,0)）\n${t("error.eip712PhishingWarning")}\n${boundaryNoticeZh}`;
        }
      } else {
        const saltHex = deriveDeterministicSaltFromSignature(masterSignature, fleetId, nonce);
        const saltDec = BigInt(saltHex).toString();
        if (el("osalt")) el("osalt").value = saltDec;
        if (el("esalt")) el("esalt").value = saltDec;
        if (out) {
          out.textContent = `EIP-712 鹽值還原成功（艦隊 #${fleetId}，序號 ${nonce}，已靜默填入表單，不顯示明文金鑰）\n${t("error.eip712PhishingWarning")}\n${boundaryNoticeZh}`;
        }
      }
    } catch (err) {
      if (out) out.textContent = "EIP-712 鹽值還原失敗: " + translateContractError(err);
    }
  };
}

initDeploymentsConfig().catch((err) => {
  if (el("deploymentsAddressTable")) {
    el("deploymentsAddressTable").textContent = "deployments.json 載入失敗: " + String(err);
  }
});

// ==================== U-08b: Economy Main Loop + Interactive Radar Quick-Flight ====================
const DOCKING_U08_ABI = PLANET_DOCKING_ABI;
const MAIN_POOL_U08_ABI = MAIN_PLANET_POOL_ABI;
const LEDGER_U08_ABI = CARGO_LEDGER_ABI;
const RECIPE_U08_ABI = RECIPE_ENGINE_ABI;

let radarSelectedTarget = { x: 36, y: 52, z: 48 };

function drawInteractiveRadar() {
  const canvas = el("radarCanvas");
  if (!canvas || !canvas.getContext) return;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const w = canvas.width;
  const h = canvas.height;
  ctx.fillStyle = "#020617";
  ctx.fillRect(0, 0, w, h);

  // Grid / Sectors layer
  if (el("layerSectors")?.checked !== false) {
    ctx.strokeStyle = "#1e293b";
    ctx.lineWidth = 1;
    for (let x = 0; x <= w; x += 68) {
      ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, h); ctx.stroke();
    }
    for (let y = 0; y <= h; y += 55) {
      ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(w, y); ctx.stroke();
    }
  }
  // Planets layer
  if (el("layerPlanets")?.checked !== false) {
    ctx.fillStyle = "#38bdf8";
    ctx.beginPath(); ctx.arc(w * 0.25, h * 0.5, 7, 0, Math.PI * 2); ctx.fill();
    ctx.fillStyle = "#bae6fd";
    ctx.font = "11px monospace";
    ctx.fillText("寂靜港 #1", w * 0.25 + 10, h * 0.5 + 4);
  }
  // Self ship layer
  const curX = Number(el("ox")?.value || DEFAULT_TUTORIAL_COORDS.x);
  const curY = Number(el("oy")?.value || DEFAULT_TUTORIAL_COORDS.y);
  const sx = Math.max(12, Math.min(w - 12, (w / 2) + curX * 2));
  const sy = Math.max(12, Math.min(h - 12, (h / 2) - curY * 1.5));
  if (el("layerSelf")?.checked !== false) {
    ctx.fillStyle = "#10b981";
    ctx.beginPath(); ctx.arc(sx, sy, 5, 0, Math.PI * 2); ctx.fill();
  }
  // Target crosshair
  const tx = Math.max(12, Math.min(w - 12, (w / 2) + radarSelectedTarget.x * 2));
  const ty = Math.max(12, Math.min(h - 12, (h / 2) - radarSelectedTarget.y * 1.5));
  ctx.strokeStyle = "#f59e0b";
  ctx.lineWidth = 1.5;
  ctx.beginPath(); ctx.moveTo(sx, sy); ctx.lineTo(tx, ty); ctx.stroke();
  ctx.beginPath(); ctx.arc(tx, ty, 6, 0, Math.PI * 2); ctx.stroke();
}

function updateQuickFlightBar() {
  const from = {
    x: Number(el("ox")?.value || DEFAULT_TUTORIAL_COORDS.x),
    y: Number(el("oy")?.value || DEFAULT_TUTORIAL_COORDS.y),
    z: Number(el("oz")?.value || DEFAULT_TUTORIAL_COORDS.z),
  };
  const est = estimateQuickFlight({
    from,
    to: radarSelectedTarget,
    availableFuelWei: 100n * 10n ** 18n,
    isSrsReady: srsReady,
  });
  if (el("qfTargetDisplay")) {
    el("qfTargetDisplay").textContent = `目標：(${radarSelectedTarget.x}, ${radarSelectedTarget.y}, ${radarSelectedTarget.z})`;
  }
  if (el("qfEstimateDisplay")) {
    el("qfEstimateDisplay").textContent =
      `航距 ${est.distance} 單位｜預估 ${est.etaSeconds}s｜油耗 ${est.fuelDisplay}｜三軸 (X:${est.xAxisBurn}, Y:${est.yAxisBurn}, Z:${est.zAxisBurn})`;
  }
  if (el("nx")) el("nx").value = String(radarSelectedTarget.x);
  if (el("ny")) el("ny").value = String(radarSelectedTarget.y);
  if (el("nz")) el("nz").value = String(radarSelectedTarget.z);
  const reasonEl = el("qfDisabledReason");
  if (reasonEl) reasonEl.textContent = est.disabledReasonZh;
  drawInteractiveRadar();
}

if (el("radarCanvas")) {
  el("radarCanvas").addEventListener("click", (ev) => {
    const rect = el("radarCanvas").getBoundingClientRect();
    const px = ((ev.clientX - rect.left) / rect.width) * el("radarCanvas").width;
    const py = ((ev.clientY - rect.top) / rect.height) * el("radarCanvas").height;
    radarSelectedTarget.x = Math.round((px - el("radarCanvas").width / 2) / 2);
    radarSelectedTarget.y = Math.round((el("radarCanvas").height / 2 - py) / 1.5);
    updateQuickFlightBar();
  });
}

if (el("radarZSlider")) {
  el("radarZSlider").addEventListener("input", () => {
    radarSelectedTarget.z = Number(el("radarZSlider").value);
    if (el("radarZValue")) el("radarZValue").textContent = String(radarSelectedTarget.z);
    updateQuickFlightBar();
  });
}

["layerSelf", "layerPlanets", "layerSignals", "layerSectors", "layerDebris"].forEach((id) => {
  if (el(id)) el(id).addEventListener("change", drawInteractiveRadar);
});

if (el("btnSyncEconomy")) {
  el("btnSyncEconomy").onclick = async () => {
    const log = el("economyLog");
    try {
      const boundRaw = await ethCall(
        getContract("ledger"),
        encodeFunctionData({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", args: [activeAccount, 0] })
      );
      const boundFuel = decodeFunctionResult({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", data: boundRaw });
      const tradRaw = await ethCall(
        getContract("fuel"),
        encodeFunctionData({ abi: FUEL_ABI, functionName: "balanceOf", args: [activeAccount] })
      );
      const tradFuel = decodeFunctionResult({ abi: FUEL_ABI, functionName: "balanceOf", data: tradRaw });
      updateBridgeHud({ boundFuelWei: boundFuel, tradableFuelWei: tradFuel });
      if (el("splitFuelSummary")) {
        el("splitFuelSummary").textContent =
          `配給餘額：${formatFuel(boundFuel)}｜可交易餘額：${formatFuel(tradFuel)}（優先扣配給燃料）`;
      }
      let cumClaimed = boundFuel;
      try {
        const cRaw = await ethCall(
          getContract("mainPool"),
          encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "cumulativeClaimed", args: [activeAccount] })
        );
        cumClaimed = decodeFunctionResult({ abi: MAIN_POOL_U08_ABI, functionName: "cumulativeClaimed", data: cRaw });
      } catch {}
      const view = buildNewbieOrbitView({
        accountAgeSeconds: 86400,
        cumulativeClaimedFuelWei: cumClaimed,
        yieldRateBps: 10_000,
      });
      const pct = Math.min(100, Math.round(Number((cumClaimed * 100n) / (800n * 10n ** 18n))));
      if (el("newbieOrbitBar")) el("newbieOrbitBar").style.width = `${pct}%`;
      if (el("newbieOrbitText")) {
        el("newbieOrbitText").textContent = `新手軌道：已領 ${formatFuel(cumClaimed)} / 800 FUEL（${pct}%）`;
      }
      if (el("newbieOrbitWarn")) {
        const warns = Array.isArray(view.warningsZh) ? view.warningsZh : [];
        el("newbieOrbitWarn").style.display = warns.length ? "block" : "none";
        el("newbieOrbitWarn").textContent = warns.join("；");
      }
      renderTutorialNarrative(newbieOrbitRemainingSeconds);
      await syncUnloadAndRefineHints().catch(() => {});
      playerLog(log, [
        t("copilot.economySynced", { totalFuel: formatFuel(boundFuel + tradFuel) }),
        formatRollingWindowNotice(formatNextRollingWindowTime()),
      ]);
    } catch (err) {
      debugLog("economy-sync-error", String(err));
      playerLog(log, t("error.economySyncFailed", { reason: translateContractError(err) }));
    }
  };
}

if (el("btnDockMainPlanet")) {
  el("btnDockMainPlanet").onclick = () => executeTx("dockMainPlanet", el("btnDockMainPlanet"), async (ctx) => {
    const log = el("economyLog");
    try {
      const fleetId = parseStrictPositiveInt(el("econFleetId")?.value, "艦隊編號");
      const fsmAddr = getContract("fsm");
      const dockingAddr = getContract("docking");
      const mainPoolAddr = getContract("mainPool");
      const ledgerAddr = getContract("ledger");
      const fuelAddr = getContract("fuel");

      // U-20b: Pre-flight live query for position, newbie orbit eligibility, docking fee, and bound/tradable FUEL
      const [fRaw, spawnRaw, newbieRaw, feeRaw, boundRaw, tradRaw] = await Promise.all([
        ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fleetId] })),
        ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "spawnCoordHash" })),
        mainPoolAddr
          ? ethCall(mainPoolAddr, encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "isInNewbieOrbit", args: [activeAccount] })).catch(() => null)
          : Promise.resolve(null),
        ethCall(dockingAddr, encodeFunctionData({ abi: DOCKING_U08_ABI, functionName: "rollingBaseFeePerHour" })).catch(() => null),
        ledgerAddr
          ? ethCall(ledgerAddr, encodeFunctionData({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", args: [activeAccount, 0] })).catch(() => null)
          : Promise.resolve(null),
        fuelAddr
          ? ethCall(fuelAddr, encodeFunctionData({ abi: FUEL_ABI, functionName: "balanceOf", args: [activeAccount] })).catch(() => null)
          : Promise.resolve(null),
      ]);
      const fInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fRaw });
      const spawnHash = decodeFunctionResult({ abi: FSM_ABI, functionName: "spawnCoordHash", data: spawnRaw });
      if (String(fInfo?.owner || "").toLowerCase() !== String(activeAccount || "").toLowerCase()) {
        throw new Error(`艦隊 #${fleetId} 不屬於目前連線帳戶。`);
      }
      // U-21b Gate #6: Duplicate-dock guard
      if (BigInt(fInfo?.dockedPlanetId ?? 0n) === 1n) {
        throw new Error(`艦隊 #${fleetId} 目前已停泊於寂靜港，無需重複停泊。`);
      }
      if (String(fInfo?.coordHash || "").toLowerCase() !== String(spawnHash || "").toLowerCase()) {
        throw new Error("艦隊目前不在寂靜港座標 (0, 0, 0)！請先點擊「一鍵返航寂靜港 (0, 0, 0)」完成返航後再停泊。");
      }
      // U-21b Gate #6: Redock cooldown warning
      try {
        const cdRaw = await ethCall(dockingAddr, encodeFunctionData({ abi: DOCKING_U08_ABI, functionName: "mainBerthRedockAvailableAt", args: [activeAccount] }));
        const cdUntil = BigInt(decodeFunctionResult({ abi: DOCKING_U08_ABI, functionName: "mainBerthRedockAvailableAt", data: cdRaw }) ?? 0n);
        const nowSec = BigInt(Math.floor(Date.now() / 1000));
        if (cdUntil > nowSec) {
          const waitMin = Number((cdUntil - nowSec + 59n) / 60n);
          throw new Error(`寂靜港重停泊冷卻中，尚需等待約 ${waitMin} 分鐘後才可再次停泊。`);
        }
      } catch (cdErr) {
        if (String(cdErr?.message || "").includes("重停泊冷卻中")) throw cdErr;
      }
      const inNewbieOrbit = newbieRaw
        ? Boolean(decodeFunctionResult({ abi: MAIN_POOL_U08_ABI, functionName: "isInNewbieOrbit", data: newbieRaw }))
        : false;
      // Query actual PlanetInfra docking fee per hour for planet 1 (pure prepaid)
      let planetFeePerHour = feeRaw
        ? BigInt(decodeFunctionResult({ abi: DOCKING_U08_ABI, functionName: "rollingBaseFeePerHour", data: feeRaw }) ?? 0n)
        : parseFuel("1");
      try {
        const infraAddr = getContract("infra");
        if (infraAddr) {
          const pFeeRaw = await ethCall(infraAddr, encodeFunctionData({ abi: INFRA_ABI, functionName: "planetDockingFeePerHour", args: [1n] }));
          const pFee = BigInt(decodeFunctionResult({ abi: INFRA_ABI, functionName: "planetDockingFeePerHour", data: pFeeRaw }) ?? 0n);
          if (pFee > 0n) planetFeePerHour = pFee;
        }
      } catch {}
      const boundFuelWei = boundRaw
        ? BigInt(decodeFunctionResult({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", data: boundRaw }) ?? 0n)
        : 0n;
      const tradableFuelWei = tradRaw
        ? BigInt(decodeFunctionResult({ abi: FUEL_ABI, functionName: "balanceOf", data: tradRaw }) ?? 0n)
        : 0n;
      const estimatedCostWei = inNewbieOrbit ? 0n : planetFeePerHour * 24n;
      const previewLines = [
        `艦隊 #${fleetId} 停泊寂靜港預繳費用預覽（24 小時）`,
        `• 新手軌道資格：${inNewbieOrbit ? "符合（虛擬泊位免付費、不佔實體泊位）" : "已畢業（純預繳實體泊位，零欠費）"}`,
        `• 預繳託管金額：${formatFuel(estimatedCostWei)}（費率 ${formatFuel(planetFeePerHour)} / 小時）`,
        `• 目前餘額：配給燃料 ${formatFuel(boundFuelWei)}｜可交易燃料 ${formatFuel(tradableFuelWei)}`,
      ];
      if (!inNewbieOrbit) {
        previewLines.push("• 純預繳說明：提前點擊「主動離港」將按未用比例退還託管 FUEL；預繳到期後不累積欠費，但可由第三方驅離泊位。");
      }
      const previewText = previewLines.join("\n");
      if (el("dockCostPreview")) el("dockCostPreview").textContent = previewLines.join(" ｜ ");
      if (typeof window.confirm === "function") {
        const confirmed = window.confirm(`${previewText}\n\n確定要送出停泊寂靜港交易嗎？`);
        if (!confirmed) {
          playerLog(log, "已取消停泊寂靜港交易。");
          return;
        }
      }

      const data = encodeFunctionData({
        abi: DOCKING_U08_ABI,
        functionName: "dockAtPlanet",
        args: [fleetId, 1n, 24n, parseFuel("10")],
      });
      const txHash = await ctx.sendTx(dockingAddr, data, "auto");
      const receipt = await waitForReceipt(txHash);
      debugLog("dock-silent-harbor", { fleetId: fleetId.toString(), txHash, status: receipt.status });
      updateBridgeHud({ fleetId: `#${fleetId}`, dockStatus: "停泊寂靜港" });
      syncBridgeHudFromChain().catch(() => {});
      playerLog(log, [
        formatPlaintextExposureNotice("A"),
        t("copilot.dockedSilentHarbor", { fleetId: fleetId.toString() }),
        formatRollingWindowNotice(formatNextRollingWindowTime()),
      ]);
    } catch (err) {
      debugLog("dock-error", String(err));
      playerLog(log, t("error.dockFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnUndockFleet")) {
  el("btnUndockFleet").onclick = () => executeTx("undockFleet", el("btnUndockFleet"), async (ctx) => {
    const log = el("economyLog");
    try {
      const fleetId = parseStrictPositiveInt(el("econFleetId")?.value, "艦隊編號");
      const dockingAddr = getContract("docking");
      const data = encodeFunctionData({ abi: DOCKING_U08_ABI, functionName: "undock", args: [fleetId] });
      playerLog(log, `正在送出艦隊 #${fleetId} 主動離港交易（將結算實停時長並退還未用預繳 FUEL）...`);
      const txHash = await ctx.sendTx(dockingAddr, data, "auto");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") throw new Error("主動離港交易未通過，請確認艦隊是否已停泊且未被鎖定。");
      updateBridgeHud({ fleetId: `#${fleetId}`, dockStatus: "已離港（深空）" });
      syncBridgeHudFromChain().catch(() => {});
      playerLog(log, `艦隊 #${fleetId} 已成功主動離港，未消耗之預繳泊位費已退回。`);
    } catch (err) {
      debugLog("undock-error", String(err));
      playerLog(log, `主動離港失敗：${translateContractError(err)}`);
    }
  });
}

if (el("btnDetachGraduatedBerth")) {
  el("btnDetachGraduatedBerth").onclick = () => executeTx("detachGraduatedBerth", el("btnDetachGraduatedBerth"), async (ctx) => {
    const log = el("economyLog");
    try {
      const fleetId = parseStrictPositiveInt(el("econFleetId")?.value, "艦隊編號");
      const dockingAddr = getContract("docking");
      const data = encodeFunctionData({ abi: DOCKING_U08_ABI, functionName: "detachGraduatedVirtualBerth", args: [fleetId] });
      playerLog(log, `正在切離艦隊 #${fleetId} 已畢業之新手虛擬泊位...`);
      const txHash = await ctx.sendTx(dockingAddr, data, "auto");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") throw new Error("切離虛擬泊位交易未通過，請確認艦隊是否處於已畢業虛擬泊位。");
      updateBridgeHud({ fleetId: `#${fleetId}`, dockStatus: "已切離虛擬泊位" });
      syncBridgeHudFromChain().catch(() => {});
      playerLog(log, `艦隊 #${fleetId} 已切離虛擬泊位，現可重新停泊付費泊位或啟航深空。`);
    } catch (err) {
      debugLog("detach-virtual-berth-error", String(err));
      playerLog(log, `切離虛擬泊位失敗：${translateContractError(err)}`);
    }
  });
}

if (el("btnStartMainPool")) {
  el("btnStartMainPool").onclick = () => executeTx("startMainPool", el("btnStartMainPool"), async (ctx) => {
    const log = el("economyLog");
    try {
      const fleetId = parseStrictPositiveInt(el("econFleetId")?.value, "艦隊編號");
      try {
        const fRaw = await ethCall(getContract("fsm"), encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fleetId] }));
        const fInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fRaw });
        if (Number(fInfo.state) === 1) {
          playerLog(log, "提示：艦隊目前處於靜默狀態，啟動寂靜港公池開採將自動解除靜默。");
        }
      } catch {}
      const data = encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "startMining", args: [fleetId] });
      const txHash = await ctx.sendTx(getContract("mainPool"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      debugLog("start-main-pool", { fleetId: fleetId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.mainPoolStarted", { fleetId: fleetId.toString() }));
    } catch (err) {
      debugLog("start-main-pool-error", String(err));
      playerLog(log, t("error.startMainPoolFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnClaimMainPool")) {
  el("btnClaimMainPool").onclick = () => executeTx("claimMainPool", el("btnClaimMainPool"), async (ctx) => {
    const log = el("economyLog");
    try {
      const mpAddr = getContract("mainPool");
      try {
        const fidStr = el("econFleetId")?.value?.trim() || el("fleetId")?.value?.trim() || "";
        if (fidStr && /^\d+$/.test(fidStr)) {
          const fRaw = await ethCall(getContract("fsm"), encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [BigInt(fidStr)] }));
          const fInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fRaw });
          if (Number(fInfo.state) === 1) {
            throw new Error("艦隊目前處於靜默狀態，無法直接領取寂靜港公池產出，請先解除靜默或停泊寂靜港。");
          }
        }
      } catch (preErr) {
        if (String(preErr?.message || "").includes("靜默狀態")) throw preErr;
      }
      const data = encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "claimTriSplitReward" });
      const txHash = await ctx.sendTx(mpAddr, data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      let detailLine = "";
      for (const l of receipt.logs || []) {
        if (l.address?.toLowerCase() === mpAddr.toLowerCase()) {
          try {
            const dec = decodeEventLog({ abi: MAIN_POOL_U08_ABI, data: l.data, topics: l.topics });
            if (dec.eventName === "MainPoolTriSplitClaimed" || dec.eventName === "TriSplitRewardClaimed") {
              const a = dec.args;
              const fuelAmt = formatFuel(a.fuelBound ?? a.fuelAmount ?? 0n);
              const siAmt = String(a.siliconBound ?? a.siliconAmount ?? 0n);
              const crAmt = String(a.crystalBound ?? a.crystalAmount ?? 0n);
              const isTruncated = Boolean(a.truncated);
              const trunc = isTruncated ? "（貨艙已滿，部分礦物已截斷，請先卸貨或精煉）" : "";
              detailLine = `實領入帳：${fuelAmt}、矽鐵 ${siAmt}、振晶 ${crAmt}${trunc}`;
              if (isTruncated && el("economyStatus")) {
                el("economyStatus").textContent = "提醒：貨艙空間不足，本次寂靜港公池部分礦物已截斷，請先卸貨或精煉後再領取。";
              }
            } else if (dec.eventName === "MainPoolRewardClaimed" && !detailLine) {
              const a = dec.args;
              detailLine = `實領入帳：${formatFuel(a.reward ?? 0n)}`;
            }
          } catch {}
        }
      }
      debugLog("claim-main-pool", { txHash, status: receipt.status, detailLine });
      syncBridgeHudFromChain().catch(() => {});
      syncUnloadAndRefineHints().catch(() => {});
      playerLog(log, detailLine ? [t("copilot.mainPoolClaimed"), detailLine] : t("copilot.mainPoolClaimed"));
    } catch (err) {
      debugLog("claim-main-pool-error", String(err));
      playerLog(log, t("error.claimMainPoolFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnStopMainPool")) {
  el("btnStopMainPool").onclick = () => executeTx("stopMainPool", el("btnStopMainPool"), async (ctx) => {
    const log = el("economyLog");
    try {
      if (typeof window !== "undefined" && typeof window.confirm === "function" && !window.__AETHER_SKIP_CONFIRM__) {
        const ok = window.confirm("停止寂靜港公池開採將直接放棄尚未領取的待領產出，建議先按「領取產出」。確定仍要停止開採嗎？");
        if (!ok) return;
      }
      const data = encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "stopMining" });
      const txHash = await ctx.sendTx(getContract("mainPool"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      debugLog("stop-main-pool", { txHash, status: receipt.status });
      playerLog(log, t("copilot.mainPoolStopped"));
    } catch (err) {
      debugLog("stop-main-pool-error", String(err));
      playerLog(log, t("error.stopMainPoolFailed", { reason: translateContractError(err) }));
    }
  });
}

async function getUnloadableCargo(fleetId, resourceId) {
  const ledgerAddr = getContract("ledger");
  if (!ledgerAddr || !fleetId) return 0n;
  const raw = await ethCall(
    ledgerAddr,
    encodeFunctionData({ abi: LEDGER_U08_ABI, functionName: "getFleetCargo", args: [fleetId, resourceId] })
  );
  return decodeFunctionResult({ abi: LEDGER_U08_ABI, functionName: "getFleetCargo", data: raw });
}

async function getMaxCraftableBatches(recipeId) {
  if (!activeAccount) return 1n;
  const ledgerAddr = getContract("ledger");
  if (!ledgerAddr) return 1n;
  const readBound = async (assetId) => {
    const raw = await ethCall(
      ledgerAddr,
      encodeFunctionData({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", args: [activeAccount, assetId] })
    );
    return decodeFunctionResult({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", data: raw });
  };
  const [boundFuel, boundSi, boundCr, boundEs] = await Promise.all([
    readBound(0),
    readBound(1),
    readBound(2),
    readBound(3),
  ]);
  if (recipeId === 1 || recipeId === 2 || recipeId === 3) {
    return boundCr > 0n ? boundCr : 1n;
  }
  if (recipeId === 4) {
    return boundEs > 0n ? boundEs : 1n;
  }
  if (recipeId === 5) {
    const bySi = boundSi / 3n;
    const byCr = boundCr;
    const byFuel = boundFuel / (2n * 10n ** 18n);
    const m = [bySi, byCr, byFuel].reduce((a, b) => (a < b ? a : b));
    return m > 0n ? m : 1n;
  }
  return 1n;
}

async function readBoundBal(ledgerAddr, userAddr, assetId) {
  const raw = await ethCall(
    ledgerAddr,
    encodeFunctionData({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", args: [userAddr, assetId] })
  );
  return decodeFunctionResult({ abi: LEDGER_U08_ABI, functionName: "getBoundBalance", data: raw });
}

async function syncUnloadAndRefineHints() {
  if (!activeAccount) return;
  try {
    const fleetId = BigInt(el("econFleetId")?.value?.trim() || "1");
    const resId = Number(el("unloadResourceId")?.value || "1");
    const avail = await getUnloadableCargo(fleetId, resId);
    if (el("unloadAvailableHint")) {
      el("unloadAvailableHint").textContent = `目前貨艙可卸貨「${formatResourceName(resId)}」：${avail.toString()} 單位`;
    }
    if (el("unloadAmount") && avail > 0n) {
      el("unloadAmount").value = avail.toString();
    }
    const ledgerAddr = activeDeployment?.contracts?.ledger || "";
    if (ledgerAddr) {
      const [bFuel, bSil, bCry, bHex] = await Promise.all([
        readBoundBal(ledgerAddr, activeAccount, 0),
        readBoundBal(ledgerAddr, activeAccount, 1),
        readBoundBal(ledgerAddr, activeAccount, 2),
        readBoundBal(ledgerAddr, activeAccount, 4),
      ]);
      const willUseBound = bFuel > 0n || bSil > 0n || bCry > 0n || bHex > 0n;
      const warnText = t("notice.boundMixWarning");
      for (const id of ["refineBoundNotice", "buildShipBoundNotice"]) {
        const node = el(id);
        if (!node) continue;
        node.textContent = warnText;
        node.style.display = willUseBound ? "block" : "none";
      }
    }
  } catch {}
}

if (el("unloadResourceId")) {
  el("unloadResourceId").addEventListener("change", () => {
    syncUnloadAndRefineHints().catch(() => {});
  });
}

if (el("btnMaxUnload")) {
  el("btnMaxUnload").onclick = async () => {
    try {
      const fleetId = BigInt(el("econFleetId")?.value?.trim() || "1");
      const resId = Number(el("unloadResourceId")?.value || "1");
      const avail = await getUnloadableCargo(fleetId, resId);
      if (el("unloadAmount")) el("unloadAmount").value = (avail > 0n ? avail : 1n).toString();
      if (el("unloadAvailableHint")) {
        el("unloadAvailableHint").textContent = `目前貨艙可卸貨「${formatResourceName(resId)}」：${avail.toString()} 單位`;
      }
    } catch {}
  };
}

if (el("btnMaxRefine")) {
  el("btnMaxRefine").onclick = async () => {
    try {
      const recipeId = Number(el("recRecipeSelect")?.value || "1");
      const maxB = await getMaxCraftableBatches(recipeId);
      if (el("recBatchCount")) el("recBatchCount").value = maxB.toString();
    } catch {}
  };
}

if (el("btnOneClickUnload")) {
  el("btnOneClickUnload").onclick = () => executeTx("unloadCargo", el("btnOneClickUnload"), async (ctx) => {
    const log = el("economyLog");
    try {
      const fleetId = parseStrictPositiveInt(el("econFleetId")?.value, "艦隊編號");
      const resourceId = Number(parseStrictPositiveInt(el("unloadResourceId")?.value, "物資種類"));
      const amount = parseStrictPositiveInt(el("unloadAmount")?.value, "卸貨數量");
      const data = encodeFunctionData({
        abi: LEDGER_U08_ABI,
        functionName: "unloadCargo",
        args: [fleetId, 1n, resourceId, amount],
      });
      const txHash = await ctx.sendTx(getContract("ledger"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") throw new Error("一鍵卸貨交易未通過，請確認停泊狀態與貨艙餘額。");
      debugLog("unload-cargo", { fleetId: fleetId.toString(), resourceId, amount: amount.toString(), txHash, status: receipt.status });
      syncBridgeHudFromChain().catch(() => {});
      playerLog(log, t("copilot.cargoUnloaded", { resourceName: formatResourceName(resourceId), amount: amount.toString() }));
    } catch (err) {
      debugLog("unload-cargo-error", String(err));
      playerLog(log, t("error.unloadFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnExecuteRefine")) {
  el("btnExecuteRefine").onclick = () => executeTx("refine", el("btnExecuteRefine"), async (ctx) => {
    const log = el("economyLog");
    try {
      const fleetId = parseStrictPositiveInt(el("econFleetId")?.value, "艦隊編號");
      const recipeId = Number(parseStrictPositiveInt(el("recRecipeSelect")?.value, "精煉配方"));
      const batch = parseStrictPositiveInt(el("recBatchCount")?.value, "精煉批次");
      const data = encodeFunctionData({
        abi: RECIPE_U08_ABI,
        functionName: "craft",
        args: [recipeId, fleetId, batch, false],
      });
      const txHash = await ctx.sendTx(getContract("recipeEngine"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") throw new Error("配方精煉交易未通過，請確認停泊狀態與原料餘額。");
      debugLog("craft", { fleetId: fleetId.toString(), recipeId, batch: batch.toString(), txHash, status: receipt.status });
      syncBridgeHudFromChain().catch(() => {});
      playerLog(log, t("copilot.refineSuccess", { recipeId, batch: batch.toString() }));
    } catch (err) {
      debugLog("refine-error", String(err));
      playerLog(log, t("error.refineFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnStartOuterHarvest")) {
  el("btnStartOuterHarvest").onclick = () => executeTx("startOuterHarvest", el("btnStartOuterHarvest"), async (ctx) => {
    const log = el("outerHarvestLog");
    try {
      const fleetId = parseStrictPositiveInt(el("econFleetId")?.value, "艦隊編號");
      const planetId = parseStrictPositiveInt(el("outerHarvestPlanetId")?.value, "外星編號");
      const data = encodeFunctionData({
        abi: DOCKING_U08_ABI,
        functionName: "startDockedHarvest",
        args: [fleetId],
      });
      const txHash = await ctx.sendTx(getContract("docking"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      debugLog("start-outer-harvest", { fleetId: fleetId.toString(), planetId: planetId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.outerHarvestStarted", { fleetId: fleetId.toString(), planetId: planetId.toString() }));
    } catch (err) {
      debugLog("start-outer-harvest-error", String(err));
      playerLog(log, t("error.outerHarvestStartFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnClaimOuterHarvest")) {
  el("btnClaimOuterHarvest").onclick = () => executeTx("claimOuterHarvest", el("btnClaimOuterHarvest"), async (ctx) => {
    const log = el("outerHarvestLog");
    try {
      const fleetId = parseStrictPositiveInt(el("econFleetId")?.value, "艦隊編號");
      const planetId = parseStrictPositiveInt(el("outerHarvestPlanetId")?.value, "外星編號");
      const data = encodeFunctionData({
        abi: DOCKING_U08_ABI,
        functionName: "claimDockedHarvest",
        args: [fleetId],
      });
      const txHash = await ctx.sendTx(getContract("docking"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      debugLog("claim-outer-harvest", { fleetId: fleetId.toString(), planetId: planetId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.outerHarvestClaimed", { planetId: planetId.toString() }));
    } catch (err) {
      debugLog("claim-outer-harvest-error", String(err));
      playerLog(log, t("error.outerHarvestClaimFailed", { reason: translateContractError(err) }));
    }
  });
}

updateQuickFlightBar();

// ==================== U-08c: Industry & Markets Real DOM + Unified Disabled Reason Guards ====================
const INFRA_VIS_U08_ABI = PLANET_INFRA_ABI;
const SHIPYARD_U08_ABI = SHIPYARD_ABI;
const FSM_MOTH_U08_ABI = FLEET_STATE_MACHINE_ABI;
const ORDERBOOK_U08_ABI = ORDERBOOK_MARKET_ABI;
const PLANET_MARKET_U08_ABI = PLANET_MARKET_ABI;

let cachedMothballState = {
  fleetId: "",
  isFleetOwner: true,
  isMothballed: false,
  remainingLockSec: 0,
  isLockedOrInTransit: false,
};
let cachedFleetLocationState = {
  fleetId: "",
  isAtSilentHarbor: false,
  dockedPlanetId: 0n,
  coordHash: "",
  spawnCoordHash: "",
};
let cachedDismantleState = {
  fleetId: "",
  isFleetOwner: true,
  isDocked: true,
  isPioneer: false,
  isBoundFirstPurchase: false,
  isListed: false,
};
let cachedShipMarketBuyState = {
  listingId: "",
  isListingActive: false,
  isSelfListing: false,
  buyerFuelWei: 0n,
  priceFuelWei: 50n * 10n ** 18n,
};

let cachedShipyardState = {
  shipyardTier: 0,
  isDockedAtShipyard: false,
  fleetShipCount: 1,
  materialsSufficient: false,
  missingMaterialDesc: "",
};

export async function syncShipyardGuardFromChain() {
  if (!activeAccount || !deploymentsConfigValid) return;
  try {
    const fsmAddr = getContract("fsm");
    const shipyardAddr = getContract("shipyard");
    const ledgerAddr = getContract("ledger");
    const fuelAddr = getContract("fuel");
    const fidStr = el("shipBuildFleetId")?.value?.trim() || el("fleetId")?.value?.trim() || "1";
    const fid = safeParseNonNegBigInt(fidStr, 1n);
    const hullModelId = Number(el("shipHullModelSelect")?.value || "101");
    if (fid <= 0n) return;

    const [infoRaw, mainPlanetRaw] = await Promise.all([
      ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fid] })),
      ethCall(shipyardAddr, encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "mainPlanetId" })).catch(() => null),
    ]);
    const info = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: infoRaw });
    const mainPlanetId = mainPlanetRaw
      ? BigInt(decodeFunctionResult({ abi: SHIPYARD_U08_ABI, functionName: "mainPlanetId", data: mainPlanetRaw }) ?? 1n)
      : 1n;
    const dockedPlanetId = BigInt(info?.dockedPlanetId ?? 0n);
    const isDocked = dockedPlanetId > 0n;
    const isAtMainPlanet = isDocked && dockedPlanetId === mainPlanetId;

    let effectiveTier = isAtMainPlanet ? 1 : 0;
    if (isDocked && !isAtMainPlanet) {
      try {
        const activeRaw = await ethCall(
          shipyardAddr,
          encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "isProShipyardActive", args: [dockedPlanetId] })
        );
        const isActive = Boolean(decodeFunctionResult({ abi: SHIPYARD_U08_ABI, functionName: "isProShipyardActive", data: activeRaw }));
        if (isActive) effectiveTier = 1;
      } catch {}
    }

    let materialsSufficient = false;
    let missingDesc = "";
    if (isDocked) {
      try {
        const quoteRaw = await ethCall(
          shipyardAddr,
          encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "quoteEffectiveBuildCost", args: [dockedPlanetId, hullModelId] })
        );
        const q = decodeFunctionResult({ abi: SHIPYARD_U08_ABI, functionName: "quoteEffectiveBuildCost", data: quoteRaw });
        const fuelNeeded = BigInt(q[0] ?? 0n);
        const silNeeded = BigInt(q[1] ?? 0n);
        const hexNeeded = BigInt(q[2] ?? 0n);
        const cryNeeded = BigInt(q[3] ?? 0n);

        const [fuelTradRaw, bFuel, bSil, bCry, bHex] = await Promise.all([
          ethCall(fuelAddr, encodeFunctionData({ abi: FUEL_ABI, functionName: "balanceOf", args: [activeAccount] })).catch(() => null),
          readBoundBal(ledgerAddr, activeAccount, 0).catch(() => 0n),
          readBoundBal(ledgerAddr, activeAccount, 1).catch(() => 0n),
          readBoundBal(ledgerAddr, activeAccount, 2).catch(() => 0n),
          readBoundBal(ledgerAddr, activeAccount, 4).catch(() => 0n),
        ]);
        const fuelTrad = fuelTradRaw ? BigInt(decodeFunctionResult({ abi: FUEL_ABI, functionName: "balanceOf", data: fuelTradRaw }) ?? 0n) : 0n;
        const totalFuel = fuelTrad + BigInt(bFuel ?? 0n);
        let totalSil = BigInt(bSil ?? 0n);
        let totalCry = BigInt(bCry ?? 0n);
        let totalHex = BigInt(bHex ?? 0n);
        const tokensAddr = activeDeployment?.contracts?.tokens;
        if (tokensAddr) {
          const ERC1155_BAL_ABI = [{ type: "function", name: "balanceOf", stateMutability: "view", inputs: [{ name: "account", type: "address" }, { name: "id", type: "uint256" }], outputs: [{ name: "", type: "uint256" }] }];
          const [tSilRaw, tCryRaw, tHexRaw] = await Promise.all([
            ethCall(tokensAddr, encodeFunctionData({ abi: ERC1155_BAL_ABI, functionName: "balanceOf", args: [activeAccount, 1n] })).catch(() => null),
            ethCall(tokensAddr, encodeFunctionData({ abi: ERC1155_BAL_ABI, functionName: "balanceOf", args: [activeAccount, 2n] })).catch(() => null),
            ethCall(tokensAddr, encodeFunctionData({ abi: ERC1155_BAL_ABI, functionName: "balanceOf", args: [activeAccount, 4n] })).catch(() => null),
          ]);
          if (tSilRaw) totalSil += BigInt(decodeFunctionResult({ abi: ERC1155_BAL_ABI, functionName: "balanceOf", data: tSilRaw }) ?? 0n);
          if (tCryRaw) totalCry += BigInt(decodeFunctionResult({ abi: ERC1155_BAL_ABI, functionName: "balanceOf", data: tCryRaw }) ?? 0n);
          if (tHexRaw) totalHex += BigInt(decodeFunctionResult({ abi: ERC1155_BAL_ABI, functionName: "balanceOf", data: tHexRaw }) ?? 0n);
        }
        const missing = [];
        if (totalFuel < fuelNeeded) missing.push("FUEL");
        if (totalSil < silNeeded) missing.push("矽鐵");
        if (totalHex < hexNeeded) missing.push("海克斯鋼");
        if (totalCry < cryNeeded) missing.push("振晶");
        materialsSufficient = missing.length === 0;
        missingDesc = missing.join("／");
      } catch {
        materialsSufficient = false;
      }
    }

    cachedShipyardState = {
      shipyardTier: effectiveTier,
      isDockedAtShipyard: isDocked && effectiveTier > 0,
      fleetShipCount: 1,
      materialsSufficient,
      missingMaterialDesc: missingDesc,
    };
    refreshAllActionGuards();
  } catch (err) {
    debugLog("sync-shipyard-guard-warn", String(err));
  }
}

let mothballCountdownTimer = null;
function scheduleMothballCountdownTick() {
  if (mothballCountdownTimer) {
    clearInterval(mothballCountdownTimer);
    mothballCountdownTimer = null;
  }
  if (!cachedMothballState.isMothballed || cachedMothballState.remainingLockSec <= 0) return;
  mothballCountdownTimer = setInterval(() => {
    if (!cachedMothballState.isMothballed) {
      clearInterval(mothballCountdownTimer);
      mothballCountdownTimer = null;
      return;
    }
    cachedMothballState.remainingLockSec = Math.max(0, cachedMothballState.remainingLockSec - 1);
    refreshAllActionGuards(cachedMothballState);
    if (cachedMothballState.remainingLockSec === 0) {
      clearInterval(mothballCountdownTimer);
      mothballCountdownTimer = null;
      syncMothballGuardFromChain().catch(() => {});
    }
  }, 1000);
}

export async function syncMothballGuardFromChain() {
  if (!activeAccount || !deploymentsConfigValid) return;
  const fidStr = el("mothballFleetId")?.value?.trim() || el("fleetId")?.value?.trim() || "";
  if (!fidStr || !/^\d+$/.test(fidStr) || BigInt(fidStr) <= 0n) return;
  try {
    const fsmAddr = getContract("fsm");
    const fid = BigInt(fidStr);
    const [infoRaw, fullInfoRaw, spawnRaw, mothAtRaw, minLockRaw, latestBlk] = await Promise.all([
      ethCall(fsmAddr, encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "getFleetInfo", args: [fid] })),
      ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fid] })).catch(() => null),
      ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "spawnCoordHash" })).catch(() => null),
      ethCall(fsmAddr, encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "mothballedAt", args: [fid] })),
      ethCall(fsmAddr, encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "mothballMinLockDuration" })),
      rpc("eth_getBlockByNumber", ["latest", false]).catch(() => null),
    ]);
    const info = decodeFunctionResult({ abi: FSM_MOTH_U08_ABI, functionName: "getFleetInfo", data: infoRaw });
    const fullInfo = fullInfoRaw ? decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fullInfoRaw }) : null;
    const spawnHash = spawnRaw ? String(decodeFunctionResult({ abi: FSM_ABI, functionName: "spawnCoordHash", data: spawnRaw }) || "") : "";
    const mothAt = Number(decodeFunctionResult({ abi: FSM_MOTH_U08_ABI, functionName: "mothballedAt", data: mothAtRaw }) || 0n);
    const minLock = Number(decodeFunctionResult({ abi: FSM_MOTH_U08_ABI, functionName: "mothballMinLockDuration", data: minLockRaw }) || 86400n);
    const nowSec = latestBlk?.timestamp ? parseInt(latestBlk.timestamp, 16) : Math.floor(Date.now() / 1000);
    const isMothballed = mothAt > 0;
    const remainingLockSec = isMothballed ? Math.max(0, mothAt + minLock - nowSec) : 0;
    const isFleetOwner = String(info.owner || "").toLowerCase() === activeAccount.toLowerCase();
    const stateNum = Number(info.state ?? 0);
    const dockedPlanetId = BigInt(fullInfo?.dockedPlanetId ?? 0n);
    const coordHash = String(fullInfo?.coordHash || "");
    const isAtSilentHarbor = Boolean(
      dockedPlanetId === 1n ||
      (coordHash && spawnHash && coordHash.toLowerCase() === spawnHash.toLowerCase())
    );
    cachedFleetLocationState = {
      fleetId: fidStr,
      isAtSilentHarbor,
      dockedPlanetId,
      coordHash,
      spawnCoordHash: spawnHash,
    };
    cachedMothballState = {
      fleetId: fidStr,
      isFleetOwner,
      isMothballed,
      remainingLockSec,
      isLockedOrInTransit: stateNum === 2 || stateNum === 3 || stateNum === 4,
    };
    cachedDismantleState = {
      ...cachedDismantleState,
      fleetId: fidStr,
      isFleetOwner,
      isDocked: dockedPlanetId > 0n,
    };
    refreshAllActionGuards(cachedMothballState);
    scheduleMothballCountdownTick();
    syncTransitStateFromChain().catch(() => {});
    syncDismantleGuardFromChain().catch(() => {});
    syncShipMarketBuyGuardFromChain().catch(() => {});
    checkPendingExploreStatus().catch(() => {});
  } catch (err) {
    debugLog("sync-mothball-guard-warn", String(err));
  }
}

export async function syncDismantleGuardFromChain() {
  if (!activeAccount || !deploymentsConfigValid) return;
  const fidStr = el("dismantleFleetId")?.value?.trim() || el("fleetId")?.value?.trim() || "";
  if (!fidStr || !/^\d+$/.test(fidStr) || BigInt(fidStr) <= 0n) return;
  try {
    const fsmAddr = getContract("fsm");
    const fid = BigInt(fidStr);
    const infoRaw = await ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fid] }));
    const info = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: infoRaw });
    const isFleetOwner = String(info?.owner || "").toLowerCase() === activeAccount.toLowerCase();
    const isDocked = BigInt(info?.dockedPlanetId ?? 0n) > 0n;
    let isPioneer = false;
    try {
      const rosterAddr = getContract("roster");
      const shipIdxStr = (el("dismantleShipIndex") || el("dismantleUnitId"))?.value?.trim() || "0";
      if (rosterAddr && /^\d+$/.test(shipIdxStr)) {
        const hullsRaw = await ethCall(
          rosterAddr,
          encodeFunctionData({ abi: FLEET_ROSTER_ABI, functionName: "getFleetHullModels", args: [fid] })
        );
        const hulls = decodeFunctionResult({ abi: FLEET_ROSTER_ABI, functionName: "getFleetHullModels", data: hullsRaw });
        const idx = Number(shipIdxStr);
        if (Array.isArray(hulls) && idx >= 0 && idx < hulls.length) {
          isPioneer = Number(hulls[idx]) === 0;
        }
      }
    } catch {}
    cachedDismantleState = {
      fleetId: fidStr,
      isFleetOwner,
      isDocked,
      isPioneer,
      isBoundFirstPurchase: false,
      isListed: false,
    };
    refreshAllActionGuards();
  } catch (err) {
    debugLog("sync-dismantle-guard-warn", String(err));
  }
}

export async function syncShipMarketBuyGuardFromChain() {
  if (!activeAccount || !deploymentsConfigValid) return;
  const lidStr = el("shipMarketListingId")?.value?.trim() || "";
  if (!lidStr || !/^\d+$/.test(lidStr) || BigInt(lidStr) <= 0n) return;
  try {
    const shipyardAddr = getContract("shipyard");
    const fuelAddr = getContract("fuel");
    const lid = BigInt(lidStr);
    const [lRaw, balRaw] = await Promise.all([
      ethCall(shipyardAddr, encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "shipListings", args: [lid] })),
      ethCall(fuelAddr, encodeFunctionData({ abi: FUEL_ABI, functionName: "balanceOf", args: [activeAccount] })),
    ]);
    const listing = decodeNamedResult(SHIPYARD_U08_ABI, "shipListings", lRaw);
    const buyerFuelWei = BigInt(decodeFunctionResult({ abi: FUEL_ABI, functionName: "balanceOf", data: balRaw }) ?? 0n);
    const isListingActive = Boolean(listing?.active);
    const isSelfListing = String(listing?.seller || "").toLowerCase() === activeAccount.toLowerCase();
    const priceFuelWei = BigInt(listing?.priceFuel ?? 0n);
    cachedShipMarketBuyState = {
      listingId: lidStr,
      isListingActive,
      isSelfListing,
      buyerFuelWei,
      priceFuelWei,
    };
    refreshAllActionGuards();
  } catch (err) {
    debugLog("sync-ship-buy-guard-warn", String(err));
  }
}

function applyGuardToDom(btnId, reasonId, res) {
  const btn = el(btnId);
  const reasonEl = el(reasonId);
  if (btn) {
    btn.disabled = res.disabled;
    btn.title = res.reasonZh;
  }
  if (reasonEl) {
    reasonEl.textContent = res.disabled ? res.reasonZh : "";
  }
}

const DISCONNECTED_ALLOWED_BTNS = new Set([
  "btnConnect", "btnConnectTop", "btnSwitchTargetChain", "btnRetrySrs", "btnForceUnlockTx", "btnClearWal", "btnRefreshTutorial",
  "btnExportSaltBackup", "btnImportSaltBackup", "btnCalcMove",
]);

async function syncShipListGuardFromChain() {
  if (!activeAccount || !deploymentsConfigValid) return;
  const fidStr = el("shipListFleetId")?.value?.trim() || el("fleetId")?.value?.trim() || "";
  const unitStr = el("shipListUnitId")?.value?.trim() || "0";
  if (!fidStr || !/^\d+$/.test(fidStr)) return;
  try {
    const fsmAddr = getContract("fsm");
    const shipyardAddr = getContract("shipyard");
    const fid = BigInt(fidStr);
    const fRaw = await ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [fid] }));
    const fInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: fRaw });
    const isFleetOwner = String(fInfo?.owner || "").toLowerCase() === activeAccount.toLowerCase();
    const isScrapped = Number(fInfo?.state ?? 0) === 4;
    let isPioneer = false;
    let isBoundFirstPurchase = false;
    let isListed = false;
    if (shipyardAddr && /^\d+$/.test(unitStr)) {
      try {
        const sRaw = await ethCall(shipyardAddr, encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "getShipUnit", args: [fid, BigInt(unitStr)] }));
        const ship = decodeFunctionResult({ abi: SHIPYARD_U08_ABI, functionName: "getShipUnit", data: sRaw });
        isPioneer = Boolean(ship?.isPioneer);
        isBoundFirstPurchase = Boolean(ship?.isBoundFirstPurchase);
        isListed = Boolean(ship?.listed);
      } catch {}
    }
    cachedShipListState = { fleetId: fidStr, isFleetOwner, isPioneer, isBoundFirstPurchase, isScrapped, isListed };
    refreshAllActionGuards();
  } catch {}
}

async function syncOrderbookGuardFromChain() {
  if (!activeAccount || !deploymentsConfigValid) return;
  try {
    const planetId = safeParseNonNegBigInt(el("marketPlanetId")?.value, 1n);
    const orderId = safeParseNonNegBigInt(el("orderFillId")?.value, 0n);
    const fillAmount = safeParseNonNegBigInt(el("orderFillAmount")?.value, 0n);
    const infraAddr = getContract("infra");
    const fuelAddr = getContract("fuel");
    const marketAddr = getContract("market");
    const [pubRaw, fuelRaw, orderRaw] = await Promise.all([
      infraAddr ? ethCall(infraAddr, encodeFunctionData({ abi: INFRA_ABI, functionName: "isPlanetCoordsPublic", args: [planetId] })).catch(() => null) : Promise.resolve(null),
      fuelAddr ? ethCall(fuelAddr, encodeFunctionData({ abi: FUEL_ABI, functionName: "balanceOf", args: [activeAccount] })).catch(() => null) : Promise.resolve(null),
      marketAddr && orderId > 0n
        ? ethCall(marketAddr, encodeFunctionData({ abi: MARKET_ABI, functionName: "orders", args: [orderId] })).catch(() => null)
        : Promise.resolve(null),
    ]);
    let effectivePublic = planetId === 1n ? true : (pubRaw ? Boolean(decodeFunctionResult({ abi: INFRA_ABI, functionName: "isPlanetCoordsPublic", data: pubRaw })) : false);
    cachedOrderbookGuardState.buyerFuelWei = fuelRaw ? BigInt(decodeFunctionResult({ abi: FUEL_ABI, functionName: "balanceOf", data: fuelRaw }) ?? 0n) : 0n;
    if (orderRaw) {
      const ord = decodeNamedResult(MARKET_ABI, "orders", orderRaw);
      const isActive = Boolean(ord.active);
      const rem = isActive ? BigInt(ord.remainingAmount ?? 0n) : 0n;
      const pricePerUnit = BigInt(ord.pricePerUnitFuel ?? 0n);
      const ordPlanetId = BigInt(ord.planetId ?? planetId);
      if (ordPlanetId === 1n) {
        effectivePublic = true;
      } else if (infraAddr && ordPlanetId !== planetId) {
        try {
          const opRaw = await ethCall(infraAddr, encodeFunctionData({ abi: INFRA_ABI, functionName: "isPlanetCoordsPublic", args: [ordPlanetId] }));
          effectivePublic = Boolean(decodeFunctionResult({ abi: INFRA_ABI, functionName: "isPlanetCoordsPublic", data: opRaw }));
        } catch {}
      }
      cachedOrderbookGuardState.remainingAmount = rem;
      cachedOrderbookGuardState.totalCostWei = fillAmount > 0n ? fillAmount * pricePerUnit : 0n;
    } else {
      cachedOrderbookGuardState.remainingAmount = 0n;
      cachedOrderbookGuardState.totalCostWei = 0n;
    }
    cachedOrderbookGuardState.isPlanetPublic = effectivePublic;
    refreshAllActionGuards();
  } catch {}
}

for (const id of ["shipListFleetId", "shipListUnitId", "shipListPriceFuel"]) {
  el(id)?.addEventListener("input", () => { syncShipListGuardFromChain().catch(() => {}); });
}
for (const id of ["marketPlanetId", "orderFillId", "orderAmount", "orderFillAmount"]) {
  el(id)?.addEventListener("input", () => { syncOrderbookGuardFromChain().catch(() => {}); });
}

export function refreshAllActionGuards(overrides = {}) {
  const isConnected = Boolean(activeAccount);
  if (!isConnected) {
    document.querySelectorAll("button").forEach((b) => {
      if (b.id && b.id.startsWith("btn") && !DISCONNECTED_ALLOWED_BTNS.has(b.id)) {
        b.disabled = true;
      }
    });
  } else if (deploymentsConfigValid) {
    for (const id of [
      "btnExplore", "btnDockMainPlanet", "btnUndockFleet", "btnDetachGraduatedBerth", "btnStartMainPool", "btnClaimMainPool", "btnStopMainPool",
      "btnSyncEconomy", "btnUnloadCargo", "btnRefineRecipe", "btnSyncFleet",
    ]) {
      if (el(id) && !hasInFlightAction(id)) el(id).disabled = false;
    }
  }
  const coordsValid = checkMoveCoordInputsBounds();
  for (const id of ["btnProve", "btnInitiateMove"]) {
    const btn = el(id);
    if (btn) {
      const blockedByBounds = id === "btnInitiateMove" && !coordsValid;
      btn.disabled = !isConnected || !deploymentsConfigValid || !srsReady || hasInFlightAction(id === "btnInitiateMove" ? "initiateMove" : "prove") || blockedByBounds;
      if (!srsReady) btn.title = "航行證明參數載入完成後即可產生證明";
      else if (blockedByBounds) btn.title = "目標座標超出世界邊界（-10000 ～ 10000）";
      else btn.title = "";
    }
  }
  renderTransitStatusUi();
  const exploreAtSilentHarbor = isConnected && cachedFleetLocationState.isAtSilentHarbor;
  if (el("btnExplore")) {
    if (exploreAtSilentHarbor) {
      el("btnExplore").disabled = true;
      el("btnExplore").title = "請先離港移動至深空座標再執行探索";
      if (el("reasonExplore")) el("reasonExplore").textContent = "請先離港移動至深空座標再執行探索";
    } else if (isConnected && deploymentsConfigValid && !hasInFlightAction("explore")) {
      el("btnExplore").disabled = false;
      el("btnExplore").title = "";
      if (el("reasonExplore")) el("reasonExplore").textContent = "";
    }
  }
  applyGuardToDom("btnTogglePlanetPublic", "reasonTogglePlanetPublic", guardCoordVisibilityToggle({
    isConnected,
    isPlanetOwner: overrides.isPlanetOwner ?? isConnected,
    hasActivePlanetListing: overrides.hasActivePlanetListing ?? false,
    targetPublic: (el("indTargetPublic")?.value ?? "true") === "true",
  }));
  applyGuardToDom("btnBuildOrUpgradeShipyard", "reasonBuildShipyard", guardShipyardBuildOrUpgrade({
    isConnected,
    isPlanetOwner: overrides.isPlanetOwner ?? false,
    currentTier: overrides.currentShipyardTier ?? 0,
    targetTier: Number(el("shipyardTargetTier")?.value || "1"),
    siliconAvail: overrides.siliconAvail ?? 0n,
    siliconRequired: overrides.siliconRequired ?? 100n,
    fuelAvailWei: overrides.fuelAvailWei ?? 0n,
    fuelRequiredWei: overrides.fuelRequiredWei ?? 100n * 10n ** 18n,
  }));
  applyGuardToDom("btnShipyardBuildShip", "reasonBuildShip", guardShipyardBuildShip({
    isConnected,
    shipyardTier: overrides.currentShipyardTier ?? cachedShipyardState.shipyardTier,
    isDockedAtShipyard: overrides.isDockedAtShipyard ?? cachedShipyardState.isDockedAtShipyard,
    fleetShipCount: overrides.fleetShipCount ?? cachedShipyardState.fleetShipCount,
    materialsSufficient: overrides.materialsSufficient ?? cachedShipyardState.materialsSufficient,
    missingMaterialDesc: overrides.missingMaterialDesc ?? cachedShipyardState.missingMaterialDesc,
  }));
  applyGuardToDom("btnDismantleShip", "reasonDismantleShip", guardDismantleShip({
    isConnected,
    isFleetOwner: overrides.isFleetOwner ?? cachedDismantleState.isFleetOwner,
    isDocked: overrides.isDocked ?? cachedDismantleState.isDocked,
    isPioneer: overrides.isPioneer ?? cachedDismantleState.isPioneer,
    isBoundFirstPurchase: overrides.isBoundFirstPurchase ?? cachedDismantleState.isBoundFirstPurchase,
    isListed: overrides.isListed ?? cachedDismantleState.isListed,
  }));
  applyGuardToDom("btnMothballFleet", "reasonMothballFleet", guardMothballFleet({
    isConnected,
    isFleetOwner: overrides.isFleetOwner ?? cachedMothballState.isFleetOwner ?? isConnected,
    isMothballed: overrides.isMothballed ?? cachedMothballState.isMothballed ?? false,
    isLockedOrInTransit: overrides.isLockedOrInTransit ?? cachedMothballState.isLockedOrInTransit ?? false,
  }));
  applyGuardToDom("btnUnmothballFleet", "reasonUnmothballFleet", guardUnmothballFleet({
    isConnected,
    isFleetOwner: overrides.isFleetOwner ?? cachedMothballState.isFleetOwner ?? isConnected,
    isMothballed: overrides.isMothballed ?? cachedMothballState.isMothballed ?? false,
    remainingLockSec: overrides.remainingLockSec ?? cachedMothballState.remainingLockSec ?? 0,
  }));
  applyGuardToDom("btnPlaceOrder", "reasonPlaceOrder", guardOrderbookPlace({
    isConnected,
    isPlanetPublic: overrides.isPlanetPublic ?? cachedOrderbookGuardState.isPlanetPublic,
    infraLevel: overrides.infraLevel ?? cachedOrderbookGuardState.infraLevel,
    amount: safeParseNonNegBigInt(el("orderAmount")?.value, 0n),
    resourceAvail: overrides.resourceAvail ?? cachedOrderbookGuardState.resourceAvail,
  }));
  applyGuardToDom("btnFillOrder", "reasonFillOrder", guardOrderbookFill({
    isConnected,
    isPlanetPublic: overrides.isPlanetPublic ?? cachedOrderbookGuardState.isPlanetPublic,
    fillAmount: safeParseNonNegBigInt(el("orderFillAmount")?.value, 0n),
    remainingAmount: overrides.remainingAmount ?? cachedOrderbookGuardState.remainingAmount,
    buyerFuelWei: overrides.buyerFuelWei ?? cachedOrderbookGuardState.buyerFuelWei,
    totalCostWei: overrides.totalCostWei ?? cachedOrderbookGuardState.totalCostWei,
  }));
  let shipPriceWei = 0n;
  try { shipPriceWei = parseFuel(el("shipListPriceFuel")?.value || "0"); } catch {}
  applyGuardToDom("btnListShip", "reasonListShip", guardShipMarketList({
    isConnected,
    isFleetOwner: overrides.isFleetOwner ?? cachedShipListState.isFleetOwner,
    isPioneer: overrides.isPioneer ?? cachedShipListState.isPioneer,
    isBoundFirstPurchase: overrides.isBoundFirstPurchase ?? cachedShipListState.isBoundFirstPurchase,
    isScrapped: overrides.isScrapped ?? cachedShipListState.isScrapped,
    isAlreadyListed: overrides.isListed ?? cachedShipListState.isListed,
    priceFuelWei: shipPriceWei,
  }));
  applyGuardToDom("btnBuyShip", "reasonBuyShip", guardShipMarketBuy({
    isConnected,
    isListingActive: overrides.isShipListingActive ?? cachedShipMarketBuyState.isListingActive,
    isSelfListing: overrides.isSelfListing ?? cachedShipMarketBuyState.isSelfListing,
    buyerFuelWei: overrides.buyerFuelWei ?? cachedShipMarketBuyState.buyerFuelWei,
    priceFuelWei: overrides.priceFuelWei ?? cachedShipMarketBuyState.priceFuelWei,
  }));
  let pmPriceWei = 0n;
  try { pmPriceWei = parseFuel(el("pmPriceFuel")?.value || "0"); } catch {}
  applyGuardToDom("btnListPlanet", "reasonListPlanet", guardPlanetMarketList({
    isConnected,
    planetId: safeParseNonNegBigInt(el("pmPlanetId")?.value, 0n),
    isPlanetOwner: overrides.isPlanetOwner ?? false,
    isPlanetCoordsPublic: overrides.isPlanetPublic ?? false,
    priceFuelWei: pmPriceWei,
  }));
  applyGuardToDom("btnBuyPlanet", "reasonBuyPlanet", guardPlanetMarketBuy({
    isConnected,
    isListingValid: overrides.isPlanetListingValid ?? false,
    isPlanetCoordsPublic: overrides.isPlanetPublic ?? false,
    actualShipyardLevel: overrides.currentShipyardTier ?? 0,
    minShipyardLevel: Number(el("pmMinShipyardLevel")?.value || "0"),
    buyerFuelWei: overrides.buyerFuelWei ?? 0n,
    priceFuelWei: pmPriceWei > 0n ? pmPriceWei : 500n * 10n ** 18n,
  }));
}

if (el("btnTogglePlanetPublic")) {
  el("btnTogglePlanetPublic").onclick = () => executeTx("togglePlanetPublic", el("btnTogglePlanetPublic"), async (ctx) => {
    const log = el("industryLog");
    try {
      const planetId = parseStrictPositiveInt(el("indPlanetId")?.value, "星球編號");
      const isPublic = el("indTargetPublic").value === "true";
      const data = encodeFunctionData({ abi: INFRA_VIS_U08_ABI, functionName: "setPlanetCoordsPublic", args: [planetId, isPublic] });
      const txHash = await ctx.sendTx(getContract("infra"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("toggle-planet-public", { planetId: planetId.toString(), isPublic, txHash, status: receipt.status });
      const lines = [];
      if (isPublic) lines.push(formatPlaintextExposureNotice("G"));
      lines.push(formatCopilotNotice("copilot.planetVisibilityChanged", { planetId: planetId.toString(), mode: isPublic ? t("ui.planet.public") : t("ui.planet.hidden") }));
      playerLog(log, lines);
    } catch (err) {
      debugLog("toggle-planet-public-error", String(err));
      playerLog(log, t("error.visibilityToggleFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnBuildOrUpgradeShipyard")) {
  el("btnBuildOrUpgradeShipyard").onclick = () => executeTx("buildOrUpgradeShipyard", el("btnBuildOrUpgradeShipyard"), async (ctx) => {
    const log = el("industryLog");
    try {
      const planetId = parseStrictPositiveInt(el("indPlanetId")?.value, "星球編號");
      const tier = Number(parseStrictPositiveInt(el("shipyardTargetTier")?.value, "船廠等級"));
      const data = encodeFunctionData({ abi: SHIPYARD_ABI, functionName: "buildOrUpgradeProShipyard", args: [planetId, tier] });
      const txHash = await ctx.sendTx(getContract("shipyard"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") throw new Error("專業船廠建造或升級交易未通過，請確認星球所有權與材料餘額。");
      debugLog("shipyard-upgrade", { planetId: planetId.toString(), tier, txHash, status: receipt.status });
      playerLog(log, t("copilot.shipyardUpgraded", { planetId: planetId.toString(), tier }));
    } catch (err) {
      debugLog("shipyard-upgrade-error", String(err));
      playerLog(log, t("error.shipyardBuildFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnShipyardBuildShip")) {
  el("btnShipyardBuildShip").onclick = () => executeTx("shipyardBuildShip", el("btnShipyardBuildShip"), async (ctx) => {
    const log = el("industryLog");
    try {
      const fleetId = parseStrictPositiveInt(el("shipBuildFleetId")?.value || el("fleetId")?.value, "艦隊編號");
      const hullModelId = Number(parseStrictPositiveInt(el("shipHullModelSelect")?.value, "艦體型號"));
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "buildShip", args: [fleetId, hullModelId] });
      const txHash = await ctx.sendTx(getContract("shipyard"), data, "0x124f80");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") throw new Error("船廠造船交易未通過，請確認停泊狀態與建造材料餘額。");
      debugLog("shipyard-build", { fleetId: fleetId.toString(), hullModelId, txHash, status: receipt.status });
      syncBridgeHudFromChain().catch(() => {});
      playerLog(log, t("copilot.shipBuilt", { hullModelId, fleetId: fleetId.toString() }));
    } catch (err) {
      debugLog("shipyard-build-error", String(err));
      playerLog(log, t("error.shipBuildFailed", { reason: translateContractError(err) }));
    }
  });
}

for (const id of ["dismantleFleetId", "dismantleShipIndex", "dismantleUnitId"]) {
  if (el(id)) {
    el(id).addEventListener("change", () => { syncDismantleGuardFromChain().catch(() => {}); });
    el(id).addEventListener("input", () => { syncDismantleGuardFromChain().catch(() => {}); });
  }
}
if (el("shipMarketListingId")) {
  el("shipMarketListingId").addEventListener("change", () => { syncShipMarketBuyGuardFromChain().catch(() => {}); });
  el("shipMarketListingId").addEventListener("input", () => { syncShipMarketBuyGuardFromChain().catch(() => {}); });
}

if (el("btnDismantleShip")) {
  el("btnDismantleShip").onclick = () => executeTx("dismantleShip", el("btnDismantleShip"), async (ctx) => {
    const log = el("industryLog");
    try {
      const fleetId = parseStrictPositiveInt(el("dismantleFleetId")?.value, "艦隊編號");
      const shipIndexInput = el("dismantleShipIndex") || el("dismantleUnitId");
      const shipIndex = parseStrictNonNegativeInt(shipIndexInput?.value, "艦船索引");
      const data = encodeFunctionData({ abi: SHIPYARD_ABI, functionName: "dismantleShip", args: [fleetId, shipIndex] });
      const txHash = await ctx.sendTx(getContract("shipyard"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (receipt.status !== "0x1") throw new Error("拆解船艦交易未通過，請確認艦船索引與停泊狀態。");
      debugLog("dismantle-ship", { fleetId: fleetId.toString(), shipIndex: shipIndex.toString(), txHash, status: receipt.status });
      syncBridgeHudFromChain().catch(() => {});
      playerLog(log, formatCopilotNotice("copilot.dismantleSuccess", { shipNo: shipIndex.toString() }));
    } catch (err) {
      debugLog("dismantle-ship-error", String(err));
      playerLog(log, t("error.dismantleFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnMothballFleet")) {
  el("btnMothballFleet").onclick = () => executeTx("mothballFleet", el("btnMothballFleet"), async (ctx) => {
    const log = el("industryLog");
    try {
      const fleetId = parseStrictPositiveInt(el("mothballFleetId")?.value, "艦隊編號");
      const data = encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "mothballFleet", args: [fleetId] });
      const txHash = await ctx.sendTx(getContract("fsm"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("mothball-fleet", { fleetId: fleetId.toString(), txHash, status: receipt.status });
      await syncMothballGuardFromChain();
      syncMothballGuardFromChain().catch(() => {});
      playerLog(log, formatCopilotNotice("copilot.mothballSuccess", { fleetId: fleetId.toString() }));
    } catch (err) {
      debugLog("mothball-fleet-error", String(err));
      playerLog(log, t("error.mothballFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnUnmothballFleet")) {
  el("btnUnmothballFleet").onclick = () => executeTx("unmothballFleet", el("btnUnmothballFleet"), async (ctx) => {
    const log = el("industryLog");
    try {
      const fleetId = parseStrictPositiveInt(el("mothballFleetId")?.value, "艦隊編號");
      const data = encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "unmothballFleet", args: [fleetId] });
      const txHash = await ctx.sendTx(getContract("fsm"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("unmothball-fleet", { fleetId: fleetId.toString(), txHash, status: receipt.status });
      await syncMothballGuardFromChain();
      syncMothballGuardFromChain().catch(() => {});
      playerLog(log, formatCopilotNotice("copilot.unmothballSuccess", { fleetId: fleetId.toString() }));
    } catch (err) {
      debugLog("unmothball-fleet-error", String(err));
      playerLog(log, t("error.unmothballFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("mothballFleetId")) {
  el("mothballFleetId").addEventListener("change", () => {
    syncMothballGuardFromChain().catch(() => {});
  });
}

// S-19: High-risk confirmation modal for abandonFleet & abandonAndResetAccount
let pendingAbandonAction = null;

function openAbandonModal(mode) {
  const modal = el("abandonConfirmModal");
  const titleEl = el("abandonModalTitle");
  const descEl = el("abandonModalDesc");
  if (!modal) return;
  pendingAbandonAction = mode;
  if (mode === "abandonFleet") {
    const fid = el("abandonFleetId")?.value?.trim() || "1";
    if (titleEl) titleEl.textContent = `確認放棄艦隊 #${fid}？`;
    if (descEl) {
      descEl.textContent =
        `放棄艦隊 #${fid} 將立即銷毀該艦隊並釋放停泊泊位，未卸貨的艙內物資與船體無法復原。確定要繼續嗎？`;
    }
  } else {
    if (titleEl) titleEl.textContent = "確認重置帳號並重領保底？";
    if (descEl) {
      descEl.textContent =
        "此操作需先清空名下所有存活艦隊，將清除舊開拓者號紀錄並補足整備保底 FUEL（最高補齊至 20 FUEL），讓您重新整備開拓者號。確定要執行嗎？";
    }
  }
  modal.classList.add("open");
}

function closeAbandonModal() {
  pendingAbandonAction = null;
  el("abandonConfirmModal")?.classList.remove("open");
}

export async function syncAbandonAvailabilityFromChain() {
  if (!activeAccount || !deploymentsConfigValid) return;
  try {
    const fsmAddr = getContract("fsm");
    const pioneerAddr = getContract("pioneer");
    const fidStr = el("abandonFleetId")?.value?.trim() || el("fleetId")?.value?.trim() || "";
    let canAbandonFleet = false;
    if (fidStr && /^\d+$/.test(fidStr) && BigInt(fidStr) > 0n) {
      const fRaw = await ethCall(fsmAddr, encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "getFleetInfo", args: [BigInt(fidStr)] }));
      const fInfo = decodeFunctionResult({ abi: FSM_MOTH_U08_ABI, functionName: "getFleetInfo", data: fRaw });
      canAbandonFleet =
        String(fInfo.owner || "").toLowerCase() === activeAccount.toLowerCase() &&
        Number(fInfo.state) !== 4 &&
        Number(fInfo.state) !== 2;
    }
    if (el("btnOpenAbandonModal")) el("btnOpenAbandonModal").disabled = !canAbandonFleet;

    const pfRaw = await ethCall(pioneerAddr, encodeFunctionData({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", args: [activeAccount] }));
    const pfId = BigInt(decodeFunctionResult({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", data: pfRaw }) || 0n);
    let canResetAccount = false;
    if (pfId > 0n) {
      const pfInfoRaw = await ethCall(fsmAddr, encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "getFleetInfo", args: [pfId] }));
      const pfInfo = decodeFunctionResult({ abi: FSM_MOTH_U08_ABI, functionName: "getFleetInfo", data: pfInfoRaw });
      canResetAccount = Number(pfInfo.state) === 4;
    }
    if (el("btnOpenResetModal")) el("btnOpenResetModal").disabled = !canResetAccount;
  } catch (err) {
    debugLog("sync-abandon-avail-warn", String(err));
  }
}

export function buildCliDaemonStateSnapshot(fleetId = null) {
  const fid = String(fleetId || el("fleetId")?.value?.trim() || "1");
  const chainId = Number(activeChainId || activeDeployment?.chainId || 0);
  const fsmAddr = activeDeployment?.contracts?.fsm || "";
  const local = chainId && fsmAddr ? loadLocalFleetSecret(chainId, fsmAddr, fid) : null;
  if (!local) return null;
  return {
    x: String(local.x),
    y: String(local.y),
    z: String(local.z),
    salt: String(local.salt),
    fleetId: fid,
    chainId,
    fsm: fsmAddr,
  };
}
// U-15c: Unauthed global plaintext export hook window.__aetherExportCliState removed.

if (el("btnOpenAbandonModal")) el("btnOpenAbandonModal").onclick = () => openAbandonModal("abandonFleet");
if (el("btnOpenResetModal")) el("btnOpenResetModal").onclick = () => openAbandonModal("resetAccount");
if (el("btnCancelAbandonAction")) el("btnCancelAbandonAction").onclick = closeAbandonModal;
if (el("btnConfirmAbandonAction")) {
  el("btnConfirmAbandonAction").onclick = () => executeTx("confirmAbandon", el("btnConfirmAbandonAction"), async (ctx) => {
    const mode = pendingAbandonAction;
    closeAbandonModal();
    const log = el("industryLog");
    if (mode === "abandonFleet") {
      try {
        const fleetId = parseStrictPositiveInt(el("abandonFleetId")?.value, "艦隊編號");
        const data = encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "abandonFleet", args: [fleetId] });
        const txHash = await ctx.sendTx(getContract("fsm"), data, "0x927c0");
        const receipt = await waitForReceipt(txHash);
        debugLog("abandon-fleet", { fleetId: fleetId.toString(), txHash, status: receipt.status });
        syncBridgeHudFromChain().catch(() => {});
        refreshTutorialProgress().catch(() => {});
        playerLog(log, t("copilot.fleetAbandoned", { fleetId: fleetId.toString() }));
      } catch (err) {
        debugLog("abandon-fleet-error", String(err));
        playerLog(log, t("error.abandonFleetFailed", { reason: translateContractError(err) }));
      }
    } else if (mode === "resetAccount") {
      try {
        const data = encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "abandonAndResetAccount" });
        const txHash = await ctx.sendTx(getContract("mainPool"), data, "0x927c0");
        const receipt = await waitForReceipt(txHash);
        debugLog("account-reset", { txHash, status: receipt.status });
        syncBridgeHudFromChain().catch(() => {});
        refreshTutorialProgress().catch(() => {});
        playerLog(log, t("copilot.accountReset"));
      } catch (err) {
        debugLog("account-reset-error", String(err));
        playerLog(log, t("error.accountResetFailed", { reason: translateContractError(err) }));
      }
    }
  });
}

// S-19 / U-16a: Live Orderbook + Exact On-Chain Tax & Net Proceeds Preview + fillOrder buyerTax approve
const cachedMarketOrders = new Map();
const cachedPlanetTaxBps = new Map();

async function fetchPlanetTaxBps(planetId, forceRefresh = false) {
  const key = planetId.toString();
  if (!forceRefresh && cachedPlanetTaxBps.has(key)) {
    return cachedPlanetTaxBps.get(key);
  }
  try {
    const infraAddr = getContract("infra");
    if (!infraAddr) return 0n;
    const raw = await ethCall(
      infraAddr,
      encodeFunctionData({ abi: INFRA_ABI, functionName: "planetTaxBps", args: [planetId] })
    );
    const bps = BigInt(decodeFunctionResult({ abi: INFRA_ABI, functionName: "planetTaxBps", data: raw }) ?? 0n);
    cachedPlanetTaxBps.set(key, bps);
    return bps;
  } catch {
    return cachedPlanetTaxBps.get(key) ?? 0n;
  }
}

function updateOrderTaxPreview() {
  const box = el("orderTaxPreview");
  if (!box) return;
  try {
    const planetId = BigInt(el("marketPlanetId")?.value?.trim() || "1");
    const amt = BigInt(el("orderAmount")?.value?.trim() || "0");
    const unitPriceWei = parseFuel(el("orderPriceFuel")?.value?.trim() || "0");
    const grossWei = amt * unitPriceWei;
    const baseBps = 200n;
    const pKey = planetId.toString();
    if (!cachedPlanetTaxBps.has(pKey)) {
      fetchPlanetTaxBps(planetId).then(() => updateOrderTaxPreview()).catch(() => {});
    }
    const planetTaxBps = cachedPlanetTaxBps.get(pKey) ?? 0n;
    const baseTaxWei = grossWei > 0n ? (grossWei * baseBps + 9999n) / 10000n : 0n;
    const sellerPlanetTaxWei = grossWei > 0n && planetTaxBps > 0n ? (grossWei * planetTaxBps + 9999n) / 10000n : 0n;
    const totalSellerTaxWei = baseTaxWei + sellerPlanetTaxWei > grossWei ? grossWei : baseTaxWei + sellerPlanetTaxWei;
    const estNetWei = grossWei > totalSellerTaxWei ? grossWei - totalSellerTaxWei : 0n;
    const planetPct = (Number(planetTaxBps) / 100).toFixed(2);
    box.textContent =
      `掛單預估：成交總額 ${formatFuel(grossWei)}｜基礎燃燒 2%（${formatFuel(baseTaxWei)}）＋賣方星球稅 ${planetPct}%（${formatFuel(sellerPlanetTaxWei)}）｜預估實收 ${formatFuel(estNetWei)}｜上架費 5 FUEL（優先扣配給）`;
  } catch {
    box.textContent = "掛單預估：請輸入有效數量與單價以試算稅額與實收金額。";
  }
}

function updateFillTaxPreview() {
  const box = el("fillTaxPreview");
  if (!box) return;
  try {
    const orderId = BigInt(el("orderFillId")?.value?.trim() || "0");
    const fillAmt = BigInt(el("orderFillAmount")?.value?.trim() || "0");
    const ord = cachedMarketOrders.get(orderId.toString());
    if (!ord) {
      box.textContent = `吃單預估：掛單 #${orderId} 尚未載入，請先點擊「重新整理掛單簿」以試算總價、稅額與實收量。`;
      return;
    }
    const pKey = ord.planetId.toString();
    if (!cachedPlanetTaxBps.has(pKey)) {
      fetchPlanetTaxBps(ord.planetId).then(() => updateFillTaxPreview()).catch(() => {});
    }
    const buyerTaxBps = cachedPlanetTaxBps.get(pKey) ?? 0n;
    const deliveredAmt = ord.isBoundOrder
      ? (fillAmt > (fillAmt * 7000n + 9999n) / 10000n ? fillAmt - (fillAmt * 7000n + 9999n) / 10000n : 0n)
      : fillAmt;
    const grossWei = deliveredAmt * ord.pricePerUnitFuel;
    const buyerTaxWei = grossWei > 0n && buyerTaxBps > 0n ? (grossWei * buyerTaxBps + 9999n) / 10000n : 0n;
    const totalBuyerPayWei = grossWei + buyerTaxWei;
    const buyerPct = (Number(buyerTaxBps) / 100).toFixed(2);
    box.textContent =
      `吃單預估：需支付 ${formatFuel(totalBuyerPayWei)}（貨款 ${formatFuel(grossWei)} ＋買方星球稅 ${buyerPct}% ${formatFuel(buyerTaxWei)}，可交易 FUEL）｜實收 ${formatResourceName(ord.resourceId)} x ${deliveredAmt.toString()}`;
  } catch {
    box.textContent = "吃單預估：請輸入有效掛單編號與數量。";
  }
}

["marketPlanetId", "orderAmount", "orderPriceFuel"].forEach((id) => {
  el(id)?.addEventListener("input", updateOrderTaxPreview);
});
["orderFillId", "orderFillAmount"].forEach((id) => {
  el(id)?.addEventListener("input", updateFillTaxPreview);
});
updateOrderTaxPreview();

async function refreshOrderbookList() {
  const listEl = el("orderbookList");
  const log = el("marketLog");
  try {
    const marketAddr = getContract("market");
    if (!marketAddr) throw new Error("尚未載入物資市場合約地址");
    const nextRaw = await ethCall(
      marketAddr,
      encodeFunctionData({ abi: ORDERBOOK_U08_ABI, functionName: "nextOrderId" })
    );
    const nextId = decodeFunctionResult({ abi: ORDERBOOK_U08_ABI, functionName: "nextOrderId", data: nextRaw });
    cachedMarketOrders.clear();
    const activeOrders = [];
    const maxScan = nextId > 1n ? (nextId - 1n > 30n ? 30n : nextId - 1n) : 0n;
    const startId = nextId > 1n ? nextId - maxScan : 1n;
    for (let id = nextId - 1n; id >= startId && id >= 1n; id--) {
      const oRaw = await ethCall(
        marketAddr,
        encodeFunctionData({ abi: ORDERBOOK_U08_ABI, functionName: "orders", args: [id] })
      );
      const o = decodeNamedResult(ORDERBOOK_U08_ABI, "orders", oRaw);
      const active = Boolean(o.active);
      const remaining = BigInt(o.remainingAmount ?? 0n);
      if (active && remaining > 0n) {
        const entry = {
          orderId: id,
          seller: o.seller,
          planetId: BigInt(o.planetId ?? 0n),
          resourceId: Number(o.resourceId ?? 0),
          remainingAmount: remaining,
          pricePerUnitFuel: BigInt(o.pricePerUnitFuel ?? 0n),
          expiryBlock: BigInt(o.expiryBlock ?? 0n),
          isBoundOrder: Boolean(o.isBoundOrder),
        };
        cachedMarketOrders.set(id.toString(), entry);
        activeOrders.push(entry);
      }
    }
    if (listEl) {
      listEl.innerHTML = "";
      if (activeOrders.length === 0) {
        listEl.innerHTML = '<div class="orderbook-row"><span>目前尚無有效掛單。</span></div>';
      } else {
        for (const ord of activeOrders) {
          const row = document.createElement("div");
          row.className = "orderbook-row";
          const infoSpan = document.createElement("span");
          infoSpan.textContent =
            `#${ord.orderId}｜星球 #${ord.planetId}｜${formatResourceName(ord.resourceId)} x ${ord.remainingAmount}｜單價 ${formatFuel(ord.pricePerUnitFuel)}`;
          const pickBtn = document.createElement("button");
          pickBtn.type = "button";
          pickBtn.style.cssText = "width:auto;margin:0;padding:3px 8px;font-size:0.72rem;";
          pickBtn.textContent = "帶入吃單";
          pickBtn.onclick = () => {
            if (el("orderFillId")) el("orderFillId").value = ord.orderId.toString();
            if (el("orderFillAmount")) el("orderFillAmount").value = (ord.remainingAmount >= 5n ? 5n : ord.remainingAmount).toString();
            updateFillTaxPreview();
          };
          row.appendChild(infoSpan);
          row.appendChild(pickBtn);
          listEl.appendChild(row);
        }
      }
    }
    const uniquePlanetIds = [...new Set(activeOrders.map((x) => x.planetId.toString()))];
    await Promise.all(uniquePlanetIds.map((pid) => fetchPlanetTaxBps(BigInt(pid), true)));
    updateOrderTaxPreview();
    updateFillTaxPreview();
    if (log) {
      playerLog(
        log,
        activeOrders.length > 0
          ? t("copilot.orderbookLoaded", { count: activeOrders.length })
          : t("copilot.orderbookEmpty")
      );
    }
  } catch (err) {
    debugLog("orderbook-load-error", String(err));
    if (log) playerLog(log, t("error.orderbookLoadFailed", { reason: translateContractError(err) }));
  }
}

if (el("btnRefreshOrderbook")) {
  el("btnRefreshOrderbook").onclick = refreshOrderbookList;
}

if (el("btnFillOrder")) {
  el("btnFillOrder").onclick = () => executeTx("fillOrder", el("btnFillOrder"), async (ctx) => {
    const log = el("marketLog");
    try {
      const marketAddr = getContract("market");
      const fuelAddr = getContract("fuel");
      const orderId = parseStrictPositiveInt(el("orderFillId")?.value, "掛單編號");
      const fillAmt = parseStrictPositiveInt(el("orderFillAmount")?.value, "吃單數量");
      if (!activeAccount) {
        const accs = await rpc("eth_accounts");
        activeAccount = accs[0];
      }
      // S-19: Read order price & ensure FUEL allowance before fillOrder
      const oRaw = await ethCall(
        marketAddr,
        encodeFunctionData({ abi: ORDERBOOK_U08_ABI, functionName: "orders", args: [orderId] })
      );
      const o = decodeNamedResult(ORDERBOOK_U08_ABI, "orders", oRaw);
      const sellerAddr = String(o.seller || "").toLowerCase();
      const remainingAmt = BigInt(o.remainingAmount ?? 0n);
      const isOrderActive = Boolean(o.active);
      if (!isOrderActive || remainingAmt < fillAmt) {
        throw new Error(`掛單 #${orderId} 已失效或剩餘數量不足（剩餘 ${remainingAmt}）。`);
      }
      if (sellerAddr === (activeAccount || "").toLowerCase()) {
        throw new Error("不可吃自己的掛單。");
      }
      const pricePerUnitFuel = BigInt(o.pricePerUnitFuel ?? 0n);
      const orderPlanetId = BigInt(o.planetId ?? 1n);
      const isBoundOrder = Boolean(o.isBoundOrder);
      const deliveredAmt = isBoundOrder
        ? (fillAmt > (fillAmt * 7000n + 9999n) / 10000n ? fillAmt - (fillAmt * 7000n + 9999n) / 10000n : 0n)
        : fillAmt;
      const grossFuelWei = deliveredAmt * pricePerUnitFuel;
      const currentTaxBps = await fetchPlanetTaxBps(orderPlanetId, true);
      updateFillTaxPreview();
      const buyerTaxWei = grossFuelWei > 0n && currentTaxBps > 0n
        ? (grossFuelWei * currentTaxBps + 9999n) / 10000n
        : 0n;
      const totalBuyerPayWei = grossFuelWei + buyerTaxWei;
      if (totalBuyerPayWei > 0n) {
        await ensureFuelAllowance(fuelAddr, activeAccount, marketAddr, totalBuyerPayWei, ctx);
      }
      const maxBuyerTaxBps = Number(currentTaxBps);
      const data = encodeFunctionData({ abi: ORDERBOOK_U08_ABI, functionName: "fillOrder", args: [orderId, fillAmt, maxBuyerTaxBps] });
      const txHash = await ctx.sendTx(marketAddr, data, "0x927c0");
      const receipt = await waitForReceipt(txHash, 45000, { expectedTopic: abiEventTopic(ORDERBOOK_U08_ABI, "OrderFilled") });
      debugLog("fill-order", { orderId: orderId.toString(), fillAmt: fillAmt.toString(), txHash, status: receipt.status });
      syncBridgeHudFromChain().catch(() => {});
      refreshOrderbookList().catch(() => {});
      playerLog(log, t("copilot.orderFilled", { orderId: orderId.toString(), amount: fillAmt.toString() }));
    } catch (err) {
      debugLog("fill-order-error", String(err));
      playerLog(log, t("error.orderFillFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnCancelOrder")) {
  el("btnCancelOrder").onclick = () => executeTx("cancelOrder", el("btnCancelOrder"), async (ctx) => {
    const log = el("marketLog");
    try {
      const orderId = parseStrictPositiveInt(el("orderFillId")?.value, "掛單編號");
      const data = encodeFunctionData({ abi: ORDERBOOK_U08_ABI, functionName: "cancelOrder", args: [orderId] });
      const txHash = await ctx.sendTx(getContract("market"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash, 45000, { expectedTopic: abiEventTopic(ORDERBOOK_U08_ABI, "OrderCancelled") });
      debugLog("cancel-order", { orderId: orderId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.orderCanceled", { orderId: orderId.toString() }));
    } catch (err) {
      debugLog("cancel-order-error", String(err));
      playerLog(log, t("error.orderCancelFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnListShip")) {
  el("btnListShip").onclick = () => executeTx("listShip", el("btnListShip"), async (ctx) => {
    const log = el("shipMarketLog");
    try {
      const fleetId = parseStrictPositiveInt(el("shipListFleetId")?.value, "艦隊編號");
      const unitId = parseStrictNonNegativeInt(el("shipListUnitId")?.value, "艦船索引");
      const priceWei = parseStrictPositiveFuel(el("shipListPriceFuel")?.value, "船艦售價");
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "listShipForSale", args: [fleetId, unitId, priceWei] });
      const txHash = await ctx.sendTx(getContract("shipyard"), data, "0x7a120");
      const receipt = await waitForReceipt(txHash);
      debugLog("list-ship", { fleetId: fleetId.toString(), unitId: unitId.toString(), price: formatFuel(priceWei), txHash, status: receipt.status });
      playerLog(log, t("copilot.shipListed", { shipNo: unitId.toString(), price: formatFuel(priceWei) }));
    } catch (err) {
      debugLog("list-ship-error", String(err));
      playerLog(log, t("error.shipListFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnBuyShip")) {
  el("btnBuyShip").onclick = () => executeTx("buyShip", el("btnBuyShip"), async (ctx) => {
    const log = el("shipMarketLog");
    try {
      const listingId = parseStrictPositiveInt(el("shipMarketListingId")?.value, "船艦掛單編號");
      const buyerFleetId = parseStrictPositiveInt(el("shipBuyTargetFleetId")?.value, "接收艦隊編號");
      const shipyardAddr = getContract("shipyard");
      const fuelAddr = getContract("fuel");
      const lRaw = await ethCall(shipyardAddr, encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "shipListings", args: [listingId] }));
      const listing = decodeNamedResult(SHIPYARD_U08_ABI, "shipListings", lRaw);
      if (!listing.active) throw new Error(`船艦掛單 #${listingId} 已失效或已售出。`);
      if (String(listing.seller || "").toLowerCase() === (activeAccount || "").toLowerCase()) {
        throw new Error("不可購買自己上架的船艦。");
      }
      const priceFuel = BigInt(listing.priceFuel ?? 0n);
      if (priceFuel > 0n && fuelAddr && activeAccount) {
        await ensureFuelAllowance(fuelAddr, activeAccount, shipyardAddr, priceFuel, ctx);
      }
      // U-20b: Verify buyerFleetId is owned and docked on-chain before buyListedShip, and use dynamic gas estimation
      const fsmAddr = getContract("fsm");
      if (fsmAddr) {
        const bfRaw = await ethCall(fsmAddr, encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [buyerFleetId] }));
        const bfInfo = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: bfRaw });
        if (String(bfInfo?.owner || "").toLowerCase() !== String(activeAccount || "").toLowerCase()) {
          throw new Error(`接收艦隊 #${buyerFleetId} 不屬於目前連線帳戶。`);
        }
        if (BigInt(bfInfo?.dockedPlanetId ?? 0n) === 0n) {
          throw new Error(`接收艦隊 #${buyerFleetId} 必須處於停泊狀態才可購買掛單船艦。`);
        }
      }
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "buyListedShip", args: [listingId, buyerFleetId] });
      const txHash = await ctx.sendTx(shipyardAddr, data, "auto");
      const receipt = await waitForReceipt(txHash);
      debugLog("buy-ship", { listingId: listingId.toString(), buyerFleetId: buyerFleetId.toString(), txHash, status: receipt.status });
      syncBridgeHudFromChain().catch(() => {});
      playerLog(log, t("copilot.shipBought", { listingId: listingId.toString(), fleetId: buyerFleetId.toString() }));
    } catch (err) {
      debugLog("buy-ship-error", String(err));
      playerLog(log, t("error.shipBuyFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnCancelShipListing")) {
  el("btnCancelShipListing").onclick = () => executeTx("cancelShipListing", el("btnCancelShipListing"), async (ctx) => {
    const log = el("shipMarketLog");
    try {
      const listingId = parseStrictPositiveInt(el("shipMarketListingId")?.value, "船艦掛單編號");
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "cancelShipListing", args: [listingId] });
      const txHash = await ctx.sendTx(getContract("shipyard"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("cancel-ship-listing", { listingId: listingId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.shipListingCanceled", { listingId: listingId.toString() }));
    } catch (err) {
      debugLog("cancel-ship-listing-error", String(err));
      playerLog(log, t("error.shipCancelFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnListPlanet")) {
  el("btnListPlanet").onclick = () => executeTx("listPlanet", el("btnListPlanet"), async (ctx) => {
    const log = el("planetMarketLog");
    try {
      const planetId = parseStrictPositiveInt(el("pmPlanetId")?.value, "星球編號");
      const priceWei = parseStrictPositiveFuel(el("pmPriceFuel")?.value, "星球售價");
      const data = encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "listPlanet", args: [planetId, priceWei] });
      const txHash = await ctx.sendTx(getContract("planetMarket"), data, "0x7a120");
      const receipt = await waitForReceipt(txHash);
      debugLog("list-planet", { planetId: planetId.toString(), price: formatFuel(priceWei), txHash, status: receipt.status });
      playerLog(log, t("copilot.planetListed", { planetId: planetId.toString(), price: formatFuel(priceWei) }));
    } catch (err) {
      debugLog("list-planet-error", String(err));
      playerLog(log, t("error.planetListFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnBuyPlanet")) {
  el("btnBuyPlanet").onclick = () => executeTx("buyPlanet", el("btnBuyPlanet"), async (ctx) => {
    const log = el("planetMarketLog");
    try {
      const listingId = parseStrictPositiveInt(el("pmListingId")?.value, "星球掛單編號");
      const minLevel = Number(parseStrictNonNegativeInt(el("pmMinShipyardLevel")?.value, "最低船廠等級"));
      const pmAddr = getContract("planetMarket");
      const fuelAddr = getContract("fuel");
      const lRaw = await ethCall(pmAddr, encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "listings", args: [listingId] }));
      const listing = decodeNamedResult(PLANET_MARKET_U08_ABI, "listings", lRaw);
      if (!listing.active) throw new Error(`星球掛單 #${listingId} 已失效或已售出。`);
      if (String(listing.seller || "").toLowerCase() === (activeAccount || "").toLowerCase()) {
        throw new Error("不可購買自己上架的星球。");
      }
      const priceFuel = BigInt(listing.priceFuel ?? 0n);
      if (priceFuel > 0n && fuelAddr && activeAccount) {
        await ensureFuelAllowance(fuelAddr, activeAccount, pmAddr, priceFuel, ctx);
      }
      const data = encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "buyPlanet", args: [listingId, minLevel] });
      const txHash = await ctx.sendTx(pmAddr, data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      debugLog("buy-planet", { listingId: listingId.toString(), minLevel, txHash, status: receipt.status });
      playerLog(log, t("copilot.planetBought", { listingId: listingId.toString(), minLevel }));
    } catch (err) {
      debugLog("buy-planet-error", String(err));
      playerLog(log, t("error.planetBuyFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnCancelPlanetListing")) {
  el("btnCancelPlanetListing").onclick = () => executeTx("cancelPlanetListing", el("btnCancelPlanetListing"), async (ctx) => {
    const log = el("planetMarketLog");
    try {
      const listingId = parseStrictPositiveInt(el("pmListingId")?.value, "星球掛單編號");
      const data = encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "cancelPlanetListing", args: [listingId] });
      const txHash = await ctx.sendTx(getContract("planetMarket"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("cancel-planet-listing", { listingId: listingId.toString(), txHash, status: receipt.status });
      playerLog(log, t("copilot.planetListingCanceled", { listingId: listingId.toString() }));
    } catch (err) {
      debugLog("cancel-planet-listing-error", String(err));
      playerLog(log, t("error.planetCancelFailed", { reason: translateContractError(err) }));
    }
  });
}

if (el("btnPrunePlanetListing")) {
  el("btnPrunePlanetListing").onclick = () => executeTx("prunePlanetListing", el("btnPrunePlanetListing"), async (ctx) => {
    const log = el("planetMarketLog");
    try {
      const listingId = parseStrictPositiveInt(el("pmListingId")?.value, "星球掛單編號");
      const data = encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "pruneListing", args: [listingId] });
      const txHash = await ctx.sendTx(getContract("planetMarket"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      debugLog("prune-planet-listing", { listingId: listingId.toString(), txHash, status: receipt.status });
      playerLog(log, formatCopilotNotice("copilot.zombiePruned", { listingId: listingId.toString() }));
    } catch (err) {
      debugLog("prune-planet-listing-error", String(err));
      playerLog(log, t("error.planetPruneFailed", { reason: translateContractError(err) }));
    }
  });
}

["indTargetPublic", "shipyardTargetTier", "orderAmount", "orderFillAmount", "shipListPriceFuel", "pmPlanetId", "pmPriceFuel", "pmMinShipyardLevel"].forEach((id) => {
  if (el(id)) el(id).addEventListener("input", () => refreshAllActionGuards());
  if (el(id)) el(id).addEventListener("change", () => refreshAllActionGuards());
});
["shipBuildFleetId", "shipHullModelSelect", "indPlanetId"].forEach((id) => {
  if (el(id)) el(id).addEventListener("change", () => syncShipyardGuardFromChain().catch(() => {}));
});

refreshAllActionGuards();

// --- S-16: zh-TW.json DOM hydration & [輔助駕駛] plaintext exposure (A-H) / rolling window helpers ---
(function hydrateS16Strings() {
  if (typeof document === "undefined") return;
  document.querySelectorAll("[data-i18n]").forEach((node) => {
    const key = node.getAttribute("data-i18n");
    if (key) node.textContent = t(key);
  });
  renderTutorialNarrative(DEFAULT_NEWBIE_ORBIT_SECONDS);
  renderBridgeHud();
  document.querySelectorAll(".tab-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      renderBridgeHud();
      if (activeAccount) syncBridgeHudFromChain().catch(() => {});
    });
  });
  if (typeof window !== "undefined") {
    window.lastmoorStrings = {
      t,
      formatCopilotNotice,
      formatSystemNotice,
      formatPlaintextExposureNotice,
      formatRollingWindowNotice,
      formatTutorialStep3,
      formatTutorialStep4,
      formatResourceName,
      computeNewbieOrbitRemainingHours,
      notifyExposureAction,
      triggerCombatLockNotice: (target = "proveLog") => notifyExposureAction("D", target),
      triggerEmergencyTowNotice: (target = "economyLog") => notifyExposureAction("F", target),
      EXPOSURE_ACTION_CODES,
    };
  }
})();

// U-21a Invariant #5: Stamp visible DEV-ONLY banner in UI whenever built with local dev gate bypass
if (typeof document !== "undefined" && typeof globalThis !== "undefined" && globalThis.__AETHER_RELEASE_MODE__ === "DEV-ONLY") {
  const renderDevOnlyBadge = () => {
    if (document.getElementById("devOnlyReleaseBanner")) return;
    const banner = document.createElement("div");
    banner.id = "devOnlyReleaseBanner";
    banner.setAttribute("data-release-mode", "DEV-ONLY");
    banner.style.cssText = "background:#7f1d1d;color:#fef2f2;font-weight:700;font-size:12px;padding:6px 12px;text-align:center;letter-spacing:0.5px;border-bottom:1px solid #ef4444;";
    banner.textContent = "DEV-ONLY 本地開發建置（已略過 84532 正式鏈上身分驗證，禁止用於公開測試發布）";
    document.body?.prepend(banner);
  };
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", renderDevOnlyBadge);
  } else {
    renderDevOnlyBadge();
  }
}
