import { webcrypto } from "node:crypto";
if (!globalThis.crypto) (globalThis as any).crypto = webcrypto;
import assert from "node:assert/strict";
import { EncryptedIndexedDbWal, buildScopedWalRecordKey } from "../src/u01/pending-wal.ts";

// Minimal in-memory IndexedDB mock supporting EncryptedIndexedDbWal operations
function installMockIndexedDb(options: { failNextPut?: boolean } = {}) {
  const storeMap = new Map<string, any>();
  let failPut = Boolean(options.failNextPut);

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
              if (failPut) {
                failPut = false;
                const err = new Error("Simulated IDB quota failure during v3->v4 upgrade");
                tx.error = err;
                queueMicrotask(() => tx.onerror?.({ target: tx }));
                throw err;
              }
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
              makeReq(() => Array.from(storeMap.values()).filter((r) => r.account === account).map((r) => structuredClone(r))),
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

  return {
    storeMap,
    setFailNextPut(v: boolean) {
      failPut = v;
    },
  };
}

function bytesToB64(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString("base64");
}

async function seedLegacyV3Record(
  wal: EncryptedIndexedDbWal,
  storeMap: Map<string, any>,
  account: string,
  chainId: number,
  id: string
) {
  const key: CryptoKey = (wal as any).activeKey;
  assert.ok(key, "activeKey must be unlocked");
  const iv = new Uint8Array(12);
  globalThis.crypto.getRandomValues(iv);
  const secretPayload = JSON.stringify({
    fromX: "0",
    fromY: "0",
    fromZ: "0",
    toX: "10",
    toY: "20",
    toZ: "30",
    salt: "0x1234",
    targetCoordHash: "0xabcd",
  });
  const aadV3 = new TextEncoder().encode(JSON.stringify(["aether:wal:v3", account.toLowerCase(), chainId, id, "1", "move"]));
  const cipherBuf = await globalThis.crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: aadV3 },
    key,
    new TextEncoder().encode(secretPayload)
  );
  storeMap.set(id, {
    id,
    account,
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
    errorZh: undefined,
  });
}

async function main() {
  const { storeMap } = installMockIndexedDb();
  const account = "0x1111111111111111111111111111111111111111";
  const chainId = 31337;

  const wal = new EncryptedIndexedDbWal();
  const rawKey = new Uint8Array(32).fill(0xab);
  const cryptoKey = await globalThis.crypto.subtle.importKey("raw", rawKey, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
  wal.setSessionKey(account, cryptoKey, chainId);

  // 1. Seed legacy v3 record and verify U-19b permanently rejects v3 without auto-upgrade
  const recId = "wal-v3-legacy-1";
  await seedLegacyV3Record(wal, storeMap, account, chainId, recId);
  assert.equal(storeMap.get(recId).aadVersion, 3, "pre-seeded record must start as aadVersion 3");

  let v3Rejected = false;
  try {
    await wal.reloadFromIdb();
  } catch (err: any) {
    v3Rejected = /aadVersion=3|清除本機快取/.test(String(err?.message || err));
  }
  assert.equal(v3Rejected, true, "legacy v3 record must be rejected instead of auto-upgraded");
  assert.equal(wal.getAll().length, 0, "rejected v3 record must remain isolated out of memory");

  // 2. Verify v4 record writes under scoped key & metadata tampering fails AES-GCM decryption
  storeMap.clear();
  const added = await wal.appendAsync({
    fleetId: "1",
    action: "move",
    fromX: "0", fromY: "0", fromZ: "0",
    toX: "10", toY: "20", toZ: "30",
    salt: "0x1234",
    targetCoordHash: "0xabcd",
  });
  const scopedKey = buildScopedWalRecordKey(chainId, account, added.id);
  const v4Rec = storeMap.get(scopedKey);
  assert.equal(v4Rec.aadVersion, 4, "new WAL record must use aadVersion 4");
  v4Rec.status = "confirmed"; // tamper metadata
  storeMap.set(scopedKey, v4Rec);
  const afterTamper = await wal.reloadFromIdb();
  assert.equal(afterTamper.length, 0, "tampered v4 metadata must fail AES-GCM decryption and be rejected");

  console.log("[U-18b WAL] ALL v4 AAD tamper & legacy v3 isolation tests PASSED");
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
