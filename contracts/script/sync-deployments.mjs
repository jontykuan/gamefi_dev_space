#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";

const args = process.argv.slice(2);
const chainIdArg = args[0] || "84532";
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

for (const r of receipts) {
  if (r.blockNumber) {
    const bn = BigInt(r.blockNumber);
    if (minBlock === null || bn < minBlock) minBlock = bn;
  }
  if (r.gasUsed) {
    totalGas += BigInt(r.gasUsed);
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

for (const [k, addr] of Object.entries(deployed)) {
  if (String(addr).toLowerCase().includes("12345678")) {
    console.error(`Placeholder address detected for ${k}: ${addr}`);
    process.exit(1);
  }
}

const existing = JSON.parse(fs.readFileSync(deploymentsPath, "utf8"));
const netKey = String(chainIdArg);
const prevNet = existing.networks?.[netKey] || {
  chainId: Number(chainIdArg),
  name: netKey === "84532" ? "Base Sepolia" : `Chain ${netKey}`,
  rpc: netKey === "84532" ? "https://sepolia.base.org" : (process.env.ANVIL_RPC_URL || process.env.RPC_URL || `http://127.0.0.1:${process.env.ANVIL_PORT || 8545}`),
};

existing.networks[netKey] = {
  chainId: Number(chainIdArg),
  name: prevNet.name,
  rpc: prevNet.rpc,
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
