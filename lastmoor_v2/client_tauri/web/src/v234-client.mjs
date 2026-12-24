/**
 * Lastmoor v2.3.5 — Live EVM JSON-RPC / EIP-1193 Contract Wiring, Fail-Closed tx_lock & L3 DraftStore
 * - Real ABI calldata encoding & eth_call / eth_sendTransaction / eth_getTransactionReceipt execution
 * - Verified 4-byte selectors matching Foundry cast sig + named ABI definitions in ./abi/index.mjs
 * - Zero fake txHashes: live chain mode strictly broadcasts real txs and reconciles real receipts
 */
import { ABIS, ABI_MANIFEST_HASH } from "./abi/index.mjs";

export const BN254_FR = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001n;
export const PRE_BROADCAST_TIMEOUT_MS = 12_000;

export const NOIR_H1_VECTOR = {
  coord: [32771, 32769, 32775],
  salt: "0x" + (987654321n).toString(16).padStart(64, "0"),
  expectedHash: "0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4",
};

// Foundry `cast sig` verified 4-byte selectors (v2.3.4)
export const SELECTORS = {
  gameTime: "0xa5d1c0c0",
  paused: "0x5c975abb",
  modules: "0xb0b6cc1a",
  hashCoord: "0xba8add11",
  ownerFleetId: "0xf3cdc680",
  balanceOf: "0x00fdd58e",
  scanSector: "0x8c8c0f10",
  getLastScan: "0x4500937a",
  lastScanAt: "0x1d991766",
  activeChallengeForTarget: "0x9a3b3979",
  challengeScannedTarget: "0x571d0787",
  challengeTarget: "0xc53d0d77",
  selfFinalize: "0x0dd83192",
  joinPortRepair: "0x586e663b",
  emergencyRepairShip: "0x7ab0b051",
  cancelSectorOrder: "0xc0710692",
  cancelDeepSpaceOrder: "0xedd22b85",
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

export const FLEET_STATE_PRECEDENCE = [
  "DERELICT",
  "P2P_LOCKED",
  "COMBAT_LOCKED",
  "MOVING",
  "DISABLED",
  "DOCKED",
  "ACTIVE",
];

export const PAUSE_EXEMPT_ACTIONS = new Set([
  "NavigationEngine.selfFinalize",
  "NavigationEngine.cancelStaleEscrow",
  "MarketExchange.cancelSectorOrder",
  "MarketExchange.cancelDeepSpaceOrder",
]);

// ─── STRICT PRE-FLIGHT INPUT VALIDATION (NEVER COALESCE EMPTY TO 0) ─────────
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

export function decodeWordUint(rawHex, wordIndex = 0) {
  const clean = String(rawHex || "0x").replace(/^0x/, "");
  const slice = clean.slice(wordIndex * 64, (wordIndex + 1) * 64);
  if (!slice) return 0n;
  return BigInt("0x" + slice);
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

export function encodeSingleUint(selector, val) {
  return selector + padUint(val);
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

// ─── UNIFIED JSON-RPC PROVIDER ADAPTER (Anvil / Direct RPC) ──────────────────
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

export async function sendTxAndWaitReceipt({ provider, from, to, data, gas = "0x4c4b40", pollMs = 150, timeoutMs = 20_000 }) {
  const txHash = await provider.request({
    method: "eth_sendTransaction",
    params: [{ from, to, data, gas }],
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

// ─── LIVE ON-CHAIN READS & WRITES ────────────────────────────────────────────
export async function fetchLiveWorldState({ provider, manifest, account }) {
  const worldCore = manifest.worldCore;
  const fleetReg = manifest.fleetRegistry || manifest.modules?.FLEET_REGISTRY;
  const vault = manifest.resourceVault || manifest.modules?.RESOURCE_VAULT;
  const radar = manifest.combatRadar || manifest.modules?.COMBAT_RADAR;
  const hasher = manifest.modules?.POSEIDON2_HASHER;

  const [chainHex, gtRaw, pausedRaw, fleetIdRaw, b0, b1, b2, b3, h1Raw] = await Promise.all([
    provider.request({ method: "eth_chainId", params: [] }),
    ethCall(provider, worldCore, SELECTORS.gameTime),
    ethCall(provider, worldCore, SELECTORS.paused),
    ethCall(provider, fleetReg, encodeOwnerFleetId(account)),
    ethCall(provider, vault, encodeBalanceOf(account, 0)),
    ethCall(provider, vault, encodeBalanceOf(account, 1)),
    ethCall(provider, vault, encodeBalanceOf(account, 2)),
    ethCall(provider, vault, encodeBalanceOf(account, 3)),
    hasher ? ethCall(provider, hasher, encodeHashCoord(NOIR_H1_VECTOR.coord, NOIR_H1_VECTOR.salt)) : Promise.resolve(null),
  ]);

  const poseidon2Ok = Boolean(h1Raw && h1Raw.toLowerCase() === NOIR_H1_VECTOR.expectedHash);
  const fleetId = Number(decodeWordUint(fleetIdRaw, 0));

  let lastScan = { scanCenter: [0, 0, 0], expiresAt: 0, targets: [] };
  let lastScanAt = 0;
  let activeChallengeId = 0;
  if (fleetId > 0 && radar) {
    const [scanRaw, scanAtRaw, chRaw] = await Promise.all([
      ethCall(provider, radar, encodeSingleUint(SELECTORS.getLastScan, fleetId)),
      ethCall(provider, radar, encodeSingleUint(SELECTORS.lastScanAt, fleetId)),
      ethCall(provider, radar, encodeSingleUint(SELECTORS.activeChallengeForTarget, fleetId)),
    ]);
    // getLastScan returns (uint32[3] scanCenter, uint64 expiresAt, uint8 count, uint256[5] targetFleetIds) -> 10 static words
    const cx = Number(decodeWordUint(scanRaw, 0));
    const cy = Number(decodeWordUint(scanRaw, 1));
    const cz = Number(decodeWordUint(scanRaw, 2));
    const expiresAt = Number(decodeWordUint(scanRaw, 3));
    const count = Number(decodeWordUint(scanRaw, 4));
    const targets = [];
    for (let i = 0; i < Math.min(count, 5); i++) {
      targets.push(Number(decodeWordUint(scanRaw, 5 + i)));
    }
    lastScan = { scanCenter: [cx, cy, cz], expiresAt, targets };
    lastScanAt = Number(decodeWordUint(scanAtRaw, 0));
    activeChallengeId = Number(decodeWordUint(chRaw, 0));
  }

  return {
    chainId: Number(BigInt(chainHex)),
    gameTime: Number(decodeWordUint(gtRaw, 0)),
    paused: decodeWordUint(pausedRaw, 0) !== 0n,
    poseidon2Ok,
    fleetId,
    resources: {
      0: Number(decodeWordUint(b0, 0) / 10n ** 18n),
      1: Number(decodeWordUint(b1, 0) / 10n ** 18n),
      2: Number(decodeWordUint(b2, 0) / 10n ** 18n),
      3: Number(decodeWordUint(b3, 0) / 10n ** 18n),
    },
    lastScan,
    lastScanAt,
    activeChallengeId,
  };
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
  // Read back real on-chain scan results via getLastScan(fleetId)
  const scanRaw = await ethCall(provider, combatRadar, encodeSingleUint(SELECTORS.getLastScan, fleetId));
  const expiresAt = Number(decodeWordUint(scanRaw, 3));
  const count = Number(decodeWordUint(scanRaw, 4));
  const targets = [];
  for (let i = 0; i < Math.min(count, 5); i++) {
    targets.push(Number(decodeWordUint(scanRaw, 5 + i)));
  }
  return { ...res, expiresAt, targets };
}

export async function sendChallengeScannedTarget({ provider, from, combatRadar, fleetId, targetFleetId }) {
  from = assertValidAddress(from, "from");
  combatRadar = assertValidAddress(combatRadar, "combatRadar");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  targetFleetId = assertPositiveInt(targetFleetId, "targetFleetId");
  const data = encodeChallengeScannedTarget(fleetId, targetFleetId);
  const res = await sendTxAndWaitReceipt({ provider, from, to: combatRadar, data });
  const chRaw = await ethCall(provider, combatRadar, encodeSingleUint(SELECTORS.activeChallengeForTarget, targetFleetId));
  return { ...res, challengeId: Number(decodeWordUint(chRaw, 0)) };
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

export async function sendSelfFinalize({ provider, from, navigationEngine, fleetId }) {
  from = assertValidAddress(from, "from");
  navigationEngine = assertValidAddress(navigationEngine, "navigationEngine");
  fleetId = assertPositiveInt(fleetId, "fleetId");
  return sendTxAndWaitReceipt({ provider, from, to: navigationEngine, data: encodeSingleUint(SELECTORS.selfFinalize, fleetId) });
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

export async function sendCancelOrder({ provider, from, marketExchange, orderId, isDeepSpace }) {
  from = assertValidAddress(from, "from");
  marketExchange = assertValidAddress(marketExchange, "marketExchange");
  orderId = assertPositiveInt(orderId, "orderId");
  const sel = isDeepSpace ? SELECTORS.cancelDeepSpaceOrder : SELECTORS.cancelSectorOrder;
  return sendTxAndWaitReceipt({ provider, from, to: marketExchange, data: encodeSingleUint(sel, orderId) });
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
    ["CombatRadar", "challengeTarget", 5],
    ["CombatRadar", "scanSector", 4],
    ["CombatRadar", "challengeScannedTarget", 2],
    ["CombatRadar", "respondRadarPing", 2],
    ["CombatRadar", "activateTowBeacon", 2],
    ["CombatEngine", "commitFormation", 3],
    ["CombatEngine", "revealFormation", 3],
    ["CombatEngine", "settleCombatBatch", 2],
    ["CombatEngine", "resolveTimeout", 1],
    ["MarketExchange", "createSectorOrder", 5],
    ["MarketExchange", "createDeepSpaceOrder", 7],
    ["ShipRegistry", "emergencyRepairShip", 1],
    ["ShipRegistry", "isShipLocked", 1],
    ["FuelEconomy", "joinPortRepair", 1],
    ["NavigationEngine", "initiateMove", 7],
    ["NavigationEngine", "selfFinalize", 1],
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
      this.state === "PREFLIGHT" ||
      this.state === "AWAITING_SIGNATURE" ||
      this.state === "BROADCAST" ||
      this.state === "BROADCAST_UNKNOWN"
    );
  }

  async run({ action, worldPaused, provider, expectedAccount, expectedChainId, execute }) {
    if (this.isLocked()) {
      throw new Error(`TX_LOCK_ACTIVE:${this.state}:${this.action}`);
    }
    if (worldPaused && !PAUSE_EXEMPT_ACTIONS.has(action)) {
      throw new Error(`WORLD_PAUSED_BLOCKED:${action}`);
    }
    this.state = "PREFLIGHT";
    this.action = action;
    this.txHash = null;
    this.error = null;
    this._emit();

    try {
      if (provider && typeof provider.request === "function") {
        const ac = new AbortController();
        const timer = setTimeout(() => ac.abort(), PRE_BROADCAST_TIMEOUT_MS);
        try {
          const [accounts, chainHex] = await Promise.all([
            provider.request({ method: "eth_accounts" }),
            provider.request({ method: "eth_chainId" }),
          ]);
          if (ac.signal.aborted) throw new Error("PRE_BROADCAST_TIMEOUT");
          const active = (accounts?.[0] || "").toLowerCase();
          if (expectedAccount && active && !provider.isDirectRpc && active !== expectedAccount.toLowerCase()) {
            throw new Error(`ACCOUNT_MISMATCH:expected=${expectedAccount}:got=${active}`);
          }
          if (expectedChainId != null && Number(BigInt(chainHex)) !== Number(expectedChainId)) {
            throw new Error(`CHAIN_ID_MISMATCH:expected=${expectedChainId}:got=${Number(BigInt(chainHex))}`);
          }
        } finally {
          clearTimeout(timer);
        }
      }

      this.state = "AWAITING_SIGNATURE";
      this._emit();

      const res = await execute();
      this.txHash = res?.txHash || null;
      this.state = "CONFIRMED";
      this.history.unshift({
        ts: Date.now(),
        action,
        status: "CONFIRMED",
        txHash: this.txHash,
        detail: res?.detail || "OK",
      });
      this._emit();
      return res;
    } catch (err) {
      const msg = err?.message || String(err);
      const isBroadcastUnknown = /BROADCAST_UNKNOWN|TIMEOUT_AFTER_SEND/i.test(msg);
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

  resetAfterReconcile() {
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
      tz: 32778,
      zSlice: 32778,
      exploreOnArrival: true,
    },
    radarDraft: {
      rangeMode: 0,
      minTier: 1,
      targetAddr: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
      targetCoord: [32781, 32764, 32778],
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
      deepSpaceRiskAck: false,
    },
  };
}
