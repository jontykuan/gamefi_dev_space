import { webcrypto } from "node:crypto";
if (!globalThis.crypto) { (globalThis as unknown as { crypto: Crypto }).crypto = webcrypto as unknown as Crypto; }
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { calculateThreeAxisMove } from "../src/axis-calculator.ts";
import {
  exportEncryptedSaltVault,
  importEncryptedSaltVault,
  collectAetherSecretsFromStorage,
  clearAetherSecretsFromStorage,
  restoreAetherSecretsToStorage,
  type KeyValueStorageLike,
} from "../src/salt-vault.ts";
import { initProver, computeCoordHash, generateMoveProof } from "../src/move-prover.ts";

class MemoryStorage implements KeyValueStorageLike {
  private map = new Map<string, string>();
  get length(): number {
    return this.map.size;
  }
  key(index: number): string | null {
    return Array.from(this.map.keys())[index] ?? null;
  }
  getItem(key: string): string | null {
    return this.map.get(key) ?? null;
  }
  setItem(key: string, value: string): void {
    this.map.set(key, value);
  }
  removeItem(key: string): void {
    this.map.delete(key);
  }
}

function hexToBytes(hex: string): Uint8Array {
  const clean = hex.startsWith("0x") ? hex.slice(2) : hex;
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

async function main() {
  console.log("=== G-07b Test 1: 3-Axis Movement Calculator ===");
  // 100 units along X => travelTime = 100 * 6 = 600s (10 min), fuel = 5.00, axisX = 1.00
  const est1 = calculateThreeAxisMove({ x: 0, y: 0, z: 0 }, { x: 100, y: 0, z: 0 });
  assert.equal(est1.dx, 100n);
  assert.equal(est1.dy, 0n);
  assert.equal(est1.dz, 0n);
  assert.equal(est1.distSq, 10_000n);
  assert.equal(est1.distance, 100n);
  assert.equal(est1.travelTimeSeconds, 600n);
  assert.equal(est1.fuelCostFormatted, "5.00");
  assert.equal(est1.axisCostXFormatted, "1.00");
  assert.equal(est1.axisCostYFormatted, "0.00");
  assert.equal(est1.axisCostZFormatted, "0.00");

  // 3-4-5 right triangle (30, 40, 0) => distance = 50, travelTime = 300s, fuel = 2.50, axisX = 0.30, axisY = 0.40
  const est2 = calculateThreeAxisMove({ x: 10, y: 20, z: 30 }, { x: 40, y: 60, z: 30 });
  assert.equal(est2.dx, 30n);
  assert.equal(est2.dy, 40n);
  assert.equal(est2.dz, 0n);
  assert.equal(est2.distSq, 2_500n);
  assert.equal(est2.distance, 50n);
  assert.equal(est2.travelTimeSeconds, 300n);
  assert.equal(est2.fuelCostFormatted, "2.50");
  assert.equal(est2.axisCostXFormatted, "0.30");
  assert.equal(est2.axisCostYFormatted, "0.40");
  assert.equal(est2.axisCostZFormatted, "0.00");

  // Negative coordinates (-50, 10, -20) -> (50, 10, -20) => dx = 100
  const est3 = calculateThreeAxisMove({ x: -50, y: 10, z: -20 }, { x: 50, y: 10, z: -20 });
  assert.equal(est3.dx, 100n);
  assert.equal(est3.distance, 100n);
  assert.equal(est3.travelTimeSeconds, 600n);
  console.log("PASS: 3-axis calculator verified (100u=600s/5 FUEL/1 axis, 3-4-5=50u=300s, negative coords).");

  console.log("=== G-07b Test 2: Encrypted Salt Export -> Clear Cache -> Import -> Real UltraHonk Proof ===");
  const storage = new MemoryStorage();
  const fleetKey = "aether:fleet:0x78a70e1ca4bf68284bc616ebcf34a6a06fa8274e:84532:0x0000000000000000000000000000000000000001:1";
  storage.setItem(
    fleetKey,
    JSON.stringify({ x: "10", y: "20", z: "30", salt: "12345678901234567890" })
  );

  const exported = collectAetherSecretsFromStorage(storage);
  const backupJson = await exportEncryptedSaltVault(exported, "aether-beta-secret-pass", "0x78a70e1ca4bf68284bc616ebcf34a6a06fa8274e");

  // Clear cache completely
  const removed = clearAetherSecretsFromStorage(storage);
  assert.equal(removed, 1);
  assert.equal(storage.getItem(fleetKey), null);

  // Wrong passphrase MUST fail
  await assert.rejects(() => importEncryptedSaltVault(backupJson, "wrong-passphrase"));

  // Import with correct passphrase restores cache
  const imported = await importEncryptedSaltVault(backupJson, "aether-beta-secret-pass");
  const restoredCount = restoreAetherSecretsToStorage(storage, imported);
  assert.equal(restoredCount, 1);

  const restoredRaw = storage.getItem(fleetKey);
  assert.ok(restoredRaw);
  const restored = JSON.parse(restoredRaw) as { x: string; y: string; z: string; salt: string };
  assert.equal(restored.x, "10");
  assert.equal(restored.y, "20");
  assert.equal(restored.z, "30");
  assert.equal(restored.salt, "12345678901234567890");

  // Generate a REAL UltraHonk MoveCircuit proof using the restored coordinates & salt!
  const circuitPath = path.resolve("web/artifacts/move_circuit.json");
  const circuitJson = JSON.parse(fs.readFileSync(circuitPath, "utf8")) as Record<string, unknown>;
  const handle = await initProver(circuitJson, { threads: 1 });
  try {
    const oldX = Number(restored.x);
    const oldY = Number(restored.y);
    const oldZ = Number(restored.z);
    const oldSalt = BigInt(restored.salt);
    const newX = oldX + 30;
    const newY = oldY + 40;
    const newZ = oldZ;
    const newSalt = 98765432109876543210n;

    const expectedOldCoordHash = await computeCoordHash(handle.api, oldX, oldY, oldZ, oldSalt);
    const res = await generateMoveProof(handle, {
      expectedOldCoordHash,
      sectorId: 829804551n,
      oldNonce: 0n,
      oldX,
      oldY,
      oldZ,
      oldSalt,
      newX,
      newY,
      newZ,
      newSalt,
    });

    assert.equal(res.dx, 30n);
    assert.equal(res.dy, 40n);
    assert.equal(res.dz, 0n);
    assert.equal(res.distSq, 2_500n);
    assert.equal(res.publicInputs.length, 11, "MoveCircuit should have 11 public inputs");

    const proofBytes = hexToBytes(res.proofHex);
    assert.ok(proofBytes.length > 0, "Proof bytes should be non-empty");
    const valid = await handle.backend.verifyProof(
      { proof: proofBytes, publicInputs: res.publicInputs },
      { verifierTarget: "evm" }
    );
    assert.equal(valid, true, "Restored salt must produce a valid UltraHonk proof");
    console.log(
      `PASS: Encrypted salt backup restored after cache wipe & generated valid UltraHonk proof (${proofBytes.length} bytes, proveMs=${res.proveMs}ms).`
    );
  } finally {
    await handle.api.destroy();
  }
}

main().catch((err) => {
  console.error("G-07b test failed:", err);
  process.exit(1);
});
