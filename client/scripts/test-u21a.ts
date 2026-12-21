import { webcrypto } from "node:crypto";
if (!globalThis.crypto) (globalThis as any).crypto = webcrypto;
/**
 * U-21a Dynamic Verification Suite (Invariants #2 & #5):
 * Verifies:
 *   - Invariant #2 (tx_lock fail-closed, monotonic version, double-confirm force-unlock & inFlight guard, disconnected boot)
 *   - Invariant #5 (WAL mid-put & mid-EIP-712 account switch, sessionGeneration validation, CLI account/chainId/strict fleetId,
 *                   84532 on-chain identity release gate across build/serve/package + DEV-ONLY stamp)
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import vm from "node:vm";
import { EncryptedIndexedDbWal } from "../src/u01/pending-wal.ts";
import { UnifiedEip712SaltSession } from "../src/u08/deployments-config.ts";
import { exportEncryptedCoordSnapshotB64 } from "../src/u01/eip712-vault.ts";
import { buildCliDaemonExport } from "../src/u07/sprite-stacking.ts";
import { loadFleetCoordStateFromFile } from "../src/cli-daemon.ts";
import { verifyReleaseGate } from "./release-gate.mjs";
import { startGatedWebServer } from "./serve-web.mjs";

const ACC_A = "0x1111111111111111111111111111111111111111";
const ACC_B = "0x2222222222222222222222222222222222222222";
const FSM_ADDR = "0x8a791620dd6260079bf849dc5567adc3f2fdc318";

async function makeAesKey(byteVal: number): Promise<CryptoKey> {
  const raw = new Uint8Array(32).fill(byteVal);
  return await crypto.subtle.importKey("raw", raw, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
}

// Lightweight in-memory IndexedDB mock with optional hook to simulate mid-put account switch
function installMockIdb(onBeforePutComplete?: (rec: unknown) => void) {
  const storeMap = new Map<string, any>();
  const mockIdb = {
    open(_name: string, _ver: number) {
      const req: any = { result: null, onupgradeneeded: null, onsuccess: null, onerror: null };
      const db = {
        objectStoreNames: { contains: () => true },
        createObjectStore: () => ({ createIndex: () => {} }),
        close() {},
        transaction(_store: string, _mode: string) {
          const tx: any = { oncomplete: null, onerror: null, onabort: null };
          const objStore = {
            put(rec: any) {
              storeMap.set(rec.id, structuredClone(rec));
              queueMicrotask(() => {
                if (onBeforePutComplete) onBeforePutComplete(rec);
                tx.oncomplete?.();
              });
            },
            delete(id: string) {
              storeMap.delete(id);
              queueMicrotask(() => tx.oncomplete?.());
            },
            index(_idx: string) {
              return {
                getAll(account: string) {
                  const r: any = { result: [], onsuccess: null, onerror: null };
                  queueMicrotask(() => {
                    r.result = Array.from(storeMap.values()).filter((x) => x.account === account);
                    r.onsuccess?.();
                  });
                  return r;
                },
                getAllKeys(account: string) {
                  const r: any = { result: [], onsuccess: null, onerror: null };
                  queueMicrotask(() => {
                    r.result = Array.from(storeMap.values())
                      .filter((x) => x.account === account)
                      .map((x) => x.id);
                    r.onsuccess?.();
                  });
                  return r;
                },
              };
            },
          };
          tx.objectStore = () => objStore;
          return tx;
        },
      };
      req.result = db;
      queueMicrotask(() => req.onsuccess?.());
      return req;
    },
  };
  (globalThis as any).indexedDB = mockIdb;
  return storeMap;
}

const results: { name: string; pass: boolean }[] = [];
async function runTest(name: string, fn: () => Promise<void>) {
  await fn();
  results.push({ name, pass: true });
  console.log(`[PASS] ${name}`);
}

// 1. Invariant #5: WAL account switch mid-IDB put preserves Account A record & prevents cross-account adoption
await runTest("test_U21a_Inv5_WalMidIdbPutAccountSwitchPreservesAccountAAndNoAdoption", async () => {
  const keyA = await makeAesKey(0xaa);
  const keyB = await makeAesKey(0xbb);
  let switched = false;
  const wal = new EncryptedIndexedDbWal();
  const idbStore = installMockIdb(() => {
    if (!switched) {
      switched = true;
      // Simulate user switching wallet to Account B right as Account A's IDB put completes
      wal.setSessionKey(ACC_B, keyB, 31337);
    }
  });

  wal.setSessionKey(ACC_A, keyA, 31337);
  const genA = wal.getSessionGeneration();
  let threw = false;
  try {
    await wal.appendPendingAsync(
      {
        fleetId: "7",
        action: "move",
        fromX: "0",
        fromY: "0",
        fromZ: "0",
        toX: "5",
        toY: "0",
        toZ: "0",
        salt: "12345",
        targetCoordHash: "0xabc",
      },
      { account: ACC_A, sessionGeneration: genA }
    );
  } catch (err: any) {
    threw = true;
    assert.match(String(err.message), /帳號已切換/);
  }
  assert.equal(threw, true, "appendPendingAsync must reject for stale caller when account switched mid-put");
  // Account B's in-memory entries must be EMPTY (zero cross-account adoption)
  assert.equal(wal.getAll().length, 0, "Account B must NOT adopt Account A's entry");
  // Account A's encrypted record MUST still be intact in IDB (NOT deleted!)
  assert.equal(idbStore.size, 1, "Account A's encrypted IDB record must NOT be deleted on account switch");

  // Switching back to Account A and reloading from IDB restores Account A's record cleanly!
  wal.setSessionKey(ACC_A, keyA, 31337);
  const restored = await wal.reloadFromIdb();
  assert.equal(restored.length, 1, "Account A must restore its encrypted record after switching back");
  assert.equal(restored[0].toX, "5");
  assert.equal(restored[0].salt, "12345");
});

// 2. Invariant #5: Mid-EIP-712 signing account switch aborts deriveAndRecordWal & stale sessionGeneration rejected
await runTest("test_U21a_Inv5_WalMidEip712SwitchAbortsAndStaleSessionGenRejected", async () => {
  installMockIdb();
  const keyA = await makeAesKey(0xaa);
  const keyB = await makeAesKey(0xbb);
  const wal = new EncryptedIndexedDbWal();
  wal.setSessionKey(ACC_A, keyA, 31337);
  const staleGen = wal.getSessionGeneration();

  // Switch to Account B -> staleGen must be rejected
  wal.setSessionKey(ACC_B, keyB, 31337);
  await assert.rejects(
    () =>
      wal.appendPendingAsync(
        {
          fleetId: "1",
          action: "move",
          fromX: "0",
          fromY: "0",
          fromZ: "0",
          toX: "1",
          toY: "0",
          toZ: "0",
          salt: "99",
          targetCoordHash: "0x01",
        },
        { account: ACC_B, sessionGeneration: staleGen }
      ),
    /工作階段已變更/
  );

  // Mid-EIP-712 signing account switch
  let currentLiveAccount = ACC_A;
  const session = new UnifiedEip712SaltSession();
  const fakeSigner = {
    async signTypedData() {
      // Simulate accountsChanged firing while user is in wallet signing modal
      currentLiveAccount = ACC_B;
      wal.setSessionKey(ACC_B, keyB, 31337);
      return ("0x" + "11".repeat(65)) as `0x${string}`;
    },
  };
  await assert.rejects(
    () =>
      session.deriveAndRecordWal({
        signer: fakeSigner,
        chainId: 31337,
        verifyingContract: FSM_ADDR,
        account: ACC_A,
        wal,
        getCurrentAccount: () => currentLiveAccount,
        fleetId: 1n,
        nonce: 1n,
        action: "move",
        from: { x: 0, y: 0, z: 0 },
        to: { x: 2, y: 0, z: 0 },
        computeCoordHash: () => "0x" + "22".repeat(32),
      }),
    /帳號已切換/
  );
  assert.equal(wal.getActiveAccount(), ACC_B.toLowerCase(), "WAL active account must remain Account B");
  assert.equal(wal.getAll().length, 0, "Account B must have 0 entries after aborted Account A signing");
});

// 3. Invariant #5: CLI daemon validates account + chainId and throws (never falls back) on missing fleetId
await runTest("test_U21a_Inv5_CliDaemonValidatesAccountChainIdAndStrictFleetId", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "aether-u21a-cli-"));
  const snapFile = path.join(tmpDir, "snap.json");
  const pass = "testpass123";
  const encryptedB64 = await exportEncryptedCoordSnapshotB64(
    {
      [`aether:fleet:${ACC_A.toLowerCase()}:31337:${FSM_ADDR}:1`]: {
        x: "10",
        y: "20",
        z: "30",
        salt: "777",
        account: ACC_A.toLowerCase(),
        chainId: 31337,
      },
    },
    pass,
    ACC_A
  );
  const payload = buildCliDaemonExport({
    chainId: 31337,
    rpcUrls: ["http://127.0.0.1:8545"],
    account: ACC_A,
    playerAddress: ACC_A,
    watchedFleetIds: [1n],
    encryptedCoordSnapshotB64: encryptedB64,
  });
  fs.writeFileSync(snapFile, JSON.stringify(payload, null, 2));

  // Valid match succeeds
  const ok = await loadFleetCoordStateFromFile(snapFile, 1n, ACC_A, pass, 31337);
  assert.equal(ok.x, "10");
  assert.equal(ok.salt, "777");

  // Mismatched account rejected
  await assert.rejects(
    () => loadFleetCoordStateFromFile(snapFile, 1n, ACC_B, pass, 31337),
    /account mismatch/i
  );

  // Mismatched chainId rejected
  await assert.rejects(
    () => loadFleetCoordStateFromFile(snapFile, 1n, ACC_A, pass, 84532),
    /chainId mismatch/i
  );

  // Missing fleetId #99 MUST THROW (never fall back to fleet #1!)
  await assert.rejects(
    () => loadFleetCoordStateFromFile(snapFile, 99n, ACC_A, pass, 31337),
    /fleetId #99 not found/i
  );

  fs.rmSync(tmpDir, { recursive: true, force: true });
});

// 4. Invariant #5: 84532 Release Gate validates on-chain eth_getCode + view probes & stamps DEV-ONLY across build/serve/package
await runTest("test_U21a_Inv5_ReleaseGate84532OnChainIdentityAndDevOnlyHeader", async () => {
  const deploymentsPath = path.resolve("web/deployments.json");

  // 4a. Default 84532 gate MUST BLOCK when 84532 is incomplete (< 22/22)
  await assert.rejects(
    () => verifyReleaseGate({ deploymentsPath, env: {}, stage: "test-84532-incomplete" }),
    /22\/22|Release gate blocked/i
  );

  // 4b. Synthetic 22/22 84532 manifest pointing to EOA (eth_getCode = "0x") MUST BLOCK
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "aether-u21a-gate-"));
  const fakeManifestPath = path.join(tmpDir, "deployments.json");
  const realManifest = JSON.parse(fs.readFileSync(deploymentsPath, "utf8"));
  const real84532 = realManifest.networks["84532"];
  const fake84532 = {
    defaultChainId: 84532,
    networks: {
      "84532": {
        chainId: 84532,
        name: "Base Sepolia",
        rpc: "https://sepolia.base.org",
        fromBlock: real84532.fromBlock,
        coreAddressAnchors: { ...real84532.coreAddressAnchors },
        contracts: { ...realManifest.networks["31337"].contracts, ...real84532.coreAddressAnchors },
      },
    },
  };
  fs.writeFileSync(fakeManifestPath, JSON.stringify(fake84532, null, 2));

  const mockEoaFetch = async (_url: string, init: any) => {
    const body = JSON.parse(init.body);
    if (body.method === "eth_chainId") {
      return new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result: "0x14a34" })); // 84532
    }
    if (body.method === "eth_getCode") {
      return new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result: "0x" })); // EOA!
    }
    return new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result: "0x" }));
  };
  await assert.rejects(
    () =>
      verifyReleaseGate({
        deploymentsPath: fakeManifestPath,
        env: {},
        fetchImpl: mockEoaFetch as any,
        stage: "test-84532-eoa",
      }),
    /empty bytecode/i
  );

  // 4c. Live Anvil 31337 with ALLOW_LOCAL_DEFAULT_CHAIN=1 passes on-chain identity probes AND stamps DEV-ONLY
  const localGate = await verifyReleaseGate({
    deploymentsPath,
    env: { ALLOW_LOCAL_DEFAULT_CHAIN: "1", ANVIL_RPC_URL: "http://127.0.0.1:8545" },
    stage: "test-local-anvil",
  });
  assert.equal(localGate.releaseMode, "DEV-ONLY");
  assert.equal(localGate.onChainVerified, true);
  assert.equal(localGate.onChainProof?.mainPlanetId, 1);

  // 4d. serve-web.mjs enforces gate AND stamps X-Aether-Release-Mode: DEV-ONLY header
  const { server, url, gate } = await startGatedWebServer({
    port: 0,
    deploymentsPath,
    env: { ALLOW_LOCAL_DEFAULT_CHAIN: "1", ANVIL_RPC_URL: "http://127.0.0.1:8545" },
  });
  try {
    assert.equal(gate.releaseMode, "DEV-ONLY");
    const res = await fetch(`${url}/index.html`);
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("x-aether-release-mode"), "DEV-ONLY");
  } finally {
    server.closeAllConnections?.();
    server.close();
  }
  fs.rmSync(tmpDir, { recursive: true, force: true });
});

// 5. Invariant #2 (U-24 rewritten from static string checks to REAL vm runtime execution):
//    tx_lock RPC fail-closed, monotonic lockVersion, double-confirm + inFlight guard, disconnected boot isolation
await runTest("test_U21a_Inv2_TxLockFailClosedMonotonicDoubleConfirmAndDisconnectedBoot", async () => {
  const appSrc = fs.readFileSync(path.resolve("web/app.js"), "utf8");
  assert.ok(!appSrc.includes("已安全解除鎖定"), "Must never claim '已安全解除鎖定'");
  const start = appSrc.indexOf('const TX_LOCK_PREFIX = "aether:u11:tx_lock:";');
  const end = appSrc.indexOf("function parseStrictSignedInt(");
  assert.ok(start >= 0 && end > start, "Could not locate tx_lock slice in app.js");
  const slice = appSrc.slice(start, end);

  const store = new Map<string, string>();
  const ls = {
    get length() { return store.size; },
    key(i: number) { return Array.from(store.keys())[i] ?? null; },
    getItem(k: string) { return store.has(k) ? store.get(k)! : null; },
    setItem(k: string, v: string) { store.set(k, String(v)); },
    removeItem(k: string) { store.delete(k); },
  };
  let confirms: boolean[] = [];
  const logs: string[] = [];
  const ctxObj: any = {
    window: {
      localStorage: ls,
      addEventListener: () => {},
      setInterval: () => 1,
      clearInterval: () => {},
      confirm: () => (confirms.length > 0 ? confirms.shift()! : true),
      ethereum: {
        request: async () => { throw new Error("RPC_DOWN"); },
      },
    },
    navigator: {},
    console, Date, Math, Number, String, Boolean, BigInt, Array, Object, Map, Set, Error, Promise, JSON, parseInt, setTimeout, clearTimeout,
    activeAccount: ACC_A,
    activeChainId: 31337,
    activeDeployment: { chainId: 31337 },
    deploymentsConfigValid: true,
    deploymentsConfigErrors: [],
    validateDeploymentConfig: () => ({ ok: true, errors: [] }),
    ensureWalletChainMatchesDeployment: async () => {},
    requireActiveChainId: () => 31337,
    el: () => null,
    playerLog: (_id: string, m: any) => logs.push(Array.isArray(m) ? m.join(" ") : String(m)),
    debugLog: () => {},
    refreshAllHuds: async () => {},
    rpc: async () => { throw new Error("RPC_DOWN"); },
    t: (k: string) => k,
  };
  vm.createContext(ctxObj);
  vm.runInContext(
    slice +
      `\nthis.__api = { writeTxLock, readTxLock, tryResolvePendingTxLock, reconcilePendingTxLocksOnLoad, forceUnlockAllPendingTxLocks, addInFlightAction, deleteInFlightAction, setAccount: (a) => { activeAccount = a; } };`,
    ctxObj
  );
  const api = ctxObj.__api;

  // 5a. Monotonic lockVersion: older version cannot overwrite newer
  const txHash = "0x" + "aa".repeat(32);
  assert.equal(api.writeTxLock({ actionKey: "dock", ownerToken: "o1", txHash, nonce: 1, account: ACC_A, chainId: 31337, lockVersion: 3, status: "pending" }), true);
  assert.equal(api.writeTxLock({ actionKey: "dock", ownerToken: "o2", txHash: "0x" + "bb".repeat(32), nonce: 2, account: ACC_A, chainId: 31337, lockVersion: 2, status: "pending" }), false);
  assert.equal(api.readTxLock("dock", ACC_A, 31337).txHash, txHash);

  // 5b. RPC unreachable -> fail-closed (outcome: rpc_unavailable, lock preserved)
  const rpcRes = await api.tryResolvePendingTxLock(api.readTxLock("dock", ACC_A, 31337));
  assert.equal(rpcRes.resolved, false);
  assert.equal(rpcRes.outcome, "rpc_unavailable");
  assert.ok(api.readTxLock("dock", ACC_A, 31337), "Lock must persist on RPC outage");

  // 5c. Disconnected boot (activeAccount=null) MUST NOT touch ACC_A's lock
  api.setAccount(null);
  await api.reconcilePendingTxLocksOnLoad();
  assert.ok(api.readTxLock("dock", ACC_A, 31337), "Disconnected boot must not clear ACC_A lock");

  // 5d. forceUnlock blocks when inFlight is active, and requires double confirm when idle
  api.setAccount(ACC_A);
  api.addInFlightAction("dock", ACC_A, 31337);
  confirms = [true, true];
  assert.equal(api.forceUnlockAllPendingTxLocks(), false, "Must block forceUnlock while inFlight");
  api.deleteInFlightAction("dock", ACC_A, 31337);
  confirms = [true, false];
  assert.equal(api.forceUnlockAllPendingTxLocks(), false, "Must abort if 2nd confirm declined");
  assert.ok(api.readTxLock("dock", ACC_A, 31337));
  confirms = [true, true];
  assert.equal(api.forceUnlockAllPendingTxLocks(), true, "Double confirm clears idle lock");
  assert.equal(api.readTxLock("dock", ACC_A, 31337), null);
});

console.log(`\n[U-21a] All ${results.length}/${results.length} tests PASSED.`);
process.exit(0);
