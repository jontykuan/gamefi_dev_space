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
  { sig: "ListingNotActive(uint256)", msg: "此 Deed 掛單已成交或已撤銷。" },
  { sig: "NotListingSeller(address,address)", msg: "只有掛單賣方本人可撤銷此 Deed 掛單。" },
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

export function generateRandomSalt() {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  let hex = "0x";
  for (const b of bytes) hex += b.toString(16).padStart(2, "0");
  return BigInt(hex).toString();
}

function toBytes32Hex(val) {
  const trimmed = String(val).trim();
  const bn = trimmed.startsWith("0x") ? BigInt(trimmed) : BigInt(trimmed);
  return `0x${bn.toString(16).padStart(64, "0")}`;
}

async function rpc(method, params = []) {
  const url = el("rpc").value.trim();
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
  const fsmAddr = el("fsmContract").value.trim();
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

el("btnPresetBase").onclick = () => {
  el("rpc").value = PRESETS.baseSepolia.rpc;
  el("radarContract").value = PRESETS.baseSepolia.radar;
  el("fsmContract").value = PRESETS.baseSepolia.fsm;
  el("pioneerContract").value = PRESETS.baseSepolia.pioneer;
  el("hasherContract").value = PRESETS.baseSepolia.hasher;
  el("explorationContract").value = PRESETS.baseSepolia.exploration;
  el("fuelContract").value = PRESETS.baseSepolia.fuel;
  el("infraContract").value = PRESETS.baseSepolia.infra;
  el("marketContract").value = PRESETS.baseSepolia.market;
  el("planetsContract").value = PRESETS.baseSepolia.planets;
};

el("btnPresetAnvil").onclick = () => {
  el("rpc").value = PRESETS.anvilOsaka.rpc;
};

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
    el("connLog").textContent = `已連線 | ChainId=${activeChainId} | Block=${parseInt(blockNum, 16)} | Account=${activeAccount ?? "(唯讀)"}`;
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
    const radarAddr = el("radarContract").value.trim();
    const fsmAddr = el("fsmContract").value.trim();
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
    const radarAddr = el("radarContract").value.trim();
    const fsmAddr = el("fsmContract").value.trim();
    const fleetId = BigInt(el("fleetId").value.trim());
    const pingId = BigInt(el("pingId").value.trim());
    const oldX = BigInt(el("ox").value.trim());
    const oldY = BigInt(el("oy").value.trim());
    const oldZ = BigInt(el("oz").value.trim());
    const oldSalt = el("osalt").value.trim();
    const newX = BigInt(el("nx").value.trim());
    const newY = BigInt(el("ny").value.trim());
    const newZ = BigInt(el("nz").value.trim());
    const newSalt = el("nsalt").value.trim() || generateRandomSalt();
    el("nsalt").value = newSalt;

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
    const explorationAddr = el("explorationContract").value.trim();
    const fuelAddr = el("fuelContract").value.trim();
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
    const infraAddr = el("infraContract").value.trim();
    const planetsAddr = el("planetsContract").value.trim();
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
    const infraAddr = el("infraContract").value.trim();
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
    const marketAddr = el("marketContract").value.trim();
    const fuelAddr = el("fuelContract").value.trim();
    const planetId = BigInt(el("marketPlanetId").value.trim());
    const resourceId = Number(el("orderResourceId").value.trim());
    const amount = BigInt(el("orderAmount").value.trim());
    const pricePerUnitFuel = BigInt(el("orderPriceFuel").value.trim());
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
  const pioneerAddr = el("pioneerContract").value.trim();
  const fsmAddr = el("fsmContract").value.trim();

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
    const pioneerAddr = el("pioneerContract").value.trim();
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
    const pioneerAddr = el("pioneerContract").value.trim();
    const hasherAddr = el("hasherContract").value.trim();
    const fsmAddr = el("fsmContract").value.trim();
    const sectorId = Number(el("pioneerSector").value.trim());
    const x = Number(el("px").value.trim());
    const y = Number(el("py").value.trim());
    const z = Number(el("pz").value.trim());
    const saltDec = generateRandomSalt();
    const saltHex = toBytes32Hex(saltDec);

    const hashRaw = await ethCall(
      hasherAddr,
      encodeFunctionData({ abi: HASHER_ABI, functionName: "hashCoord", args: [x, y, z, saltHex] })
    );
    const coordHash = decodeFunctionResult({ abi: HASHER_ABI, functionName: "hashCoord", data: hashRaw });

    const data = encodeFunctionData({
      abi: PIONEER_ABI,
      functionName: "mintPioneerShip",
      args: [sectorId, coordHash],
    });
    const txHash = await sendTx(pioneerAddr, data, "0x927c0");
    const receipt = await waitForReceipt(txHash);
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
    const radarAddr = el("radarContract").value.trim();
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
    const lensAddr = el("lensContract").value.trim();
    if (!lensAddr) throw new Error("請先填入 GameLens 合約地址");
    const raw = await ethCall(
      lensAddr,
      encodeFunctionData({ abi: GAME_LENS_S09_ABI, functionName: "getDeedValuation" })
    );
    const dv = decodeFunctionResult({ abi: GAME_LENS_S09_ABI, functionName: "getDeedValuation", data: raw });
    log.textContent = formatDeedValuation(dv);
  } catch (err) {
    log.textContent = "查詢 Deed 估值失敗: " + translateContractError(err);
  }
}

async function queryLensPendingYields() {
  const log = el("lensYieldLog");
  try {
    const lensAddr = el("lensContract").value.trim();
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
    const lensAddr = el("lensContract").value.trim();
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
    const lensAddr = el("lensContract").value.trim();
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
      const fsmAddr = el("fsmContract").value.trim();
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
      const deedMarketAddr = el("deedMarketContract").value.trim();
      const deedNftAddr = el("deedNftContract").value.trim();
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
      if (appRec.status !== "0x1") throw new Error("Deed NFT approve 失敗");

      log.textContent = `正在送出 listDeed (deedTokenId=${deedTokenId}, price=${formatFuelWei(priceFuel)})...`;
      const listData = encodeFunctionData({
        abi: DEED_MARKET_ABI,
        functionName: "listDeed",
        args: [deedTokenId, priceFuel],
      });
      const txHash = await sendTx(deedMarketAddr, listData, "0x61a80");
      const receipt = await waitForReceipt(txHash);
      log.textContent = `Deed #${deedTokenId} 掛單已確認 (tx=${txHash}, status=${receipt.status})`;
    } catch (err) {
      log.textContent = "Deed 掛單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnGetDeedListing")) {
  el("btnGetDeedListing").onclick = async () => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = el("deedMarketContract").value.trim();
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
      log.textContent = "查詢 Deed 掛單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnBuyDeed")) {
  el("btnBuyDeed").onclick = async () => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = el("deedMarketContract").value.trim();
      const fuelAddr = el("fuelContract").value.trim();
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
      log.textContent = `吃單買入 Deed #${l.deedTokenId} 已確認 (tx=${txHash}, status=${receipt.status})`;
      queryLensDeedValuation().catch(() => {});
    } catch (err) {
      log.textContent = "Deed 吃單失敗: " + translateContractError(err);
    }
  };
}

if (el("btnCancelDeed")) {
  el("btnCancelDeed").onclick = async () => {
    const log = el("deedMarketLog");
    try {
      const deedMarketAddr = el("deedMarketContract").value.trim();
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
      log.textContent = "撤銷 Deed 掛單失敗: " + translateContractError(err);
    }
  };
}

// --- 7. PaymentEscrow (S-09h: createEscrow / releaseEscrow / refundEscrow / getEscrow) ---
if (el("btnCreateEscrow")) {
  el("btnCreateEscrow").onclick = async () => {
    const log = el("escrowLog");
    try {
      const escrowAddr = el("escrowContract").value.trim();
      const fuelAddr = el("fuelContract").value.trim();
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
      const escrowAddr = el("escrowContract").value.trim();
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
      const escrowAddr = el("escrowContract").value.trim();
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
      const escrowAddr = el("escrowContract").value.trim();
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
    const rpcUrl = el("rpc")?.value?.trim() || "https://sepolia.base.org";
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
      rpcUrls: [el("rpc")?.value?.trim() || "https://sepolia.base.org"],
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
