import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";

import { MandatoryBackupGate } from "../src/backup-gate.mjs";
import { RadarDelegateDaemon } from "../src/radar-daemon.mjs";
import { verifyStartupConnectivity } from "../src/startup-verify.mjs";

const H1 = "0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4";

async function testBackupGate() {
  const gate = new MandatoryBackupGate();
  const key = crypto.randomBytes(32);

  // 1. Empty vault MUST reject export (no empty-backup bypass!)
  assert.throws(() => gate.exportEncryptedBackup(key), /EMPTY_VAULT_NOT_ALLOWED/);
  assert.throws(() => gate.assertCanInitiateFirstMove(1), /FLEET_RECORD_MISSING/);

  // 2. Zero salt MUST be rejected
  assert.throws(
    () => gate.saveFleetSecret(1, { x: 32771, y: 32769, z: 32775, salt: "0", coordHash: H1 }),
    /ZERO_SALT_FORBIDDEN/
  );

  // 3. Save secret -> first move still locked until backup restore verified
  gate.saveFleetSecret(1, { x: 32771, y: 32769, z: 32775, salt: "987654321", coordHash: H1 });
  assert.throws(() => gate.assertCanInitiateFirstMove(1), /BACKUP_GATE_LOCKED/);

  // 4. Tampered backup ciphertext MUST fail AES-GCM auth
  const blob = gate.exportEncryptedBackup(key);
  const flipped = (parseInt(blob.ciphertextHex.slice(0, 2), 16) ^ 0xff).toString(16).padStart(2, "0");
  const tampered = { ...blob, ciphertextHex: flipped + blob.ciphertextHex.slice(2) };
  assert.throws(() => gate.verifyBackupRestore(key, tampered, 1));
  assert.throws(() => gate.assertCanInitiateFirstMove(1), /BACKUP_GATE_LOCKED/);

  // 5. Valid backup restore unlocks first departure
  assert.equal(gate.verifyBackupRestore(key, blob, 1), true);
  assert.equal(gate.assertCanInitiateFirstMove(1), true);

  console.log("[PASS] MandatoryBackupGate: empty-vault blocked, zero-salt blocked, AES-GCM tamper blocked, verified restore unlocked");
}

async function testRadarDelegateSecp256k1AndBbSidecar() {
  const bbBin = process.env.BB_BIN || path.join(os.homedir(), ".bb/bin/bb");
  const castBin = process.env.CAST_BIN || path.join(os.homedir(), ".foundry/bin/cast");
  const daemon = new RadarDelegateDaemon({ bbBinPath: bbBin });

  // 1. Real secp256k1 keypair & Ethereum address cross-checked against `cast wallet address`
  const hot = daemon.createHotKey(1);
  assert.match(hot.address, /^0x[0-9a-f]{40}$/);
  const castAddr = execFileSync(castBin, ["wallet", "address", "--private-key", hot.privateKeyHex], {
    encoding: "utf8",
  })
    .trim()
    .toLowerCase();
  assert.equal(hot.address, castAddr, "Derived Ethereum address must match Foundry cast wallet address byte-for-byte");

  // 2. Real ECDSA sign & verify
  const payload = Buffer.from("lastmoor-radar-challenge-1");
  const sig = daemon.signChallengePayload(1, payload);
  assert.equal(daemon.verifyChallengeSignature(1, payload, sig), true);
  assert.equal(daemon.verifyChallengeSignature(1, Buffer.from("tampered"), sig), false);

  // 3. Real native `bb prove` sidecar execution (< 2,000 ms gate)
  const circuitsDir = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../../circuits/radar_evade/target");
  const tmpOut = fs.mkdtempSync(path.join(os.tmpdir(), "lastmoor-bb-"));
  const { elapsedMs } = daemon.generateEvadeProof({
    bytecodePath: path.join(circuitsDir, "radar_evade.json"),
    witnessPath: path.join(circuitsDir, "radar_evade.gz"),
    vkPath: path.join(circuitsDir, "vk/vk"),
    outDir: tmpOut,
  });
  assert.ok(elapsedMs < 2000, `Expected bb prove < 2000ms, got ${elapsedMs}ms`);
  assert.ok(fs.existsSync(path.join(tmpOut, "proof")));
  fs.rmSync(tmpOut, { recursive: true, force: true });

  console.log(`[PASS] RadarDelegateDaemon: real secp256k1 address verified vs cast (${hot.address}), ECDSA sign/verify ok, native bb prove=${elapsedMs}ms (<2000ms)`);
}

async function testLiveStartupVerify() {
  const rpcUrl = process.env.ANVIL_RPC_URL;
  const manifestPath = process.env.DEPLOYMENT_MANIFEST;
  if (!rpcUrl || !manifestPath) {
    throw new Error("ANVIL_RPC_URL and DEPLOYMENT_MANIFEST must be set for live startup verification (no fake green allowed)");
  }
  const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));

  // 1. Live green against real anvil deployment
  const res = await verifyStartupConnectivity({
    rpcUrl,
    expectedChainId: 31337,
    worldCoreAddress: manifest.worldCore,
    expectedModules: {
      FLEET_REGISTRY: manifest.fleetRegistry,
      NAVIGATION_ENGINE: manifest.navigationEngine,
      PLANET_MANAGER: manifest.planetManager,
      COMBAT_RADAR: manifest.combatRadar,
      MARKET_EXCHANGE: manifest.marketExchange,
      RESOURCE_VAULT: manifest.resourceVault,
    },
  });
  assert.equal(res.ok, true);
  assert.equal(res.chainId, 31337);

  // 2. Wrong chainId MUST fail closed
  await assert.rejects(
    () =>
      verifyStartupConnectivity({
        rpcUrl,
        expectedChainId: 84532,
        worldCoreAddress: manifest.worldCore,
      }),
    /CHAIN_ID_MISMATCH/
  );

  // 3. Tampered module address MUST fail closed
  await assert.rejects(
    () =>
      verifyStartupConnectivity({
        rpcUrl,
        expectedChainId: 31337,
        worldCoreAddress: manifest.worldCore,
        expectedModules: {
          FLEET_REGISTRY: "0x000000000000000000000000000000000000dead",
        },
      }),
    /MODULE_MISMATCH_FLEET_REGISTRY/
  );

  console.log(`[PASS] StartupVerify: live anvil RPC (chainId=31337, WorldCore=${manifest.worldCore}) verified + fail-closed on chainId/module mismatch`);
}

async function main() {
  await testBackupGate();
  await testRadarDelegateSecp256k1AndBbSidecar();
  await testLiveStartupVerify();
  console.log("ALL CLIENT BOUNDARY & LIVE ANVIL TESTS PASSED");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
