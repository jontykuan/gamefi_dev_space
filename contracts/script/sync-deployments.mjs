#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";

const args = process.argv.slice(2);
const chainIdArg = args[0] || "84532";
const chainIdNum = Number(chainIdArg);
if (!Number.isInteger(chainIdNum) || chainIdNum <= 0) {
  console.error(`Invalid chainId: ${chainIdArg}`);
  process.exit(1);
}
const repoRoot = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..", "..");
const broadcastPath =
  args[1] ||
  path.join(repoRoot, "contracts", "broadcast", "DeployAether.s.sol", String(chainIdArg), "run-latest.json");
const deploymentsPath = path.join(repoRoot, "client", "web", "deployments.json");

if (!fs.existsSync(broadcastPath)) {
  console.error(`Broadcast file not found: ${broadcastPath}`);
  process.exit(1);
}

const broadcast = JSON.parse(fs.readFileSync(broadcastPath, "utf8"));
if (broadcast.chain == null || !Number.isInteger(Number(broadcast.chain)) || Number(broadcast.chain) !== chainIdNum) {
  console.error(`Missing or mismatched broadcast.chain (${broadcast.chain}) vs requested chainId (${chainIdNum})`);
  process.exit(1);
}
const txs = broadcast.transactions || [];
const receipts = broadcast.receipts || [];

const CONTRACT_MAP = {
  GravityWaveRadar: "radar",
  FleetStateMachine: "fsm",
  PioneerShipNFT: "pioneer",
  Poseidon2CoordHasher: "hasher",
  Exploration: "exploration",
  FuelToken: "fuel",
  PlanetInfra: "infra",
  OrderbookMarket: "market",
  PlanetNFT: "planets",
  GameLens: "lens",
  PlanetDeedMarket: "deedMarket",
  PlanetDeedNFT: "deedNft",
  PaymentEscrow: "escrow",
  PlanetDocking: "docking",
  MainPlanetPool: "mainPool",
  CargoLedger: "ledger",
  RecipeEngine: "recipeEngine",
  Shipyard: "shipyard",
  FacilityRegistry: "facilityRegistry",
  ShipRepair: "shipRepair",
  PlanetMarket: "planetMarket",
  SnapshotCombat: "combat",
  PlanetDockingHarvestLib: "planetDockingHarvestLib",
  PlanetDockingBerthLib: "planetDockingBerthLib",
  DirectionTokens: "tokens",
  FleetRoster: "roster",
  GameConfig: "gameConfig",
  DrandQuicknetBeacon: "beacon",
  HonkVerifier: "moveVerifier",
  PlanetVaultAndRepairBay: "planetVaultAndRepairBay",
  ShipModuleManager: "shipModuleManager",
  DeepSpaceTrade: "deepSpaceTrade",
  DerelictSalvage: "derelictSalvage",
};

const deployed = {};
let minBlock = null;
let totalGas = 0n;

for (const tx of txs) {
  if (tx.transactionType === "CREATE" && tx.contractName && tx.contractAddress) {
    const key = CONTRACT_MAP[tx.contractName];
    if (key) {
      deployed[key] = tx.contractAddress;
    }
  }
}

if (txs.length > 0 && receipts.length === 0) {
  console.error("Broadcast contains transactions but zero receipts; refusing to sync unverified deployment.");
  process.exit(1);
}
const receiptByHash = new Map();
for (const r of receipts) {
  const statusStr = String(r.status ?? "").toLowerCase();
  if (statusStr !== "0x1" && statusStr !== "1" && r.status !== 1 && r.status !== true) {
    console.error(`Deployment receipt failed or missing status 0x1 (txHash=${r.transactionHash || "unknown"}, status=${String(r.status)})`);
    process.exit(1);
  }
  if (r.transactionHash) {
    receiptByHash.set(String(r.transactionHash).toLowerCase(), r);
  }
  if (r.blockNumber) {
    const bn = BigInt(r.blockNumber);
    if (minBlock === null || bn < minBlock) minBlock = bn;
  }
  if (r.gasUsed) {
    totalGas += BigInt(r.gasUsed);
  }
}
for (const tx of txs) {
  if (tx.transactionType === "CREATE" && tx.hash) {
    const rec = receiptByHash.get(String(tx.hash).toLowerCase());
    if (!rec) {
      console.error(`Missing receipt for CREATE transaction ${tx.contractName || "unknown"} (${tx.hash})`);
      process.exit(1);
    }
  }
}

const REQUIRED_KEYS = [
  "radar", "fsm", "pioneer", "hasher", "exploration", "fuel", "infra", "market",
  "planets", "lens", "deedMarket", "deedNft", "escrow", "docking", "mainPool",
  "ledger", "recipeEngine", "shipyard", "facilityRegistry", "shipRepair",
  "planetMarket", "combat",
];

const missing = REQUIRED_KEYS.filter((k) => !deployed[k]);
if (missing.length > 0) {
  console.error(`Missing deployed contract addresses: ${missing.join(", ")}`);
  process.exit(1);
}

const ZERO_ADDR = "0x0000000000000000000000000000000000000000";
const EVM_ADDR_RE = /^0x[0-9a-fA-F]{40}$/;
const seenDeployedAddr = new Map();
for (const [k, addr] of Object.entries(deployed)) {
  const norm = String(addr || "").trim();
  if (!norm || !EVM_ADDR_RE.test(norm) || norm.toLowerCase() === ZERO_ADDR || norm.toLowerCase().includes("12345678")) {
    console.error(`Invalid, empty, zero, or placeholder address detected for ${k}: ${addr}`);
    process.exit(1);
  }
  const lower = norm.toLowerCase();
  const existingKey = seenDeployedAddr.get(lower);
  if (existingKey) {
    console.error(`Duplicate contract address detected across keys: ${k} and ${existingKey} both point to ${lower}`);
    process.exit(1);
  }
  seenDeployedAddr.set(lower, k);
}

const existing = JSON.parse(fs.readFileSync(deploymentsPath, "utf8"));
const netKey = String(chainIdNum);
const explicitRpc = String(args[2] || process.env.RPC_URL || process.env.ANVIL_RPC_URL || "").trim();
const prevNet = existing.networks?.[netKey] || null;
// U-14a: Forbid silently reusing stale prevNet?.rpc across deploys
const resolvedRpc = explicitRpc || (netKey === "84532" ? "https://sepolia.base.org" : "");
if (!resolvedRpc) {
  console.error(`Missing explicit RPC URL for chain ${netKey}: pass 3rd CLI arg or RPC_URL / ANVIL_RPC_URL (reusing old deployments.json rpc is forbidden)`);
  process.exit(1);
}
try {
  const parsedRpc = new URL(resolvedRpc);
  if (parsedRpc.username || parsedRpc.password) {
    console.error(`Credentialed RPC URLs (username/password) are forbidden: ${parsedRpc.origin}`);
    process.exit(1);
  }
  const isLocal = ["127.0.0.1", "localhost", "::1", "[::1]"].includes(parsedRpc.hostname);
  if (parsedRpc.protocol !== "https:" && !(parsedRpc.protocol === "http:" && isLocal)) {
    console.error(`Invalid RPC protocol for non-local URL: ${resolvedRpc}`);
    process.exit(1);
  }
} catch {
  console.error(`Malformed RPC URL: ${resolvedRpc}`);
  process.exit(1);
}
const skipRpcCheck = args.includes("--skip-rpc-check") || process.env.SKIP_RPC_CODE_CHECK === "1";
if (!skipRpcCheck) {
  const rpcCall = async (method, params) => {
    const res = await fetch(resolvedRpc, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
    });
    if (!res.ok) throw new Error(`RPC HTTP ${res.status}`);
    const json = await res.json();
    if (json?.error) throw new Error(json.error.message || "RPC error");
    return json.result;
  };
  const liveChainHex = await rpcCall("eth_chainId", []);
  const liveChainId = parseInt(String(liveChainHex || "0x0"), 16);
  if (liveChainId !== chainIdNum) {
    console.error(`RPC eth_chainId mismatch: live=${liveChainId} vs requested=${chainIdNum} (${resolvedRpc})`);
    process.exit(1);
  }
  for (const k of REQUIRED_KEYS) {
    const addr = deployed[k];
    const code = await rpcCall("eth_getCode", [addr, "latest"]);
    if (!code || code === "0x" || code === "0x0") {
      console.error(`On-chain eth_getCode returned empty bytecode for required contract ${k} (${addr})`);
      process.exit(1);
    }
  }
  for (const [k, addr] of Object.entries(deployed)) {
    if (REQUIRED_KEYS.includes(k)) continue;
    const code = await rpcCall("eth_getCode", [addr, "latest"]);
    if (!code || code === "0x" || code === "0x0") {
      console.error(`On-chain eth_getCode returned empty bytecode for contract ${k} (${addr})`);
      process.exit(1);
    }
  }
}

const resolvedName = prevNet?.name || (netKey === "84532" ? "Base Sepolia" : `Chain ${netKey}`);

existing.networks[netKey] = {
  chainId: chainIdNum,
  name: resolvedName,
  rpc: resolvedRpc,
  ...(minBlock !== null ? { fromBlock: Number(minBlock) } : {}),
  contracts: deployed,
};

fs.writeFileSync(deploymentsPath, JSON.stringify(existing, null, 2) + "\n", "utf8");
console.log(
  JSON.stringify(
    {
      chainId: Number(chainIdArg),
      fromBlock: minBlock !== null ? Number(minBlock) : null,
      totalGas: totalGas.toString(),
      contractsSynced: Object.keys(deployed).length,
      deploymentsPath,
    },
    null,
    2
  )
);
