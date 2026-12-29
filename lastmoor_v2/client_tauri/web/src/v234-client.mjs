/**
 * Lastmoor v2.3.9 — Hardened Live EVM JSON-RPC / EIP-1193 Contract Wiring (MUSE Red-Team Remediated)
 * Fixes verified against Solidity contracts & Foundry `cast calldata`:
 *  - Exact parameter ordering for dock(fleetId,planetId,hours), shipyardRepairShip(shipId,planetId), settleMining(fleetId)
 *  - Full encodeInitiateMove & sendInitiateMove with payable escrow support
 *  - Payable buyAsset(listingId) reading listings(id) and attaching exact ETH msg.value when payMode === 0
 *  - Real on-chain hydration for Fleet, Ships, DockSession, Open Orders, Secondary Listings, AxisDemand
 *  - selfFinalize removed from PAUSE_EXEMPT_ACTIONS (matches NavigationEngine.sol whenNotPaused)
 *  - FailClosedTxLock distinguishes DEMO_OK vs live CONFIRMED
 */
import { ABIS, ABI_MANIFEST_HASH } from "./abi/index.mjs";

export const BN254_FR = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001n;
export const PRE_BROADCAST_TIMEOUT_MS = 12_000;
export const ONE_E18 = 10n ** 18n;

export const NOIR_H1_VECTOR = {
  coord: [32771, 32769, 32775],
  salt: "0x" + (987654321n).toString(16).padStart(64, "0"),
  expectedHash: "0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4",
};

// Foundry `cast sig` verified 4-byte selectors
export const SELECTORS = {
  gameTime: "0xa5d1c0c0",
  paused: "0x5c975abb",
  modules: "0xb0b6cc1a",
  hashCoord: "0xba8add11",

  ownerFleetId: "0xf3cdc680",
  getFleet: "0xf9740c75",
  setRadarDelegate: "0xeb95fecb",
  mintPioneer: "0x5aaa43ee",

  balanceOf: "0x00fdd58e",
  axisDemand: "0x910f3e8f",
  quoteAxisFuel: "0x8509e706",
  loadCargoFromWallet: "0xa0c60a9d",
  unloadCargoToWallet: "0xa98b9089",

  nextShipId: "0x43cc088f",
  ownerOf: "0x6352211e",
  getShip: "0x4025b22d",
  hasDisabledActiveShip: "0x1a2760c8",
  fleetDurabilityBps: "0x0baaf576",
  emergencyRepairShip: "0x7ab0b051",
  shipyardRepairShip: "0x078df9d6",
  buildShipAtShipyard: "0x62a96c92",

  useRepairKit: "0xbc2a3d1b",
  useShieldCell: "0xe46324b9",
  craftConsumable: "0xd2d908e9",

  joinPortRepair: "0x586e663b",
  claimPortRepair: "0xe2819629",
  epochFleetWeight: "0x9a9c7fae",
  epochFleetClaimed: "0x83077c80",
  upgradeFuelExtractor: "0x7f03530c",
  settlePlanetFuel: "0x66f6aebc",
  craftTowBeacon: "0xe5fd4671",

  initiateMove: "0x3bbb00a7",
  keeperTipWei: "0xbc4dac15",
  hasPendingMove: "0x525998a8",
  pendingMoves: "0x7bb3b6ee",
  quoteMoveFuel: "0xf7664f65",
  completeMove: "0x53412070",
  selfFinalize: "0x0dd83192",
  cancelStaleEscrow: "0x594cbc82",

  scanSector: "0x8c8c0f10",
  getLastScan: "0x4500937a",
  lastScanAt: "0x1d991766",
  activeChallengeForTarget: "0x9a3b3979",
  challengeScannedTarget: "0x571d0787",
  challengeTarget: "0xc53d0d77",
  escapeChallenge: "0x016f268a",
  activateTowBeacon: "0x90ff6094",
  completeTow: "0xa96afeee",
  respondRadarPing: "0xaebf85f3",
  challenges: "0x8f1d3776",

  commitFormation: "0xdcb71bd8",
  revealFormation: "0x1dca57ec",
  settleCombatBatch: "0xd6d1693b",
  resolveTimeout: "0x292f3da5",
  computeCommitHash: "0x2abeb4d1",

  nextSectorOrderId: "0xa0fc1757",
  sectorOrders: "0x6795f86f",
  nextDeepSpaceOrderId: "0x8d97ec56",
  deepSpaceOrders: "0x6d185433",
  createSectorOrder: "0xdac559f5",
  fillSectorOrder: "0x4ce97bf3",
  cancelSectorOrder: "0xc0710692",
  createDeepSpaceOrder: "0x722fdf79",
  fillDeepSpaceOrder: "0x82891214",
  cancelDeepSpaceOrder: "0xedd22b85",

  nextPlanetId: "0xc16bedad",
  getDockSession: "0x09a90c90",
  dock: "0xb0a24aff",
  undock: "0x831a161c",
  upgradeBuilding: "0x43ce0b32",
  startMining: "0xc062c90b",
  startRefining: "0x02f4b359",
  settleMining: "0x408173ea",
  setPlanetTaxes: "0x4ff8b327",
  depositPlanetFuel: "0x9f0e211c",
  claimPlanetAutoMine: "0x7f6f98c8",

  nextListingId: "0xaaccf1ec",
  listings: "0xde74e57b",
  buyAsset: "0x110d35b8",
  listAsset: "0x57fd051e",
  cancelListing: "0x305a67a8",
  withdrawEth: "0xa0ef91df",
  pendingEth: "0xbeae30f5",

  // v2.5.0 GM & Silentport Dispatch verified selectors (Foundry cast sig)
  isGM: "0x3a0995e9",
  setGM: "0xb9592e92",
  gm: "0xc0129d43",
  dispatchShipToPort: "0x435ffabb",
  settlePortDispatch: "0xb572b8e4",
  recallShipFromPort: "0xc56a0094",
  isFleetBlockedByPortDispatch: "0xab29437b",
  pendingPortDispatchFuel: "0x730bff16",
  portDispatches: "0x9ee39302",
  gmForceRecallPortDispatch: "0xc07d3344",
  gmGrantFuel: "0xba523e90",
  gmResetFleetCoord: "0x0bdcf93c",
  gmForceFinalizePendingMove: "0xbee95bbf",
  gmForceRefundBattle: "0xffbc3af4",
  gmForceCancelSectorOrder: "0xcecdfa46",
  gmForceCancelDeepSpaceOrder: "0xd35c6404",
  gmForceUnstakeShip: "0xba1975ad",
  gmForceCompleteTow: "0x1ff84b69",
};

export const ALL_18_MODULES = [
  "FLEET_REGISTRY",
  "SHIP_REGISTRY",
  "NAVIGATION_ENGINE",
  "PLANET_MANAGER",
  "FUEL_ECONOMY",
  "COMBAT_RADAR",
  "COMBAT_ENGINE",
  "MARKET_EXCHANGE",
  "MINING_STAKE_MANAGER",
  "ITEM_CONSUMABLES",
  "EQUIPMENT_AND_STATIONS",
  "ASSET_MARKETPLACE",
  "RESOURCE_VAULT",
  "DRAND_BEACON",
  "SPAWN_VERIFIER",
  "MOVE_ABS_VERIFIER",
  "RADAR_EVADE_VERIFIER",
  "POSEIDON2_HASHER",
];

// Matches Solidity contracts strictly: selfFinalize has `whenNotPaused`, so ONLY these 3 are pause-exempt!
export const PAUSE_EXEMPT_ACTIONS = new Set([
  "NavigationEngine.cancelStaleEscrow",
  "MarketExchange.cancelSectorOrder",
  "MarketExchange.cancelDeepSpaceOrder",
]);

export const POSEIDON2_GATED_ACTIONS = new Set([
  "FleetRegistry.mintPioneer",
  "NavigationEngine.initiateMove",
  "CombatRadar.respondRadarPing",
  "CombatRadar.challengeTarget",
  "MarketExchange.createDeepSpaceOrder",
]);

// ─── STRICT PRE-FLIGHT INPUT VALIDATION ──────────────────────────────────────
export function assertValidAddress(addr, field = "address") {
  if (typeof addr !== "string" || !/^0x[0-9a-fA-F]{40}$/.test(addr.trim())) {
    throw new Error(`INVALID_${field.toUpperCase()}: must be 0x + 40 hex chars`);
  }
  if (/^0x0{40}$/i.test(addr.trim())) {
    throw new Error(`ZERO_${field.toUpperCase()}_FORBIDDEN`);
  }
  return addr.trim();
}

export function assertPositiveInt(val, field = "value", max = Number.MAX_SAFE_INTEGER) {
  if (val === "" || val === null || val === undefined || typeof val === "boolean") {
    throw new Error(`EMPTY_${field.toUpperCase()}`);
  }
  const n = Number(val);
  if (!Number.isInteger(n) || n <= 0 || n > max) {
    throw new Error(`INVALID_${field.toUpperCase()}: must be integer in [1, ${max}]`);
  }
  return n;
}

export function assertNonNegativeInt(val, field = "value", max = Number.MAX_SAFE_INTEGER) {
  if (val === "" || val === null || val === undefined || typeof val === "boolean") {
    throw new Error(`EMPTY_${field.toUpperCase()}`);
  }
  const n = Number(val);
  if (!Number.isInteger(n) || n < 0 || n > max) {
    throw new Error(`INVALID_${field.toUpperCase()}: must be integer in [0, ${max}]`);
  }
  return n;
}

export function assertValidCoord(coord, field = "coord") {
  if (!Array.isArray(coord) || coord.length !== 3) {
    throw new Error(`INVALID_${field.toUpperCase()}: must be [x, y, z]`);
  }
  return coord.map((v, i) => {
    if (v === "" || v === null || v === undefined || typeof v === "boolean") {
      throw new Error(`EMPTY_${field.toUpperCase()}_${i}`);
    }
    const n = Number(v);
    if (!Number.isInteger(n) || n < 0 || n > 65535) {
      throw new Error(`OUT_OF_RANGE_${field.toUpperCase()}_${i}: must be integer in [0, 65535]`);
    }
    return n;
  });
}

export function assertValidSalt(saltHex, field = "salt") {
  if (typeof saltHex !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(saltHex.trim())) {
    throw new Error(`INVALID_${field.toUpperCase()}: must be 0x + 64 hex chars`);
  }
  const v = BigInt(saltHex.trim());
  if (v === 0n || v >= BN254_FR) {
    throw new Error(`OUT_OF_FIELD_${field.toUpperCase()}`);
  }
  return saltHex.trim().toLowerCase();
}

export function assertRangeMode(mode) {
  if (mode === "" || mode === null || mode === undefined) throw new Error("EMPTY_RANGE_MODE");
  const n = Number(mode);
  if (n !== 0 && n !== 1) throw new Error("INVALID_RANGE_MODE: must be 0 or 1");
  return n;
}

export function assertMinTier(tier) {
  if (tier === "" || tier === null || tier === undefined) throw new Error("EMPTY_MIN_TIER");
  const n = Number(tier);
  if (!Number.isInteger(n) || n < 1 || n > 3) throw new Error("INVALID_MIN_TIER: must be 1, 2, or 3");
  return n;
}

// ─── ABI WORD ENCODING / DECODING ────────────────────────────────────────────
export function padUint(v) {
  const n = BigInt(v);
  if (n < 0n) throw new Error(`NEGATIVE_UINT:${v}`);
  return n.toString(16).padStart(64, "0");
}

export function padAddr(addr) {
  const clean = String(addr || "").toLowerCase().replace(/^0x/, "");
  if (!/^[0-9a-f]{40}$/.test(clean)) throw new Error(`INVALID_ADDRESS:${addr}`);
  return clean.padStart(64, "0");
}

export function padBytes32(hex) {
  const clean = String(hex || "").toLowerCase().replace(/^0x/, "");
  if (!/^[0-9a-f]{1,64}$/.test(clean)) throw new Error(`INVALID_BYTES32:${hex}`);
  return clean.padStart(64, "0");
}

export function encodeDynamicBytes(hexOrBytes) {
  let clean = "";
  if (hexOrBytes instanceof Uint8Array || Array.isArray(hexOrBytes)) {
    clean = Array.from(hexOrBytes, (b) => Number(b).toString(16).padStart(2, "0")).join("");
  } else {
    clean = String(hexOrBytes || "").toLowerCase().replace(/^0x/, "");
  }
  if (clean.length % 2 !== 0 || (clean.length > 0 && !/^[0-9a-f]+$/.test(clean))) {
    throw new Error("INVALID_DYNAMIC_BYTES");
  }
  const byteLen = clean.length / 2;
  const paddedLen = Math.ceil(byteLen / 32) * 64;
  return padUint(byteLen) + clean.padEnd(paddedLen, "0");
}

export function decodeWordUint(rawHex, wordIndex = 0) {
  const clean = String(rawHex || "0x").replace(/^0x/, "");
  const slice = clean.slice(wordIndex * 64, (wordIndex + 1) * 64);
  if (!slice) return 0n;
  return BigInt("0x" + slice);
}

export function decodeWordAddr(rawHex, wordIndex = 0) {
  const clean = String(rawHex || "0x").replace(/^0x/, "");
  const slice = clean.slice(wordIndex * 64, (wordIndex + 1) * 64);
  if (slice.length < 64) return "0x0000000000000000000000000000000000000000";
  return "0x" + slice.slice(24);
}

export function decodeWordBytes32(rawHex, wordIndex = 0) {
  const clean = String(rawHex || "0x").replace(/^0x/, "");
  const slice = clean.slice(wordIndex * 64, (wordIndex + 1) * 64);
  if (slice.length < 64) return "0x" + "0".repeat(64);
  return "0x" + slice;
}

export function encodeSingleUint(selector, val) {
  return selector + padUint(val);
}

export function encodeTwoUints(selector, a, b) {
  return selector + padUint(a) + padUint(b);
}

export function encodeThreeUints(selector, a, b, c) {
  return selector + padUint(a) + padUint(b) + padUint(c);
}

export function encodeSingleAddr(selector, addr) {
  return selector + padAddr(addr);
}

export function encodeScanSector(scannerFleetId, scanCenter, rangeMode, minTier) {
  return (
    SELECTORS.scanSector +
    padUint(scannerFleetId) +
    padUint(scanCenter[0]) +
    padUint(scanCenter[1]) +
    padUint(scanCenter[2]) +
    padUint(rangeMode) +
    padUint(minTier)
  );
}

export function encodeChallengeScannedTarget(scannerFleetId, targetFleetId) {
  return SELECTORS.challengeScannedTarget + padUint(scannerFleetId) + padUint(targetFleetId);
}

export function encodeChallengeTarget(scannerFleetId, targetAddr, scannerCoord, scannerSalt, targetCoord) {
  return (
    SELECTORS.challengeTarget +
    padUint(scannerFleetId) +
    padAddr(targetAddr) +
    padUint(scannerCoord[0]) +
    padUint(scannerCoord[1]) +
    padUint(scannerCoord[2]) +
    padBytes32(scannerSalt) +
    padUint(targetCoord[0]) +
    padUint(targetCoord[1]) +
    padUint(targetCoord[2])
  );
}

export function encodeHashCoord(coord, saltHex) {
  return SELECTORS.hashCoord + padUint(coord[0]) + padUint(coord[1]) + padUint(coord[2]) + padBytes32(saltHex);
}

export function encodeBalanceOf(account, resourceId) {
  return SELECTORS.balanceOf + padAddr(account) + padUint(resourceId);
}

export function encodeOwnerFleetId(account) {
  return SELECTORS.ownerFleetId + padAddr(account);
}

export function encodeQuoteMoveFuel(deltaCoord) {
  return SELECTORS.quoteMoveFuel + padUint(deltaCoord[0]) + padUint(deltaCoord[1]) + padUint(deltaCoord[2]);
}

/**
 * Exact ABI encoder for NavigationEngine.initiateMove(
 *   uint256 fleetId, bytes proof, bytes32 newCoordHash, uint64 newSectorId,
 *   uint32[3] absDelta, MoveExploreIntent intent (10 static words), bytes sig
 * )
 * Head occupies 18 words (576 bytes = 0x240):
 *  word 0: fleetId
 *  word 1: offset to proof (= 576)
 *  word 2: newCoordHash
 *  word 3: newSectorId
 *  words 4..6: absDelta[0..2]
 *  words 7..16: intent tuple (10 static fields)
 *  word 17: offset to sig (= 576 + proofEncodedBytesLen)
 */
export function encodeInitiateMove({ fleetId, proof, newCoordHash, newSectorId, absDelta, intent = null, sig = "0x" }) {
  const zeroAddr = "0x0000000000000000000000000000000000000000";
  const zeroB32 = "0x" + "0".repeat(64);
  const it = intent || {
    account: zeroAddr,
    fleetId: 0,
    moveNonce: 0,
    targetCoordHash: zeroB32,
    allowedSteps: 0,
    maxFuelCost: 0,
    maxGasPrice: 0,
    maxEscrowWei: 0,
    drandTargetOffset: 0,
    deadline: 0,
  };
  const proofEnc = encodeDynamicBytes(proof);
  const sigEnc = encodeDynamicBytes(sig);
  const headBytes = 18 * 32; // 576
  const proofOffset = headBytes;
  const sigOffset = headBytes + proofEnc.length / 2;

  const head =
    padUint(fleetId) +
    padUint(proofOffset) +
    padBytes32(newCoordHash) +
    padUint(newSectorId) +
    padUint(absDelta[0]) +
    padUint(absDelta[1]) +
    padUint(absDelta[2]) +
    padAddr(it.account || zeroAddr) +
    padUint(it.fleetId ?? 0) +
    padUint(it.moveNonce ?? 0) +
    padBytes32(it.targetCoordHash || zeroB32) +
    padUint(it.allowedSteps ?? 0) +
    padUint(it.maxFuelCost ?? 0) +
    padUint(it.maxGasPrice ?? 0) +
    padUint(it.maxEscrowWei ?? 0) +
    padUint(it.drandTargetOffset ?? 0) +
    padUint(it.deadline ?? 0) +
    padUint(sigOffset);

  return SELECTORS.initiateMove + head + proofEnc + sigEnc;
}

export function encodeComputeCommitHash(challengeId, sideOwner, sortedShipIds, saltHex) {
  const head = padUint(challengeId) + padAddr(sideOwner) + padUint(128) + padBytes32(saltHex);
  const tail = padUint(sortedShipIds.length) + sortedShipIds.map(padUint).join("");
  return SELECTORS.computeCommitHash + head + tail;
}

export function encodeCommitFormation(challengeId, sortedShipIds, commitHashHex) {
  const head = padUint(challengeId) + padUint(96) + padBytes32(commitHashHex);
  const tail = padUint(sortedShipIds.length) + sortedShipIds.map(padUint).join("");
  return SELECTORS.commitFormation + head + tail;
}

export function encodeRevealFormation(challengeId, permIndices, saltHex) {
  const head = padUint(challengeId) + padUint(96) + padBytes32(saltHex);
  const tail = padUint(permIndices.length) + permIndices.map(padUint).join("");
  return SELECTORS.revealFormation + head + tail;
}

export function encodeCreateSectorOrder(fleetId, sellResId, sellAmtWei, buyResId, buyAmtWei) {
  return (
    SELECTORS.createSectorOrder +
    padUint(fleetId) +
    padUint(sellResId) +
    padUint(sellAmtWei) +
    padUint(buyResId) +
    padUint(buyAmtWei)
  );
}

export function encodeCreateDeepSpaceOrder(fleetId, coord, saltHex, sellResId, sellAmtWei, buyResId, buyAmtWei) {
  return (
    SELECTORS.createDeepSpaceOrder +
    padUint(fleetId) +
    padUint(coord[0]) +
    padUint(coord[1]) +
    padUint(coord[2]) +
    padBytes32(saltHex) +
    padUint(sellResId) +
    padUint(sellAmtWei) +
    padUint(buyResId) +
    padUint(buyAmtWei)
  );
}

export function encodeMintPioneer(proof, coordHash) {
  const proofEnc = encodeDynamicBytes(proof);
  return SELECTORS.mintPioneer + padUint(64) + padBytes32(coordHash) + proofEnc;
}

export function encodeRespondRadarPing(challengeId, proof) {
  const proofEnc = encodeDynamicBytes(proof);
  return SELECTORS.respondRadarPing + padUint(challengeId) + padUint(64) + proofEnc;
}

export function encodeListAsset(nft, tokenId, priceWei, payMode) {
  return (
    SELECTORS.listAsset +
    padAddr(nft) +
    padUint(tokenId) +
    padUint(priceWei) +
    padUint(payMode)
  );
}

// ─── UNIFIED JSON-RPC PROVIDER ADAPTER ───────────────────────────────────────
export function createJsonRpcProvider(rpcUrl) {
  let reqId = 1;
  return {
    isDirectRpc: true,
    rpcUrl,
    async request({ method, params = [] }) {
      const res = await fetch(rpcUrl, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: reqId++, method, params }),
      });
      if (!res.ok) throw new Error(`RPC_HTTP_${res.status}`);
      const body = await res.json();
      if (body.error) {
        const msg = body.error.data
          ? `${body.error.message} (${typeof body.error.data === "string" ? body.error.data : JSON.stringify(body.error.data)})`
          : body.error.message;
        throw new Error(`RPC_ERROR:${msg}`);
      }
      return body.result;
    },
  };
}

export async function ethCall(provider, to, data) {
  return provider.request({ method: "eth_call", params: [{ to, data }, "latest"] });
}

export async function sendTxAndWaitReceipt({ provider, from, to, data, value = undefined, gas = undefined, gasCap = 5_000_000, pollMs = 150, timeoutMs = 20_000 }) {
  const baseTx = value ? { from, to, data, value } : { from, to, data };
  let resolvedGas = gas;
  if (!resolvedGas) {
    try {
      const estHex = await provider.request({ method: "eth_estimateGas", params: [baseTx] });
      const est = Number(BigInt(estHex));
      const padded = Math.max(21_000, Math.ceil(est * 1.25));
      if (padded > gasCap) {
        throw new Error(`GAS_ESTIMATE_EXCEEDS_CAP:${padded}>${gasCap}`);
      }
      resolvedGas = "0x" + padded.toString(16);
    } catch (estErr) {
      const msg = String(estErr?.message || estErr);
      if (msg.startsWith("GAS_ESTIMATE_EXCEEDS_CAP:")) throw estErr;
      if (/method not found|unsupported method|not implemented/i.test(msg)) {
        resolvedGas = "0x4c4b40";
      } else if (/revert|execution reverted|panic|custom error|invalid opcode|insufficient funds/i.test(msg)) {
        throw new Error(`GAS_ESTIMATE_REVERTED:${msg}`);
      } else {
        throw new Error(`GAS_ESTIMATE_FAILED:${msg}`);
      }
    }
  }
  const txObj = { ...baseTx, gas: resolvedGas };
  const txHash = await provider.request({
    method: "eth_sendTransaction",
    params: [txObj],
  });
  if (!txHash || !/^0x[0-9a-fA-F]{64}$/.test(txHash)) {
    throw new Error(`INVALID_TX_HASH:${txHash}`);
  }
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const receipt = await provider.request({ method: "eth_getTransactionReceipt", params: [txHash] });
    if (receipt) {
      if (receipt.status !== "0x1") {
        throw new Error(`TX_REVERTED:${txHash}`);
      }
      return {
        txHash,
        blockNumber: Number(BigInt(receipt.blockNumber || "0x0")),
        gasUsed: Number(BigInt(receipt.gasUsed || "0x0")),
        logs: receipt.logs || [],
        receipt,
      };
    }
    await new Promise((r) => setTimeout(r, pollMs));
  }
  throw new Error(`TIMEOUT_AFTER_SEND:${txHash}`);
}

// ─── LIVE ON-CHAIN HYDRATION (SHIPS, FLEET, DOCK, ORDERS, LISTINGS) ──────────
export async function fetchLiveWorldState({ provider, manifest, account }) {
  const worldCore = manifest.worldCore;
  const fleetReg = manifest.fleetRegistry || manifest.modules?.FLEET_REGISTRY;
  const shipReg = manifest.shipRegistry || manifest.modules?.SHIP_REGISTRY;
  const navEng = manifest.navigationEngine || manifest.modules?.NAVIGATION_ENGINE;
  const planetMgr = manifest.planetManager || manifest.modules?.PLANET_MANAGER;
  const vault = manifest.resourceVault || manifest.modules?.RESOURCE_VAULT;
  const radar = manifest.combatRadar || manifest.modules?.COMBAT_RADAR;
  const market = manifest.marketExchange || manifest.modules?.MARKET_EXCHANGE;
  const assetMkt = manifest.assetMarketplace || manifest.modules?.ASSET_MARKETPLACE;
  const hasher = manifest.poseidon2Hasher || manifest.modules?.POSEIDON2_HASHER;
  const fuelEcon = manifest.fuelEconomy || manifest.modules?.FUEL_ECONOMY;

  const [chainHex, gtRaw, pausedRaw, fleetIdRaw, b0, b1, b2, b3, b10, ax0, ax1, ax2, disRaw, h1Raw, isGmRaw] = await Promise.all([
    provider.request({ method: "eth_chainId", params: [] }),
    ethCall(provider, worldCore, SELECTORS.gameTime),
    ethCall(provider, worldCore, SELECTORS.paused),
    ethCall(provider, fleetReg, encodeOwnerFleetId(account)),
    ethCall(provider, vault, encodeBalanceOf(account, 0)),
    ethCall(provider, vault, encodeBalanceOf(account, 1)),
    ethCall(provider, vault, encodeBalanceOf(account, 2)),
    ethCall(provider, vault, encodeBalanceOf(account, 3)),
    ethCall(provider, vault, encodeBalanceOf(account, 10)).catch(() => "0x0"),
    ethCall(provider, vault, encodeSingleUint(SELECTORS.axisDemand, 0)).catch(() => "0x0"),
    ethCall(provider, vault, encodeSingleUint(SELECTORS.axisDemand, 1)).catch(() => "0x0"),
    ethCall(provider, vault, encodeSingleUint(SELECTORS.axisDemand, 2)).catch(() => "0x0"),
    shipReg ? ethCall(provider, shipReg, encodeSingleAddr(SELECTORS.hasDisabledActiveShip, account)).catch(() => "0x0") : Promise.resolve("0x0"),
    hasher ? ethCall(provider, hasher, encodeHashCoord(NOIR_H1_VECTOR.coord, NOIR_H1_VECTOR.salt)) : Promise.resolve(null),
    worldCore && account ? ethCall(provider, worldCore, encodeSingleAddr(SELECTORS.isGM, account)).catch(() => "0x0") : Promise.resolve("0x0"),
  ]);
  const isGM = decodeWordUint(isGmRaw, 0) !== 0n;

  const poseidon2Ok = Boolean(h1Raw && h1Raw.toLowerCase() === NOIR_H1_VECTOR.expectedHash);
  const fleetId = Number(decodeWordUint(fleetIdRaw, 0));
  const normAxis = (raw) => Number((1.0 + Math.min(4.0, Number(decodeWordUint(raw, 0)) / 1000)).toFixed(2));

  // Fleet details, dock session, pending move, radar scan
  let fleetInfo = null;
  let dockedPlanetId = null;
  let lastScan = { scanCenter: [0, 0, 0], expiresAt: 0, targets: [] };
  let lastScanAt = 0;
  let activeChallengeId = 0;
  let hasPendingMove = false;
  let pendingMove = null;
  const gameTimeVal = Number(decodeWordUint(gtRaw, 0));
  const currentEpoch = Math.floor(gameTimeVal / 3600);
  const prevEpoch = currentEpoch > 0 ? currentEpoch - 1 : 0;
  let portRepair = {
    currentEpoch,
    prevEpoch,
    epochEndsInSec: 3600 - (gameTimeVal % 3600),
    joinedCurrentEpoch: false,
    prevEpochWeight: 0n,
    prevEpochClaimed: false,
    claimablePrevEpoch: false,
  };

  if (fleetId > 0) {
    const enc2 = (sel, a, b) => sel + padUint(a) + padUint(b);
    const [fleetRaw, dockRaw, scanRaw, scanAtRaw, chRaw, pendRaw, pmRaw, curW, prevW, prevC] = await Promise.all([
      ethCall(provider, fleetReg, encodeSingleUint(SELECTORS.getFleet, fleetId)).catch(() => null),
      planetMgr ? ethCall(provider, planetMgr, encodeSingleUint(SELECTORS.getDockSession, fleetId)).catch(() => null) : Promise.resolve(null),
      radar ? ethCall(provider, radar, encodeSingleUint(SELECTORS.getLastScan, fleetId)).catch(() => "0x") : Promise.resolve("0x"),
      radar ? ethCall(provider, radar, encodeSingleUint(SELECTORS.lastScanAt, fleetId)).catch(() => "0x0") : Promise.resolve("0x0"),
      radar ? ethCall(provider, radar, encodeSingleUint(SELECTORS.activeChallengeForTarget, fleetId)).catch(() => "0x0") : Promise.resolve("0x0"),
      navEng ? ethCall(provider, navEng, encodeSingleUint(SELECTORS.hasPendingMove, fleetId)).catch(() => "0x0") : Promise.resolve("0x0"),
      navEng ? ethCall(provider, navEng, encodeSingleUint(SELECTORS.pendingMoves, fleetId)).catch(() => null) : Promise.resolve(null),
      fuelEcon ? ethCall(provider, fuelEcon, enc2(SELECTORS.epochFleetWeight, currentEpoch, fleetId)).catch(() => "0x0") : Promise.resolve("0x0"),
      fuelEcon && prevEpoch > 0 ? ethCall(provider, fuelEcon, enc2(SELECTORS.epochFleetWeight, prevEpoch, fleetId)).catch(() => "0x0") : Promise.resolve("0x0"),
      fuelEcon && prevEpoch > 0 ? ethCall(provider, fuelEcon, enc2(SELECTORS.epochFleetClaimed, prevEpoch, fleetId)).catch(() => "0x0") : Promise.resolve("0x0"),
    ]);

    if (fleetRaw && fleetRaw.length >= 2 + 11 * 64) {
      fleetInfo = {
        owner: decodeWordAddr(fleetRaw, 0),
        radarDelegate: decodeWordAddr(fleetRaw, 1),
        coordHash: decodeWordBytes32(fleetRaw, 2),
        sectorId: decodeWordUint(fleetRaw, 3),
        moveNonce: Number(decodeWordUint(fleetRaw, 6)),
        durabilityBps: Number(decodeWordUint(fleetRaw, 7)),
        tier: Number(decodeWordUint(fleetRaw, 8)),
        status: Number(decodeWordUint(fleetRaw, 9)),
        freeDepartures: Number(decodeWordUint(fleetRaw, 10)),
      };
    }
    if (dockRaw && dockRaw.length >= 2 + 3 * 64) {
      const isDocked = decodeWordUint(dockRaw, 2) !== 0n;
      dockedPlanetId = isDocked ? Number(decodeWordUint(dockRaw, 0)) : null;
    }
    const cx = Number(decodeWordUint(scanRaw, 0));
    const cy = Number(decodeWordUint(scanRaw, 1));
    const cz = Number(decodeWordUint(scanRaw, 2));
    const expiresAt = Number(decodeWordUint(scanRaw, 3));
    const count = Number(decodeWordUint(scanRaw, 4));
    const targets = [];
    for (let i = 0; i < Math.min(count, 5); i++) targets.push(Number(decodeWordUint(scanRaw, 5 + i)));
    lastScan = { scanCenter: [cx, cy, cz], expiresAt, targets };
    lastScanAt = Number(decodeWordUint(scanAtRaw, 0));
    activeChallengeId = Number(decodeWordUint(chRaw, 0));
    hasPendingMove = decodeWordUint(pendRaw, 0) !== 0n;
    if (pmRaw && pmRaw.length >= 2 + 12 * 64) {
      pendingMove = {
        player: decodeWordAddr(pmRaw, 0),
        newCoordHash: decodeWordBytes32(pmRaw, 1),
        newSectorId: decodeWordUint(pmRaw, 2),
        arrivalGameTime: Number(decodeWordUint(pmRaw, 3)),
        targetDrandRound: Number(decodeWordUint(pmRaw, 4)),
        gasEscrowWei: decodeWordUint(pmRaw, 5),
        maxGasPrice: decodeWordUint(pmRaw, 6),
        intentDeadline: Number(decodeWordUint(pmRaw, 7)),
        allowedSteps: Number(decodeWordUint(pmRaw, 8)),
        moveCompleted: decodeWordUint(pmRaw, 9) !== 0n,
        exploreFinalized: decodeWordUint(pmRaw, 10) !== 0n,
        active: decodeWordUint(pmRaw, 11) !== 0n,
      };
      if (pendingMove.active) hasPendingMove = true;
    }
    const curWeight = decodeWordUint(curW, 0);
    const prevWeight = decodeWordUint(prevW, 0);
    const prevClaimed = decodeWordUint(prevC, 0) !== 0n;
    portRepair = {
      currentEpoch,
      prevEpoch,
      epochEndsInSec: 3600 - (gameTimeVal % 3600),
      joinedCurrentEpoch: curWeight > 0n,
      prevEpochWeight: prevWeight,
      prevEpochClaimed: prevClaimed,
      claimablePrevEpoch: prevWeight > 0n && !prevClaimed,
    };
  }

  // Hydrate real owned ships from ShipRegistry (bounded scan up to 64 newest IDs)
  const ships = [];
  if (shipReg) {
    const nextRaw = await ethCall(provider, shipReg, SELECTORS.nextShipId).catch(() => "0x1");
    const nextId = Number(decodeWordUint(nextRaw, 0));
    const startId = Math.max(1, nextId - 64);
    const ids = [];
    for (let id = startId; id < nextId; id++) ids.push(id);
    const owners = await Promise.all(
      ids.map((id) => ethCall(provider, shipReg, encodeSingleUint(SELECTORS.ownerOf, id)).catch(() => null))
    );
    const myIds = ids.filter((_, i) => owners[i] && decodeWordAddr(owners[i], 0).toLowerCase() === account.toLowerCase());
    const shipRaws = await Promise.all(
      myIds.map((id) => ethCall(provider, shipReg, encodeSingleUint(SELECTORS.getShip, id)).catch(() => null))
    );
    for (let i = 0; i < myIds.length; i++) {
      const raw = shipRaws[i];
      if (!raw || raw.length < 2 + 9 * 64) continue;
      const shipType = Number(decodeWordUint(raw, 0));
      ships.push({
        shipId: myIds[i],
        shipType,
        maxDurability: Number(decodeWordUint(raw, 1)),
        durability: Number(decodeWordUint(raw, 2)),
        maxShield: Number(decodeWordUint(raw, 3)),
        shield: Number(decodeWordUint(raw, 4)),
        attack: Number(decodeWordUint(raw, 5)),
        cargoCap: Number(decodeWordUint(raw, 6)),
        stakedPlanetId: Number(decodeWordUint(raw, 7)),
        lockedChallengeId: Number(decodeWordUint(raw, 8)),
        soulbound: shipType === 0,
        hasRepairModule: false,
      });
    }
  }

  // Hydrate real open MarketExchange orders (bounded scan of last 24)
  const orders = [];
  if (market) {
    const [nextSecRaw, nextDsRaw] = await Promise.all([
      ethCall(provider, market, SELECTORS.nextSectorOrderId).catch(() => "0x1"),
      ethCall(provider, market, SELECTORS.nextDeepSpaceOrderId).catch(() => "0x1"),
    ]);
    const nextSec = Number(decodeWordUint(nextSecRaw, 0));
    const nextDs = Number(decodeWordUint(nextDsRaw, 0));
    const secIds = [];
    for (let id = Math.max(1, nextSec - 16); id < nextSec; id++) secIds.push(id);
    const dsIds = [];
    for (let id = Math.max(1, nextDs - 16); id < nextDs; id++) dsIds.push(id);

    const [secRaws, dsRaws] = await Promise.all([
      Promise.all(secIds.map((id) => ethCall(provider, market, encodeSingleUint(SELECTORS.sectorOrders, id)).catch(() => null))),
      Promise.all(dsIds.map((id) => ethCall(provider, market, encodeSingleUint(SELECTORS.deepSpaceOrders, id)).catch(() => null))),
    ]);
    const resNames = { 0: "FUEL", 1: "矽鐵", 2: "振晶", 3: "海克斯鋼" };
    secRaws.forEach((raw, idx) => {
      if (!raw || raw.length < 2 + 8 * 64) return;
      if (decodeWordUint(raw, 7) === 0n) return; // closed
      const maker = decodeWordAddr(raw, 0);
      const sellId = Number(decodeWordUint(raw, 3));
      const sellAmt = Number(decodeWordUint(raw, 4) / ONE_E18);
      const buyId = Number(decodeWordUint(raw, 5));
      const buyAmt = Number(decodeWordUint(raw, 6) / ONE_E18);
      orders.push({
        id: secIds[idx],
        mode: "SECTOR",
        maker: `${maker.slice(0, 6)}…${maker.slice(-4)}`,
        sell: `${sellAmt} ${resNames[sellId] || "#" + sellId}`,
        ask: `${buyAmt} ${resNames[buyId] || "#" + buyId}`,
        tax: "動態稅率",
      });
    });
    dsRaws.forEach((raw, idx) => {
      if (!raw || raw.length < 2 + 9 * 64) return;
      if (decodeWordUint(raw, 8) === 0n) return; // closed
      const maker = decodeWordAddr(raw, 0);
      const sellId = Number(decodeWordUint(raw, 3));
      const sellAmt = Number(decodeWordUint(raw, 4) / ONE_E18);
      const buyId = Number(decodeWordUint(raw, 5));
      const buyAmt = Number(decodeWordUint(raw, 6) / ONE_E18);
      orders.push({
        id: dsIds[idx],
        mode: "DEEPSPACE",
        maker: `${maker.slice(0, 6)}…${maker.slice(-4)}`,
        sell: `${sellAmt} ${resNames[sellId] || "#" + sellId}`,
        ask: `${buyAmt} ${resNames[buyId] || "#" + buyId}`,
        tax: "1.0% (公開座標)",
      });
    });
  }

  // Hydrate withdrawable ETH proceeds from AssetMarketplace.pendingEth(account)
  let pendingEthWei = 0n;
  if (assetMkt) {
    const pEthRaw = await ethCall(provider, assetMkt, encodeSingleAddr(SELECTORS.pendingEth, account)).catch(() => "0x0");
    pendingEthWei = decodeWordUint(pEthRaw, 0);
  }

  // Hydrate real active AssetMarketplace listings (bounded scan of last 20)
  const secondaryListings = [];
  if (assetMkt) {
    const nextListRaw = await ethCall(provider, assetMkt, SELECTORS.nextListingId).catch(() => "0x1");
    const nextList = Number(decodeWordUint(nextListRaw, 0));
    const listIds = [];
    for (let id = Math.max(1, nextList - 20); id < nextList; id++) listIds.push(id);
    const listRaws = await Promise.all(
      listIds.map((id) => ethCall(provider, assetMkt, encodeSingleUint(SELECTORS.listings, id)).catch(() => null))
    );
    const payLabels = { 0: "ETH", 1: "FUEL", 2: "海克斯鋼" };
    listRaws.forEach((raw, idx) => {
      if (!raw || raw.length < 2 + 6 * 64) return;
      if (decodeWordUint(raw, 5) === 0n) return; // inactive
      const seller = decodeWordAddr(raw, 0);
      const nft = decodeWordAddr(raw, 1);
      const tokenId = Number(decodeWordUint(raw, 2));
      const priceWei = decodeWordUint(raw, 3);
      const payMode = Number(decodeWordUint(raw, 4));
      const isShip = shipReg && nft.toLowerCase() === shipReg.toLowerCase();
      const dispPrice = payMode === 0
        ? `${(Number(priceWei) / 1e18).toFixed(4)} ETH`
        : `${Number(priceWei / ONE_E18).toLocaleString()} ${payLabels[payMode] || "TOKEN"}`;
      secondaryListings.push({
        listingId: listIds[idx],
        kind: isShip ? "ship" : "item",
        shipType: 101,
        itemKey: "ancient_equip",
        title: `${isShip ? "艦船" : "裝備"} #${tokenId}`,
        seller: `${seller.slice(0, 6)}…${seller.slice(-4)}`,
        priceWei,
        payMode,
        priceLabel: dispPrice,
      });
    });
  }

  // v2.5.0 Silentport single-ship dispatch hydration
  let fleetBlockedByPortDispatch = false;
  if (fuelEcon && fleetId > 0) {
    const blkRaw = await ethCall(provider, fuelEcon, encodeSingleUint(SELECTORS.isFleetBlockedByPortDispatch, fleetId)).catch(() => "0x0");
    fleetBlockedByPortDispatch = decodeWordUint(blkRaw, 0) !== 0n;
  }
  if (fuelEcon && ships.length > 0) {
    await Promise.all(ships.map(async (sh) => {
      const [pdRaw, pfRaw] = await Promise.all([
        ethCall(provider, fuelEcon, encodeSingleUint(SELECTORS.portDispatches, sh.shipId)).catch(() => null),
        ethCall(provider, fuelEcon, encodeSingleUint(SELECTORS.pendingPortDispatchFuel, sh.shipId)).catch(() => "0x0"),
      ]);
      if (pdRaw && pdRaw.length >= 2 + 5 * 64) {
        sh.portDispatched = decodeWordUint(pdRaw, 4) !== 0n;
        sh.portDispatchFlagship = decodeWordUint(pdRaw, 3) !== 0n;
      } else {
        sh.portDispatched = false;
        sh.portDispatchFlagship = false;
      }
      sh.pendingPortFuel = Number(decodeWordUint(pfRaw, 0) / ONE_E18);
    }));
  }

  return {
    chainId: Number(BigInt(chainHex)),
    gameTime: Number(decodeWordUint(gtRaw, 0)),
    paused: decodeWordUint(pausedRaw, 0) !== 0n,
    isGM,
    fleetBlockedByPortDispatch,
    poseidon2Ok,
    fleetId,
    fleetInfo,
    dockedPlanetId,
    hasPendingMove,
    pendingMove,
    portRepair,
    hasDisabledActiveShip: decodeWordUint(disRaw, 0) !== 0n,
    axisRates: { x: normAxis(ax0), y: normAxis(ax1), z: normAxis(ax2) },
    resources: {
      0: Number(decodeWordUint(b0, 0) / ONE_E18),
      1: Number(decodeWordUint(b1, 0) / ONE_E18),
      2: Number(decodeWordUint(b2, 0) / ONE_E18),
      3: Number(decodeWordUint(b3, 0) / ONE_E18),
      10: Number(decodeWordUint(b10, 0)),
    },
    ships,
    orders,
    secondaryListings,
    pendingEthWei,
    lastScan,
    lastScanAt,
    activeChallengeId,
  };
}

// ─── LIVE ON-CHAIN WRITES (ALL PARAMETER ORDERS VERIFIED) ────────────────────
export async function hashCoordOnChain({ provider, poseidon2Hasher, coord, salt }) {
  poseidon2Hasher = assertValidAddress(poseidon2Hasher, "poseidon2Hasher");
  coord = assertValidCoord(coord, "coord");
  salt = assertValidSalt(salt, "salt");
  const raw = await ethCall(provider, poseidon2Hasher, encodeHashCoord(coord, salt));
  return decodeWordBytes32(raw, 0);
}

export async function sendInitiateMove({ provider, from, navigationEngine, poseidon2Hasher, fleetId, proof, destCoord, nextSalt, absDelta, intent = null, sig = "0x", escrowWei = 0n }) {
  from = assertValidAddress(from, "from");
  navigationEngine = assertValidAddress(navigationEngine, "navigationEngine");
  poseidon2Hasher = assertValidAddress(poseidon2Hasher, "poseidon2Hasher");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  destCoord = assertValidCoord(destCoord, "destCoord");
  nextSalt = assertValidSalt(nextSalt, "nextSalt");
  const hashRaw = await ethCall(provider, poseidon2Hasher, encodeHashCoord(destCoord, nextSalt));
  const newCoordHash = decodeWordBytes32(hashRaw, 0);
  const newSectorId = coordToSector(destCoord);
  const data = encodeInitiateMove({ fleetId, proof, newCoordHash, newSectorId, absDelta, intent, sig });
  const value = escrowWei > 0n ? "0x" + escrowWei.toString(16) : undefined;
  const res = await sendTxAndWaitReceipt({ provider, from, to: navigationEngine, data, value });
  return { ...res, newCoordHash, newSectorId };
}

export async function sendScanSector({ provider, from, combatRadar, fleetId, scanCenter, rangeMode, minTier }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  scanCenter = assertValidCoord(scanCenter, "scanCenter");
  rangeMode = assertRangeMode(rangeMode);
  minTier = assertMinTier(minTier);
  const data = encodeScanSector(fleetId, scanCenter, rangeMode, minTier);
  const res = await sendTxAndWaitReceipt({ provider, from, to: combatRadar, data });
  try {
    const scanRaw = await ethCall(provider, combatRadar, encodeSingleUint(SELECTORS.getLastScan, fleetId));
    const expiresAt = Number(decodeWordUint(scanRaw, 3));
    const count = Number(decodeWordUint(scanRaw, 4));
    const targets = [];
    for (let i = 0; i < Math.min(count, 5); i++) targets.push(Number(decodeWordUint(scanRaw, 5 + i)));
    return { ...res, expiresAt, targets, scanReadError: null };
  } catch (readErr) {
    // TX already confirmed on-chain: never throw FAILED and lure double-send burning FUEL!
    return { ...res, expiresAt: 0, targets: [], scanReadError: readErr?.message || String(readErr) };
  }
}

export async function sendChallengeScannedTarget({ provider, from, combatRadar, fleetId, targetFleetId }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  targetFleetId = assertPositiveInt(targetFleetId, "targetFleetId");
  const data = encodeChallengeScannedTarget(fleetId, targetFleetId);
  const res = await sendTxAndWaitReceipt({ provider, from, to: combatRadar, data });
  try {
    const chRaw = await ethCall(provider, combatRadar, encodeSingleUint(SELECTORS.activeChallengeForTarget, targetFleetId));
    return { ...res, challengeId: Number(decodeWordUint(chRaw, 0)), challengeReadError: null };
  } catch (readErr) {
    return { ...res, challengeId: 0, challengeReadError: readErr?.message || String(readErr) };
  }
}

export async function sendChallengeTarget({ provider, from, combatRadar, fleetId, targetAddr, scannerCoord, scannerSalt, targetCoord }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  targetAddr = assertValidAddress(targetAddr, "targetAddr");
  scannerCoord = assertValidCoord(scannerCoord, "scannerCoord");
  scannerSalt = assertValidSalt(scannerSalt, "scannerSalt");
  targetCoord = assertValidCoord(targetCoord, "targetCoord");
  const data = encodeChallengeTarget(fleetId, targetAddr, scannerCoord, scannerSalt, targetCoord);
  return sendTxAndWaitReceipt({ provider, from, to: combatRadar, data });
}

export async function sendEscapeChallenge({ provider, from, combatRadar, challengeId }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  challengeId = assertPositiveInt(challengeId, "challengeId");
  return sendTxAndWaitReceipt({ provider, from, to: combatRadar, data: encodeSingleUint(SELECTORS.escapeChallenge, challengeId) });
}

export async function sendActivateTowBeacon({ provider, from, combatRadar, fleetId, targetPlanetId }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  targetPlanetId = assertNonNegativeInt(targetPlanetId, "targetPlanetId");
  return sendTxAndWaitReceipt({ provider, from, to: combatRadar, data: encodeTwoUints(SELECTORS.activateTowBeacon, fleetId, targetPlanetId) });
}

export async function sendCompleteMove({ provider, from, navigationEngine, fleetId }) {
  from = assertValidAddress(from, "from");
  navigationEngine = assertValidAddress(navigationEngine, "navigationEngine");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: navigationEngine, data: encodeSingleUint(SELECTORS.completeMove, fleetId) });
}

export async function sendSelfFinalize({ provider, from, navigationEngine, fleetId }) {
  from = assertValidAddress(from, "from");
  navigationEngine = assertValidAddress(navigationEngine, "navigationEngine");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: navigationEngine, data: encodeSingleUint(SELECTORS.selfFinalize, fleetId) });
}

export async function sendCancelStaleEscrow({ provider, from, navigationEngine, fleetId }) {
  from = assertValidAddress(from, "from");
  navigationEngine = assertValidAddress(navigationEngine, "navigationEngine");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: navigationEngine, data: encodeSingleUint(SELECTORS.cancelStaleEscrow, fleetId) });
}

export async function sendJoinPortRepair({ provider, from, fuelEconomy, fleetId }) {
  from = assertValidAddress(from, "from");
  fuelEconomy = assertValidAddress(fuelEconomy, "fuelEconomy");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: fuelEconomy, data: encodeSingleUint(SELECTORS.joinPortRepair, fleetId) });
}

export async function sendEmergencyRepairShip({ provider, from, shipRegistry, shipId }) {
  from = assertValidAddress(from, "from");
  shipRegistry = assertValidAddress(shipRegistry, "shipRegistry");
  shipId = assertPositiveInt(shipId, "shipId");
  return sendTxAndWaitReceipt({ provider, from, to: shipRegistry, data: encodeSingleUint(SELECTORS.emergencyRepairShip, shipId) });
}

// FIXED parameter order: ShipRegistry.shipyardRepairShip(uint256 shipId, uint256 planetId)
export async function sendShipyardRepairShip({ provider, from, shipRegistry, shipId, planetId }) {
  from = assertValidAddress(from, "from");
  shipRegistry = assertValidAddress(shipRegistry, "shipRegistry");
  shipId = assertPositiveInt(shipId, "shipId");
  planetId = assertNonNegativeInt(planetId, "planetId");
  return sendTxAndWaitReceipt({ provider, from, to: shipRegistry, data: encodeTwoUints(SELECTORS.shipyardRepairShip, shipId, planetId) });
}

export async function sendBuildShipAtShipyard({ provider, from, shipRegistry, planetId, shipType }) {
  from = assertValidAddress(from, "from");
  shipRegistry = assertValidAddress(shipRegistry, "shipRegistry");
  planetId = assertNonNegativeInt(planetId, "planetId");
  shipType = assertPositiveInt(shipType, "shipType");
  return sendTxAndWaitReceipt({ provider, from, to: shipRegistry, data: encodeTwoUints(SELECTORS.buildShipAtShipyard, planetId, shipType) });
}

export async function sendUseConsumable({ provider, from, itemConsumables, shipId, kind }) {
  from = assertValidAddress(from, "from");
  itemConsumables = assertValidAddress(itemConsumables, "itemConsumables");
  shipId = assertPositiveInt(shipId, "shipId");
  if (kind !== "shield_cell" && kind !== "repair_kit") {
    throw new Error(`INVALID_CONSUMABLE_KIND:${kind}`);
  }
  const sel = kind === "shield_cell" ? SELECTORS.useShieldCell : SELECTORS.useRepairKit;
  return sendTxAndWaitReceipt({ provider, from, to: itemConsumables, data: encodeSingleUint(sel, shipId) });
}

export async function sendSetRadarDelegate({ provider, from, fleetRegistry, fleetId, delegateAddr }) {
  from = assertValidAddress(from, "from");
  fleetRegistry = assertValidAddress(fleetRegistry, "fleetRegistry");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  const cleanDelegate = /^0x0{40}$/i.test(String(delegateAddr || "").trim())
    ? "0x0000000000000000000000000000000000000000"
    : assertValidAddress(delegateAddr, "delegateAddr");
  const data = SELECTORS.setRadarDelegate + padUint(fleetId) + padAddr(cleanDelegate);
  return sendTxAndWaitReceipt({ provider, from, to: fleetRegistry, data });
}

export async function sendCargoTransfer({ provider, from, resourceVault, fleetId, resId, amountUnits, direction }) {
  from = assertValidAddress(from, "from");
  resourceVault = assertValidAddress(resourceVault, "resourceVault");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  resId = assertNonNegativeInt(resId, "resId");
  amountUnits = assertPositiveInt(amountUnits, "amountUnits");
  if (direction !== "load" && direction !== "unload") {
    throw new Error(`INVALID_CARGO_DIRECTION:${direction}`);
  }
  const sel = direction === "unload" ? SELECTORS.unloadCargoToWallet : SELECTORS.loadCargoFromWallet;
  const wei = BigInt(amountUnits) * ONE_E18;
  return sendTxAndWaitReceipt({ provider, from, to: resourceVault, data: encodeThreeUints(sel, fleetId, resId, wei) });
}

export async function sendCreateSectorOrder({ provider, from, marketExchange, fleetId, sellResId, sellAmount, buyResId, buyAmount }) {
  from = assertValidAddress(from, "from");
  marketExchange = assertValidAddress(marketExchange, "marketExchange");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  sellResId = assertNonNegativeInt(sellResId, "sellResId");
  buyResId = assertNonNegativeInt(buyResId, "buyResId");
  sellAmount = assertPositiveInt(sellAmount, "sellAmount");
  buyAmount = assertPositiveInt(buyAmount, "buyAmount");
  const data = encodeCreateSectorOrder(fleetId, sellResId, BigInt(sellAmount) * ONE_E18, buyResId, BigInt(buyAmount) * ONE_E18);
  return sendTxAndWaitReceipt({ provider, from, to: marketExchange, data });
}

export async function sendCreateDeepSpaceOrder({ provider, from, marketExchange, fleetId, coord, salt, sellResId, sellAmount, buyResId, buyAmount }) {
  from = assertValidAddress(from, "from");
  marketExchange = assertValidAddress(marketExchange, "marketExchange");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  coord = assertValidCoord(coord, "coord");
  salt = assertValidSalt(salt, "salt");
  sellResId = assertNonNegativeInt(sellResId, "sellResId");
  buyResId = assertNonNegativeInt(buyResId, "buyResId");
  sellAmount = assertPositiveInt(sellAmount, "sellAmount");
  buyAmount = assertPositiveInt(buyAmount, "buyAmount");
  const data = encodeCreateDeepSpaceOrder(fleetId, coord, salt, sellResId, BigInt(sellAmount) * ONE_E18, buyResId, BigInt(buyAmount) * ONE_E18);
  return sendTxAndWaitReceipt({ provider, from, to: marketExchange, data });
}

export async function sendCancelOrder({ provider, from, marketExchange, orderId, isDeepSpace }) {
  from = assertValidAddress(from, "from");
  marketExchange = assertValidAddress(marketExchange, "marketExchange");
  orderId = assertPositiveInt(orderId, "orderId");
  if (typeof isDeepSpace !== "boolean") {
    throw new Error(`INVALID_ORDER_MODE:${isDeepSpace}`);
  }
  const sel = isDeepSpace ? SELECTORS.cancelDeepSpaceOrder : SELECTORS.cancelSectorOrder;
  return sendTxAndWaitReceipt({ provider, from, to: marketExchange, data: encodeSingleUint(sel, orderId) });
}

// FIXED: reads listings(listingId) on-chain and attaches exact msg.value when payMode === 0 (PAY_ETH)
export async function sendBuyAsset({ provider, from, assetMarketplace, listingId }) {
  from = assertValidAddress(from, "from");
  assetMarketplace = assertValidAddress(assetMarketplace, "assetMarketplace");
  listingId = assertPositiveInt(listingId, "listingId");
  const raw = await ethCall(provider, assetMarketplace, encodeSingleUint(SELECTORS.listings, listingId));
  const active = decodeWordUint(raw, 5) !== 0n;
  if (!active) throw new Error(`LISTING_NOT_ACTIVE:#${listingId}`);
  const priceWei = decodeWordUint(raw, 3);
  const payMode = Number(decodeWordUint(raw, 4));
  const value = payMode === 0 ? "0x" + priceWei.toString(16) : undefined;
  return sendTxAndWaitReceipt({ provider, from, to: assetMarketplace, data: encodeSingleUint(SELECTORS.buyAsset, listingId), value });
}

// FIXED parameter order: PlanetManager.dock(uint256 fleetId, uint256 planetId, uint32 hoursToBuy)
export async function sendPlanetDock({ provider, from, planetManager, fleetId, planetId, hours }) {
  from = assertValidAddress(from, "from");
  planetManager = assertValidAddress(planetManager, "planetManager");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  planetId = assertNonNegativeInt(planetId, "planetId");
  hours = assertPositiveInt(hours, "hours", 720);
  return sendTxAndWaitReceipt({ provider, from, to: planetManager, data: encodeThreeUints(SELECTORS.dock, fleetId, planetId, hours) });
}

export async function sendPlanetUndock({ provider, from, planetManager, fleetId }) {
  from = assertValidAddress(from, "from");
  planetManager = assertValidAddress(planetManager, "planetManager");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: planetManager, data: encodeSingleUint(SELECTORS.undock, fleetId) });
}

export async function sendUpgradeBuilding({ provider, from, planetManager, planetId, buildingType }) {
  from = assertValidAddress(from, "from");
  planetManager = assertValidAddress(planetManager, "planetManager");
  planetId = assertNonNegativeInt(planetId, "planetId");
  buildingType = assertNonNegativeInt(buildingType, "buildingType", 16);
  return sendTxAndWaitReceipt({ provider, from, to: planetManager, data: encodeTwoUints(SELECTORS.upgradeBuilding, planetId, buildingType) });
}

// FIXED parameter: PlanetManager.settleMining(uint256 fleetId)
export async function sendSettleMining({ provider, from, planetManager, fleetId }) {
  from = assertValidAddress(from, "from");
  planetManager = assertValidAddress(planetManager, "planetManager");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: planetManager, data: encodeSingleUint(SELECTORS.settleMining, fleetId) });
}

export async function sendSetPlanetTaxes({ provider, from, planetManager, planetId, miningTaxBps, refineTaxBps }) {
  from = assertValidAddress(from, "from");
  planetManager = assertValidAddress(planetManager, "planetManager");
  planetId = assertNonNegativeInt(planetId, "planetId");
  miningTaxBps = assertNonNegativeInt(miningTaxBps, "miningTaxBps", 1000);
  refineTaxBps = assertNonNegativeInt(refineTaxBps, "refineTaxBps", 1000);
  return sendTxAndWaitReceipt({ provider, from, to: planetManager, data: encodeThreeUints(SELECTORS.setPlanetTaxes, planetId, miningTaxBps, refineTaxBps) });
}

export async function sendCommitFormation({ provider, from, combatEngine, challengeId, sortedShipIds, saltHex }) {
  from = assertValidAddress(from, "from");
  combatEngine = assertValidAddress(combatEngine, "combatEngine");
  challengeId = assertPositiveInt(challengeId, "challengeId");
  saltHex = assertValidSalt(saltHex, "saltHex");
  const hashRaw = await ethCall(provider, combatEngine, encodeComputeCommitHash(challengeId, from, sortedShipIds, saltHex));
  const commitHash = "0x" + hashRaw.replace(/^0x/, "").slice(0, 64);
  const data = encodeCommitFormation(challengeId, sortedShipIds, commitHash);
  const res = await sendTxAndWaitReceipt({ provider, from, to: combatEngine, data });
  return { ...res, commitHash };
}

export async function sendRevealFormation({ provider, from, combatEngine, challengeId, permIndices, saltHex }) {
  from = assertValidAddress(from, "from");
  combatEngine = assertValidAddress(combatEngine, "combatEngine");
  challengeId = assertPositiveInt(challengeId, "challengeId");
  saltHex = assertValidSalt(saltHex, "saltHex");
  const data = encodeRevealFormation(challengeId, permIndices, saltHex);
  return sendTxAndWaitReceipt({ provider, from, to: combatEngine, data });
}

export async function sendSettleCombatBatch({ provider, from, combatEngine, challengeId, maxSteps = 16 }) {
  from = assertValidAddress(from, "from");
  combatEngine = assertValidAddress(combatEngine, "combatEngine");
  challengeId = assertPositiveInt(challengeId, "challengeId");
  maxSteps = assertPositiveInt(maxSteps, "maxSteps", 64);
  return sendTxAndWaitReceipt({ provider, from, to: combatEngine, data: encodeTwoUints(SELECTORS.settleCombatBatch, challengeId, maxSteps) });
}

export async function sendResolveTimeout({ provider, from, combatEngine, challengeId }) {
  from = assertValidAddress(from, "from");
  combatEngine = assertValidAddress(combatEngine, "combatEngine");
  challengeId = assertPositiveInt(challengeId, "challengeId");
  return sendTxAndWaitReceipt({ provider, from, to: combatEngine, data: encodeSingleUint(SELECTORS.resolveTimeout, challengeId) });
}

// ─── v2.3.14 BATCH 1–3 FULL PLAYER-JOURNEY READERS & WRITERS ─────────────────
export async function fetchRadarChallengeParams({ provider, combatRadar, challengeId }) {
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  challengeId = assertPositiveInt(challengeId, "challengeId");
  const raw = await ethCall(provider, combatRadar, encodeSingleUint(SELECTORS.challenges, challengeId));
  if (!raw || raw.length < 2 + 8 * 64) {
    throw new Error(`CHALLENGE_NOT_FOUND:#${challengeId}`);
  }
  // Note: Solidity auto-getter omits static array uint32[3] scanCenter -> 8 words returned
  const scannerFleetId = Number(decodeWordUint(raw, 0));
  const targetFleetId = Number(decodeWordUint(raw, 1));
  const targetCoordHashSnapshot = decodeWordBytes32(raw, 2);
  const radiusSq = Number(decodeWordUint(raw, 3));
  const lockAt = Number(decodeWordUint(raw, 4));
  const deadline = Number(decodeWordUint(raw, 5));
  const resolved = decodeWordUint(raw, 6) !== 0n;
  const evaded = decodeWordUint(raw, 7) !== 0n;
  if (scannerFleetId <= 0) {
    throw new Error(`CHALLENGE_NOT_FOUND:#${challengeId}`);
  }
  const scanRaw = await ethCall(provider, combatRadar, encodeSingleUint(SELECTORS.getLastScan, scannerFleetId));
  const scanCenter = [
    Number(decodeWordUint(scanRaw, 0)),
    Number(decodeWordUint(scanRaw, 1)),
    Number(decodeWordUint(scanRaw, 2)),
  ];
  return {
    challengeId,
    scannerFleetId,
    targetFleetId,
    targetCoordHashSnapshot,
    scanCenter,
    radiusSq,
    lockAt,
    deadline,
    resolved,
    evaded,
  };
}

export async function sendMintPioneer({ provider, from, fleetRegistry, poseidon2Hasher, proof, coord, salt, coordHash = null }) {
  from = assertValidAddress(from, "from");
  fleetRegistry = assertValidAddress(fleetRegistry, "fleetRegistry");
  let resolvedHash = coordHash;
  if (!resolvedHash) {
    poseidon2Hasher = assertValidAddress(poseidon2Hasher, "poseidon2Hasher");
    coord = assertValidCoord(coord, "coord");
    salt = assertValidSalt(salt, "salt");
    resolvedHash = await hashCoordOnChain({ provider, poseidon2Hasher, coord, salt });
  }
  const data = encodeMintPioneer(proof, resolvedHash);
  const res = await sendTxAndWaitReceipt({ provider, from, to: fleetRegistry, data });
  return { ...res, coordHash: resolvedHash };
}

export async function sendRespondRadarPing({ provider, from, combatRadar, challengeId, proof }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  challengeId = assertPositiveInt(challengeId, "challengeId");
  const data = encodeRespondRadarPing(challengeId, proof);
  return sendTxAndWaitReceipt({ provider, from, to: combatRadar, data });
}

export async function sendStartMining({ provider, from, planetManager, fleetId, planetId }) {
  from = assertValidAddress(from, "from");
  planetManager = assertValidAddress(planetManager, "planetManager");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  planetId = assertNonNegativeInt(planetId, "planetId");
  return sendTxAndWaitReceipt({ provider, from, to: planetManager, data: encodeTwoUints(SELECTORS.startMining, fleetId, planetId) });
}

export async function sendStartRefining({ provider, from, planetManager, fleetId, planetId, recipeId }) {
  from = assertValidAddress(from, "from");
  planetManager = assertValidAddress(planetManager, "planetManager");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  planetId = assertNonNegativeInt(planetId, "planetId");
  recipeId = assertNonNegativeInt(recipeId, "recipeId", 32);
  return sendTxAndWaitReceipt({ provider, from, to: planetManager, data: encodeThreeUints(SELECTORS.startRefining, fleetId, planetId, recipeId) });
}

export async function sendCompleteTow({ provider, from, combatRadar, fleetId }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: combatRadar, data: encodeSingleUint(SELECTORS.completeTow, fleetId) });
}

export async function sendCraftTowBeacon({ provider, from, fuelEconomy, planetId }) {
  from = assertValidAddress(from, "from");
  fuelEconomy = assertValidAddress(fuelEconomy, "fuelEconomy");
  planetId = assertNonNegativeInt(planetId, "planetId");
  return sendTxAndWaitReceipt({ provider, from, to: fuelEconomy, data: encodeSingleUint(SELECTORS.craftTowBeacon, planetId) });
}

export async function sendClaimPortRepair({ provider, from, fuelEconomy, epoch }) {
  from = assertValidAddress(from, "from");
  fuelEconomy = assertValidAddress(fuelEconomy, "fuelEconomy");
  epoch = assertNonNegativeInt(epoch, "epoch");
  return sendTxAndWaitReceipt({ provider, from, to: fuelEconomy, data: encodeSingleUint(SELECTORS.claimPortRepair, epoch) });
}

export async function sendFillSectorOrder({ provider, from, marketExchange, orderId, takerFleetId }) {
  from = assertValidAddress(from, "from");
  marketExchange = assertValidAddress(marketExchange, "marketExchange");
  orderId = assertPositiveInt(orderId, "orderId");
  takerFleetId = assertPositiveInt(takerFleetId, "takerFleetId");
  return sendTxAndWaitReceipt({ provider, from, to: marketExchange, data: encodeTwoUints(SELECTORS.fillSectorOrder, orderId, takerFleetId) });
}

export async function sendFillDeepSpaceOrder({ provider, from, marketExchange, orderId, takerFleetId }) {
  from = assertValidAddress(from, "from");
  marketExchange = assertValidAddress(marketExchange, "marketExchange");
  orderId = assertPositiveInt(orderId, "orderId");
  takerFleetId = assertPositiveInt(takerFleetId, "takerFleetId");
  return sendTxAndWaitReceipt({ provider, from, to: marketExchange, data: encodeTwoUints(SELECTORS.fillDeepSpaceOrder, orderId, takerFleetId) });
}

export async function sendListAsset({ provider, from, assetMarketplace, nft, tokenId, priceWei, payMode }) {
  from = assertValidAddress(from, "from");
  assetMarketplace = assertValidAddress(assetMarketplace, "assetMarketplace");
  nft = assertValidAddress(nft, "nft");
  tokenId = assertPositiveInt(tokenId, "tokenId");
  const priceBig = BigInt(priceWei);
  if (priceBig <= 0n) throw new Error(`INVALID_PRICE_WEI:${priceWei}`);
  payMode = assertNonNegativeInt(payMode, "payMode", 2);
  const data = encodeListAsset(nft, tokenId, priceBig, payMode);
  return sendTxAndWaitReceipt({ provider, from, to: assetMarketplace, data });
}

export async function sendCancelListing({ provider, from, assetMarketplace, listingId }) {
  from = assertValidAddress(from, "from");
  assetMarketplace = assertValidAddress(assetMarketplace, "assetMarketplace");
  listingId = assertPositiveInt(listingId, "listingId");
  return sendTxAndWaitReceipt({ provider, from, to: assetMarketplace, data: encodeSingleUint(SELECTORS.cancelListing, listingId) });
}

export async function sendWithdrawEth({ provider, from, assetMarketplace }) {
  from = assertValidAddress(from, "from");
  assetMarketplace = assertValidAddress(assetMarketplace, "assetMarketplace");
  return sendTxAndWaitReceipt({ provider, from, to: assetMarketplace, data: SELECTORS.withdrawEth });
}

// ─── v2.5.0 SILENTPORT DISPATCH & GM RESCUE WRITES ───────────────────────────
export async function sendDispatchShipToPort({ provider, from, fuelEconomy, shipId, isFlagship = false }) {
  from = assertValidAddress(from, "from");
  fuelEconomy = assertValidAddress(fuelEconomy, "fuelEconomy");
  const sid = assertPositiveInt(shipId, "shipId");
  const data = SELECTORS.dispatchShipToPort + padUint(sid) + padUint(isFlagship ? 1 : 0);
  return sendTxAndWaitReceipt({ provider, from, to: fuelEconomy, data });
}

export async function sendSettlePortDispatch({ provider, from, fuelEconomy, shipId }) {
  from = assertValidAddress(from, "from");
  fuelEconomy = assertValidAddress(fuelEconomy, "fuelEconomy");
  const sid = assertPositiveInt(shipId, "shipId");
  return sendTxAndWaitReceipt({ provider, from, to: fuelEconomy, data: encodeSingleUint(SELECTORS.settlePortDispatch, sid) });
}

export async function sendRecallShipFromPort({ provider, from, fuelEconomy, shipId }) {
  from = assertValidAddress(from, "from");
  fuelEconomy = assertValidAddress(fuelEconomy, "fuelEconomy");
  const sid = assertPositiveInt(shipId, "shipId");
  return sendTxAndWaitReceipt({ provider, from, to: fuelEconomy, data: encodeSingleUint(SELECTORS.recallShipFromPort, sid) });
}

export async function sendGMGrantFuel({ provider, from, resourceVault, to, amountUnits }) {
  from = assertValidAddress(from, "from");
  resourceVault = assertValidAddress(resourceVault, "resourceVault");
  const target = assertValidAddress(to, "to");
  const amt = BigInt(assertPositiveInt(amountUnits, "amountUnits")) * ONE_E18;
  const data = SELECTORS.gmGrantFuel + padAddr(target) + padUint(amt);
  return sendTxAndWaitReceipt({ provider, from, to: resourceVault, data });
}

export async function sendGMResetFleetCoord({ provider, from, fleetRegistry, fleetId, coordHash, sectorId }) {
  from = assertValidAddress(from, "from");
  fleetRegistry = assertValidAddress(fleetRegistry, "fleetRegistry");
  const fid = assertPositiveInt(fleetId, "fleetId");
  const sid = assertNonNegativeInt(sectorId, "sectorId");
  const data = SELECTORS.gmResetFleetCoord + padUint(fid) + padBytes32(coordHash) + padUint(sid);
  return sendTxAndWaitReceipt({ provider, from, to: fleetRegistry, data });
}

export async function sendGMForceFinalizePendingMove({ provider, from, navigationEngine, fleetId }) {
  from = assertValidAddress(from, "from");
  navigationEngine = assertValidAddress(navigationEngine, "navigationEngine");
  const fid = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: navigationEngine, data: encodeSingleUint(SELECTORS.gmForceFinalizePendingMove, fid) });
}

export async function sendGMForceRefundBattle({ provider, from, combatEngine, challengeId }) {
  from = assertValidAddress(from, "from");
  combatEngine = assertValidAddress(combatEngine, "combatEngine");
  const cid = assertPositiveInt(challengeId, "challengeId");
  return sendTxAndWaitReceipt({ provider, from, to: combatEngine, data: encodeSingleUint(SELECTORS.gmForceRefundBattle, cid) });
}

export async function sendGMForceCancelOrder({ provider, from, marketExchange, orderId, isDeepSpace = false }) {
  from = assertValidAddress(from, "from");
  marketExchange = assertValidAddress(marketExchange, "marketExchange");
  const oid = assertPositiveInt(orderId, "orderId");
  const sel = isDeepSpace ? SELECTORS.gmForceCancelDeepSpaceOrder : SELECTORS.gmForceCancelSectorOrder;
  return sendTxAndWaitReceipt({ provider, from, to: marketExchange, data: encodeSingleUint(sel, oid) });
}

export async function sendGMForceUnstakeShip({ provider, from, miningStakeManager, shipId }) {
  from = assertValidAddress(from, "from");
  miningStakeManager = assertValidAddress(miningStakeManager, "miningStakeManager");
  const sid = assertPositiveInt(shipId, "shipId");
  return sendTxAndWaitReceipt({ provider, from, to: miningStakeManager, data: encodeSingleUint(SELECTORS.gmForceUnstakeShip, sid) });
}

export async function sendGMForceCompleteTow({ provider, from, combatRadar, fleetId }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  const fid = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: combatRadar, data: encodeSingleUint(SELECTORS.gmForceCompleteTow, fid) });
}

export async function sendGMForceRecallPortDispatch({ provider, from, fuelEconomy, shipId }) {
  from = assertValidAddress(from, "from");
  fuelEconomy = assertValidAddress(fuelEconomy, "fuelEconomy");
  const sid = assertPositiveInt(shipId, "shipId");
  return sendTxAndWaitReceipt({ provider, from, to: fuelEconomy, data: encodeSingleUint(SELECTORS.gmForceRecallPortDispatch, sid) });
}

// ─── NAMED ABI VERIFICATION & SALT UTILS ─────────────────────────────────────
export function getAbiFunction(contractName, fnName) {
  const abi = ABIS[contractName];
  if (!Array.isArray(abi)) throw new Error(`UNKNOWN_ABI_CONTRACT:${contractName}`);
  const entry = abi.find((item) => item.type === "function" && item.name === fnName);
  if (!entry) throw new Error(`UNKNOWN_ABI_FUNCTION:${contractName}.${fnName}`);
  return entry;
}

export function verifyV234AbiSignatures() {
  const checks = [
    ["Poseidon2Hasher", "hashCoord", 2],
    ["FleetRegistry", "setRadarDelegate", 2],
    ["ResourceVault", "loadCargoFromWallet", 3],
    ["ResourceVault", "unloadCargoToWallet", 3],
    ["ResourceVault", "axisDemand", 1],
    ["CombatRadar", "challengeTarget", 5],
    ["CombatRadar", "scanSector", 4],
    ["CombatRadar", "challengeScannedTarget", 2],
    ["CombatRadar", "escapeChallenge", 1],
    ["CombatRadar", "respondRadarPing", 2],
    ["CombatRadar", "activateTowBeacon", 2],
    ["CombatEngine", "computeCommitHash", 4],
    ["CombatEngine", "commitFormation", 3],
    ["CombatEngine", "revealFormation", 3],
    ["CombatEngine", "settleCombatBatch", 2],
    ["CombatEngine", "resolveTimeout", 1],
    ["MarketExchange", "createSectorOrder", 5],
    ["MarketExchange", "createDeepSpaceOrder", 7],
    ["MarketExchange", "cancelSectorOrder", 1],
    ["MarketExchange", "cancelDeepSpaceOrder", 1],
    ["ShipRegistry", "emergencyRepairShip", 1],
    ["ShipRegistry", "shipyardRepairShip", 2],
    ["ShipRegistry", "buildShipAtShipyard", 2],
    ["ShipRegistry", "isShipLocked", 1],
    ["ItemConsumables", "useRepairKit", 1],
    ["ItemConsumables", "useShieldCell", 1],
    ["FuelEconomy", "joinPortRepair", 1],
    ["PlanetManager", "dock", 3],
    ["PlanetManager", "undock", 1],
    ["PlanetManager", "upgradeBuilding", 2],
    ["PlanetManager", "settleMining", 1],
    ["PlanetManager", "setPlanetTaxes", 3],
    ["NavigationEngine", "initiateMove", 7],
    ["NavigationEngine", "completeMove", 1],
    ["NavigationEngine", "selfFinalize", 1],
    ["NavigationEngine", "cancelStaleEscrow", 1],
    ["AssetMarketplace", "buyAsset", 1],
  ];
  const results = [];
  for (const [c, fn, arity] of checks) {
    const entry = getAbiFunction(c, fn);
    if ((entry.inputs || []).length !== arity) {
      throw new Error(`ABI_ARITY_MISMATCH:${c}.${fn}:expected=${arity}:got=${(entry.inputs || []).length}`);
    }
    results.push({ contract: c, fn, inputs: entry.inputs.map((i) => `${i.name}:${i.type}`) });
  }
  return { ok: true, abiManifestHash: ABI_MANIFEST_HASH, verifiedCount: results.length, results };
}

export function generateBrowserFreshSalt(usedSaltsSet) {
  const used = usedSaltsSet || new Set();
  for (let i = 0; i < 32; i++) {
    const bytes = new Uint8Array(31);
    globalThis.crypto.getRandomValues(bytes);
    let val = 0n;
    for (const b of bytes) val = (val << 8n) | BigInt(b);
    if (val === 0n || val >= BN254_FR) continue;
    const hex = "0x" + val.toString(16).padStart(64, "0");
    if (!used.has(hex)) return hex;
  }
  throw new Error("CSPRNG_SALT_EXHAUSTED");
}

export function coordToSector([x, y, z]) {
  const sx = BigInt(Math.floor(Number(x) / 8));
  const sy = BigInt(Math.floor(Number(y) / 8));
  const sz = BigInt(Math.floor(Number(z) / 8));
  return (sx << 32n) | (sy << 16n) | sz;
}

function withTimeout(promise, ms, code) {
  let timer;
  const timeoutPromise = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(code)), ms);
  });
  return Promise.race([promise, timeoutPromise]).finally(() => clearTimeout(timer));
}

export class FailClosedTxLock {
  constructor(onChange = null) {
    this.state = "IDLE";
    this.action = null;
    this.txHash = null;
    this.error = null;
    this.history = [];
    this.onChange = onChange;
  }

  _emit() {
    if (typeof this.onChange === "function") {
      this.onChange({
        state: this.state,
        action: this.action,
        txHash: this.txHash,
        error: this.error,
        history: this.history.slice(0, 12),
      });
    }
  }

  isLocked() {
    return (
      this.state === "PROVING" ||
      this.state === "PREFLIGHT" ||
      this.state === "AWAITING_SIGNATURE" ||
      this.state === "BROADCAST" ||
      this.state === "BROADCAST_UNKNOWN"
    );
  }

  async run({
    action,
    worldPaused,
    provider,
    expectedAccount,
    expectedChainId,
    manifestChainId = null,
    poseidon2Verified = false,
    proveFn = null,
    proveTimeoutMs = 120_000,
    preflightTimeoutMs = PRE_BROADCAST_TIMEOUT_MS,
    executeTimeoutMs = 60_000,
    execute,
  }) {
    if (this.isLocked()) {
      throw new Error(`TX_LOCK_ACTIVE:${this.state}:${this.action}`);
    }
    if (worldPaused && !PAUSE_EXEMPT_ACTIONS.has(action)) {
      throw new Error(`WORLD_PAUSED_BLOCKED:${action}`);
    }
    // H5: Fail-closed by default (poseidon2Verified defaults to false!)
    if (provider && !poseidon2Verified && POSEIDON2_GATED_ACTIONS.has(action)) {
      throw new Error(`POSEIDON2_GATE_BLOCKED:${action}: 鏈上 Poseidon2Hasher H1 校驗未通過，已硬性阻斷交易`);
    }

    this.action = action;
    this.txHash = null;
    this.error = null;

    // WO-1: Pre-broadcast ZK proving phase. Any error or timeout here transitions cleanly to FAILED
    // (NEVER BROADCAST_UNKNOWN) because zero RPC transaction has been broadcast yet.
    let proofResult = null;
    if (provider && typeof proveFn === "function") {
      this.state = "PROVING";
      this._emit();
      try {
        proofResult = await withTimeout(
          Promise.resolve().then(() => proveFn()),
          proveTimeoutMs,
          "PROVE_TIMEOUT"
        );
      } catch (proveErr) {
        const msg = proveErr?.message || String(proveErr);
        this.state = "FAILED";
        this.error = msg;
        this.history.unshift({
          ts: Date.now(),
          action,
          status: "FAILED",
          txHash: null,
          detail: `PROVE_STAGE:${msg}`,
        });
        this._emit();
        throw proveErr;
      }
    }

    this.state = "PREFLIGHT";
    this._emit();

    try {
      if (provider && typeof provider.request === "function") {
        // M3: Real Promise.race timeout so hanging RPC/wallet cannot wedge PREFLIGHT
        const [accounts, chainHex] = await withTimeout(
          Promise.all([
            provider.request({ method: "eth_accounts" }),
            provider.request({ method: "eth_chainId" }),
          ]),
          preflightTimeoutMs,
          "PRE_BROADCAST_TIMEOUT"
        );
        const active = (accounts?.[0] || "").toLowerCase();
        if (expectedAccount && active && !provider.isDirectRpc && active !== expectedAccount.toLowerCase()) {
          throw new Error(`ACCOUNT_MISMATCH:expected=${expectedAccount}:got=${active}`);
        }
        const liveChainId = Number(BigInt(chainHex));
        if (expectedChainId != null && liveChainId !== Number(expectedChainId)) {
          throw new Error(`CHAIN_ID_MISMATCH:expected=${expectedChainId}:got=${liveChainId}`);
        }
        if (manifestChainId != null && liveChainId !== Number(manifestChainId)) {
          throw new Error(`MANIFEST_CHAIN_MISMATCH:manifest=${manifestChainId}:live=${liveChainId}`);
        }
      }

      this.state = "AWAITING_SIGNATURE";
      this._emit();

      const res = await withTimeout(Promise.resolve().then(() => execute(proofResult)), executeTimeoutMs, "EXECUTE_TIMEOUT");

      // H3: Lock itself enforces txHash & receipt invariant (never trusts caller!)
      const hasValidHash = typeof res?.txHash === "string" && /^0x[0-9a-fA-F]{64}$/.test(res.txHash);
      if (provider) {
        if (!hasValidHash) {
          throw new Error(`INVALID_LIVE_TX_HASH:${res?.txHash ?? "missing"}`);
        }
        if (!res?.receipt || res.receipt.status !== "0x1") {
          throw new Error(`INVALID_LIVE_TX_RECEIPT:${res?.receipt?.status ?? "missing"}`);
        }
        this.txHash = res.txHash;
        this.state = "CONFIRMED";
      } else {
        // OFFLINE_DEMO can NEVER be marked CONFIRMED even if caller passed a fake hash
        this.txHash = null;
        this.state = "DEMO_OK";
      }

      this.history.unshift({
        ts: Date.now(),
        action,
        status: this.state,
        txHash: this.txHash,
        detail: res?.detail || (this.state === "CONFIRMED" ? "ON_CHAIN_CONFIRMED" : "OFFLINE_DEMO_LOCAL"),
      });
      this._emit();
      return res;
    } catch (err) {
      const msg = err?.message || String(err);
      const isBroadcastUnknown = /BROADCAST_UNKNOWN|TIMEOUT_AFTER_SEND|EXECUTE_TIMEOUT/i.test(msg);
      const hashMatch = msg.match(/0x[0-9a-fA-F]{64}/);
      if (isBroadcastUnknown && hashMatch) this.txHash = hashMatch[0];
      this.state = isBroadcastUnknown ? "BROADCAST_UNKNOWN" : "FAILED";
      this.error = msg;
      this.history.unshift({
        ts: Date.now(),
        action,
        status: this.state,
        txHash: this.txHash,
        detail: msg,
      });
      this._emit();
      throw err;
    }
  }

  // M2: Explicit reconciliation path for BROADCAST_UNKNOWN so lock never permanently deadlocks
  async reconcileBroadcastUnknown(provider) {
    if (this.state !== "BROADCAST_UNKNOWN") return { status: this.state, resolved: true };
    if (provider && this.txHash) {
      const receipt = await withTimeout(
        provider.request({ method: "eth_getTransactionReceipt", params: [this.txHash] }),
        PRE_BROADCAST_TIMEOUT_MS,
        "RECONCILE_TIMEOUT"
      );
      if (receipt) {
        this.state = receipt.status === "0x1" ? "CONFIRMED" : "FAILED";
        this.error = receipt.status === "0x1" ? null : `TX_REVERTED:${this.txHash}`;
        this.history.unshift({
          ts: Date.now(),
          action: this.action || "reconcile",
          status: this.state,
          txHash: this.txHash,
          detail: "RECONCILED_ON_CHAIN",
        });
        this._emit();
        return { status: this.state, resolved: true, receipt };
      }
      return { status: "BROADCAST_UNKNOWN", resolved: false };
    }
    return { status: "BROADCAST_UNKNOWN", resolved: false };
  }

  forceResetAfterAudit() {
    if (this.state !== "BROADCAST_UNKNOWN") {
      throw new Error(`FORCE_RESET_ONLY_FOR_BROADCAST_UNKNOWN:${this.state}`);
    }
    this.state = "IDLE";
    this.action = null;
    this.error = null;
    this._emit();
  }

  resetAfterReconcile() {
    if (this.state === "BROADCAST_UNKNOWN") return;
    this.state = "IDLE";
    this.action = null;
    this.error = null;
    this._emit();
  }
}

export function createInitialDraftStore() {
  return {
    navDraft: {
      tx: 32781,
      ty: 32764,
      tz: 32768,
      zSlice: 32768,
      exploreOnArrival: true,
    },
    radarDraft: {
      rangeMode: 0,
      minTier: 1,
      targetAddr: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
      targetCoord: [32781, 32764, 32768],
      selectedScannedFleetId: null,
    },
    combatDraft: {
      activeChallengeId: 42,
      selectedShipIds: [1011, 2012, 3013],
      orderShipIds: [1011, 2012, 3013],
      commitSaltWalSaved: false,
      commitSaltHex: null,
      phase: "COMMIT",
    },
    shipyardDraft: {
      mintType: 101,
      selectedRepairShipIds: [1011],
      dockHours: 6,
      towTargetPlanetId: 0,
    },
    marketDraft: {
      mode: "SECTOR",
      sellResId: 1,
      sellAmount: 250,
      buyResId: 0,
      buyAmount: 120,
      p2pSellResId: 2,
      p2pSellAmount: 200,
      p2pBuyResId: 0,
      p2pBuyAmount: 850,
      deepSpaceRiskAck: false,
    },
  };
}
