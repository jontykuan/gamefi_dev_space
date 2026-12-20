import { webcrypto } from "node:crypto";
if (!globalThis.crypto) (globalThis as any).crypto = webcrypto;
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { EncryptedIndexedDbWal } from "../src/u01/pending-wal.ts";
import { exportEncryptedCoordSnapshotB64 } from "../src/u01/eip712-vault.ts";
import { loadFleetCoordStateFromFile } from "../src/cli-daemon.ts";

async function makeDummyKey(): Promise<CryptoKey> {
  return await globalThis.crypto.subtle.generateKey(
    { name: "AES-GCM", length: 256 },
    true,
    ["encrypt", "decrypt"]
  );
}

async function run() {
  // 1. WAL forbids anonymous sync entries & binds sessionGeneration + account
  const wal = new EncryptedIndexedDbWal();
  assert.throws(() => {
    wal.appendPending({
      fleetId: "1",
      action: "move",
      fromX: "0",
      fromY: "0",
      fromZ: "0",
      toX: "1",
      toY: "0",
      toZ: "0",
      salt: "123",
      targetCoordHash: "0x01",
    });
  }, /尚未解鎖/);

  const keyA = await makeDummyKey();
  const keyB = await makeDummyKey();
  const accA = "0x1111111111111111111111111111111111111111";
  const accB = "0x2222222222222222222222222222222222222222";

  wal.setSessionKey(accA, keyA, 31337);
  const genA = wal.getSessionGeneration();
  const eA = wal.appendPending({
    fleetId: "1",
    action: "move",
    fromX: "0",
    fromY: "0",
    fromZ: "0",
    toX: "5",
    toY: "0",
    toZ: "0",
    salt: "777",
    targetCoordHash: "0xaa",
  }, { account: accA, sessionGeneration: genA });
  assert.equal(wal.getAll().length, 1);

  // Switch to Account B -> entries wiped, sessionGeneration incremented
  wal.setSessionKey(accB, keyB, 31337);
  const genB = wal.getSessionGeneration();
  assert.ok(genB > genA, "sessionGeneration must increment on account switch");
  assert.equal(wal.getAll().length, 0, "account B must not inherit account A entries");

  // Stale markConfirmed from Account A's sessionGeneration must throw & not touch Account B
  const eB = wal.appendPending({
    fleetId: "1",
    action: "move",
    fromX: "0",
    fromY: "0",
    fromZ: "0",
    toX: "9",
    toY: "0",
    toZ: "0",
    salt: "999",
    targetCoordHash: "0xbb",
  }, { account: accB, sessionGeneration: genB });

  assert.throws(() => {
    wal.markConfirmed(eB.id, { account: accA, sessionGeneration: genA });
  }, /帳號已切換|工作階段已變更/);
  assert.equal(wal.getById(eB.id)?.status, "pending", "stale call must not mutate account B entry");

  // Tombstone persistence across A -> B -> A switches
  wal.deleteEntry(eB.id);
  wal.setSessionKey(accA, keyA, 31337);
  wal.setSessionKey(accB, keyB, 31337);
  assert.equal(wal.getById(eB.id), undefined, "deleted entry must not resurrect across switches");
  console.log("[PASS] U-20a WAL sessionGeneration, no anonymous adoption & tombstone tests");

  // 2. CLI daemon single-account validation
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "u20a-cli-"));
  const snapFile = path.join(tmpDir, "cli-state.json");
  const snapB64 = await exportEncryptedCoordSnapshotB64(
    { [`aether:fleet:${accA.toLowerCase()}:31337:0x3333333333333333333333333333333333333333:1`]: { x: "3", y: "4", z: "5", salt: "42", account: accA } },
    "secret-pass-1234",
    accA
  );
  const cliPayload = {
    schema: "aether-cli-daemon-v1",
    chainId: 31337,
    rpcUrls: ["http://127.0.0.1:8545"],
    account: accA,
    playerAddress: accA,
    watchedFleetIds: ["1"],
    encryptedCoordSnapshotB64: snapB64,
    exportedAtIso: new Date().toISOString(),
  };
  fs.writeFileSync(snapFile, JSON.stringify(cliPayload, null, 2));

  // Matching account succeeds
  const loaded = await loadFleetCoordStateFromFile(snapFile, 1n, accA, "secret-pass-1234");
  assert.equal(loaded.x, "3");
  assert.equal(loaded.y, "4");
  assert.equal(loaded.z, "5");
  assert.equal(loaded.salt, "42");

  // Mismatched account is rejected before decrypting
  await assert.rejects(
    () => loadFleetCoordStateFromFile(snapFile, 1n, accB, "secret-pass-1234"),
    /account mismatch/i
  );
  fs.rmSync(tmpDir, { recursive: true, force: true });
  console.log("[PASS] U-20a CLI daemon single-account snapshot validation");

  // 3. package-playtest.mjs hard gate on 84532 (without ALLOW_LOCAL_DEFAULT_CHAIN=1)
  let gateBlocked = false;
  try {
    execFileSync(process.execPath, [path.resolve("client/scripts/package-playtest.mjs")], {
      cwd: process.cwd(),
      env: { ...process.env, ALLOW_LOCAL_DEFAULT_CHAIN: "" },
      stdio: "pipe",
    });
  } catch (err: any) {
    gateBlocked = err?.status === 1;
  }
  assert.equal(gateBlocked, true, "package-playtest.mjs MUST exit(1) when default chain 84532 lacks 22/22 valid non-zero keys");
  console.log("[PASS] U-20a package-playtest.mjs hard 84532 22/22 gate exits 1");
  process.exit(0);
}

run().catch((err) => {
  console.error(err);
  process.exit(1);
});
