import { t, formatCopilotNotice, formatPlaintextExposureNotice, formatTutorialStep4 } from "../src/s16/strings.js";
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
import { PendingCoordWal } from "../src/u01/pending-wal.ts";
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
  encodeFunctionData,
  decodeFunctionResult,
  decodeEventLog,
  parseAbi,
  keccak256,
  toHex,
} from "viem";
import { DRAND_QUICKNET_API_BASE, waitForDrandProof } from "../src/drand.ts";
import { calculateThreeAxisMove } from "../src/axis-calculator.ts";
import {
  exportEncryptedSaltVault,
  importEncryptedSaltVault,
  collectAetherSecretsFromStorage,
  clearAetherSecretsFromStorage,
  restoreAetherSecretsToStorage,
} from "../src/salt-vault.ts";
import {
  GAME_LENS_S09_ABI,
  DEED_MARKET_ABI,
  DEED_NFT_ABI,
  PAYMENT_ESCROW_ABI,
  FSM_HOVER_ABI,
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

const RADAR_ABI = parseAbi([
  "function pings(uint256 pingId) external view returns (address pinger, uint32 sectorId, uint256 targetFleetId, uint64 deadline, bool resolved)",
  "function registerStealth(uint32 sectorId, uint256 fleetId) external",
  "function respondToPing(uint256 pingId, bytes calldata zkProof, bytes32 newCoordHash, uint64 dx, uint64 dy, uint64 dz) external",
]);

const PIONEER_ABI = parseAbi([
  "function starterClaimed(address player) external view returns (bool)",
  "function pioneerTokenOf(address player) external view returns (uint256)",
  "function pioneerFleetOf(address player) external view returns (uint256)",
  "function claimStarterPack() external",
  "function mintPioneerShip(uint32 sectorId, bytes32 coordHash) external returns (uint256 tokenId, uint256 fleetId)",
]);

const HASHER_ABI = parseAbi([
  "function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external view returns (bytes32)",
]);

const FSM_ABI = parseAbi([
  "function getFleetInfo(uint256 fleetId) external view returns ((address owner, uint8 state, uint64 lastActionAt, uint64 moveNonce, uint32 sectorId, bytes32 coordHash, uint256 dockedPlanetId, uint64 immuneUntil))",
]);

const EXPLORATION_ABI = parseAbi([
  "function EXPLORE_COST() external view returns (uint256)",
  "function exploreChunk(uint256 fleetId, int32 x, int32 y, int32 z, bytes32 salt) external returns (bytes32 chunkId, uint32 zoneId)",
  "function finalizeExplore(bytes32 chunkId, bytes calldata beaconProof) external returns (bool spawned, uint256 planetId)",
  "function computeChunkId(int32 x, int32 y, int32 z) external pure returns (bytes32)",
  "function commits(bytes32 chunkId) external view returns (address explorer, uint256 fleetId, uint32 zoneId, uint64 targetRound, bool finalized)",
  "event ChunkExploreStarted(bytes32 indexed chunkId, uint32 indexed zoneId, address indexed explorer, uint256 fleetId, uint64 targetRound)",
  "event ChunkExploreFinalized(bytes32 indexed chunkId, address indexed explorer, bool spawned, uint256 planetId)",
]);

const FUEL_ABI = parseAbi([
  "function allowance(address owner, address spender) external view returns (uint256)",
  "function approve(address spender, uint256 amount) external returns (bool)",
  "function balanceOf(address owner) external view returns (uint256)",
]);

const INFRA_ABI = parseAbi([
  "function infraLevel(uint256 planetId) external view returns (uint8)",
  "function dailyQuotaLimit(uint8 level) external pure returns (uint256)",
  "function dailyQuotaUsed(uint256 planetId, uint256 day, address user) external view returns (uint256)",
  "function setInfraLevel(uint256 planetId, uint8 level) external",
]);

const PLANETS_ABI = parseAbi([
  "function ownerOf(uint256 tokenId) external view returns (address)",
]);

const MARKET_ABI = parseAbi([
  "function placeOrder(uint256 planetId, uint16 resourceId, uint256 amount, uint256 pricePerUnitFuel, uint64 expiryBlock) external returns (uint256 orderId)",
]);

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
    rpc: "http://127.0.0.1:8545",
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
  { sig: "BlacklistedByPlanet(uint256,address)", msg: "此地址已被該星球列入黑名單，無法於此市場掛單。" },
  { sig: "InvalidOrderParams()", msg: "掛單參數無效（數量、單價須大於 0 且到期區塊須高於目前區塊）。" },
  { sig: "InsufficientOrderAmount(uint256,uint256)", msg: "吃單數量超過掛單剩餘數量。" },
  { sig: "BuyerTaxExceedsMax(uint16,uint16)", msg: "星球買方稅率高於你設定的上限。" },
  { sig: "ChunkAlreadyExplored(bytes32)", msg: "此座標區塊（Chunk）已被探索過，請移動至其他座標。" },
  { sig: "InvalidCoordHash()", msg: "輸入座標與 salt 雜湊與鏈上艦隊 coordHash 不一致。" },
  { sig: "RoundInFuture(uint64)", msg: "drand 隨機數輪次尚未到達，請稍候再試。" },
  { sig: "AlreadyFinalized(bytes32)", msg: "此探索已結算完成。" },
  { sig: "StarterPackAlreadyClaimed(address)", msg: "此地址已領取過新手起始資源包（一地址終身限領一次）。" },
  { sig: "StarterPackNotClaimed(address)", msg: "請先完成 Step 1 領取起始資源包，再鑄造開拓者號。" },
  { sig: "PioneerAlreadyMinted(address,uint256)", msg: "此地址已鑄造過「開拓者號」NFT（一地址終身限鑄一次）；後續請以 FUEL 擴編新艦隊。" },
  { sig: "PioneerNonTransferable()", msg: "「開拓者號」為靈魂綁定新手艦 NFT，禁止轉移。" },
  { sig: "FuelTokenNotConfigured()", msg: "FleetStateMachine 尚未設定 FUEL 代幣地址。" },
  { sig: "ERC20InsufficientAllowance(address,uint256,uint256)", msg: "FUEL 授權額度不足，請先執行 approve。" },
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
  { sig: "DeepSpaceTradeForbiddenInMainSector(uint32)", msg: "主星星域禁止深空點對點交易，請改用市場掛單。" },
  { sig: "CargoTransferForbiddenInMainSector(uint32)", msg: "主星星域禁止艦隊間直接貨艙轉帳。" },
  { sig: "CentrifugeFacilityRequired(uint256)", msg: "REC-04 原液轉 FUEL 限於建有中子離心廠的星球執行。" },
  { sig: "HarvestShipSlotsFull(uint256,uint256,uint256,uint256)", msg: "該星球艦數採集槽已滿，無法新增採集艦隊。" },
];

export function translateContractError(err) {
  const raw = err instanceof Error ? err.message : String(err);
  for (const item of ERROR_TRANSLATIONS) {
    const name = item.sig.split("(")[0];
    const selector = keccak256(toHex(item.sig)).slice(0, 10).toLowerCase();
    if (raw.includes(name) || raw.toLowerCase().includes(selector)) {
      return `${item.msg}（原始訊息：${raw}）`;
    }
  }
  if (raw.toLowerCase().includes("insufficient allowance")) {
    return `授權額度不足，請先核准代幣花費。（原始訊息：${raw}）`;
  }
  if (raw.toLowerCase().includes("insufficient balance")) {
    return `餘額不足，無法完成交易。（原始訊息：${raw}）`;
  }
  return raw;
}

let activeAccount = null;
let activeChainId = null;
let srsReady = false;
let srsLoading = false;

const worker = new Worker("./dist/worker.js", { type: "module" });
const pendingProofs = new Map();
let proofReqCounter = 0;

function el(id) {
  return document.getElementById(id);
}

function setSrsStatus(ready, loading, text) {
  srsReady = ready;
  srsLoading = loading;
  el("srsStatus").textContent = text;
  const btn = el("btnProve");
  btn.disabled = !ready;
  btn.title = ready ? "" : "SRS 預載未完成前無法產生真實 ZK proof";
}

function storageKey(chainId, fsmAddr, fleetId) {
  return `aether:fleet:${chainId}:${fsmAddr.toLowerCase()}:${fleetId}`;
}

export function loadLocalFleetSecret(chainId, fsmAddr, fleetId) {
  try {
    const raw = localStorage.getItem(storageKey(chainId, fsmAddr, fleetId));
    return raw ? JSON.parse(raw) : null;
  } catch {
    return null;
  }
}

export function saveLocalFleetSecret(chainId, fsmAddr, fleetId, data) {
  localStorage.setItem(storageKey(chainId, fsmAddr, fleetId), JSON.stringify(data));
}

// U-08a: Auto-loaded deployments.json + Unified EIP-712 Salt Session + Pending WAL (zero random salt)
let deploymentsManifest = null;
let activeDeployment = null;
const eip712SaltSession = new UnifiedEip712SaltSession();
const coordWal = new PendingCoordWal(window.localStorage);

function renderWalLog() {
  const box = el("walLog");
  if (!box) return;
  const entries = coordWal.getAll();
  if (!entries.length) {
    box.textContent = "Pending WAL 尚無紀錄";
    return;
  }
  box.textContent = JSON.stringify(entries.slice(-5), null, 2);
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

export async function initDeploymentsConfig(preferredChainId = null) {
  deploymentsManifest = await loadDeploymentsManifest("./deployments.json");
  activeDeployment = selectNetworkDeployment(deploymentsManifest, preferredChainId);
  renderDeploymentsTable();
  renderWalLog();
  return activeDeployment;
}

export function getRpcUrl() {
  return activeDeployment?.rpc || PRESETS.baseSepolia.rpc;
}

export function getContract(key) {
  return activeDeployment?.contracts?.[key] || PRESETS.baseSepolia[key] || "";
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

async function rpc(method, params = []) {
  const url = getRpcUrl();
  const res = await fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params }),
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

async function sendTx(to, data, gasLimit = "0x186a00") {
  if (window.ethereum) {
    const accounts = await window.ethereum.request({ method: "eth_requestAccounts" });
    activeAccount = accounts[0];
    return window.ethereum.request({
      method: "eth_sendTransaction",
      params: [{ from: activeAccount, to, data, gas: gasLimit }],
    });
  }
  if (!activeAccount) {
    const accs = await rpc("eth_accounts");
    activeAccount = accs[0];
  }
  if (!activeAccount) {
    throw new Error("無可用簽名帳戶（請連接 MetaMask 或使用已解鎖帳戶的本地 RPC）");
  }
  return rpc("eth_sendTransaction", [{ from: activeAccount, to, data, gas: gasLimit }]);
}

async function waitForReceipt(txHash, timeoutMs = 45000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const receipt = await rpc("eth_getTransactionReceipt", [txHash]);
    if (receipt) return receipt;
    await new Promise((r) => setTimeout(r, 400));
  }
  throw new Error(`等待交易回執逾時: ${txHash}`);
}

async function ensureFuelAllowance(fuelAddr, owner, spender, neededWei) {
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
    args: [spender, neededWei * 10n],
  });
  const txHash = await sendTx(fuelAddr, approveData, "0x30d40");
  const receipt = await waitForReceipt(txHash);
  if (receipt.status !== "0x1") throw new Error("FUEL approve 交易失敗");
  return txHash;
}

function proveInWorker(payload) {
  return new Promise((resolve, reject) => {
    const reqId = ++proofReqCounter;
    pendingProofs.set(reqId, { resolve, reject });
    worker.postMessage({ type: "prove", reqId, payload });
  });
}

worker.onmessage = (e) => {
  const msg = e.data || {};
  if (msg.type === "ready") {
    setSrsStatus(true, false, `SRS 狀態：已就緒（冷啟動初始化 ${msg.initMs} ms）`);
    return;
  }
  if (msg.type === "proof") {
    const firstKey = pendingProofs.keys().next().value;
    if (firstKey !== undefined) {
      const { resolve } = pendingProofs.get(firstKey);
      pendingProofs.delete(firstKey);
      resolve(msg);
    }
    return;
  }
  if (msg.type === "error") {
    if (msg.stage === "init") {
      setSrsStatus(false, false, `SRS 狀態：預載失敗（${msg.message}）`);
      return;
    }
    const firstKey = pendingProofs.keys().next().value;
    if (firstKey !== undefined) {
      const { reject } = pendingProofs.get(firstKey);
      pendingProofs.delete(firstKey);
      reject(new Error(msg.message));
    }
  }
};

function startSrsPreload() {
  if (srsReady || srsLoading) return;
  setSrsStatus(false, true, "SRS 狀態：載入中（正在初始化 Noir / Barretenberg WASM 與 CRS）...");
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
  const fleetId = el("fleetId").value.trim();
  if (!activeChainId || !fsmAddr || !fleetId) return;
  const saved = loadLocalFleetSecret(activeChainId, fsmAddr, fleetId);
  if (saved) {
    el("ox").value = saved.x;
    el("oy").value = saved.y;
    el("oz").value = saved.z;
    el("osalt").value = saved.salt;
    if (!el("ex").value) el("ex").value = saved.x;
    if (!el("ey").value) el("ey").value = saved.y;
    if (!el("ez").value) el("ez").value = saved.z;
    if (!el("esalt").value) el("esalt").value = saved.salt;
  }
}

// U-08a: Legacy manual preset buttons replaced by deployments.json auto-loader & #networkSelect

el("btnConnect").onclick = async () => {
  try {
    const chainHex = await rpc("eth_chainId");
    activeChainId = parseInt(chainHex, 16);
    const blockNum = await rpc("eth_blockNumber");
    if (window.ethereum) {
      const accs = await window.ethereum.request({ method: "eth_requestAccounts" });
      activeAccount = accs[0] || null;
    } else {
      const accs = await rpc("eth_accounts");
      activeAccount = accs[0] || null;
    }
    if (deploymentsManifest && activeChainId) {
      activeDeployment = selectNetworkDeployment(deploymentsManifest, activeChainId);
      renderDeploymentsTable();
    }
    if (el("walletStatusBadge")) {
      el("walletStatusBadge").textContent = activeAccount
        ? `${activeAccount.slice(0, 6)}...${activeAccount.slice(-4)}`
        : "唯讀模式";
      el("walletStatusBadge").className = "badge done";
    }
    el("connLog").textContent = `已連線 | ${activeDeployment?.name ?? "Chain"} (${activeChainId}) | Block=${parseInt(blockNum, 16)} | Account=${activeAccount ?? "(唯讀)"}`;
    hydrateLocalFleetFields();
    refreshSaltBackupUi();
    refreshTutorialProgress().catch(() => {});
    startSrsPreload();
  } catch (err) {
    el("connLog").textContent = "連線失敗: " + translateContractError(err);
  }
};

el("btnSyncFleet").onclick = async () => {
  const log = el("proveLog");
  try {
    const radarAddr = getContract("radar");
    const fsmAddr = getContract("fsm");
    const fleetId = BigInt(el("fleetId").value.trim());
    const pingId = BigInt(el("pingId").value.trim());
    const { fleetInfo, ping } = await fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId);
    hydrateLocalFleetFields();
    log.textContent = JSON.stringify(
      {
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
      },
      null,
      2
    );
  } catch (err) {
    log.textContent = "讀取鏈上狀態失敗: " + translateContractError(err);
  }
};

el("btnProve").onclick = async () => {
  const log = el("proveLog");
  if (!srsReady) {
    log.textContent = "無法產證：SRS 尚未預載完成，請先連線錢包/RPC 並等待 SRS 就緒。";
    return;
  }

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
    const chainIdForSalt = activeChainId ?? activeDeployment?.chainId ?? 84532;
    const { saltHex: derivedSaltHex, saltDecimal: newSalt, walEntry: moveWalEntry } =
      await eip712SaltSession.deriveAndRecordWal({
        signer: createWalletEip712Signer(),
        chainId: chainIdForSalt,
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
    el("nsalt").value = newSalt;
    renderWalLog();

    const { fleetInfo, ping } = await fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId);
    if (ping.resolved) {
      throw new Error(`Ping #${pingId} 已結算 (resolved=true)`);
    }
    if (ping.targetFleetId !== fleetId) {
      throw new Error(`Ping #${pingId} 目標艦隊為 #${ping.targetFleetId}，非 #${fleetId}`);
    }

    const lastActionAt = BigInt(fleetInfo.lastActionAt);
    const sectorId = BigInt(fleetInfo.sectorId);
    const oldNonce = BigInt(fleetInfo.moveNonce);

    async function proveAndSend(attempt) {
      const latestBefore = await getLatestBlock();
      let targetTs = latestBefore.timestamp + 1n;
      let elapsedSec = targetTs - lastActionAt;
      if (elapsedSec <= 0n) elapsedSec = 1n;

      log.textContent = `[Attempt ${attempt}] 正在計算真實 UltraHonk Proof (targetTs=${targetTs}, elapsedSec=${elapsedSec})...`;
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
        log.textContent = `[Attempt ${attempt}] 預測時間戳已過期，重新產證 (targetTs=${targetTs}, elapsedSec=${elapsedSec})...`;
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

      const txHash = await sendTx(radarAddr, calldata);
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

    log.textContent = JSON.stringify(
      {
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
      },
      null,
      2
    );
  } catch (err) {
    log.textContent = "產證或送鏈失敗: " + translateContractError(err);
  }
};

// 2. Exploration + drand Quicknet instant relay
el("btnExplore").onclick = async () => {
  const log = el("exploreLog");
  try {
    const explorationAddr = getContract("exploration");
    const fuelAddr = getContract("fuel");
    const fleetId = BigInt(el("exploreFleetId").value.trim());
    const x = Number(el("ex").value.trim());
    const y = Number(el("ey").value.trim());
    const z = Number(el("ez").value.trim());
    const saltHex = toBytes32Hex(el("esalt").value.trim());

    if (!activeAccount) {
      const accs = await rpc("eth_accounts");
      activeAccount = accs[0];
    }

    const exploreCost = 55n * 10n ** 18n;
    log.textContent = "正在檢查 FUEL 授權與送出 exploreChunk...";
    await ensureFuelAllowance(fuelAddr, activeAccount, explorationAddr, exploreCost);

    const exploreData = encodeFunctionData({
      abi: EXPLORATION_ABI,
      functionName: "exploreChunk",
      args: [fleetId, x, y, z, saltHex],
    });
    const exploreTxHash = await sendTx(explorationAddr, exploreData, "0x927c0");
    const exploreReceipt = await waitForReceipt(exploreTxHash);
    if (exploreReceipt.status !== "0x1") {
      throw new Error(`exploreChunk 交易失敗 (tx=${exploreTxHash})`);
    }

    let chunkId = null;
    let targetRound = null;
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
        } catch {
          // ignore non-matching logs
        }
      }
    }

    if (!chunkId || targetRound === null) {
      const chunkRaw = await ethCall(
        explorationAddr,
        encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "computeChunkId", args: [x, y, z] })
      );
      chunkId = decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "computeChunkId", data: chunkRaw });
      const commitRaw = await ethCall(
        explorationAddr,
        encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "commits", args: [chunkId] })
      );
      const commit = decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "commits", data: commitRaw });
      targetRound = commit[3];
    }

    log.textContent = `exploreChunk 已上鏈 (tx=${exploreTxHash})，等待 drand Quicknet 第 ${targetRound} 輪簽名...`;
    const { beaconProof } = await waitForDrandProof(targetRound, {
      apiBase: DRAND_QUICKNET_API_BASE,
      pollIntervalMs: 1000,
      timeoutMs: 45_000,
      onTick: ({ targetRound: r, remainingSec }) => {
        log.textContent = `exploreChunk 已上鏈 (tx=${exploreTxHash})\n等待 drand Quicknet 第 ${r} 輪簽名中（倒數約 ${remainingSec} 秒）...`;
      },
    });

    log.textContent = `已取得 drand 第 ${targetRound} 輪簽名並轉為 128-byte EIP-2537 格式，正在送出 finalizeExplore...`;
    const finalizeData = encodeFunctionData({
      abi: EXPLORATION_ABI,
      functionName: "finalizeExplore",
      args: [chunkId, beaconProof],
    });
    const finalizeTxHash = await sendTx(explorationAddr, finalizeData, "0x124f80");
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
      localStorage.setItem(`aether:tut:explored:${activeChainId}:${activeAccount.toLowerCase()}`, "1");
      refreshTutorialProgress().catch(() => {});
    }
    log.textContent = JSON.stringify(
      {
        chunkId,
        targetRound: targetRound.toString(),
        exploreTxHash,
        exploreGasUsed: parseInt(exploreReceipt.gasUsed, 16),
        finalizeTxHash,
        finalizeStatus: finalizeReceipt.status,
        finalizeGasUsed: parseInt(finalizeReceipt.gasUsed, 16),
        spawned,
        planetId: planetId.toString(),
      },
      null,
      2
    );
  } catch (err) {
    log.textContent = "探索失敗: " + translateContractError(err);
  }
};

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

    log.textContent = JSON.stringify(
      {
        planetId: planetId.toString(),
        planetOwner,
        isPlanetOwner: Boolean(isOwner),
        infraLevel: level,
        dailyQuotaLimit: limit.toString(),
        dailyQuotaUsedToday: used.toString(),
      },
      null,
      2
    );
  } catch (err) {
    guide.style.display = "none";
    btnUpgrade.style.display = "none";
    log.textContent = "檢查星球基建失敗: " + translateContractError(err);
  }
}

el("btnCheckInfra").onclick = checkPlanetInfra;

el("btnUpgradeInfra").onclick = async () => {
  const log = el("marketLog");
  try {
    const infraAddr = getContract("infra");
    const planetId = BigInt(el("marketPlanetId").value.trim());
    const data = encodeFunctionData({
      abi: INFRA_ABI,
      functionName: "setInfraLevel",
      args: [planetId, 1],
    });
    const txHash = await sendTx(infraAddr, data, "0x30d40");
    const receipt = await waitForReceipt(txHash);
    log.textContent = `星球 #${planetId} 升級 Lv.1 交易已確認 (tx=${txHash}, status=${receipt.status})`;
    await checkPlanetInfra();
  } catch (err) {
    log.textContent = "升級星球基建失敗: " + translateContractError(err);
  }
};

el("btnPlaceOrder").onclick = async () => {
  const log = el("marketLog");
  try {
    const marketAddr = getContract("market");
    const fuelAddr = getContract("fuel");
    const planetId = BigInt(el("marketPlanetId").value.trim());
    const resourceId = Number(el("orderResourceId").value.trim());
    const amount = BigInt(el("orderAmount").value.trim());
    const pricePerUnitFuel = parseFuel(el("orderPriceFuel").value.trim());
    const offset = BigInt(el("orderExpiryOffset").value.trim());

    if (!activeAccount) {
      const accs = await rpc("eth_accounts");
      activeAccount = accs[0];
    }

    const latest = await getLatestBlock();
    const expiryBlock = latest.number + offset;
    await ensureFuelAllowance(fuelAddr, activeAccount, marketAddr, 5n * 10n ** 18n);

    const data = encodeFunctionData({
      abi: MARKET_ABI,
      functionName: "placeOrder",
      args: [planetId, resourceId, amount, pricePerUnitFuel, expiryBlock],
    });
    const txHash = await sendTx(marketAddr, data, "0x927c0");
    const receipt = await waitForReceipt(txHash);
    log.textContent = JSON.stringify(
      {
        txHash,
        status: receipt.status,
        gasUsed: parseInt(receipt.gasUsed, 16),
      },
      null,
      2
    );
  } catch (err) {
    log.textContent = "市場掛單失敗: " + translateContractError(err);
  }
};


// 0. New-Player Tutorial Skeleton (PioneerShipNFT onboarding)
function setBadge(id, text, cls) {
  const b = el(id);
  if (!b) return;
  b.textContent = text;
  b.className = cls ? `badge ${cls}` : "badge";
}

async function refreshTutorialProgress() {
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
    log.textContent = "請先連線錢包並填入已部署的 PioneerShipNFT 合約地址。";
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
    const step3Done = Boolean(exploredKey && localStorage.getItem(exploredKey) === "1");

    let step4Done = false;
    let fleetStateNum = null;
    let fleetMoveNonce = 0n;
    if (step2Done && fsmAddr) {
      el("fleetId").value = pioneerFleetId.toString();
      el("exploreFleetId").value = pioneerFleetId.toString();
      const infoRaw = await ethCall(
        fsmAddr,
        encodeFunctionData({ abi: FSM_ABI, functionName: "getFleetInfo", args: [pioneerFleetId] })
      );
      const info = decodeFunctionResult({ abi: FSM_ABI, functionName: "getFleetInfo", data: infoRaw });
      fleetStateNum = Number(info.state);
      fleetMoveNonce = BigInt(info.moveNonce);
      step4Done = fleetStateNum === 1 || fleetMoveNonce >= 1n;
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
    el("btnEnterStealth").disabled = !step2Done;
    if (step2Done && el("lensFleetIds") && !el("lensFleetIds").value.trim()) {
      el("lensFleetIds").value = pioneerFleetId.toString();
    }
    refreshSaltBackupUi();

    log.textContent = JSON.stringify(
      {
        account: activeAccount,
        step1_starterClaimed: step1Done,
        step2_pioneerFleetId: pioneerFleetId.toString(),
        step3_firstExploreDone: step3Done,
        step4_stealthOrResponded: step4Done,
        fleetState: fleetStateNum,
        moveNonce: fleetMoveNonce.toString(),
      },
      null,
      2
    );
  } catch (err) {
    log.textContent = "同步新手教學進度失敗: " + translateContractError(err);
  }
}

el("btnRefreshTutorial").onclick = refreshTutorialProgress;

el("btnClaimStarter").onclick = async () => {
  const log = el("tutorialLog");
  try {
    const pioneerAddr = getContract("pioneer");
    const data = encodeFunctionData({ abi: PIONEER_ABI, functionName: "claimStarterPack" });
    const txHash = await sendTx(pioneerAddr, data, "0x493e0");
    const receipt = await waitForReceipt(txHash);
    log.textContent = `Step 1 領取起始資源交易已確認 (tx=${txHash}, status=${receipt.status})`;
    await refreshTutorialProgress();
  } catch (err) {
    log.textContent = "領取起始資源失敗: " + translateContractError(err);
  }
};

el("btnMintPioneer").onclick = async () => {
  const log = el("tutorialLog");
  try {
    const pioneerAddr = getContract("pioneer");
    const hasherAddr = getContract("hasher");
    const fsmAddr = getContract("fsm");
    const sectorId = Number(el("pioneerSector").value.trim());
    const x = Number(el("px").value.trim());
    const y = Number(el("py").value.trim());
    const z = Number(el("pz").value.trim());
    const chainIdForMint = activeChainId ?? activeDeployment?.chainId ?? 84532;
    const { saltHex, saltDecimal: saltDec, coordHash, walEntry: mintWalEntry } =
      await eip712SaltSession.deriveAndRecordWal({
        signer: createWalletEip712Signer(),
        chainId: chainIdForMint,
        wal: coordWal,
        fleetId: 0n,
        nonce: 0n,
        action: "stealth_register",
        from: { x: 0, y: 0, z: 0 },
        to: { x, y, z },
        computeCoordHash: async (cx, cy, cz, sh) => {
          const hRaw = await ethCall(
            hasherAddr,
            encodeFunctionData({ abi: HASHER_ABI, functionName: "hashCoord", args: [cx, cy, cz, sh] })
          );
          return decodeFunctionResult({ abi: HASHER_ABI, functionName: "hashCoord", data: hRaw });
        },
      });
    renderWalLog();

    const data = encodeFunctionData({
      abi: PIONEER_ABI,
      functionName: "mintPioneerShip",
      args: [sectorId, coordHash],
    });
    const txHash = await sendTx(pioneerAddr, data, "0x927c0");
    coordWal.markSubmitted(mintWalEntry.id, txHash);
    renderWalLog();
    const receipt = await waitForReceipt(txHash);
    if (receipt.status === "0x1") {
      coordWal.markConfirmed(mintWalEntry.id);
    } else {
      coordWal.markReverted(mintWalEntry.id, "鑄造開拓者號交易失敗");
    }
    renderWalLog();
    if (receipt.status === "0x1") {
      const fleetRaw = await ethCall(
        pioneerAddr,
        encodeFunctionData({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", args: [activeAccount] })
      );
      const pioneerFleetId = decodeFunctionResult({ abi: PIONEER_ABI, functionName: "pioneerFleetOf", data: fleetRaw });
      const chainId = activeChainId ?? parseInt(await rpc("eth_chainId"), 16);
      saveLocalFleetSecret(chainId, fsmAddr, pioneerFleetId.toString(), {
        x: String(x),
        y: String(y),
        z: String(z),
        salt: saltDec,
      });
      el("fleetId").value = pioneerFleetId.toString();
      el("exploreFleetId").value = pioneerFleetId.toString();
      hydrateLocalFleetFields();
    }
    log.textContent = `Step 2 開拓者號鑄造已確認 (tx=${txHash}, status=${receipt.status}, coordHash=${coordHash})`;
    await refreshTutorialProgress();
  } catch (err) {
    log.textContent = "鑄造開拓者號失敗: " + translateContractError(err);
  }
};

el("btnEnterStealth").onclick = async () => {
  const log = el("tutorialLog");
  try {
    const radarAddr = getContract("radar");
    const sectorId = Number(el("pioneerSector").value.trim());
    const fleetId = BigInt(el("fleetId").value.trim());
    const data = encodeFunctionData({
      abi: RADAR_ABI,
      functionName: "registerStealth",
      args: [sectorId, fleetId],
    });
    const txHash = await sendTx(radarAddr, data, "0x493e0");
    const receipt = await waitForReceipt(txHash);
    log.textContent = `Step 4 進入隱匿並註冊雷達清單已確認 (tx=${txHash}, status=${receipt.status})`;
    await refreshTutorialProgress();
  } catch (err) {
    log.textContent = "進入隱匿失敗: " + translateContractError(err);
  }
};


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
    ].join("\n");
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

if (el("btnExportSalt")) {
  el("btnExportSalt").onclick = async () => {
    const log = el("saltVaultLog");
    try {
      const pass = el("saltPassphrase").value;
      const entries = collectAetherSecretsFromStorage(localStorage);
      const count = Object.keys(entries).length;
      if (count === 0) {
        log.textContent = "目前本地沒有可匯出的艦隊 salt 資料。";
        return;
      }
      const backup = await exportEncryptedSaltVault(entries, pass);
      el("saltBackupJson").value = backup;
      log.textContent = `已加密匯出 ${count} 筆艦隊座標/salt 備份（PBKDF2-SHA256 + AES-256-GCM）。`;
    } catch (err) {
      log.textContent = "匯出失敗: " + (err instanceof Error ? err.message : String(err));
    }
  };
}

if (el("btnClearSaltCache")) {
  el("btnClearSaltCache").onclick = () => {
    const removed = clearAetherSecretsFromStorage(localStorage);
    el("saltVaultLog").textContent = `已清除本地 ${removed} 筆艦隊 salt 快取。`;
  };
}

if (el("btnImportSalt")) {
  el("btnImportSalt").onclick = async () => {
    const log = el("saltVaultLog");
    try {
      const pass = el("saltPassphrase").value;
      const backup = el("saltBackupJson").value.trim();
      const entries = await importEncryptedSaltVault(backup, pass);
      const restored = restoreAetherSecretsToStorage(localStorage, entries);
      hydrateLocalFleetFields();
      log.textContent = `已成功解密並還原 ${restored} 筆艦隊座標/salt 至 localStorage。`;
    } catch (err) {
      log.textContent = "匯入失敗: " + (err instanceof Error ? err.message : String(err));
    }
  };
}


// --- S-09 UX: Salt Backup Status, File Download / Import & Tutorial Step 3 Link ---
function refreshSaltBackupUi() {
  const st = getSaltBackupStatus(localStorage);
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
    hydrateLocalFleetFields();
    el("cardExplore")?.scrollIntoView({ behavior: "smooth", block: "start" });
    el("exploreLog").textContent = "已自動帶入首支開拓者號艦隊 ID、座標與 salt，請點擊上方「探索並自動等待 drand 結算」完成 Step 3。";
  };
}

// Override Salt Export to also download .json file and mark backed-up status
if (el("btnExportSalt")) {
  el("btnExportSalt").onclick = async () => {
    const log = el("saltVaultLog");
    try {
      const pass = el("saltPassphrase").value;
      const entries = collectAetherSecretsFromStorage(localStorage);
      const count = Object.keys(entries).length;
      if (count === 0) {
        log.textContent = "目前本地沒有可匯出的艦隊 salt 資料。";
        return;
      }
      const backup = await exportEncryptedSaltVault(entries, pass);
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
    const text = el("saltBackupJson")?.value?.trim();
    if (!text) {
      el("saltVaultLog").textContent = "尚未產生備份 JSON，請先點擊「匯出並下載備份檔」。";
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
  const prevClear = el("btnClearSaltCache").onclick;
  el("btnClearSaltCache").onclick = () => {
    prevClear?.();
    markSaltBackupCompleted(localStorage, 0);
    refreshSaltBackupUi();
  };
}

if (el("btnImportSalt")) {
  el("btnImportSalt").onclick = async () => {
    const log = el("saltVaultLog");
    try {
      const pass = el("saltPassphrase").value;
      const backup = el("saltBackupJson").value.trim();
      const entries = await importEncryptedSaltVault(backup, pass);
      const restored = restoreAetherSecretsToStorage(localStorage, entries);
      hydrateLocalFleetFields();
      markSaltBackupCompleted(localStorage, restored);
      refreshSaltBackupUi();
      log.textContent = `已成功解密並還原 ${restored} 筆艦隊座標/salt 至 localStorage。`;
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
    log.textContent = "查詢星球開發特許狀估值失敗: " + translateContractError(err);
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
    log.textContent = "查詢待領產出與懸停油耗失敗: " + translateContractError(err);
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
    log.textContent = "查詢設施維護狀態失敗: " + translateContractError(err);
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
    log.textContent = "查詢艦隊耐久失敗: " + translateContractError(err);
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
  el("btnSettleHover").onclick = async () => {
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
      const txHash = await sendTx(fsmAddr, data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      log.textContent = `艦隊 #${targetFleet} 懸停油耗結算已上鏈 (tx=${txHash}, status=${receipt.status})，正在重新同步...`;
      await queryLensPendingYields();
    } catch (err) {
      log.textContent = "結算懸停油耗失敗: " + translateContractError(err);
    }
  };
}

// --- 6. PlanetDeedMarket (S-09d: listDeed / buyDeed / cancelListing / getListing) ---
if (el("btnListDeed")) {
  el("btnListDeed").onclick = async () => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = getContract("deedMarket");
      const deedNftAddr = getContract("deedNft");
      const deedTokenId = BigInt(el("deedTokenId").value.trim());
      const priceFuel = BigInt(el("deedPriceWei").value.trim());
      if (!deedMarketAddr || !deedNftAddr) throw new Error("請先填入 PlanetDeedMarket 與 PlanetDeedNFT 合約地址");

      log.textContent = `正在核准 PlanetDeedNFT #${deedTokenId} 給二級市場...`;
      const approveData = encodeFunctionData({
        abi: DEED_NFT_ABI,
        functionName: "approve",
        args: [deedMarketAddr, deedTokenId],
      });
      const appTx = await sendTx(deedNftAddr, approveData, "0x30d40");
      const appRec = await waitForReceipt(appTx);
      if (appRec.status !== "0x1") throw new Error("星球開發特許狀授權失敗");

      log.textContent = `正在送出 listDeed (deedTokenId=${deedTokenId}, price=${formatFuelWei(priceFuel)})...`;
      const listData = encodeFunctionData({
        abi: DEED_MARKET_ABI,
        functionName: "listDeed",
        args: [deedTokenId, priceFuel],
      });
      const txHash = await sendTx(deedMarketAddr, listData, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      log.textContent = formatCopilotNotice("copilot.operationSuccess", { detail: `星球開發特許狀 #${deedTokenId} 掛單已確認`, txHash });
    } catch (err) {
      log.textContent = "星球開發特許狀掛單失敗: " + translateContractError(err);
    }
  };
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
      log.textContent = "查詢星球開發特許狀掛單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnBuyDeed")) {
  el("btnBuyDeed").onclick = async () => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = getContract("deedMarket");
      const fuelAddr = getContract("fuel");
      const listingId = BigInt(el("deedListingId").value.trim());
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

      log.textContent = `正在核准 ${formatFuelWei(l.priceFuel)} 並執行 buyDeed #${listingId}（內含 2% FUEL 燃燒）...`;
      await ensureFuelAllowance(fuelAddr, activeAccount, deedMarketAddr, l.priceFuel);
      const buyData = encodeFunctionData({
        abi: DEED_MARKET_ABI,
        functionName: "buyDeed",
        args: [listingId],
      });
      const txHash = await sendTx(deedMarketAddr, buyData, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      log.textContent = formatCopilotNotice("copilot.operationSuccess", { detail: `吃單買入星球開發特許狀 #${l.deedTokenId} 已確認`, txHash });
      queryLensDeedValuation().catch(() => {});
    } catch (err) {
      log.textContent = "星球開發特許狀吃單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnCancelDeed")) {
  el("btnCancelDeed").onclick = async () => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = getContract("deedMarket");
      const listingId = BigInt(el("deedListingId").value.trim());
      if (!deedMarketAddr) throw new Error("請先填入 PlanetDeedMarket 合約地址");
      const data = encodeFunctionData({
        abi: DEED_MARKET_ABI,
        functionName: "cancelListing",
        args: [listingId],
      });
      const txHash = await sendTx(deedMarketAddr, data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      log.textContent = `撤銷掛單 #${listingId} 已確認 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      log.textContent = "撤銷星球開發特許狀掛單失敗: " + translateContractError(err);
    }
  };
}

// --- 7. PaymentEscrow (S-09h: createEscrow / releaseEscrow / refundEscrow / getEscrow) ---
if (el("btnCreateEscrow")) {
  el("btnCreateEscrow").onclick = async () => {
    const log = el("escrowLog");
    try {
      const escrowAddr = getContract("escrow");
      const fuelAddr = getContract("fuel");
      const payee = el("escrowPayee").value.trim();
      const targetPlanetId = BigInt(el("escrowTargetPlanet").value.trim());
      const amountFuel = BigInt(el("escrowAmountWei").value.trim());
      const deadlineOffsetSec = BigInt(el("escrowDeadlineSec").value.trim());
      if (!escrowAddr || !fuelAddr || !payee) throw new Error("請填入 PaymentEscrow、FuelToken 與收款方地址");
      if (!activeAccount) {
        const accs = await rpc("eth_accounts");
        activeAccount = accs[0];
      }

      const latest = await getLatestBlock();
      const deadline = latest.timestamp + deadlineOffsetSec;

      log.textContent = `正在核准 ${formatFuelWei(amountFuel)} 並建立結算單（目標星球 #${targetPlanetId}）...`;
      await ensureFuelAllowance(fuelAddr, activeAccount, escrowAddr, amountFuel);
      const data = encodeFunctionData({
        abi: PAYMENT_ESCROW_ABI,
        functionName: "createEscrow",
        args: [payee, targetPlanetId, amountFuel, deadline],
      });
      const txHash = await sendTx(escrowAddr, data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      log.textContent = `結算單已建立 (tx=${txHash}, status=${receipt.status}, deadline=${deadline})`;
    } catch (err) {
      log.textContent = "建立結算單失敗: " + translateContractError(err);
    }
  };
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
      log.textContent = "查詢結算單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnReleaseEscrow")) {
  el("btnReleaseEscrow").onclick = async () => {
    const log = el("escrowLog");
    try {
      const escrowAddr = getContract("escrow");
      const escrowId = BigInt(el("escrowIdInput").value.trim());
      const payeeFleetId = BigInt(el("escrowPayeeFleetId").value.trim());
      if (!escrowAddr) throw new Error("請先填入 PaymentEscrow 合約地址");
      const data = encodeFunctionData({
        abi: PAYMENT_ESCROW_ABI,
        functionName: "releaseEscrow",
        args: [escrowId, payeeFleetId],
      });
      const txHash = await sendTx(escrowAddr, data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      log.textContent = `結算單 #${escrowId} 已依停泊目標星釋放款項 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      log.textContent = "釋放結算單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnRefundEscrow")) {
  el("btnRefundEscrow").onclick = async () => {
    const log = el("escrowLog");
    try {
      const escrowAddr = getContract("escrow");
      const escrowId = BigInt(el("escrowIdInput").value.trim());
      if (!escrowAddr) throw new Error("請先填入 PaymentEscrow 合約地址");
      const data = encodeFunctionData({
        abi: PAYMENT_ESCROW_ABI,
        functionName: "refundEscrow",
        args: [escrowId],
      });
      const txHash = await sendTx(escrowAddr, data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      log.textContent = `結算單 #${escrowId} 逾期退款已確認 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      log.textContent = "逾期退款失敗: " + translateContractError(err);
    }
  };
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
    const pass = el("saltPassphrase")?.value?.trim() || "aether-snapshot";
    const secrets = collectAetherSecretsFromStorage(window.localStorage);
    const snapB64 = await exportEncryptedCoordSnapshotB64(secrets, pass);
    const payload = buildCliDaemonExport({
      chainId: 84532,
      rpcUrls: [getRpcUrl() || "https://sepolia.base.org"],
      playerAddress: "0x0000000000000000000000000000000000000000",
      watchedFleetIds: [1n],
      encryptedCoordSnapshotB64: snapB64,
    });
    if (out) out.textContent = JSON.stringify(payload, null, 2);
  };
}

window.__AETHER_U__ = {
  buildEip712SaltTypedData,
  deriveDeterministicSaltFromSignature,
  exportEncryptedCoordSnapshotB64,
  importEncryptedCoordSnapshotB64,
  PendingCoordWal,
  translateU01ContractError,
  u02Shell,
  RadarZkFlightLoop,
  buildNewbieOrbitView,
  buildRollingDockingView,
  evaluateSplitBalanceSpend,
  quoteRec04Refining,
  buildDualLayerDurabilityView,
  buildCoordVisibilityModal,
  IndustrialFacilitiesController,
  buildOrderbookTaxWarning,
  evaluateShipMarketListing,
  PlanetMarketFlow,
  buildTowModalView,
  u07Registry,
  u07Renderer,
};

// ==================== U-08a: Tab Switcher, Deployments Auto-Load, EIP-712 Salt Recovery ====================
document.querySelectorAll(".u08-tab-btn").forEach((btn) => {
  btn.addEventListener("click", () => switchBridgeTab(btn.dataset.tab));
});

if (el("btnConnectTop")) {
  el("btnConnectTop").onclick = () => el("btnConnect")?.click();
}

if (el("networkSelect")) {
  el("networkSelect").onchange = () => {
    if (!deploymentsManifest) return;
    activeDeployment = selectNetworkDeployment(deploymentsManifest, el("networkSelect").value);
    renderDeploymentsTable();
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
    switchBridgeTab("tab-radar");
    if (typeof prevGoExplore === "function") await prevGoExplore();
  };
}

if (el("btnRecoverEip712Salt")) {
  el("btnRecoverEip712Salt").onclick = async () => {
    const out = el("saltVaultLog");
    try {
      const fleetId = BigInt(el("recoverFleetId")?.value?.trim() || "1");
      const nonce = BigInt(el("recoverNonce")?.value?.trim() || "0");
      const chainId = activeChainId ?? activeDeployment?.chainId ?? 84532;
      eip712SaltSession.clearSession();
      const { masterSignature, boundaryNoticeZh } = await eip712SaltSession.ensureMasterSignature(
        createWalletEip712Signer(),
        chainId
      );
      const saltHex = deriveDeterministicSaltFromSignature(masterSignature, fleetId, nonce);
      const saltDec = BigInt(saltHex).toString();
      if (el("osalt")) el("osalt").value = saltDec;
      if (el("esalt")) el("esalt").value = saltDec;
      if (out) {
        out.textContent = `EIP-712 鹽值還原成功（Fleet #${fleetId}, Nonce ${nonce}）\nsaltHex: ${saltHex}\nsaltDec: ${saltDec}\n${boundaryNoticeZh}`;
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
const DOCKING_U08_ABI = parseAbi([
  "function dockAtPlanet(uint256 fleetId, uint256 planetId, uint256 hoursToPrepay, uint256 maxTotalFee) external",
  "function startDockedHarvest(uint256 fleetId, uint256 planetId) external",
  "function claimDockedHarvest(uint256 fleetId, uint256 planetId) external returns (uint256)",
]);
const MAIN_POOL_U08_ABI = parseAbi([
  "function startMining(uint256 fleetId) external",
  "function claimTriSplitReward() external returns (uint256 fuelOut, uint256 siliconOut, uint256 carbonOut)",
  "function stopMining() external",
]);
const LEDGER_U08_ABI = parseAbi([
  "function getBoundBalance(address user, uint16 assetId) external view returns (uint256)",
  "function unloadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external",
]);
const RECIPE_U08_ABI = parseAbi([
  "function refine(uint16 recipeId, uint256 batchCount) external",
]);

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
    ctx.fillText("主星 #1", w * 0.25 + 10, h * 0.5 + 4);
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
  const btn = el("btnQuickZkLaunch");
  const reasonEl = el("qfDisabledReason");
  if (btn) btn.disabled = Boolean(est.disabledReasonZh);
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

if (el("btnQuickZkLaunch")) {
  el("btnQuickZkLaunch").onclick = async () => {
    const log = el("proveLog");
    try {
      const fleetId = BigInt(el("fleetId")?.value?.trim() || "1");
      const chainId = activeChainId ?? activeDeployment?.chainId ?? 84532;
      const from = {
        x: Number(el("ox")?.value || DEFAULT_TUTORIAL_COORDS.x),
        y: Number(el("oy")?.value || DEFAULT_TUTORIAL_COORDS.y),
        z: Number(el("oz")?.value || DEFAULT_TUTORIAL_COORDS.z),
      };
      const derived = await eip712SaltSession.deriveAndRecordWal({
        signer: createWalletEip712Signer(),
        chainId,
        wal: coordWal,
        fleetId,
        nonce: BigInt(Date.now()),
        action: "move",
        from,
        to: radarSelectedTarget,
        computeCoordHash: async (cx, cy, cz, sh) => {
          const hRaw = await ethCall(
            getContract("hasher"),
            encodeFunctionData({ abi: HASHER_ABI, functionName: "hashCoord", args: [cx, cy, cz, sh] })
          );
          return decodeFunctionResult({ abi: HASHER_ABI, functionName: "hashCoord", data: hRaw });
        },
      });
      if (el("nsalt")) el("nsalt").value = derived.saltDecimal;
      if (el("ex")) el("ex").value = String(radarSelectedTarget.x);
      if (el("ey")) el("ey").value = String(radarSelectedTarget.y);
      if (el("ez")) el("ez").value = String(radarSelectedTarget.z);
      if (el("esalt")) el("esalt").value = derived.saltDecimal;
      renderWalLog();
      if (log) {
        log.textContent = `快捷出航已寫入 WAL (id=${derived.walEntry.id})，已自動同步目標座標與 EIP-712 鹽值至探索面板。`;
      }
    } catch (err) {
      if (log) log.textContent = "快捷出航失敗: " + translateContractError(err);
    }
  };
}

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
      if (el("splitFuelSummary")) {
        el("splitFuelSummary").textContent =
          `綁定餘額：${formatFuel(boundFuel)}｜可交易餘額：${formatFuel(tradFuel)}（優先扣綁定燃料）`;
      }
      const view = buildNewbieOrbitView({
        accountAgeDays: 1,
        cumulativeClaimedFuelWei: boundFuel,
        currentYieldRateBps: 10_000,
        isDockedAtMainPlanet: true,
      });
      const pct = Math.min(100, Math.round(Number((boundFuel * 100n) / (800n * 10n ** 18n))));
      if (el("newbieOrbitBar")) el("newbieOrbitBar").style.width = `${pct}%`;
      if (el("newbieOrbitText")) {
        el("newbieOrbitText").textContent = `新手軌道：已領 ${formatFuel(boundFuel)} / 800 $FUEL（${pct}%）`;
      }
      if (el("newbieOrbitWarn")) {
        el("newbieOrbitWarn").style.display = view.warningsZh.length ? "block" : "none";
        el("newbieOrbitWarn").textContent = view.warningsZh.join("；");
      }
      if (log) log.textContent = `經濟狀態已同步｜總可用燃料 ${formatFuel(boundFuel + tradFuel)}`;
    } catch (err) {
      if (log) log.textContent = "同步經濟狀態失敗: " + translateContractError(err);
    }
  };
}

if (el("btnDockMainPlanet")) {
  el("btnDockMainPlanet").onclick = async () => {
    const log = el("economyLog");
    try {
      const fleetId = BigInt(el("econFleetId")?.value?.trim() || "1");
      const data = encodeFunctionData({
        abi: DOCKING_U08_ABI,
        functionName: "dockAtPlanet",
        args: [fleetId, 1n, 24n, parseFuel("10")],
      });
      const txHash = await sendTx(getContract("docking"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已停泊主星 Planet #1 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "停泊主星失敗: " + translateContractError(err);
    }
  };
}

if (el("btnStartMainPool")) {
  el("btnStartMainPool").onclick = async () => {
    const log = el("economyLog");
    try {
      const fleetId = BigInt(el("econFleetId")?.value?.trim() || "1");
      const data = encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "startMining", args: [fleetId] });
      const txHash = await sendTx(getContract("mainPool"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已開始主池採礦 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "開始主池採礦失敗: " + translateContractError(err);
    }
  };
}

if (el("btnClaimMainPool")) {
  el("btnClaimMainPool").onclick = async () => {
    const log = el("economyLog");
    try {
      const data = encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "claimTriSplitReward" });
      const txHash = await sendTx(getContract("mainPool"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已領取主池產出 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "領取主池產出失敗: " + translateContractError(err);
    }
  };
}

if (el("btnStopMainPool")) {
  el("btnStopMainPool").onclick = async () => {
    const log = el("economyLog");
    try {
      const data = encodeFunctionData({ abi: MAIN_POOL_U08_ABI, functionName: "stopMining" });
      const txHash = await sendTx(getContract("mainPool"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已停止主池採礦 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "停止主池採礦失敗: " + translateContractError(err);
    }
  };
}

if (el("btnOneClickUnload")) {
  el("btnOneClickUnload").onclick = async () => {
    const log = el("economyLog");
    try {
      const fleetId = BigInt(el("econFleetId")?.value?.trim() || "1");
      const resourceId = Number(el("unloadResourceId")?.value?.trim() || "1");
      const amount = BigInt(el("unloadAmount")?.value?.trim() || "1");
      const data = encodeFunctionData({
        abi: LEDGER_U08_ABI,
        functionName: "unloadCargo",
        args: [fleetId, 1n, resourceId, amount],
      });
      const txHash = await sendTx(getContract("ledger"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `一鍵卸貨完成（資源 #${resourceId} x ${amount}, tx=${txHash}, status=${receipt.status}）`;
    } catch (err) {
      if (log) log.textContent = "一鍵卸貨失敗: " + translateContractError(err);
    }
  };
}

if (el("btnExecuteRefine")) {
  el("btnExecuteRefine").onclick = async () => {
    const log = el("economyLog");
    try {
      const recipeId = Number(el("recRecipeSelect")?.value || "1");
      const batch = BigInt(el("recBatchCount")?.value?.trim() || "1");
      const data = encodeFunctionData({
        abi: RECIPE_U08_ABI,
        functionName: "refine",
        args: [recipeId, batch],
      });
      const txHash = await sendTx(getContract("recipeEngine"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `REC-0${recipeId} 精煉完成 (batch=${batch}, tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "REC 精煉失敗: " + translateContractError(err);
    }
  };
}

if (el("btnStartOuterHarvest")) {
  el("btnStartOuterHarvest").onclick = async () => {
    const log = el("outerHarvestLog");
    try {
      const fleetId = BigInt(el("econFleetId")?.value?.trim() || "1");
      const planetId = BigInt(el("outerHarvestPlanetId")?.value?.trim() || "2");
      const data = encodeFunctionData({
        abi: DOCKING_U08_ABI,
        functionName: "startDockedHarvest",
        args: [fleetId, planetId],
      });
      const txHash = await sendTx(getContract("docking"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已於星球 #${planetId} 開始外星採集 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "開始外星採集失敗: " + translateContractError(err);
    }
  };
}

if (el("btnClaimOuterHarvest")) {
  el("btnClaimOuterHarvest").onclick = async () => {
    const log = el("outerHarvestLog");
    try {
      const fleetId = BigInt(el("econFleetId")?.value?.trim() || "1");
      const planetId = BigInt(el("outerHarvestPlanetId")?.value?.trim() || "2");
      const data = encodeFunctionData({
        abi: DOCKING_U08_ABI,
        functionName: "claimDockedHarvest",
        args: [fleetId, planetId],
      });
      const txHash = await sendTx(getContract("docking"), data, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已領取星球 #${planetId} 採集產出 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "領取外星採集失敗: " + translateContractError(err);
    }
  };
}

updateQuickFlightBar();

// ==================== U-08c: Industry & Markets Real DOM + Unified Disabled Reason Guards ====================
const INFRA_VIS_U08_ABI = parseAbi([
  "function setPlanetCoordsPublic(uint256 planetId, bool isPublic) external",
]);
const SHIPYARD_U08_ABI = parseAbi([
  "function buildOrUpgradeShipyard(uint256 planetId, uint8 targetTier) external",
  "function buildShipAtShipyard(uint256 planetId, uint256 fleetId, uint16 hullModelId) external",
  "function dismantleShip(uint256 fleetId, uint256 unitId) external",
  "function listShip(uint256 fleetId, uint256 unitId, uint256 priceFuel) external returns (uint256)",
  "function buyShip(uint256 listingId, uint256 buyerFleetId) external",
  "function cancelShipListing(uint256 listingId) external",
]);
const FSM_MOTH_U08_ABI = parseAbi([
  "function mothballFleet(uint256 fleetId) external",
  "function unmothballFleet(uint256 fleetId) external",
]);
const ORDERBOOK_U08_ABI = parseAbi([
  "function fillOrder(uint256 orderId, uint256 fillAmount, uint16 maxBuyerTaxBps) external",
  "function cancelOrder(uint256 orderId) external",
]);
const PLANET_MARKET_U08_ABI = parseAbi([
  "function listPlanet(uint256 planetId, uint256 priceFuel) external returns (uint256)",
  "function buyPlanet(uint256 listingId, uint8 minShipyardLevel) external",
  "function cancelPlanetListing(uint256 listingId) external",
  "function pruneListing(uint256 listingId) external",
]);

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

export function refreshAllActionGuards(overrides = {}) {
  const isConnected = Boolean(activeAccount);
  applyGuardToDom("btnTogglePlanetPublic", "reasonTogglePlanetPublic", guardCoordVisibilityToggle({
    isConnected,
    isPlanetOwner: overrides.isPlanetOwner ?? isConnected,
    hasActivePlanetListing: overrides.hasActivePlanetListing ?? false,
    targetPublic: (el("indTargetPublic")?.value ?? "true") === "true",
  }));
  applyGuardToDom("btnBuildOrUpgradeShipyard", "reasonBuildShipyard", guardShipyardBuildOrUpgrade({
    isConnected,
    isPlanetOwner: overrides.isPlanetOwner ?? isConnected,
    currentTier: overrides.currentShipyardTier ?? 0,
    targetTier: Number(el("shipyardTargetTier")?.value || "1"),
    siliconAvail: overrides.siliconAvail ?? 1000n,
    siliconRequired: overrides.siliconRequired ?? 100n,
    fuelAvailWei: overrides.fuelAvailWei ?? 500n * 10n ** 18n,
    fuelRequiredWei: overrides.fuelRequiredWei ?? 100n * 10n ** 18n,
  }));
  applyGuardToDom("btnShipyardBuildShip", "reasonBuildShip", guardShipyardBuildShip({
    isConnected,
    shipyardTier: overrides.currentShipyardTier ?? 1,
    isDockedAtShipyard: overrides.isDockedAtShipyard ?? isConnected,
    fleetShipCount: overrides.fleetShipCount ?? 1,
    materialsSufficient: overrides.materialsSufficient ?? true,
  }));
  applyGuardToDom("btnDismantleShip", "reasonDismantleShip", guardDismantleShip({
    isConnected,
    isFleetOwner: overrides.isFleetOwner ?? isConnected,
    isDocked: overrides.isDocked ?? isConnected,
    isPioneer: overrides.isPioneer ?? false,
    isBoundFirstPurchase: overrides.isBoundFirstPurchase ?? false,
    isListed: overrides.isListed ?? false,
  }));
  applyGuardToDom("btnMothballFleet", "reasonMothballFleet", guardMothballFleet({
    isConnected,
    isFleetOwner: overrides.isFleetOwner ?? isConnected,
    isMothballed: overrides.isMothballed ?? false,
    isLockedOrInTransit: overrides.isLockedOrInTransit ?? false,
  }));
  applyGuardToDom("btnUnmothballFleet", "reasonUnmothballFleet", guardUnmothballFleet({
    isConnected,
    isFleetOwner: overrides.isFleetOwner ?? isConnected,
    isMothballed: overrides.isMothballed ?? false,
    remainingLockSec: overrides.remainingLockSec ?? 0,
  }));
  applyGuardToDom("btnPlaceOrder", "reasonPlaceOrder", guardOrderbookPlace({
    isConnected,
    isPlanetPublic: overrides.isPlanetPublic ?? true,
    infraLevel: overrides.infraLevel ?? 1,
    amount: BigInt(el("orderAmount")?.value || "5"),
    resourceAvail: overrides.resourceAvail ?? 100n,
  }));
  applyGuardToDom("btnFillOrder", "reasonFillOrder", guardOrderbookFill({
    isConnected,
    isPlanetPublic: overrides.isPlanetPublic ?? true,
    fillAmount: BigInt(el("orderFillAmount")?.value || "5"),
    remainingAmount: overrides.remainingAmount ?? 100n,
    buyerFuelWei: overrides.buyerFuelWei ?? 500n * 10n ** 18n,
    totalCostWei: overrides.totalCostWei ?? 10n * 10n ** 18n,
  }));
  let shipPriceWei = 0n;
  try { shipPriceWei = parseFuel(el("shipListPriceFuel")?.value || "0"); } catch {}
  applyGuardToDom("btnListShip", "reasonListShip", guardShipMarketList({
    isConnected,
    isFleetOwner: overrides.isFleetOwner ?? isConnected,
    isPioneer: overrides.isPioneer ?? false,
    isBoundFirstPurchase: overrides.isBoundFirstPurchase ?? false,
    isScrapped: overrides.isScrapped ?? false,
    isAlreadyListed: overrides.isListed ?? false,
    priceFuelWei: shipPriceWei,
  }));
  applyGuardToDom("btnBuyShip", "reasonBuyShip", guardShipMarketBuy({
    isConnected,
    isListingActive: overrides.isShipListingActive ?? true,
    isSelfListing: overrides.isSelfListing ?? false,
    buyerFuelWei: overrides.buyerFuelWei ?? 500n * 10n ** 18n,
    priceFuelWei: shipPriceWei > 0n ? shipPriceWei : 50n * 10n ** 18n,
  }));
  let pmPriceWei = 0n;
  try { pmPriceWei = parseFuel(el("pmPriceFuel")?.value || "0"); } catch {}
  applyGuardToDom("btnListPlanet", "reasonListPlanet", guardPlanetMarketList({
    isConnected,
    planetId: BigInt(el("pmPlanetId")?.value || "2"),
    isPlanetOwner: overrides.isPlanetOwner ?? isConnected,
    isPlanetCoordsPublic: overrides.isPlanetPublic ?? true,
    priceFuelWei: pmPriceWei,
  }));
  applyGuardToDom("btnBuyPlanet", "reasonBuyPlanet", guardPlanetMarketBuy({
    isConnected,
    isListingValid: overrides.isPlanetListingValid ?? true,
    isPlanetCoordsPublic: overrides.isPlanetPublic ?? true,
    actualShipyardLevel: overrides.currentShipyardTier ?? 1,
    minShipyardLevel: Number(el("pmMinShipyardLevel")?.value || "0"),
    buyerFuelWei: overrides.buyerFuelWei ?? 1000n * 10n ** 18n,
    priceFuelWei: pmPriceWei > 0n ? pmPriceWei : 500n * 10n ** 18n,
  }));
}

if (el("btnTogglePlanetPublic")) {
  el("btnTogglePlanetPublic").onclick = async () => {
    const log = el("industryLog");
    try {
      const planetId = BigInt(el("indPlanetId").value.trim());
      const isPublic = el("indTargetPublic").value === "true";
      const data = encodeFunctionData({ abi: INFRA_VIS_U08_ABI, functionName: "setPlanetCoordsPublic", args: [planetId, isPublic] });
      const txHash = await sendTx(getContract("infra"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = formatCopilotNotice("copilot.planetVisibilityChanged", { planetId, mode: isPublic ? t("ui.planet.public") : t("ui.planet.hidden"), txHash });
    } catch (err) {
      if (log) log.textContent = "切換公開狀態失敗: " + translateContractError(err);
    }
  };
}

if (el("btnBuildOrUpgradeShipyard")) {
  el("btnBuildOrUpgradeShipyard").onclick = async () => {
    const log = el("industryLog");
    try {
      const planetId = BigInt(el("indPlanetId").value.trim());
      const tier = Number(el("shipyardTargetTier").value);
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "buildOrUpgradeShipyard", args: [planetId, tier] });
      const txHash = await sendTx(getContract("shipyard"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `星球 #${planetId} 船廠已達 Lv.${tier} (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "建造／升級船廠失敗: " + translateContractError(err);
    }
  };
}

if (el("btnShipyardBuildShip")) {
  el("btnShipyardBuildShip").onclick = async () => {
    const log = el("industryLog");
    try {
      const planetId = BigInt(el("indPlanetId").value.trim());
      const fleetId = BigInt(el("shipBuildFleetId").value.trim());
      const hullModelId = Number(el("shipHullModelSelect").value);
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "buildShipAtShipyard", args: [planetId, fleetId, hullModelId] });
      const txHash = await sendTx(getContract("shipyard"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `船廠造船完成（型號 #${hullModelId} 入編艦隊 #${fleetId}, tx=${txHash}, status=${receipt.status}）`;
    } catch (err) {
      if (log) log.textContent = "船廠造船失敗: " + translateContractError(err);
    }
  };
}

if (el("btnDismantleShip")) {
  el("btnDismantleShip").onclick = async () => {
    const log = el("industryLog");
    try {
      const fleetId = BigInt(el("dismantleFleetId").value.trim());
      const unitId = BigInt(el("dismantleUnitId").value.trim());
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "dismantleShip", args: [fleetId, unitId] });
      const txHash = await sendTx(getContract("shipyard"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `拆船完成（unitId=${unitId}, tx=${txHash}, status=${receipt.status}）`;
    } catch (err) {
      if (log) log.textContent = "拆船失敗: " + translateContractError(err);
    }
  };
}

if (el("btnMothballFleet")) {
  el("btnMothballFleet").onclick = async () => {
    const log = el("industryLog");
    try {
      const fleetId = BigInt(el("mothballFleetId").value.trim());
      const data = encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "mothballFleet", args: [fleetId] });
      const txHash = await sendTx(getContract("fsm"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = formatCopilotNotice("copilot.mothballSuccess", { fleetId, txHash });
    } catch (err) {
      if (log) log.textContent = "封存艦隊失敗: " + translateContractError(err);
    }
  };
}

if (el("btnUnmothballFleet")) {
  el("btnUnmothballFleet").onclick = async () => {
    const log = el("industryLog");
    try {
      const fleetId = BigInt(el("mothballFleetId").value.trim());
      const data = encodeFunctionData({ abi: FSM_MOTH_U08_ABI, functionName: "unmothballFleet", args: [fleetId] });
      const txHash = await sendTx(getContract("fsm"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `艦隊 #${fleetId} 已解封 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "解封艦隊失敗: " + translateContractError(err);
    }
  };
}

if (el("btnFillOrder")) {
  el("btnFillOrder").onclick = async () => {
    const log = el("marketLog");
    try {
      const orderId = BigInt(el("orderFillId").value.trim());
      const fillAmt = BigInt(el("orderFillAmount").value.trim());
      const data = encodeFunctionData({ abi: ORDERBOOK_U08_ABI, functionName: "fillOrder", args: [orderId, fillAmt, 1500] });
      const txHash = await sendTx(getContract("market"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `吃單成交（Order #${orderId} x ${fillAmt}, tx=${txHash}, status=${receipt.status}）`;
    } catch (err) {
      if (log) log.textContent = "吃單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnCancelOrder")) {
  el("btnCancelOrder").onclick = async () => {
    const log = el("marketLog");
    try {
      const orderId = BigInt(el("orderFillId").value.trim());
      const data = encodeFunctionData({ abi: ORDERBOOK_U08_ABI, functionName: "cancelOrder", args: [orderId] });
      const txHash = await sendTx(getContract("market"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已撤銷掛單 #${orderId} (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "撤單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnListShip")) {
  el("btnListShip").onclick = async () => {
    const log = el("shipMarketLog");
    try {
      const fleetId = BigInt(el("shipListFleetId").value.trim());
      const unitId = BigInt(el("shipListUnitId").value.trim());
      const priceWei = parseFuel(el("shipListPriceFuel").value.trim());
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "listShip", args: [fleetId, unitId, priceWei] });
      const txHash = await sendTx(getContract("shipyard"), data, "0x7a120");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `船艦掛單成功（unitId=${unitId}, 售價 ${formatFuel(priceWei)}, tx=${txHash}, status=${receipt.status}）`;
    } catch (err) {
      if (log) log.textContent = "船艦掛單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnBuyShip")) {
  el("btnBuyShip").onclick = async () => {
    const log = el("shipMarketLog");
    try {
      const listingId = BigInt(el("shipMarketListingId").value.trim());
      const buyerFleetId = BigInt(el("shipBuyTargetFleetId").value.trim());
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "buyShip", args: [listingId, buyerFleetId] });
      const txHash = await sendTx(getContract("shipyard"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `船艦成交（Listing #${listingId} → 艦隊 #${buyerFleetId}, tx=${txHash}, status=${receipt.status}）`;
    } catch (err) {
      if (log) log.textContent = "船艦購買失敗: " + translateContractError(err);
    }
  };
}

if (el("btnCancelShipListing")) {
  el("btnCancelShipListing").onclick = async () => {
    const log = el("shipMarketLog");
    try {
      const listingId = BigInt(el("shipMarketListingId").value.trim());
      const data = encodeFunctionData({ abi: SHIPYARD_U08_ABI, functionName: "cancelShipListing", args: [listingId] });
      const txHash = await sendTx(getContract("shipyard"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已撤銷船艦掛單 #${listingId} (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "撤銷船艦掛單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnListPlanet")) {
  el("btnListPlanet").onclick = async () => {
    const log = el("planetMarketLog");
    try {
      const planetId = BigInt(el("pmPlanetId").value.trim());
      const priceWei = parseFuel(el("pmPriceFuel").value.trim());
      const data = encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "listPlanet", args: [planetId, priceWei] });
      const txHash = await sendTx(getContract("planetMarket"), data, "0x7a120");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `星球 #${planetId} 非託管掛單完成（售價 ${formatFuel(priceWei)}, tx=${txHash}, status=${receipt.status}）`;
    } catch (err) {
      if (log) log.textContent = "星球掛單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnBuyPlanet")) {
  el("btnBuyPlanet").onclick = async () => {
    const log = el("planetMarketLog");
    try {
      const listingId = BigInt(el("pmListingId").value.trim());
      const minLevel = Number(el("pmMinShipyardLevel").value.trim() || "0");
      const data = encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "buyPlanet", args: [listingId, minLevel] });
      const txHash = await sendTx(getContract("planetMarket"), data, "0x927c0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `星球整包成交（Listing #${listingId}, minShipyardLv=${minLevel}, tx=${txHash}, status=${receipt.status}）`;
    } catch (err) {
      if (log) log.textContent = "星球購買失敗: " + translateContractError(err);
    }
  };
}

if (el("btnCancelPlanetListing")) {
  el("btnCancelPlanetListing").onclick = async () => {
    const log = el("planetMarketLog");
    try {
      const listingId = BigInt(el("pmListingId").value.trim());
      const data = encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "cancelPlanetListing", args: [listingId] });
      const txHash = await sendTx(getContract("planetMarket"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已撤銷星球掛單 #${listingId} (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "撤銷星球掛單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnPrunePlanetListing")) {
  el("btnPrunePlanetListing").onclick = async () => {
    const log = el("planetMarketLog");
    try {
      const listingId = BigInt(el("pmListingId").value.trim());
      const data = encodeFunctionData({ abi: PLANET_MARKET_U08_ABI, functionName: "pruneListing", args: [listingId] });
      const txHash = await sendTx(getContract("planetMarket"), data, "0x493e0");
      const receipt = await waitForReceipt(txHash);
      if (log) log.textContent = `已清理殭屍掛單 #${listingId} (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      if (log) log.textContent = "清理殭屍單失敗: " + translateContractError(err);
    }
  };
}

["indTargetPublic", "shipyardTargetTier", "orderAmount", "orderFillAmount", "shipListPriceFuel", "pmPlanetId", "pmPriceFuel", "pmMinShipyardLevel"].forEach((id) => {
  if (el(id)) el(id).addEventListener("input", () => refreshAllActionGuards());
  if (el(id)) el(id).addEventListener("change", () => refreshAllActionGuards());
});

refreshAllActionGuards();

// --- S-16: zh-TW.json DOM hydration & [輔助駕駛] plaintext exposure / outcome helpers ---
(function hydrateS16Strings() {
  if (typeof document === "undefined") return;
  document.querySelectorAll("[data-i18n]").forEach((node) => {
    const key = node.getAttribute("data-i18n");
    if (key) node.textContent = t(key);
  });
  if (typeof window !== "undefined") {
    window.lastmoorStrings = { t, formatCopilotNotice, formatPlaintextExposureNotice, formatTutorialStep4 };
  }
})();
