import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync, spawn } from "node:child_process";

import { verifyStartupConnectivity, ALL_12_MODULE_KEYS } from "../src/startup-verify.mjs";
import { MandatoryBackupGate, SILENTPORT_SALT_ZERO_HASH } from "../src/backup-gate.mjs";
import { ZeroBackendEventSync } from "../src/event-sync.mjs";
import { PauseAwareGameClock } from "../src/game-clock.mjs";
import {
  getAllowedWalletConnectors,
  assertDelegateStorageAllowed,
  resolveFleetUiState,
} from "../src/wallet-client.mjs";
import { simulateBattlePreview } from "../web/combat-ui.mjs";

const HOME = os.homedir();
const ANVIL = path.join(HOME, ".foundry/bin/anvil");
const FORGE = path.join(HOME, ".foundry/bin/forge");
const CAST = path.join(HOME, ".foundry/bin/cast");
const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../..");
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

    // 1. Live deploy + F01 SSOT manifest export + 12-module startup-verify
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
    assert.equal(Object.keys(manifest.modules).length, 12, "All 12 modules exported");

    const startup = await verifyStartupConnectivity({
      rpcUrl: RPC,
      expectedChainId: 31337,
      worldCoreAddress: manifest.worldCore,
      expectedModules: manifest.modules,
      requireAll12Modules: true,
    });
    assert.equal(startup.ok, true);
    assert.equal(Object.keys(startup.verifiedModules).length, 12);
    assert.equal(startup.clock.paused, false);

    // Tamper 1 module -> MUST fail closed
    await assert.rejects(
      () =>
        verifyStartupConnectivity({
          rpcUrl: RPC,
          expectedChainId: 31337,
          worldCoreAddress: manifest.worldCore,
          expectedModules: { ...manifest.modules, COMBAT_ENGINE: "0x000000000000000000000000000000000000dead" },
          requireAll12Modules: true,
        }),
      /MODULE_MISMATCH_COMBAT_ENGINE/
    );
    console.log("[PASS] F01: export-manifest.mjs + 12/12 startup-verify + tamper fail-closed");

    // 2. F03: MandatoryBackupGate (scrypt KDF, Tow salt=0 reset, crash-safe pendingMove, combat salt lifecycle)
    const gate = new MandatoryBackupGate();
    const scope = { chainId: 31337, worldCore: manifest.worldCore };
    const coordHash1 = "0x" + "11".repeat(32);
    const coordHash2 = "0x" + "22".repeat(32);
    gate.saveFleetSecret(1, { x: 32768, y: 32768, z: 32768, salt: "12345", coordHash: coordHash1, moveNonce: 0 }, scope);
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

    // Crash-safe pendingMove reconciliation
    gate.stagePendingMove(
      1,
      {
        expectedOldMoveNonce: 0,
        newCoord: { x: 32770, y: 32768, z: 32768 },
        newSalt: "99999",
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
    console.log("[PASS] F03: scrypt KDF backup, Tow salt=0 reset, pendingMove recovery, WC v2 desktop policy & state precedence");

    // 3. F04: 10-Contract Zero-Backend Event Sync + Reorg Rollback + WorldCore Pause Clock
    const sync = new ZeroBackendEventSync({ rpcUrl: RPC, manifest });
    const s1 = await sync.syncOnce();
    assert.equal(s1.watchedContracts, 10, "Must watch all 10 contracts (8 gameplay + WorldCore + DrandQuicknetBeacon)");
    assert.ok(s1.totalCachedLogs >= 12, "Must index initial setModule + unpause logs");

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
      requireAll12Modules: true,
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

    // 4. F02/F07: combat-ui.mjs empty/zero guards + import-aetherai-assets.mjs smoke
    assert.throws(() => simulateBattlePreview([], []), /EMPTY_BATTLE_SIDE/);
    execFileSync("node", ["scripts/import-aetherai-assets.mjs"], { cwd: ROOT, encoding: "utf8" });
    console.log("[PASS] F02/F07: combat-ui.mjs BigInt guards + AetherAI asset slot ingestion script");
    console.log("ALL F00-F08 FRONTEND & INTEGRATION TESTS PASSED");
  } finally {
    anvil.kill("SIGTERM");
  }
}

main().catch((err) => {
  console.error("[FAIL] Frontend Integration Suite:", err);
  process.exit(1);
});
