import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync, spawn } from "node:child_process";

import {
  verifyStartupConnectivity,
  ALL_18_MODULE_KEYS,
  NOIR_H1_VECTOR,
} from "../src/startup-verify.mjs";
import { MandatoryBackupGate, SILENTPORT_SALT_ZERO_HASH } from "../src/backup-gate.mjs";
import { ZeroBackendEventSync } from "../src/event-sync.mjs";
import { PauseAwareGameClock } from "../src/game-clock.mjs";
import {
  getAllowedWalletConnectors,
  assertDelegateStorageAllowed,
  resolveFleetUiState,
} from "../src/wallet-client.mjs";
import {
  simulateBattlePreview,
  computeDepositFuel,
  computeEscapeWindowSec,
  MIN_COMBAT_DEPOSIT_FUEL,
} from "../web/combat-ui.mjs";

const HOME = os.homedir();
const EXE = process.platform === "win32" ? ".exe" : "";
const ANVIL = path.join(HOME, `.foundry/bin/anvil${EXE}`);
const FORGE = path.join(HOME, `.foundry/bin/forge${EXE}`);
const CAST = path.join(HOME, `.foundry/bin/cast${EXE}`);
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const CONTRACTS_DIR = path.join(ROOT, "contracts");

const PK_DEPLOYER = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";
const PORT = String(18950 + Math.floor(Math.random() * 400));
const RPC = `http://127.0.0.1:${PORT}`;

async function rpc(method, params = []) {
  const res = await fetch(RPC, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  const body = await res.json();
  if (body.error) throw new Error(body.error.message);
  return body.result;
}

async function waitForRpc() {
  for (let i = 0; i < 40; i++) {
    try {
      await rpc("eth_chainId");
      return;
    } catch {}
    await new Promise((r) => setTimeout(r, 150));
  }
  throw new Error("Anvil RPC failed to start");
}

async function main() {
  const anvil = spawn(ANVIL, ["--port", PORT, "--gas-limit", "100000000", "--silent"], { stdio: "ignore" });
  try {
    await waitForRpc();

    // 1. Live deploy + F01 SSOT manifest export (v2.3.4: 18 modules + 16 ABIs) + Poseidon2Hasher Noir H1 startup gate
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
    assert.equal(manifest.schemaVersion, "2.3.4");
    assert.equal(Object.keys(manifest.modules).length, 18, "All 18 v2.3.4 modules exported (incl. POSEIDON2_HASHER)");
    assert.ok(manifest.modules.POSEIDON2_HASHER, "POSEIDON2_HASHER must be exported");

    const startup = await verifyStartupConnectivity({
      rpcUrl: RPC,
      expectedChainId: 31337,
      worldCoreAddress: manifest.worldCore,
      expectedModules: manifest.modules,
      requireAll18Modules: true,
      verifyPoseidon2Vector: true,
    });
    assert.equal(startup.ok, true);
    assert.equal(Object.keys(startup.verifiedModules).length, ALL_18_MODULE_KEYS.length);
    assert.equal(startup.poseidon2Verified, true);
    assert.equal(startup.clock.paused, false);

    // Tamper 1 module -> MUST fail closed
    await assert.rejects(
      () =>
        verifyStartupConnectivity({
          rpcUrl: RPC,
          expectedChainId: 31337,
          worldCoreAddress: manifest.worldCore,
          expectedModules: { ...manifest.modules, COMBAT_ENGINE: "0x000000000000000000000000000000000000dead" },
          requireAll18Modules: true,
        }),
      /MODULE_MISMATCH_COMBAT_ENGINE/
    );

    // Tamper POSEIDON2_HASHER -> MUST fail closed (v2.3.4 brick prevention)
    await assert.rejects(
      () =>
        verifyStartupConnectivity({
          rpcUrl: RPC,
          expectedChainId: 31337,
          worldCoreAddress: manifest.worldCore,
          expectedModules: { ...manifest.modules, POSEIDON2_HASHER: "0x000000000000000000000000000000000000dead" },
          requireAll18Modules: true,
          verifyPoseidon2Vector: true,
        }),
      /MODULE_MISMATCH_POSEIDON2_HASHER/
    );

    // Verify freshly generated 16-ABI bundle matches all v2.3.4 named signatures
    const { verifyV234AbiSignatures, assertValidAddress, assertPositiveInt, assertValidCoord, assertValidSalt } = await import("../web/src/v234-client.mjs");
    const abiCheck = verifyV234AbiSignatures();
    assert.equal(abiCheck.ok, true);
    assert.ok(abiCheck.verifiedCount >= 37, `Expected >= 37 ABI signatures, got ${abiCheck.verifiedCount}`);
    console.log("[PASS] F01: v2.3.4 export-manifest (18 modules + 16 ABIs) + Poseidon2 Noir H1 gate + named ABI check");

    // 2. F03: MandatoryBackupGate (scrypt KDF, v2.3.4 one-time salt rotation + SALT_REUSE_FORBIDDEN + exposure tracking)
    const gate = new MandatoryBackupGate();
    const scope = { chainId: 31337, worldCore: manifest.worldCore };
    const coordHash1 = "0x" + "11".repeat(32);
    const coordHash2 = "0x" + "22".repeat(32);
    gate.saveFleetSecret(1, { x: 32768, y: 32768, z: 32768, salt: "12345", coordHash: coordHash1, moveNonce: 0 }, scope);

    // Mark exposed (e.g. after challengeTarget / createDeepSpaceOrder)
    gate.markCoordSaltExposed(1, "CHALLENGE_TARGET", scope);
    assert.equal(gate.getExposureStatus(1, scope)?.reason, "CHALLENGE_TARGET");

    // Reusing exposed/used salt on next move MUST fail closed
    assert.throws(
      () =>
        gate.stagePendingMove(
          1,
          {
            expectedOldMoveNonce: 0,
            newCoord: { x: 32770, y: 32768, z: 32768 },
            newSalt: "12345",
            newCoordHash: coordHash2,
          },
          scope
        ),
      /SALT_REUSE_FORBIDDEN/
    );

    const freshSalt = gate.generateFreshSalt(1, scope);
    assert.notEqual(freshSalt, "12345");

    gate.stageCombatSalt({
      chainId: 31337,
      combatEngine: manifest.combatEngine,
      challengeId: 1,
      sideOwner: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
      bundle: { sortedShipIds: ["1"], permIndices: [0], saltHex: "0x" + "aa".repeat(32) },
    });
    gate.markCombatSaltState({
      chainId: 31337,
      combatEngine: manifest.combatEngine,
      challengeId: 1,
      sideOwner: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8",
      state: "COMMITTED",
      txHash: "0x" + "bb".repeat(32),
    });

    const enc = gate.exportEncryptedBackup("StrongPassphrase#2026");
    assert.equal(gate.verifyBackupRestore(enc, "StrongPassphrase#2026", 1, scope), true);
    assert.equal(gate.assertCanTransact(1, scope), true);

    // Crash-safe pendingMove reconciliation with fresh rotated salt clears exposure
    gate.stagePendingMove(
      1,
      {
        expectedOldMoveNonce: 0,
        newCoord: { x: 32770, y: 32768, z: 32768 },
        newSalt: freshSalt,
        newCoordHash: coordHash2,
      },
      scope
    );
    assert.equal(
      gate.reconcilePendingMove(1, { status: 1, moveNonce: 0, coordHash: coordHash1 }, scope).action,
      "IN_FLIGHT_MOVING"
    );
    assert.equal(
      gate.reconcilePendingMove(1, { status: 0, moveNonce: 1, coordHash: coordHash2 }, scope).action,
      "PROMOTED_NEW_COORD"
    );
    assert.equal(gate.getExposureStatus(1, scope), null, "Moving with fresh salt clears exposure warning");

    // Tow Beacon salt=0 recovery
    gate.resetFleetAfterTow(
      1,
      { x: 32768, y: 32768, z: 32768, coordHash: SILENTPORT_SALT_ZERO_HASH, isPublicPlanet: true },
      scope
    );
    assert.equal(gate.assertCanTransact(1, scope), true);

    // Runtime-split wallet policy & fleet state precedence
    assert.deepEqual(getAllowedWalletConnectors("TAURI_DESKTOP"), ["walletconnect_v2"]);
    assert.throws(() => assertDelegateStorageAllowed({ runtimeMode: "BROWSER_PREVIEW", chainId: 84532 }), /BROWSER_PREVIEW_KEY_STORAGE_FORBIDDEN/);
    assert.equal(resolveFleetUiState({ status: 0, hasActiveSpatialLock: true, hasDisabledActiveShip: true }).state, "COMBAT_LOCKED");
    assert.equal(resolveFleetUiState({ status: 0, hasDisabledActiveShip: true }).state, "DISABLED");
    console.log("[PASS] F03: v2.3.4 one-time salt rotation, SALT_REUSE_FORBIDDEN, exposure lifecycle & scrypt KDF backup");

    // 3. F04: 10-Contract Zero-Backend Event Sync + Reorg Rollback + WorldCore Pause Clock
    const sync = new ZeroBackendEventSync({ rpcUrl: RPC, manifest });
    const s1 = await sync.syncOnce();
    assert.equal(s1.watchedContracts, 10, "Must watch all 10 contracts (8 gameplay + WorldCore + DrandQuicknetBeacon)");
    assert.ok(s1.totalCachedLogs >= 18, "Must index initial 18 setModule + unpause logs");

    const snapId = await rpc("evm_snapshot");
    execFileSync(CAST, ["send", manifest.worldCore, "pause()", "--private-key", PK_DEPLOYER, "--rpc-url", RPC], {
      encoding: "utf8",
    });
    const sPaused = await sync.syncOnce();
    assert.ok(sPaused.addedLogs >= 1, "Paused event indexed");

    const startupPaused = await verifyStartupConnectivity({
      rpcUrl: RPC,
      expectedChainId: 31337,
      worldCoreAddress: manifest.worldCore,
      expectedModules: manifest.modules,
      requireAll18Modules: true,
    });
    const clock = new PauseAwareGameClock();
    clock.syncFromChain(startupPaused.clock);
    assert.equal(clock.paused, true);
    const gt1 = clock.nowGameTime(Date.now());
    const gt2 = clock.nowGameTime(Date.now() + 60_000);
    assert.equal(gt1, gt2, "gameTime MUST freeze during WorldCore.pause()");
    assert.equal(clock.isActionAllowedWhilePaused("NavigationEngine.initiateMove"), false);
    assert.equal(clock.isActionAllowedWhilePaused("NavigationEngine.selfFinalize"), true);
    assert.equal(clock.isActionAllowedWhilePaused("MarketExchange.cancelDeepSpaceOrder"), true);

    // Trigger chain reorg via evm_revert -> verify sync rolls back cleanly
    await rpc("evm_revert", [snapId]);
    const sReorg = await sync.syncOnce();
    assert.ok(sReorg.reorgCount >= 1, "Reorg rollback triggered");
    assert.equal(sReorg.totalCachedLogs, s1.totalCachedLogs, "Cached logs rolled back to exact pre-reorg count");
    console.log("[PASS] F04: 10-contract sync, WorldCore pause-frozen gameTime + safety exits, and reorg rollback");

    // 4. F02/F07: combat-ui.mjs v2.3.4 200 FUEL deposit floor + Ruling 2C dynamic escape window + asset ingestion
    assert.throws(() => simulateBattlePreview([], []), /EMPTY_BATTLE_SIDE/);
    assert.equal(computeDepositFuel([{ shipType: 0 }]), MIN_COMBAT_DEPOSIT_FUEL, "Single Pioneer enforces 200 FUEL floor");
    assert.equal(computeDepositFuel([{ shipType: 101 }, { shipType: 201 }]), 400n);
    assert.equal(computeEscapeWindowSec(1), 60);
    assert.equal(computeEscapeWindowSec(4), 120);
    execFileSync("node", ["scripts/import-aetherai-assets.mjs"], { cwd: ROOT, encoding: "utf8" });
    console.log("[PASS] F02/F07: combat-ui.mjs 200 FUEL floor, 60+(N-1)*20s escape window & AetherAI asset slots");
    // 5. v2.3.7 Pre-Deploy Release Gate script + strict pre-flight input validation
    assert.throws(() => assertValidAddress("", "targetAddr"), /INVALID_TARGETADDR/);
    assert.throws(() => assertValidAddress("0x0000000000000000000000000000000000000000", "targetAddr"), /ZERO_TARGETADDR_FORBIDDEN/);
    assert.throws(() => assertPositiveInt("", "amount"), /EMPTY_AMOUNT/);
    assert.throws(() => assertPositiveInt(0, "fleetId"), /INVALID_FLEETID/);
    assert.throws(() => assertValidCoord(["", 32768, 32768], "coord"), /EMPTY_COORD_0/);
    assert.throws(() => assertValidCoord([70000, 32768, 32768], "coord"), /OUT_OF_RANGE_COORD_0/);
    assert.throws(() => assertValidSalt("0x" + "00".repeat(32), "salt"), /OUT_OF_FIELD_SALT/);

    execFileSync("node", ["scripts/post-deploy-gate.mjs", "31337", RPC, "--skip-export"], { cwd: ROOT, encoding: "utf8" });
    const gateReport = JSON.parse(fs.readFileSync(path.join(ROOT, "deployments/31337.gate-report.json"), "utf8"));
    assert.equal(gateReport.status, "PASS");
    assert.equal(gateReport.verifiedModulesCount, 18);
    assert.equal(gateReport.poseidon2Verified, true);
    console.log("[PASS] v2.3.7: strict pre-flight input validation + automated post-deploy-gate.mjs PASS");
    console.log("ALL v2.3.4 FRONTEND & INTEGRATION TESTS PASSED");
  } finally {
    anvil.kill("SIGTERM");
  }
}

main().catch((err) => {
  console.error("[FAIL] Frontend Integration Suite:", err);
  process.exit(1);
});
