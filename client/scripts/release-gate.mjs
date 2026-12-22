/**
 * U-21a Release Gate (Invariant #5):
 * Shared by build-web.mjs, serve-web.mjs, and package-playtest.mjs.
 * Verifies:
 *   1. defaultChainId === 84532 (unless ALLOW_LOCAL_DEFAULT_CHAIN=1 -> forces DEV-ONLY)
 *   2. 22/22 valid non-zero contract addresses
 *   3. Live on-chain contract identity via JSON-RPC:
 *      - eth_chainId matches targetChainId
 *      - eth_getCode != "0x" on core contracts (rejects EOAs / empty addresses)
 *      - Real eth_call view probes (FuelToken.symbol(), MainPlanetPool.mainPlanetId()==1,
 *        FleetStateMachine.spawnCoordHash()!=0, PlanetNFT.totalSupply()>=1)
 *   Any local dev bypass flag (ALLOW_LOCAL_DEFAULT_CHAIN=1 or DEV_SKIP_ONCHAIN_GATE=1)
 *   strictly stamps releaseMode="DEV-ONLY" for both HTTP headers and UI banner.
 */
import fs from "node:fs";

export const REQUIRED_CONTRACT_KEYS = [
  "radar",
  "fsm",
  "pioneer",
  "hasher",
  "exploration",
  "fuel",
  "infra",
  "market",
  "planets",
  "lens",
  "deedMarket",
  "deedNft",
  "escrow",
  "docking",
  "mainPool",
  "ledger",
  "recipeEngine",
  "shipyard",
  "facilityRegistry",
  "shipRepair",
  "planetMarket",
  "combat",
];

// Function selectors (keccak256 4-byte):
// symbol()          -> 0x95d89b41
// mainPlanetId()    -> 0x5c36b186 (verified dynamically if needed; we also probe spawnCoordHash() and totalSupply())
// spawnCoordHash()  -> 0x2088a1e7 (computed via viem keccak256 below to avoid any hardcoded typo!)
import { encodeFunctionData, decodeFunctionResult, parseAbi } from "viem";

const PROBE_ABIS = {
  fuel: parseAbi(["function symbol() view returns (string)"]),
  fsm: parseAbi([
    "function spawnCoordHash() view returns (bytes32)",
    "function mainPlanetPool() view returns (address)",
    "function planetDocking() view returns (address)",
    "function fuelToken() view returns (address)",
  ]),
  mainPool: parseAbi([
    "function mainPlanetId() view returns (uint256)",
    "function fleetState() view returns (address)",
    "function planetDocking() view returns (address)",
    "function fuel() view returns (address)",
  ]),
  docking: parseAbi([
    "function fleetState() view returns (address)",
    "function mainPlanetPool() view returns (address)",
    "function planets() view returns (address)",
    "function fuelToken() view returns (address)",
  ]),
  planets: parseAbi(["function ownerOf(uint256 tokenId) view returns (address)"]),
};

export const PINNED_84532_FROM_BLOCK = 72481997;

export const PINNED_84532_CORE_ANCHORS = Object.freeze({
  fsm: "0x78a70e1ca4bf68284bc616ebcf34a6a06fa8274e",
  fuel: "0x47b1ca340c2c932e20091bd382e80989501091e2",
  planets: "0xe0b6600f5fbb44c7f4e1ef3fbe32e88a233f9df3",
  docking: "0x1c23a6d89f95ef3148bcda8e242cab145bf9c0e4",
  mainPool: "0x0c8b5822b6e02cda722174f19a1439a7495a3fa6",
  exploration: "0x8f8058cfae2fa14b16620e3d130445390c1cf1c1",
  pioneer: "0x978e3286eb805934215a88694d80b09aded68d90",
  radar: "0x1aa0558d85a0d734fd051e17ed0d29c6e01ac09c",
  hasher: "0x608fc878f19cd281509339df37aa607036e4d4b8",
  infra: "0xbc9337c815525c89ebb5b7990e7422ba17eb40f2",
  market: "0x8fc705522756cfd4e1e72a83c770b31bc9edb497",
  ledger: "0x416c42991d05b31e9a6dc209e91ad22b79d87ae6",
});

export const ALLOWED_BASE_SEPOLIA_RPC_HOSTS = [
  "sepolia.base.org",
  "base-sepolia.g.alchemy.com",
  "base-sepolia.infura.io",
  "base-sepolia-rpc.publicnode.com",
  "base-sepolia.publicnode.com",
  "base-sepolia.drpc.org",
  "base-sepolia.blockpi.network",
  "base-sepolia.blastapi.io",
];

export function isAllowedBaseSepoliaRpcUrl(rpcUrl) {
  if (typeof rpcUrl !== "string" || !rpcUrl.trim()) return false;
  let parsed;
  try {
    parsed = new URL(rpcUrl.trim());
  } catch {
    return false;
  }
  if (parsed.protocol !== "https:") return false;
  const host = parsed.hostname.toLowerCase();
  if (
    host === "localhost" ||
    host === "127.0.0.1" ||
    host === "0.0.0.0" ||
    host === "::1" ||
    host === "[::1]" ||
    /^10\./.test(host) ||
    /^192\.168\./.test(host) ||
    /^172\.(1[6-9]|2\d|3[0-1])\./.test(host)
  ) {
    return false;
  }
  if (ALLOWED_BASE_SEPOLIA_RPC_HOSTS.includes(host)) return true;
  if (host.endsWith(".base.org") || host.endsWith(".quiknode.pro")) return true;
  return false;
}

export function isValidNonZeroAddress(addr) {
  return (
    typeof addr === "string" &&
    /^0x[0-9a-fA-F]{40}$/.test(addr) &&
    addr.toLowerCase() !== "0x0000000000000000000000000000000000000000"
  );
}

async function rpcCall(rpcUrl, method, params = [], fetchImpl = globalThis.fetch) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 8000);
  try {
    const res = await fetchImpl(rpcUrl, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
      signal: controller.signal,
    });
    if (!res.ok) {
      throw new Error(`RPC HTTP ${res.status} for ${method}`);
    }
    const json = await res.json();
    if (json.error) {
      throw new Error(`RPC error for ${method}: ${json.error.message || JSON.stringify(json.error)}`);
    }
    return json.result;
  } finally {
    clearTimeout(timer);
  }
}

export async function verifyOnChainContractIdentity(targetChainId, rpcUrl, contracts, fetchImpl = globalThis.fetch) {
  if (!rpcUrl) {
    throw new Error(`Release gate failed: missing RPC URL for chain ${targetChainId}`);
  }
  const chainHex = await rpcCall(rpcUrl, "eth_chainId", [], fetchImpl);
  const liveChainId = parseInt(String(chainHex), 16);
  if (liveChainId !== Number(targetChainId)) {
    throw new Error(`Release gate failed: RPC chainId=${liveChainId} does not match expected ${targetChainId}`);
  }

  // 0. Distinct-address check across all 22 required contracts (blocks same-address bypass)
  const seenAddrs = new Map();
  const duplicatePairs = [];
  for (const key of REQUIRED_CONTRACT_KEYS) {
    const addr = String(contracts[key] || "").toLowerCase();
    if (!/^0x[0-9a-f]{40}$/.test(addr)) continue;
    if (seenAddrs.has(addr)) {
      duplicatePairs.push(`${seenAddrs.get(addr)}==${key}(${addr})`);
    } else {
      seenAddrs.set(addr, key);
    }
  }
  if (duplicatePairs.length > 0) {
    throw new Error(
      `Release gate failed: duplicate contract address(es) detected across the 22 required keys: ${duplicatePairs.slice(0, 6).join(", ")}`
    );
  }

  // 1. eth_getCode check on all 22 required contracts (rejects EOAs / undeployed addresses)
  const emptyCodeKeys = [];
  for (const key of REQUIRED_CONTRACT_KEYS) {
    const addr = contracts[key];
    const code = await rpcCall(rpcUrl, "eth_getCode", [addr, "latest"], fetchImpl);
    if (!code || code === "0x" || code.length <= 2) {
      emptyCodeKeys.push(`${key}@${addr}`);
    }
  }
  if (emptyCodeKeys.length > 0) {
    throw new Error(
      `Release gate failed: ${emptyCodeKeys.length} contract(s) on chain ${targetChainId} have empty bytecode (EOA or undeployed): ${emptyCodeKeys.slice(0, 6).join(", ")}`
    );
  }

  // 2. Semantic view probes confirming actual contract identities (not arbitrary dummy contracts)
  const fuelSymRaw = await rpcCall(
    rpcUrl,
    "eth_call",
    [{ to: contracts.fuel, data: encodeFunctionData({ abi: PROBE_ABIS.fuel, functionName: "symbol" }) }, "latest"],
    fetchImpl
  );
  const fuelSymbol = decodeFunctionResult({ abi: PROBE_ABIS.fuel, functionName: "symbol", data: fuelSymRaw });
  if (!fuelSymbol || typeof fuelSymbol !== "string" || fuelSymbol.length === 0) {
    throw new Error(`Release gate failed: FuelToken(${contracts.fuel}).symbol() returned empty`);
  }

  const spawnRaw = await rpcCall(
    rpcUrl,
    "eth_call",
    [{ to: contracts.fsm, data: encodeFunctionData({ abi: PROBE_ABIS.fsm, functionName: "spawnCoordHash" }) }, "latest"],
    fetchImpl
  );
  const spawnHash = decodeFunctionResult({ abi: PROBE_ABIS.fsm, functionName: "spawnCoordHash", data: spawnRaw });
  if (!spawnHash || spawnHash === "0x0000000000000000000000000000000000000000000000000000000000000000") {
    throw new Error(`Release gate failed: FleetStateMachine(${contracts.fsm}).spawnCoordHash() is zero`);
  }

  const mpRaw = await rpcCall(
    rpcUrl,
    "eth_call",
    [{ to: contracts.mainPool, data: encodeFunctionData({ abi: PROBE_ABIS.mainPool, functionName: "mainPlanetId" }) }, "latest"],
    fetchImpl
  );
  const mainPid = decodeFunctionResult({ abi: PROBE_ABIS.mainPool, functionName: "mainPlanetId", data: mpRaw });
  if (BigInt(mainPid) !== 1n) {
    throw new Error(`Release gate failed: MainPlanetPool(${contracts.mainPool}).mainPlanetId()=${mainPid} (expected 1)`);
  }

  const p1OwnerRaw = await rpcCall(
    rpcUrl,
    "eth_call",
    [{ to: contracts.planets, data: encodeFunctionData({ abi: PROBE_ABIS.planets, functionName: "ownerOf", args: [1n] }) }, "latest"],
    fetchImpl
  );
  const p1Owner = decodeFunctionResult({ abi: PROBE_ABIS.planets, functionName: "ownerOf", data: p1OwnerRaw });
  if (!isValidNonZeroAddress(p1Owner)) {
    throw new Error(`Release gate failed: PlanetNFT(${contracts.planets}).ownerOf(1) invalid`);
  }

  // 3. U-23b Cross-wiring identity verification (FleetStateMachine <-> MainPlanetPool <-> PlanetDocking)
  // Blocks arbitrary dummy contracts from bypassing the release gate.
  const crossChecks = [
    { label: "FleetStateMachine.mainPlanetPool", target: contracts.fsm, abi: PROBE_ABIS.fsm, fn: "mainPlanetPool", expected: contracts.mainPool },
    { label: "FleetStateMachine.planetDocking", target: contracts.fsm, abi: PROBE_ABIS.fsm, fn: "planetDocking", expected: contracts.docking },
    { label: "FleetStateMachine.fuelToken", target: contracts.fsm, abi: PROBE_ABIS.fsm, fn: "fuelToken", expected: contracts.fuel },
    { label: "MainPlanetPool.fleetState", target: contracts.mainPool, abi: PROBE_ABIS.mainPool, fn: "fleetState", expected: contracts.fsm },
    { label: "MainPlanetPool.planetDocking", target: contracts.mainPool, abi: PROBE_ABIS.mainPool, fn: "planetDocking", expected: contracts.docking },
    { label: "MainPlanetPool.fuel", target: contracts.mainPool, abi: PROBE_ABIS.mainPool, fn: "fuel", expected: contracts.fuel },
    { label: "PlanetDocking.fleetState", target: contracts.docking, abi: PROBE_ABIS.docking, fn: "fleetState", expected: contracts.fsm },
    { label: "PlanetDocking.mainPlanetPool", target: contracts.docking, abi: PROBE_ABIS.docking, fn: "mainPlanetPool", expected: contracts.mainPool },
    { label: "PlanetDocking.planets", target: contracts.docking, abi: PROBE_ABIS.docking, fn: "planets", expected: contracts.planets },
    { label: "PlanetDocking.fuelToken", target: contracts.docking, abi: PROBE_ABIS.docking, fn: "fuelToken", expected: contracts.fuel },
  ];
  for (const chk of crossChecks) {
    const raw = await rpcCall(
      rpcUrl,
      "eth_call",
      [{ to: chk.target, data: encodeFunctionData({ abi: chk.abi, functionName: chk.fn }) }, "latest"],
      fetchImpl
    );
    const actual = String(decodeFunctionResult({ abi: chk.abi, functionName: chk.fn, data: raw }) || "").toLowerCase();
    if (actual !== String(chk.expected || "").toLowerCase()) {
      throw new Error(
        `Release gate failed: cross-wiring mismatch at ${chk.label}()=${actual} (expected manifest ${chk.expected})`
      );
    }
  }

  return {
    liveChainId,
    fuelSymbol,
    spawnHash,
    mainPlanetId: Number(mainPid),
    verifiedContracts: REQUIRED_CONTRACT_KEYS.length,
    crossWiringVerified: crossChecks.length,
  };
}

export async function verifyReleaseGate(options = {}) {
  const {
    deploymentsPath,
    env = process.env,
    fetchImpl = globalThis.fetch,
    stage = "release",
  } = options;

  if (!deploymentsPath || !fs.existsSync(deploymentsPath)) {
    throw new Error(`[${stage}] Missing deployments.json at ${deploymentsPath}`);
  }
  const manifest = JSON.parse(fs.readFileSync(deploymentsPath, "utf8"));
  const allowLocalDefault = env.ALLOW_LOCAL_DEFAULT_CHAIN === "1";
  const devSkipOnChain = env.DEV_SKIP_ONCHAIN_GATE === "1";
  const isDevOnly = allowLocalDefault || devSkipOnChain;
  const releaseMode = isDevOnly ? "DEV-ONLY" : "PRODUCTION";

  const defaultChainId = Number(manifest?.defaultChainId || 0);
  if (!allowLocalDefault && defaultChainId !== 84532) {
    throw new Error(
      `[${stage}] Release gate blocked: defaultChainId must be 84532 (got ${defaultChainId}). Set ALLOW_LOCAL_DEFAULT_CHAIN=1 only for DEV-ONLY local builds.`
    );
  }
  const targetChainId = allowLocalDefault
    ? Number(env.LOCAL_TARGET_CHAIN_ID || (manifest?.networks?.["31337"] ? 31337 : defaultChainId))
    : 84532;

  const net = manifest?.networks?.[String(targetChainId)];
  if (!net || typeof net !== "object") {
    throw new Error(`[${stage}] Release gate blocked: missing network entry for chainId ${targetChainId} in deployments.json`);
  }
  // U-24d: Strictly enforce numeric net.chainId === targetChainId BEFORE any RPC call
  if (typeof net.chainId !== "number" || !Number.isInteger(net.chainId) || net.chainId !== targetChainId) {
    throw new Error(
      `[${stage}] Release gate blocked: network "${targetChainId}" requires numeric net.chainId === ${targetChainId} (got ${typeof net.chainId}: ${JSON.stringify(net.chainId)}).`
    );
  }

  const contracts = net.contracts || {};
  const missingOrInvalid = [];
  const addrToKey = new Map();
  const duplicateAddrs = [];
  for (const key of REQUIRED_CONTRACT_KEYS) {
    if (!isValidNonZeroAddress(contracts[key])) {
      missingOrInvalid.push(`${key}=${String(contracts[key] ?? "<missing>")}`);
      continue;
    }
    const norm = contracts[key].toLowerCase();
    if (addrToKey.has(norm)) {
      duplicateAddrs.push(`${key}==${addrToKey.get(norm)}(${contracts[key]})`);
    } else {
      addrToKey.set(norm, key);
    }
  }
  if (missingOrInvalid.length > 0) {
    throw new Error(
      `[${stage}] Release gate blocked: chain ${targetChainId} requires 22/22 valid non-zero contract addresses (${REQUIRED_CONTRACT_KEYS.length - missingOrInvalid.length}/22 valid). Invalid: ${missingOrInvalid.join(", ")}`
    );
  }
  if (duplicateAddrs.length > 0) {
    throw new Error(
      `[${stage}] Release gate blocked: duplicate contract address across distinct keys on chain ${targetChainId}: ${duplicateAddrs.slice(0, 6).join(", ")}`
    );
  }

  // U-24: Enforce positive integer fromBlock and pinned 84532 coreAddressAnchors
  const fromBlockNum = Number(net.fromBlock);
  if (!Number.isInteger(fromBlockNum) || fromBlockNum < 1) {
    throw new Error(
      `[${stage}] Release gate blocked: chain ${targetChainId} requires a real positive integer fromBlock (got ${String(net.fromBlock ?? "<missing>")}).`
    );
  }
  if (targetChainId === 84532 && !isDevOnly) {
    if (fromBlockNum !== PINNED_84532_FROM_BLOCK) {
      throw new Error(
        `[${stage}] Release gate blocked: chain 84532 fromBlock (${fromBlockNum}) must strictly equal pinned anchor (${PINNED_84532_FROM_BLOCK}).`
      );
    }
    const manifestAnchors = net.coreAddressAnchors;
    if (!manifestAnchors || typeof manifestAnchors !== "object") {
      throw new Error(
        `[${stage}] Release gate blocked: chain 84532 deployments.json is missing coreAddressAnchors.`
      );
    }
    for (const [k, pinnedAddr] of Object.entries(PINNED_84532_CORE_ANCHORS)) {
      const mAnchor = String(manifestAnchors[k] || "").toLowerCase();
      const cAddr = String(contracts[k] || "").toLowerCase();
      if (mAnchor !== pinnedAddr) {
        throw new Error(
          `[${stage}] Release gate blocked: chain 84532 coreAddressAnchors.${k} (${mAnchor || "<missing>"}) does not match pinned anchor (${pinnedAddr}).`
        );
      }
      if (cAddr !== pinnedAddr) {
        throw new Error(
          `[${stage}] Release gate blocked: chain 84532 contracts.${k} (${cAddr || "<missing>"}) does not match pinned core anchor (${pinnedAddr}).`
        );
      }
    }
  }

  let onChainProof = null;
  if (!devSkipOnChain) {
    const rpcUrl =
      targetChainId === 84532
        ? env.BASE_SEPOLIA_RPC_URL || net.rpc
        : env.ANVIL_RPC_URL || net.rpc;
    if (targetChainId === 84532 && !isDevOnly && !isAllowedBaseSepoliaRpcUrl(rpcUrl)) {
      throw new Error(
        `[${stage}] Release gate blocked: PRODUCTION 84532 RPC URL is not in the Base Sepolia HTTPS allowlist (${String(rpcUrl || "<empty>")}). Arbitrary local/fake RPC bypass is forbidden.`
      );
    }
    onChainProof = await verifyOnChainContractIdentity(targetChainId, rpcUrl, contracts, fetchImpl);
  }

  return {
    releaseMode,
    isDevOnly,
    targetChainId,
    validCount: REQUIRED_CONTRACT_KEYS.length,
    onChainVerified: !devSkipOnChain,
    onChainProof,
  };
}
