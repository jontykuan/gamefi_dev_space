import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  CORE_MODULE_KEYS,
  buildStartupMulticallPayload,
  verifyStartupMulticallResult,
} from "../src/startup-verify.mjs";
import { EncryptedVaultGate, MAIN_SECTOR_ID, packSector } from "../src/backup-gate.mjs";
import { generateRadarDelegateKey, handleRadarChallengeEvent } from "../src/radar-daemon.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "../..");

// ─── 1. Startup Single-Multicall Verification ───
const dummyCodehash = "0x" + "ab".repeat(32);
const manifest = {
  chainId: 84532,
  multicall3: "0xcA11bde05977b3631167028862bE2a173976CA11",
  contracts: Object.fromEntries(
    CORE_MODULE_KEYS.map((name, idx) => [
      name,
      { address: `0x${String(idx + 1).padStart(40, "0")}`, codehash: dummyCodehash },
    ])
  ),
};

const multicallPayload = buildStartupMulticallPayload(manifest);
assert.equal(multicallPayload.rpcCallsCount, 1, "Startup check must use exactly 1 Multicall RPC");
assert.equal(multicallPayload.calls.length, 6, "Must verify all 6 core modules");

const okRes = verifyStartupMulticallResult(manifest, {
  chainId: 84532,
  codehashes: Object.fromEntries(CORE_MODULE_KEYS.map((name) => [name, dummyCodehash])),
});
assert.equal(okRes.ok, true);
assert.equal(okRes.verifiedModules, 6);

assert.throws(
  () =>
    verifyStartupMulticallResult(manifest, {
      chainId: 1,
      codehashes: Object.fromEntries(CORE_MODULE_KEYS.map((name) => [name, dummyCodehash])),
    }),
  /ChainId mismatch/
);
console.log("[PASS] Ticket 3.1: Single Multicall3 chainId + 6-module codehash verification");

// ─── 2. Native `bb` Sidecar Proving Benchmark (< 2000 ms per circuit) ───
const bbBin = process.env.BB_BIN || path.join(os.homedir(), ".bb/bin/bb");
for (const circuit of ["spawn", "move_abs", "radar_evade"]) {
  const bytecode = path.join(ROOT, "circuits", circuit, "target", `${circuit}.json`);
  const witness = path.join(ROOT, "circuits", circuit, "target", "witness.gz");
  const vk = path.join(ROOT, "circuits", circuit, "target", "vk", "vk");
  const tmpOut = fs.mkdtempSync(path.join(os.tmpdir(), `lm-bench-${circuit}-`));
  const t0 = performance.now();
  execFileSync(bbBin, ["prove", "-t", "evm", "-b", bytecode, "-w", witness, "-k", vk, "-o", tmpOut], {
    stdio: "pipe",
  });
  const elapsedMs = Math.round(performance.now() - t0);
  fs.rmSync(tmpOut, { recursive: true, force: true });
  assert.ok(elapsedMs < 2000, `${circuit} prove took ${elapsedMs}ms (>= 2000ms)`);
  console.log(`[PASS] Ticket 3.2: bb sidecar prove (${circuit}) = ${elapsedMs} ms (< 2000 ms)`);
}

// ─── 3. Encrypted Vault & Mandatory Pre-Departure Backup Gate ───
assert.equal(packSector(32771, 32769, 32775), MAIN_SECTOR_ID);
const vault = new EncryptedVaultGate("11".repeat(32));
vault.saveFleetSecret(1, { x: 32771, y: 32769, z: 32775, salt: "987654321" });

assert.throws(() => vault.assertCanInitiateFirstMove(), /BLOCKED/);
const backupJson = vault.exportEncryptedBackup();
assert.equal(vault.verifyRestoreBackup(backupJson), true);
assert.equal(vault.assertCanInitiateFirstMove(), true);
console.log("[PASS] Ticket 3.3: AES-256-GCM vault & mandatory pre-first-move backup/restore gate");

// ─── 4. Background Radar Daemon & Single-Responsibility radarDelegate ───
const delegate = generateRadarDelegateKey();
assert.equal(delegate.scope, "respondRadarPing-only");

const evadeRes = await handleRadarChallengeEvent({
  event: { challengeId: 42, scanCenter: [32779, 32762, 32777], radiusSq: 4 },
  fleetSecret: {
    x: 32781,
    y: 32764,
    z: 32778,
    salt: "222222222",
    coordHash: "0x2e3e0ed02b8d14b248661f6f3019460df24c2467e475797e5c1842a1c5a7c6ad",
  },
  proveRadarEvade: async () => ({ proofHex: "0x1234", elapsedMs: 100 }),
  submitRespondRadarPing: async (cid) => `0xtx_${cid}`,
});
assert.equal(evadeRes.status, "EVADED");
assert.equal(evadeRes.txHash, "0xtx_42");
console.log("[PASS] Ticket 3.4: Background radar daemon & radarDelegate auto-response");
