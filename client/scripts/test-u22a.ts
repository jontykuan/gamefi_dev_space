// U-22a Verification Suite (Invariants #2 & #5):
// 1. Invariant #2: Independent `tx_lock:${chainId}:${account}:${actionKey}` keys (no cross-action clobber,
//    no legacy unscoped fallback), no 9s jitter auto-unlock on nonce-ahead without confirmed replacement tx,
//    confirmed receipt / verified replacement tx unlocks, RPC-down fail-closed, ownerToken + tabId guards.
// 2. Invariant #5a: Normal-path CLI export preserves `account` in `collectInMemoryFleetSecrets()` and rejects
//    anonymous/cross-account entries.
// 3. Invariant #5b: WAL IndexedDB primary key bound to `${chainId}:${account}:${entryId}`; switching accounts
//    never deletes or adopts legacy accountless/unscoped entries.
// 4. Invariant #5c: Release gate verifies `eth_chainId` AND distinct addresses across all 22 required keys.

import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import vm from "node:vm";
import { webcrypto } from "node:crypto";
import { EncryptedIndexedDbWal, buildScopedWalRecordKey } from "../src/u01/pending-wal.ts";
import { verifyReleaseGate, verifyOnChainContractIdentity } from "./release-gate.mjs";

if (!globalThis.crypto) {
  (globalThis as any).crypto = webcrypto;
}

const APP_JS_PATH = path.resolve(process.cwd(), "web/app.js");
const DEPLOYMENTS_PATH = path.resolve(process.cwd(), "web/deployments.json");

async function runTest(name: string, fn: () => Promise<void>) {
  await fn();
  console.log(`[PASS] ${name}`);
}

function makeMemoryLocalStorage() {
  const store = new Map<string, string>();
  return {
    get length() { return store.size; },
    key(i: number) { return Array.from(store.keys())[i] ?? null; },
    getItem(k: string) { return store.has(k) ? store.get(k)! : null; },
    setItem(k: string, v: string) { store.set(k, String(v)); },
    removeItem(k: string) { store.delete(k); },
    clear() { store.clear(); },
    _raw: store,
  };
}

function installMockIdb() {
  const records = new Map<string, any>();
  const makeReq = (getResult: () => any) => {
    const req: any = { result: undefined, error: null, onsuccess: null, onerror: null };
    queueMicrotask(() => {
      try {
        req.result = getResult();
        req.onsuccess?.({ target: req });
      } catch (err) {
        req.error = err;
        req.onerror?.({ target: req });
      }
    });
    return req;
  };
  (globalThis as any).indexedDB = {
    open(_name: string, _ver: number) {
      const req: any = { result: null, error: null, onupgradeneeded: null, onsuccess: null, onerror: null };
      const db = {
        objectStoreNames: { contains: () => true },
        close() {},
        transaction(_storeName: string, _mode: string) {
          const tx: any = { oncomplete: null, onerror: null, onabort: null, error: null };
          const scheduleComplete = () => queueMicrotask(() => tx.oncomplete?.({}));
          tx.objectStore = () => ({
            put(rec: any) {
              records.set(rec.id, structuredClone(rec));
              scheduleComplete();
              return makeReq(() => rec.id);
            },
            delete(id: string) {
              records.delete(id);
              scheduleComplete();
              return makeReq(() => undefined);
            },
            index(idxName: string) {
              return {
                getAll(val: string) {
                  return makeReq(() =>
                    Array.from(records.values())
                      .filter((r) => (r[idxName] ?? "") === val)
                      .map((r) => structuredClone(r))
                  );
                },
                getAllKeys(val: string) {
                  const r = makeReq(() =>
                    Array.from(records.entries())
                      .filter(([, rec]) => (rec[idxName] ?? "") === val)
                      .map(([k]) => k)
                  );
                  const orig = r.onsuccess;
                  queueMicrotask(() => {
                    void orig;
                    scheduleComplete();
                  });
                  return r;
                },
              };
            },
          });
          return tx;
        },
      };
      queueMicrotask(() => {
        req.result = db;
        req.onsuccess?.({ target: req });
      });
      return req;
    },
  };
  return records;
}

async function generateAesKey(): Promise<CryptoKey> {
  return await globalThis.crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, true, ["encrypt", "decrypt"]);
}

function loadTxLockHarness(appSrc: string, overrides: Record<string, any> = {}) {
  const startIdx = appSrc.indexOf("const TX_LOCK_PREFIX =");
  assert.ok(startIdx >= 0, "TX_LOCK_PREFIX not found in web/app.js");
  const endIdx = appSrc.indexOf("async function estimateGasWithBuffer(", startIdx);
  assert.ok(endIdx > startIdx, "Could not locate end of tx_lock block");
  const slice = appSrc.slice(startIdx, endIdx);
  const ls = overrides.localStorage || makeMemoryLocalStorage();
  const sandbox: any = {
    console,
    Date,
    Math,
    Number,
    String,
    Object,
    Array,
    JSON,
    Promise,
    Set,
    Map,
    BigInt,
    window: {
      localStorage: ls,
      confirm: () => true,
      setInterval: () => 1,
      clearInterval: () => {},
      addEventListener: () => {},
    },
    document: { getElementById: () => null },
    el: () => null,
    activeAccount: overrides.activeAccount || "0x1111111111111111111111111111111111111111",
    activeChainId: overrides.activeChainId || 31337,
    activeDeployment: { chainId: overrides.activeChainId || 31337 },
    logLines: [] as string[],
    playerLog: (_id: string, m: string) => sandbox.logLines.push(m),
    debugLog: () => {},
    restoreActionButton: () => {},
    refreshAllViews: async () => {},
    rpc: overrides.rpc || (async () => null),
    ...overrides,
  };
  vm.createContext(sandbox);
  vm.runInContext(
    slice +
      "\nthis.__exports = { TX_LOCK_PREFIX, TX_LOCK_TAB_ID, txLockStorageKey, parseTxLockStorageKey, readTxLock, writeTxLock, clearTxLock, forceUnlockAllPendingTxLocks, tryResolvePendingTxLock, inFlightActions };",
    sandbox
  );
  return { exports: sandbox.__exports, localStorage: ls, sandbox };
}

await runTest("test_U22a_Inv2_IndependentTxLockKeysNoCrossActionClobberAndOwnerToken", async () => {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf8");
  // Static check: no 9s jitter automatic replaced/dropped unlock
  assert.ok(!appSrc.includes("TX_LOCK_NONCE_JITTER_MS"), "9s jitter auto-unlock constant must be removed");
  assert.ok(!appSrc.includes('aether:u11:tx_lock:v1'), "Legacy single-JSON tx_lock key must not be used");

  const sharedStorage = makeMemoryLocalStorage();
  const accA = "0x1111111111111111111111111111111111111111";
  const tab1 = loadTxLockHarness(appSrc, { localStorage: sharedStorage, activeAccount: accA, activeChainId: 31337 });
  const tab2 = loadTxLockHarness(appSrc, { localStorage: sharedStorage, activeAccount: accA, activeChainId: 31337 });

  assert.notEqual(tab1.exports.TX_LOCK_TAB_ID, tab2.exports.TX_LOCK_TAB_ID, "Distinct tabs must have distinct tabIds");

  // Independent keys for two actions on same account/chain
  const moveKey = tab1.exports.txLockStorageKey("move", accA, 31337);
  const exploreKey = tab1.exports.txLockStorageKey("explore", accA, 31337);
  assert.equal(moveKey, `aether:u11:tx_lock:31337:${accA}:move`);
  assert.equal(exploreKey, `aether:u11:tx_lock:31337:${accA}:explore`);

  tab1.exports.writeTxLock({
    actionKey: "move",
    account: accA,
    chainId: 31337,
    status: "pending",
    txHash: "0x" + "aa".repeat(32),
    nonce: 5,
    ownerToken: "owner_move_1",
  });
  tab2.exports.writeTxLock({
    actionKey: "explore",
    account: accA,
    chainId: 31337,
    status: "pending",
    txHash: "0x" + "bb".repeat(32),
    nonce: 6,
    ownerToken: "owner_explore_2",
  });

  // Neither action clobbers the other
  assert.equal(tab1.exports.readTxLock("move", accA, 31337)?.ownerToken, "owner_move_1");
  assert.equal(tab1.exports.readTxLock("explore", accA, 31337)?.ownerToken, "owner_explore_2");

  // Cross-tab clear without matching ownerToken is blocked
  const badClear = tab2.exports.clearTxLock("move", "confirmed", accA, 31337, "wrong_token");
  assert.equal(badClear, false, "Cross-tab clear with wrong ownerToken must be rejected");
  assert.equal(tab1.exports.readTxLock("move", accA, 31337)?.status, "pending");

  // Cross-tab force-unlock on fresh lock owned by tab1 is blocked in tab2
  const forcedByTab2 = tab2.exports.forceUnlockAllPendingTxLocks();
  assert.equal(tab1.exports.readTxLock("move", accA, 31337)?.status, "pending", "Tab 2 must not force-unlock tab 1's fresh lock");
  assert.equal(forcedByTab2, true, "Tab 2 only force-unlocks its own explore lock");
  assert.equal(tab2.exports.readTxLock("explore", accA, 31337), null, "Tab 2's own explore lock should be cleared");

  // In-flight lock cannot be force-unlocked even by its own tab
  tab1.exports.inFlightActions.add("move");
  const forcedWhileInFlight = tab1.exports.forceUnlockAllPendingTxLocks();
  assert.equal(forcedWhileInFlight, false, "inFlight action must block force-unlock");
  assert.equal(tab1.exports.readTxLock("move", accA, 31337)?.status, "pending");
  tab1.exports.inFlightActions.delete("move");

  // Nonce-ahead WITHOUT confirmed replacement tx (even after 15s) must NOT auto-unlock
  const staleMove = tab1.exports.readTxLock("move", accA, 31337);
  staleMove.timestamp = Date.now() - 15_000;
  sharedStorage.setItem(moveKey, JSON.stringify(staleMove));
  tab1.sandbox.rpc = async (method: string) => {
    if (method === "eth_getTransactionReceipt") return null;
    if (method === "eth_getTransactionByHash") return null;
    if (method === "eth_getTransactionCount") return "0xa"; // nonce jumped ahead, no confirmed replacement tx
    if (method === "eth_blockNumber") return "0x5";
    if (method === "eth_getBlockByNumber") return { transactions: [] };
    return null;
  };
  const resolvedNoReplace = await tab1.exports.tryResolvePendingTxLock(tab1.exports.readTxLock("move", accA, 31337));
  assert.equal(resolvedNoReplace.resolved, false, "Nonce-ahead without verified confirmed replacement tx must remain fail-closed");
  assert.equal(tab1.exports.readTxLock("move", accA, 31337)?.status, "pending");

  // Verified confirmed replacement tx at same nonce DOES unlock
  const replHash = "0x" + "cc".repeat(32);
  const lockWithRepl = { ...tab1.exports.readTxLock("move", accA, 31337), replacementTxHash: replHash };
  tab1.sandbox.rpc = async (method: string, params: any[]) => {
    if (method === "eth_getTransactionReceipt") {
      return params?.[0] === replHash ? { status: "0x1", transactionHash: replHash } : null;
    }
    if (method === "eth_getTransactionByHash") {
      return params?.[0] === replHash ? { from: accA, nonce: "0x5", hash: replHash } : null;
    }
    return null;
  };
  const resolvedWithReplace = await tab1.exports.tryResolvePendingTxLock(lockWithRepl);
  assert.equal(resolvedWithReplace.resolved, true, "Verified confirmed replacement tx at same nonce should unlock");
  assert.equal(resolvedWithReplace.outcome, "replaced");
  assert.equal(tab1.exports.readTxLock("move", accA, 31337), null);

  // RPC completely down stays fail-closed
  tab1.exports.writeTxLock({
    actionKey: "dock",
    account: accA,
    chainId: 31337,
    status: "pending",
    txHash: "0x" + "dd".repeat(32),
    nonce: 7,
    ownerToken: "owner_dock_1",
  });
  tab1.sandbox.rpc = async () => { throw new Error("RPC_DOWN"); };
  const resolvedRpcDown = await tab1.exports.tryResolvePendingTxLock(tab1.exports.readTxLock("dock", accA, 31337));
  assert.equal(resolvedRpcDown.resolved, false, "RPC down must stay fail-closed");
  assert.equal(tab1.exports.readTxLock("dock", accA, 31337)?.status, "pending");
});

await runTest("test_U22a_Inv5a_CliExportPreservesAccountAndRejectsCrossAccount", async () => {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf8");
  const startIdx = appSrc.indexOf("function extractAccountFromFleetSecretKey(");
  assert.ok(startIdx >= 0, "extractAccountFromFleetSecretKey not found");
  const endIdx = appSrc.indexOf("function restoreInMemoryFleetSecrets(", startIdx);
  assert.ok(endIdx > startIdx, "restoreInMemoryFleetSecrets not found after collectInMemoryFleetSecrets");
  const slice = appSrc.slice(startIdx, endIdx);

  const accA = "0x1111111111111111111111111111111111111111";
  const accB = "0x2222222222222222222222222222222222222222";
  const keyA = `aether:fleet:${accA}:31337:101:secret`;
  const keyB = `aether:fleet:${accB}:31337:202:secret`;
  const sandbox: any = {
    activeAccount: accA,
    activeChainId: 31337,
    inMemoryFleetSecrets: new Map<string, any>([
      [keyA, { x: "1", y: "2", z: "3", salt: "0x1234" }],
      [keyB, { x: "9", y: "9", z: "9", salt: "0x9999" }],
      ["aether:fleet:anonymous:303", { x: "0", y: "0", z: "0", salt: "0x0" }],
    ]),
  };
  vm.createContext(sandbox);
  vm.runInContext(
    slice + "\nthis.__exports = { extractAccountFromFleetSecretKey, collectInMemoryFleetSecrets };",
    sandbox
  );

  const collected = sandbox.__exports.collectInMemoryFleetSecrets();
  const keys = Object.keys(collected);
  assert.equal(keys.length, 1, "Only activeAccount's fleet secret should be exported (rejecting cross-account and anonymous)");
  assert.equal(keys[0], keyA);
  assert.equal(collected[keyA].account, accA, "Exported record must preserve activeAccount");
  assert.equal(collected[keyA].salt, "0x1234");
});

await runTest("test_U22a_Inv5b_WalIdbScopedKeyAndLegacyAccountlessUntouched", async () => {
  const idbStore = installMockIdb();
  const wal = new EncryptedIndexedDbWal();
  const accA = "0x1111111111111111111111111111111111111111";
  const accB = "0x2222222222222222222222222222222222222222";
  const keyA = await generateAesKey();
  const keyB = await generateAesKey();

  // Seed a legacy accountless record AND a legacy unscoped record
  idbStore.set("wal_legacy_no_account", {
    id: "wal_legacy_no_account",
    account: "",
    chainId: 31337,
    aadVersion: 4,
    fleetId: "99",
    action: "move",
    status: "pending",
    iv: "AAAA",
    ciphertext: "BBBB",
    createdAt: 1000,
    updatedAt: 1000,
  });
  idbStore.set("wal_legacy_unscoped_accA", {
    id: "wal_legacy_unscoped_accA",
    account: accA,
    chainId: 31337,
    aadVersion: 4,
    fleetId: "98",
    action: "move",
    status: "pending",
    iv: "AAAA",
    ciphertext: "BBBB",
    createdAt: 1001,
    updatedAt: 1001,
  });

  // Account A writes a WAL entry -> primary key MUST be `${chainId}:${account}:${entry.id}`
  wal.setSessionKey(accA, keyA, 31337);
  const entryA = await wal.appendPendingAsync({
    fleetId: "1",
    action: "move",
    fromX: "0", fromY: "0", fromZ: "0",
    toX: "1", toY: "0", toZ: "0",
    salt: "0x11",
    targetCoordHash: "0xaa",
  });
  const expectedKeyA = buildScopedWalRecordKey(31337, accA, entryA.id);
  assert.ok(idbStore.has(expectedKeyA), `IDB record must use scoped key ${expectedKeyA}`);
  assert.equal(idbStore.get(expectedKeyA).entryId, entryA.id);

  // Switch to Account B, reload and clearAllAsync(accB)
  wal.setSessionKey(accB, keyB, 31337);
  const loadedB = await wal.reloadFromIdb();
  assert.equal(loadedB.length, 0, "Account B must not adopt Account A's or legacy accountless entries");
  await wal.clearAllAsync(accB);

  // Legacy accountless, legacy unscoped, and Account A's scoped record must ALL remain untouched in IDB
  assert.ok(idbStore.has("wal_legacy_no_account"), "Account switch/clear must NEVER delete legacy accountless record");
  assert.ok(idbStore.has("wal_legacy_unscoped_accA"), "Account switch/clear must NEVER delete legacy unscoped record");
  assert.ok(idbStore.has(expectedKeyA), "Account B clear must NEVER delete Account A's scoped record");

  // Switch back to Account A -> only Account A's valid scoped entry is loaded (legacy unscoped rejected)
  wal.setSessionKey(accA, keyA, 31337);
  const loadedA = await wal.reloadFromIdb();
  assert.equal(loadedA.length, 1, "Account A should reload only its own valid scoped entry");
  assert.equal(loadedA[0].id, entryA.id, "Logical entry.id must be preserved after reload");
  assert.equal(loadedA[0].toX, "1");
});

await runTest("test_U22a_Inv5c_ReleaseGateRejectsWrongChainIdAndDuplicateAddresses", async () => {
  // 1. Mock RPC returning wrong eth_chainId (0x1 instead of 0x14a34 / 84532)
  const server = http.createServer((req, res) => {
    let body = "";
    req.on("data", (c) => (body += c));
    req.on("end", () => {
      const parsed = JSON.parse(body || "{}");
      res.setHeader("Content-Type", "application/json");
      if (parsed.method === "eth_chainId") {
        res.end(JSON.stringify({ jsonrpc: "2.0", id: parsed.id, result: "0x1" }));
      } else {
        res.end(JSON.stringify({ jsonrpc: "2.0", id: parsed.id, result: "0x6001" }));
      }
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", () => resolve()));
  const port = (server.address() as any).port;
  const mockRpcUrl = `http://127.0.0.1:${port}`;

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "u22a-gate-"));
  try {
    const liveManifest = JSON.parse(fs.readFileSync(DEPLOYMENTS_PATH, "utf8"));
    const live31337 = liveManifest.networks?.["31337"];
    assert.ok(live31337 && live31337.contracts?.planets, "Live 31337 manifest must exist");

    // Wrong eth_chainId for 84532
    const live84532 = liveManifest.networks?.["84532"];
    const wrongChainManifest = path.join(tmpDir, "wrong-chain.json");
    fs.writeFileSync(
      wrongChainManifest,
      JSON.stringify({
        defaultChainId: 84532,
        networks: {
          "84532": {
            ...live31337,
            chainId: 84532,
            rpc: "https://sepolia.base.org",
            fromBlock: live84532.fromBlock,
            coreAddressAnchors: { ...live84532.coreAddressAnchors },
            contracts: { ...live31337.contracts, ...live84532.coreAddressAnchors },
          },
        },
      }, null, 2)
    );
    await assert.rejects(
      () =>
        verifyReleaseGate({
          deploymentsPath: wrongChainManifest,
          stage: "test-wrong-chain",
          fetchImpl: (_url: string, init?: RequestInit) => globalThis.fetch(mockRpcUrl, init),
        }),
      /chainId.*does not match/i,
      "Release gate must reject mismatched eth_chainId"
    );

    // Duplicate addresses across all 22 keys against live Anvil 31337
    const dupContracts: Record<string, string> = {};
    for (const k of Object.keys(live31337.contracts)) {
      dupContracts[k] = live31337.contracts.planets;
    }
    await assert.rejects(
      () => verifyOnChainContractIdentity(31337, "http://127.0.0.1:8545", dupContracts),
      /duplicate|distinct|reused|shared/i,
      "Release gate must reject duplicate addresses across the 22 required keys"
    );

    // Real 31337 manifest against live Anvil passes cleanly
    const okRes = await verifyOnChainContractIdentity(31337, "http://127.0.0.1:8545", live31337.contracts);
    assert.equal(okRes.liveChainId, 31337);
    assert.equal(okRes.verifiedContracts, 22);
  } finally {
    server.closeAllConnections?.();
    server.close();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

console.log("\n[U-22a] All 4/4 tests PASSED.");
process.exit(0);
