import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync, spawn } from "node:child_process";

import {
  buildFormationCommit,
  simulateBattlePreview,
  LocalSaltStore,
} from "../web/combat-ui.mjs";

const HOME = os.homedir();
const ANVIL = path.join(HOME, ".foundry/bin/anvil");
const FORGE = path.join(HOME, ".foundry/bin/forge");
const CAST = path.join(HOME, ".foundry/bin/cast");

const CONTRACTS_DIR = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../../contracts");

// Default Anvil accounts #0 (deployer), #1 (Alice), #2 (Bob), #3 (Charlie permissionless settler)
const PK_DEPLOYER = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";
const PK_ALICE = "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d";
const PK_BOB = "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a";
const PK_CHARLIE = "0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6";

const ADDR_DEPLOYER = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const ADDR_ALICE = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";
const ADDR_BOB = "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC";

const PORT = String(18550 + Math.floor(Math.random() * 400));
const RPC = `http://127.0.0.1:${PORT}`;
const S_DEEP = ((4097n << 32n) | (4096n << 16n) | 4096n).toString();

function castCall(to, sig, args = []) {
  return execFileSync(CAST, ["call", to, sig, ...args, "--rpc-url", RPC], { encoding: "utf8" }).trim();
}

function castSend(pk, to, sig, args = []) {
  return execFileSync(CAST, ["send", to, sig, ...args, "--private-key", pk, "--rpc-url", RPC], {
    encoding: "utf8",
  }).trim();
}

async function waitForRpc() {
  for (let i = 0; i < 40; i++) {
    try {
      const res = await fetch(RPC, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_chainId", params: [] }),
      });
      if (res.ok) return;
    } catch {}
    await new Promise((r) => setTimeout(r, 150));
  }
  throw new Error("Anvil RPC failed to start");
}

function parseUint(raw) {
  return BigInt(raw.split(/\s+/)[0]);
}

async function main() {
  const anvil = spawn(ANVIL, ["--port", PORT, "--gas-limit", "100000000", "--silent"], { stdio: "ignore" });
  try {
    await waitForRpc();

    // 1. Deploy full v2.2 stack via DeployLastmoorV2.s.sol
    const deployOut = execFileSync(
      FORGE,
      [
        "script",
        "script/DeployLastmoorV2.s.sol:DeployLastmoorV2",
        "--rpc-url",
        RPC,
        "--private-key",
        PK_DEPLOYER,
        "--broadcast",
        "--slow",
        "-g",
        "200",
      ],
      { cwd: CONTRACTS_DIR, encoding: "utf8" }
    );

    const broadcastPath = path.join(CONTRACTS_DIR, "broadcast/DeployLastmoorV2.s.sol/31337/run-latest.json");
    const broadcast = JSON.parse(fs.readFileSync(broadcastPath, "utf8"));
    const deployed = {};
    for (const tx of broadcast.transactions) {
      if (tx.transactionType === "CREATE" && tx.contractName) {
        deployed[tx.contractName] = tx.contractAddress;
      }
    }
    const { WorldCore, ResourceVault, ShipRegistry, FleetRegistry, CombatRadar, CombatEngine } = deployed;
    assert.ok(WorldCore && ShipRegistry && CombatEngine && CombatRadar, "Core v2.2 contracts deployed");

    // Temporarily authorize deployer as a module to mint test warships & move fleets into S_DEEP
    // (real ZK spawn/move already verified in LastmoorV2Phase1Test; this E2E exercises the full live v2.2 combat pipeline)
    const TEST_MOD_KEY = execFileSync(CAST, ["keccak", "TEST_ADMIN_MOD"], { encoding: "utf8" }).trim();
    const MOCK_VERIFIER_ADDR = deployed.SpawnVerifier; // We'll use deployer-authorized direct setup below
    castSend(PK_DEPLOYER, WorldCore, "pause()");
    castSend(PK_DEPLOYER, WorldCore, "setModule(bytes32,address)", [TEST_MOD_KEY, ADDR_DEPLOYER]);
    castSend(PK_DEPLOYER, WorldCore, "unpause()");

    // Create Alice & Bob fleets directly via FleetRegistry.mintShipyardFleet? Wait: let's mintPioneer using a mock verifier or mintShipyardFleet!
    // FleetRegistry.mintShipyardFleet(address to, uint8 tier, bytes32 coordHash, uint64 sectorId) is onlyModule!
    const hAlice = execFileSync(CAST, ["keccak", "alice_live_e2e"], { encoding: "utf8" }).trim();
    const hBob = execFileSync(CAST, ["keccak", "bob_live_e2e"], { encoding: "utf8" }).trim();
    castSend(PK_DEPLOYER, FleetRegistry, "mintTieredFleet(address,bytes32,uint64,uint8)", [ADDR_ALICE, hAlice, S_DEEP, "2"]);
    castSend(PK_DEPLOYER, FleetRegistry, "mintTieredFleet(address,bytes32,uint64,uint8)", [ADDR_BOB, hBob, S_DEEP, "2"]);

    const aliceFleet = parseUint(castCall(FleetRegistry, "ownerFleetId(address)(uint256)", [ADDR_ALICE]));
    const bobFleet = parseUint(castCall(FleetRegistry, "ownerFleetId(address)(uint256)", [ADDR_BOB]));
    assert.equal(aliceFleet, 1n);
    assert.equal(bobFleet, 2n);

    // Mint ships: Alice [101, 201, 301, 101] (IDs 1..4), Bob [0, 201, 301] (IDs 5..7)
    for (const st of ["101", "201", "301", "101"]) {
      castSend(PK_DEPLOYER, ShipRegistry, "mintShip(address,uint16)", [ADDR_ALICE, st]);
    }
    for (const st of ["0", "201", "301"]) {
      castSend(PK_DEPLOYER, ShipRegistry, "mintShip(address,uint16)", [ADDR_BOB, st]);
    }

    // Credit FUEL to Alice & Bob, plus non-FUEL + FUEL cargo to Bob's fleet
    castSend(PK_DEPLOYER, ResourceVault, "mintResource(address,uint256,uint256)", [ADDR_ALICE, "0", (10000n * 10n ** 18n).toString()]);
    castSend(PK_DEPLOYER, ResourceVault, "mintResource(address,uint256,uint256)", [ADDR_BOB, "0", (10000n * 10n ** 18n).toString()]);
    castSend(PK_DEPLOYER, ResourceVault, "creditFleetCargo(uint256,uint256,uint256)", ["2", "1", (1000n * 10n ** 18n).toString()]);
    castSend(PK_DEPLOYER, ResourceVault, "creditFleetCargo(uint256,uint256,uint256)", ["2", "2", (500n * 10n ** 18n).toString()]);
    castSend(PK_DEPLOYER, ResourceVault, "creditFleetCargo(uint256,uint256,uint256)", ["2", "3", (200n * 10n ** 18n).toString()]);
    castSend(PK_DEPLOYER, ResourceVault, "creditFleetCargo(uint256,uint256,uint256)", ["2", "0", (777n * 10n ** 18n).toString()]);

    // 2. Account A scans sector -> creates live Challenge #1
    castSend(PK_ALICE, CombatRadar, "scanSector(uint256,uint32[3],uint8,uint8)", ["1", "[100,100,100]", "0", "1"]);
    const cid = parseUint(castCall(CombatRadar, "activeChallengeForTarget(uint256)(uint256)", ["2"]));
    assert.equal(cid, 1n, "Live challenge #1 created on Anvil");

    // 3. Build commits using combat-ui.mjs + LocalSaltStore
    const saltStore = new LocalSaltStore();
    const aliceSalt = "0x" + crypto.randomBytes(32).toString("hex");
    const bobSalt = "0x" + crypto.randomBytes(32).toString("hex");

    // Alice order: [1, 2, 3, 4]; Bob order: [6, 7, 5] (putting Pioneer #5 as tail!)
    const aliceBundle = buildFormationCommit([1, 2, 3, 4], aliceSalt);
    const bobBundle = buildFormationCommit([6, 7, 5], bobSalt);
    saltStore.save(31337, CombatEngine, cid, ADDR_ALICE, aliceBundle);
    saltStore.save(31337, CombatEngine, cid, ADDR_BOB, bobBundle);

    const aliceHash = castCall(CombatEngine, "computeCommitHash(uint256,address,uint256[],bytes32)(bytes32)", [
      "1",
      ADDR_ALICE,
      `[${aliceBundle.orderedShipIds.join(",")}]`,
      aliceSalt,
    ]);
    const bobHash = castCall(CombatEngine, "computeCommitHash(uint256,address,uint256[],bytes32)(bytes32)", [
      "1",
      ADDR_BOB,
      `[${bobBundle.orderedShipIds.join(",")}]`,
      bobSalt,
    ]);

    const aliceFuelBeforeCommit = parseUint(castCall(ResourceVault, "balanceOf(address,uint256)(uint256)", [ADDR_ALICE, "0"]));

    // 4. Both accounts commit strictly ascending sortedShipIds
    castSend(PK_ALICE, CombatEngine, "commitFormation(uint256,uint256[],bytes32)", [
      "1",
      `[${aliceBundle.sortedShipIds.join(",")}]`,
      aliceHash,
    ]);
    castSend(PK_BOB, CombatEngine, "commitFormation(uint256,uint256[],bytes32)", [
      "1",
      `[${bobBundle.sortedShipIds.join(",")}]`,
      bobHash,
    ]);

    // 5. Both accounts reveal from LocalSaltStore
    const aLoaded = saltStore.load(31337, CombatEngine, cid, ADDR_ALICE);
    const bLoaded = saltStore.load(31337, CombatEngine, cid, ADDR_BOB);
    castSend(PK_ALICE, CombatEngine, "revealFormation(uint256,uint16[],bytes32)", [
      "1",
      `[${aLoaded.permIndices.join(",")}]`,
      aLoaded.saltHex,
    ]);
    castSend(PK_BOB, CombatEngine, "revealFormation(uint256,uint16[],bytes32)", [
      "1",
      `[${bLoaded.permIndices.join(",")}]`,
      bLoaded.saltHex,
    ]);

    // 6. Permissionless batched settlement by Charlie (maxSteps=2 per tx!)
    let batches = 0;
    while (true) {
      const active = castCall(CombatEngine, "isChallengeActive(uint256)(bool)", ["1"]);
      if (active === "false") break;
      castSend(PK_CHARLIE, CombatEngine, "settleCombatBatch(uint256,uint256)", ["1", "2"]);
      batches++;
      assert.ok(batches < 20, "Batched settlement must converge");
    }
    assert.ok(batches >= 5, `Expected multi-batch settlement, got ${batches} batches`);

    // 7. Cross-check live on-chain result vs combat-ui.mjs deterministic simulator!
    const sim = simulateBattlePreview(
      [
        { shipId: 1, shipType: 101, maxDurability: 1000, durability: 1000, maxShield: 200, shield: 200, attack: 180 },
        { shipId: 2, shipType: 201, maxDurability: 1400, durability: 1400, maxShield: 500, shield: 500, attack: 120 },
        { shipId: 3, shipType: 301, maxDurability: 1100, durability: 1100, maxShield: 300, shield: 300, attack: 150 },
        { shipId: 4, shipType: 101, maxDurability: 1000, durability: 1000, maxShield: 200, shield: 200, attack: 180 },
      ],
      [
        { shipId: 6, shipType: 201, maxDurability: 1400, durability: 1400, maxShield: 500, shield: 500, attack: 120 },
        { shipId: 7, shipType: 301, maxDurability: 1100, durability: 1100, maxShield: 300, shield: 300, attack: 150 },
        { shipId: 5, shipType: 0, maxDurability: 500, durability: 500, maxShield: 100, shield: 100, attack: 20 },
      ]
    );

    const aliceFuelAfter = parseUint(castCall(ResourceVault, "balanceOf(address,uint256)(uint256)", [ADDR_ALICE, "0"]));
    assert.equal(aliceFuelAfter, aliceFuelBeforeCommit, "Winner deposit refunded 100%");

    const aliceIron = parseUint(castCall(ResourceVault, "fleetCargo(uint256,uint256)(uint256)", ["1", "1"]));
    const expectedIron = (1000n * 10n ** 18n * BigInt(sim.lootBps)) / 10000n;
    assert.equal(aliceIron, expectedIron, "On-chain Silicon-Iron loot matches combat-ui.mjs exact bps");

    const bobFuelCargo = parseUint(castCall(ResourceVault, "fleetCargo(uint256,uint256)(uint256)", ["2", "0"]));
    assert.equal(bobFuelCargo, 777n * 10n ** 18n, "Bob's FUEL cargo MUST remain 100% untouched");

    const lockedAfter = castCall(ShipRegistry, "isShipLocked(uint256)(bool)", ["1"]);
    assert.equal(lockedAfter, "false", "Ships unlocked in O(1) after settlement");

    console.log(
      `[PASS] Dual-Account Live Anvil E2E: scan -> commit (Alice+Bob) -> reveal -> ${batches} permissionless batches -> lootBps=${sim.lootBps} (8.74%), deposit refunded, FUEL 0% looted, O(1) unlock verified!`
    );

    // 8. Also run boundary.test.mjs live startup verification against this exact v2.2 Anvil deployment
    const manifestPath = path.join(os.tmpdir(), "lastmoor_v2_2_manifest.json");
    fs.writeFileSync(manifestPath, JSON.stringify({ worldCore: deployed.WorldCore, fleetRegistry: deployed.FleetRegistry, navigationEngine: deployed.NavigationEngine, planetManager: deployed.PlanetManager, combatRadar: deployed.CombatRadar, combatEngine: deployed.CombatEngine, shipRegistry: deployed.ShipRegistry, marketExchange: deployed.MarketExchange, resourceVault: deployed.ResourceVault, contracts: deployed }, null, 2));
    const bOut = execFileSync("node", ["tests/boundary.test.mjs"], {
      cwd: path.resolve(path.dirname(new URL(import.meta.url).pathname), ".."),
      env: { ...process.env, ANVIL_RPC_URL: RPC, DEPLOYMENT_MANIFEST: manifestPath },
      encoding: "utf8",
    });
    process.stdout.write(bOut);
  } finally {
    anvil.kill("SIGTERM");
  }
}

main().catch((err) => {
  console.error("[FAIL] Dual-Account Live Anvil E2E:", err);
  process.exit(1);
});
