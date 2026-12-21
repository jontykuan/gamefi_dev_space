import { webcrypto } from "node:crypto";
if (!globalThis.crypto) (globalThis as any).crypto = webcrypto;
import assert from "node:assert/strict";
import { EncryptedIndexedDbWal, buildScopedWalRecordKey } from "../src/u01/pending-wal.ts";
import { exportEncryptedCoordSnapshotB64, importEncryptedCoordSnapshotB64 } from "../src/u01/eip712-vault.ts";
import { buildCliDaemonExport } from "../src/u07/sprite-stacking.ts";
import { CliStateFileSchema } from "../src/schemas.ts";

function installMockIndexedDb() {
  const storeMap = new Map<string, any>();
  let putCalls = 0;

  function makeReq(executor: () => any) {
    const req: any = { result: undefined, error: null, onsuccess: null, onerror: null };
    queueMicrotask(() => {
      try {
        req.result = executor();
        req.onsuccess?.({ target: req });
      } catch (err) {
        req.error = err;
        req.onerror?.({ target: req });
      }
    });
    return req;
  }

  const dbObj: any = {
    objectStoreNames: { contains: () => true },
    close: () => {},
    createObjectStore: () => ({ createIndex: () => {} }),
    transaction: (_storeName: string, _mode: string) => {
      const tx: any = {
        oncomplete: null,
        onerror: null,
        objectStore: () => ({
          put: (rec: any) =>
            makeReq(() => {
              putCalls++;
              storeMap.set(rec.id, structuredClone(rec));
              queueMicrotask(() => tx.oncomplete?.());
              return rec.id;
            }),
          delete: (id: string) =>
            makeReq(() => {
              storeMap.delete(id);
              queueMicrotask(() => tx.oncomplete?.());
            }),
          index: (_idxName: string) => ({
            getAll: (account: string) =>
              makeReq(() =>
                Array.from(storeMap.values())
                  .filter((r) => r.account === account)
                  .map((r) => structuredClone(r))
              ),
          }),
          getAll: () => makeReq(() => Array.from(storeMap.values()).map((r) => structuredClone(r))),
        }),
      };
      return tx;
    },
  };

  (globalThis as any).indexedDB = {
    open: () => {
      const req: any = { result: dbObj, onsuccess: null, onerror: null, onupgradeneeded: null };
      queueMicrotask(() => req.onsuccess?.({ target: req }));
      return req;
    },
  };

  return { storeMap, getPutCalls: () => putCalls, resetPutCalls: () => { putCalls = 0; } };
}

function bytesToB64(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString("base64");
}

async function seedLegacyV3Record(
  key: CryptoKey,
  storeMap: Map<string, any>,
  account: string,
  chainId: number,
  id: string
) {
  const iv = new Uint8Array(12);
  globalThis.crypto.getRandomValues(iv);
  const secretPayload = JSON.stringify({
    fromX: "0", fromY: "0", fromZ: "0",
    toX: "10", toY: "20", toZ: "30",
    salt: "0x1234", targetCoordHash: "0xabcd",
  });
  const aadV3 = new TextEncoder().encode(`aether:wal:v3:${account.toLowerCase()}:${chainId}:${id}:1:move`);
  const cipherBuf = await globalThis.crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: aadV3 },
    key,
    new TextEncoder().encode(secretPayload)
  );
  storeMap.set(id, {
    id,
    account: account.toLowerCase(),
    chainId,
    aadVersion: 3,
    fleetId: "1",
    action: "move",
    status: "pending",
    txHash: "0x1111111111111111111111111111111111111111111111111111111111111111",
    iv: bytesToB64(iv),
    ciphertext: bytesToB64(new Uint8Array(cipherBuf)),
    createdAt: 1700000000000,
    updatedAt: 1700000001000,
  });
}

async function main() {
  const { storeMap, getPutCalls, resetPutCalls } = installMockIndexedDb();
  const account = "0x1111111111111111111111111111111111111111" as `0x${string}`;
  const chainId = 31337;

  const wal = new EncryptedIndexedDbWal();
  const rawKey = new Uint8Array(32).fill(0xab);
  const cryptoKey = await globalThis.crypto.subtle.importKey("raw", rawKey, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
  wal.setSessionKey(account, cryptoKey, chainId);

  // 1. U-19b #3: Legacy v3 record MUST be rejected on reload, NEVER auto-upgraded or written as v4
  const recId = "wal-v3-legacy-reject";
  await seedLegacyV3Record(cryptoKey, storeMap, account, chainId, recId);
  resetPutCalls();
  let rejected = false;
  let rejectMsg = "";
  try {
    await wal.reloadFromIdb();
  } catch (err: any) {
    rejected = true;
    rejectMsg = String(err?.message || err);
  }
  assert.equal(rejected, true, "v3 record must reject reloadFromIdb");
  assert.match(rejectMsg, /清除本機快取|重新完成錢包簽章|aadVersion=3/, "error must prompt clearing local cache & re-signing");
  assert.equal(getPutCalls(), 0, "must NEVER write v4 to IndexedDB when encountering v3");
  assert.equal(storeMap.get(recId).aadVersion, 3, "v3 record in IDB must remain untouched (no v4 rewrite)");
  assert.equal(wal.getAll().length, 0, "v3 record must NOT be loaded into memory");

  // 2. Valid v4 record appends, reloads, and still rejects metadata tampering
  storeMap.clear();
  const added = await wal.appendAsync({
    fleetId: "1",
    action: "move",
    fromX: "0", fromY: "0", fromZ: "0",
    toX: "5", toY: "0", toZ: "0",
    salt: "0x99",
    targetCoordHash: "0x2222",
  });
  const scopedAddedKey = buildScopedWalRecordKey(chainId, account, added.id);
  assert.equal(storeMap.get(scopedAddedKey).aadVersion, 4, "new records must be written as aadVersion 4");
  const reloaded = await wal.reloadFromIdb();
  assert.equal(reloaded.length, 1);
  assert.equal(reloaded[0].toX, "5");
  storeMap.get(scopedAddedKey).status = "confirmed"; // tamper
  const afterTamper = await wal.reloadFromIdb();
  assert.equal(afterTamper.length, 0, "tampered v4 metadata must fail decryption");

  // 3. U-19b #4: CLI snapshot export includes account field & decrypts with cli-daemon schema
  const key1 = `aether:fleet:${account.toLowerCase()}:${chainId}:0x2222222222222222222222222222222222222222:1`;
  const secrets = {
    [key1]: { x: "1", y: "0", z: "0", salt: "0x1234", account },
  };
  const pass = "test-pass-1234";
  const snapB64 = await exportEncryptedCoordSnapshotB64(secrets, pass, account);
  const exported = buildCliDaemonExport({
    chainId,
    rpcUrls: ["http://127.0.0.1:8545"],
    account,
    playerAddress: account,
    watchedFleetIds: [1n],
    encryptedCoordSnapshotB64: snapB64,
  });
  const parsed = CliStateFileSchema.safeParse(exported);
  assert.equal(parsed.success, true, "CLI export must pass CliStateFileSchema");
  assert.equal(exported.account, account, "CLI export must include connected account field");
  assert.equal(exported.playerAddress, account);
  const decrypted = await importEncryptedCoordSnapshotB64(exported.encryptedCoordSnapshotB64, pass, exported.playerAddress);
  assert.equal(decrypted[key1].x, "1");
  assert.equal(decrypted[key1].account, account);

  console.log("[U-19b Unit] ALL WAL v3-rejection & CLI snapshot account/schema tests PASSED");
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
