import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync, spawn } from "node:child_process";

import {
  buildFormationCommit,
  simulateBattlePreview,
  LocalSaltStore,
} from "../web/combat-ui.mjs";
import {
  createJsonRpcProvider,
  fetchLiveWorldState,
  sendScanSector,
  sendChallengeScannedTarget,
} from "../web/src/v234-client.mjs";

const HOME = os.homedir();
const EXE = process.platform === "win32" ? ".exe" : "";
const ANVIL = path.join(HOME, `.foundry/bin/anvil${EXE}`);
const FORGE = path.join(HOME, `.foundry/bin/forge${EXE}`);
const CAST = path.join(HOME, `.foundry/bin/cast${EXE}`);

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const CONTRACTS_DIR = path.join(ROOT, "contracts");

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
const S_DEEP_CENTER = [32776, 32768, 32768]; // sector (4097, 4096, 4096)

function castCall(to, sig, args = []) {
  return execFileSync(CAST, ["call", to, sig, ...args, "--rpc-url", RPC], { encoding: "utf8" }).trim();
}

function castSend(pk, to, sig, args = []) {
  return execFileSync(CAST, ["send", to, sig, ...args, "--private-key", pk, "--rpc-url", RPC], {
    encoding: "utf8",
  }).trim();
}

function castSendUnlocked(fromAddr, to, sig, args = []) {
  return execFileSync(CAST, ["send", to, sig, ...args, "--from", fromAddr, "--unlocked", "--rpc-url", RPC], {
    encoding: "utf8",
  }).trim();
}

async function waitForRpc(provider) {
  for (let i = 0; i < 40; i++) {
    try {
      await provider.request({ method: "eth_chainId" });
      return;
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
  const provider = createJsonRpcProvider(RPC);
  try {
    await waitForRpc(provider);

    // 1. Deploy full v2.3.4 stack via DeployLastmoorV2.s.sol & export manifest
    execFileSync(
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

    execFileSync("node", ["scripts/export-manifest.mjs", "31337"], { cwd: ROOT, encoding: "utf8" });
    const manifest = JSON.parse(fs.readFileSync(path.join(ROOT, "deployments/31337.json"), "utf8"));
    const {
      worldCore: WorldCore,
      resourceVault: ResourceVault,
      shipRegistry: ShipRegistry,
      fleetRegistry: FleetRegistry,
      combatRadar: CombatRadar,
      combatEngine: CombatEngine,
      planetManager: PlanetManager,
    } = manifest;
    assert.ok(WorldCore && ShipRegistry && CombatEngine && CombatRadar && PlanetManager, "Core v2.3.4 contracts deployed");

    // Respect v2.3.1+ scoped RBAC via Anvil impersonation (no fake admin module bypass!)
    await provider.request({ method: "anvil_impersonateAccount", params: [PlanetManager] });
    await provider.request({ method: "anvil_impersonateAccount", params: [FleetRegistry] });
    await provider.request({ method: "anvil_setBalance", params: [PlanetManager, "0x56bc75e2d63100000"] });
    await provider.request({ method: "anvil_setBalance", params: [FleetRegistry, "0x56bc75e2d63100000"] });

    const hAlice = execFileSync(CAST, ["keccak", "alice_live_e2e"], { encoding: "utf8" }).trim();
    const hBob = execFileSync(CAST, ["keccak", "bob_live_e2e"], { encoding: "utf8" }).trim();
    castSend(PK_DEPLOYER, FleetRegistry, "mintTieredFleet(address,bytes32,uint64,uint8)", [ADDR_ALICE, hAlice, S_DEEP, "2"]);
    castSend(PK_DEPLOYER, FleetRegistry, "mintTieredFleet(address,bytes32,uint64,uint8)", [ADDR_BOB, hBob, S_DEEP, "2"]);

    const aliceFleet = parseUint(castCall(FleetRegistry, "ownerFleetId(address)(uint256)", [ADDR_ALICE]));
    const bobFleet = parseUint(castCall(FleetRegistry, "ownerFleetId(address)(uint256)", [ADDR_BOB]));
    assert.equal(aliceFleet, 1n);
    assert.equal(bobFleet, 2n);

    // Mint ships through FleetRegistry (scoped RBAC authorized caller for ShipRegistry.mintShip)
    for (const st of ["101", "201", "301", "101"]) {
      castSendUnlocked(FleetRegistry, ShipRegistry, "mintShip(address,uint16)", [ADDR_ALICE, st]);
    }
    for (const st of ["0", "201", "301"]) {
      castSendUnlocked(FleetRegistry, ShipRegistry, "mintShip(address,uint16)", [ADDR_BOB, st]);
    }

    // Credit FUEL & cargo through PlanetManager (registered WorldCore module)
    castSendUnlocked(PlanetManager, ResourceVault, "mintResource(address,uint256,uint256)", [ADDR_ALICE, "0", (10000n * 10n ** 18n).toString()]);
    castSendUnlocked(PlanetManager, ResourceVault, "mintResource(address,uint256,uint256)", [ADDR_BOB, "0", (10000n * 10n ** 18n).toString()]);
    castSendUnlocked(PlanetManager, ResourceVault, "creditFleetCargo(uint256,uint256,uint256)", ["2", "1", (1000n * 10n ** 18n).toString()]);
    castSendUnlocked(PlanetManager, ResourceVault, "creditFleetCargo(uint256,uint256,uint256)", ["2", "2", (500n * 10n ** 18n).toString()]);
    castSendUnlocked(PlanetManager, ResourceVault, "creditFleetCargo(uint256,uint256,uint256)", ["2", "3", (200n * 10n ** 18n).toString()]);
    castSendUnlocked(PlanetManager, ResourceVault, "creditFleetCargo(uint256,uint256,uint256)", ["2", "0", (777n * 10n ** 18n).toString()]);

    await provider.request({ method: "anvil_stopImpersonatingAccount", params: [PlanetManager] });
    await provider.request({ method: "anvil_stopImpersonatingAccount", params: [FleetRegistry] });

    // 2. REAL FRONTEND CLIENT LIVE CHAIN READ + TWO-PHASE RADAR TX (scanSector -> challengeScannedTarget)
    const liveBefore = await fetchLiveWorldState({ provider, manifest, account: ADDR_ALICE });
    assert.equal(liveBefore.poseidon2Ok, true, "Frontend live Poseidon2 Noir H1 check passed");
    assert.equal(liveBefore.fleetId, 1);
    assert.equal(liveBefore.resources[0], 10000, "Frontend live ResourceVault.balanceOf(FUEL) == 10000");

    const scanRes = await sendScanSector({
      provider,
      from: ADDR_ALICE,
      combatRadar: CombatRadar,
      fleetId: 1,
      scanCenter: S_DEEP_CENTER,
      rangeMode: 0,
      minTier: 1,
    });
    assert.ok(scanRes.txHash.startsWith("0x") && scanRes.txHash.length === 66, "Real scanSector txHash");
    assert.deepEqual(scanRes.targets, [2], "Real on-chain getLastScan returned target Fleet #2");

    const liveAfterScan = await fetchLiveWorldState({ provider, manifest, account: ADDR_ALICE });
    assert.equal(liveAfterScan.resources[0], 9990, "Real on-chain FUEL debited by 10 FUEL for 1-sector scan");

    const chRes = await sendChallengeScannedTarget({
      provider,
      from: ADDR_ALICE,
      combatRadar: CombatRadar,
      fleetId: 1,
      targetFleetId: 2,
    });
    assert.equal(chRes.challengeId, 1, "Real frontend challengeScannedTarget created Challenge #1 on Anvil");
    const cid = BigInt(chRes.challengeId);

    // 3. Build commits using combat-ui.mjs + memory-only LocalSaltStore
    const saltStore = new LocalSaltStore();
    const aliceSalt = "0x" + crypto.randomBytes(32).toString("hex");
    const bobSalt = "0x" + crypto.randomBytes(32).toString("hex");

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

    // 6. Permissionless batched settlement by Charlie (maxSteps=2 per tx)
    let batches = 0;
    while (true) {
      const active = castCall(CombatEngine, "isChallengeActive(uint256)(bool)", ["1"]);
      if (active === "false") break;
      castSend(PK_CHARLIE, CombatEngine, "settleCombatBatch(uint256,uint256)", ["1", "2"]);
      batches++;
      assert.ok(batches < 20, "Batched settlement must converge");
    }
    assert.ok(batches >= 5, `Expected multi-batch settlement, got ${batches} batches`);

    // 7. Cross-check live on-chain result vs combat-ui.mjs deterministic simulator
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
      `[PASS] Dual-Account Live Anvil E2E: real v234-client scanSector -> challengeScannedTarget -> commit -> reveal -> ${batches} batches -> lootBps=${sim.lootBps}, FUEL 0% looted!`
    );

    // 8. Run boundary.test.mjs against this exact live Anvil deployment
    const bOut = execFileSync("node", ["tests/boundary.test.mjs"], {
      cwd: path.join(ROOT, "client_tauri"),
      env: { ...process.env, ANVIL_RPC_URL: RPC, DEPLOYMENT_MANIFEST: path.join(ROOT, "deployments/31337.json") },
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
