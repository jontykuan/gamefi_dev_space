import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const ROOT = path.resolve(process.cwd(), "..");
const APP_JS_PATH = path.join(ROOT, "client/web/app.js");
const INDEX_HTML_PATH = path.join(ROOT, "client/web/index.html");

function extractTxLockSlice(src: string): string {
  const start = src.indexOf('const TX_LOCK_PREFIX = "aether:u11:tx_lock:";');
  const end = src.indexOf("function parseStrictSignedInt(");
  assert.ok(start >= 0 && end > start, "Could not locate tx_lock / executeTx slice in app.js");
  return src.slice(start, end);
}

interface MockStorage {
  map: Map<string, string>;
  throwOnGet: boolean;
  throwOnSet: boolean;
  clobberAfterSetOwner?: string | null;
  getItem(k: string): string | null;
  setItem(k: string, v: string): void;
  removeItem(k: string): void;
  key(i: number): string | null;
  readonly length: number;
}

function createSharedStorage(): MockStorage {
  const map = new Map<string, string>();
  const storage: MockStorage = {
    map,
    throwOnGet: false,
    throwOnSet: false,
    clobberAfterSetOwner: null,
    getItem(k: string) {
      if (this.throwOnGet) throw new Error("QuotaExceededError / Storage disabled");
      return map.has(k) ? map.get(k)! : null;
    },
    setItem(k: string, v: string) {
      if (this.throwOnSet) throw new Error("QuotaExceededError / Storage disabled");
      map.set(k, v);
      if (this.clobberAfterSetOwner) {
        const parsed = JSON.parse(v);
        parsed.ownerToken = this.clobberAfterSetOwner;
        parsed.lockVersion = (parsed.lockVersion || 1) + 1;
        map.set(k, JSON.stringify(parsed));
      }
    },
    removeItem(k: string) {
      map.delete(k);
    },
    key(i: number) {
      return Array.from(map.keys())[i] ?? null;
    },
    get length() {
      return map.size;
    },
  };
  return storage;
}

function createTabSandbox(
  slice: string,
  storage: MockStorage,
  opts: {
    account: string;
    chainId: number;
    hasWebLocks?: boolean;
    rpcHandler?: (method: string, params: unknown[]) => Promise<unknown>;
    confirmResults?: boolean[];
  }
) {
  const logs: string[] = [];
  const confirmQueue = [...(opts.confirmResults ?? [true, true])];
  const btnEls: Record<string, { style: { display: string }; disabled: boolean }> = {
    btnForceUnlockTx: { style: { display: "none" }, disabled: false },
    btnManualReconcileUnlock: { style: { display: "none" }, disabled: false },
    connLog: { style: { display: "block" }, disabled: false },
  };
  const windowObj: Record<string, unknown> = {
    localStorage: storage,
    addEventListener: () => {},
    setInterval: () => 1,
    clearInterval: () => {},
    confirm: () => (confirmQueue.length > 0 ? confirmQueue.shift()! : true),
    ethereum: opts.rpcHandler
      ? {
          request: ({ method, params }: { method: string; params: unknown[] }) =>
            opts.rpcHandler!(method, params),
        }
      : undefined,
  };
  const context: Record<string, unknown> = {
    window: windowObj,
    navigator: opts.hasWebLocks ? { locks: { request: async (_n: string, _o: unknown, cb: (l: object) => unknown) => cb({}) } } : {},
    console,
    Date,
    Math,
    Number,
    String,
    Boolean,
    BigInt,
    Array,
    Object,
    Map,
    Set,
    Error,
    Promise,
    JSON,
    parseInt,
    setTimeout,
    clearTimeout,
    activeAccount: opts.account,
    activeChainId: opts.chainId,
    activeDeployment: { chainId: opts.chainId },
    deploymentsConfigValid: true,
    deploymentsConfigErrors: [],
    validateDeploymentConfig: () => ({ ok: true, errors: [] }),
    ensureWalletChainMatchesDeployment: async () => {},
    requireActiveChainId: () => opts.chainId,
    el: (id: string) => btnEls[id] ?? null,
    playerLog: (_id: string, msg: unknown) => logs.push(Array.isArray(msg) ? msg.join(" | ") : String(msg)),
    debugLog: () => {},
    refreshAllHuds: async () => {},
    rpc: (method: string, params: unknown[]) =>
      opts.rpcHandler ? opts.rpcHandler(method, params) : Promise.reject(new Error("no rpc")),
    t: (k: string) => k,
  };

  const wrapped =
    slice +
    `\nthis.__exports = {
      TX_LOCK_PREFIX,
      TX_LOCK_DROPPED_MS,
      txLockStorageKey,
      readTxLock,
      writeTxLock,
      clearTxLock,
      executeTx,
      sendTx,
      memoryTxLocks,
      manualReconcileUnlockPendingTxLocks,
      forceUnlockAllPendingTxLocks,
      updateForceUnlockButtonVisibility,
      inFlightActions,
    };`;
  vm.createContext(context);
  vm.runInContext(wrapped, context);
  return { exports: context.__exports as Record<string, any>, logs, btnEls };
}

async function main() {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const htmlSrc = fs.readFileSync(INDEX_HTML_PATH, "utf-8");

  // 0. HTML check: btnManualReconcileUnlock exists next to btnForceUnlockTx
  assert.ok(htmlSrc.includes('id="btnManualReconcileUnlock"'), "index.html must include btnManualReconcileUnlock");
  assert.ok(htmlSrc.includes("手動對帳解鎖"), "index.html must label button 手動對帳解鎖");
  assert.ok(appSrc.includes('if (el("btnManualReconcileUnlock"))'), "app.js must bind btnManualReconcileUnlock");
  console.log("[U-23a] 0. HTML button & binding check PASS");

  const slice = extractTxLockSlice(appSrc);
  const acc = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

  // 1. lockVersion write guard: stale tab cannot clobber newer lockVersion
  {
    const storage = createSharedStorage();
    const tabA = createTabSandbox(slice, storage, { account: acc, chainId: 31337 });
    const tabB = createTabSandbox(slice, storage, { account: acc, chainId: 31337 });

    const r1 = { actionKey: "harvest", ownerToken: "tok-A", txHash: "0x" + "11".repeat(32), account: acc, chainId: 31337, timestamp: Date.now(), lockVersion: 1, status: "pending" };
    assert.equal(tabA.exports.writeTxLock(r1), true);
    const r2 = { actionKey: "harvest", ownerToken: "tok-A", txHash: "0x" + "22".repeat(32), account: acc, chainId: 31337, timestamp: Date.now() + 10, lockVersion: 3, status: "pending" };
    assert.equal(tabA.exports.writeTxLock(r2), true);

    // Stale tabB tries to overwrite with lockVersion 2 (older than existing 3)
    const staleWrite = tabB.exports.writeTxLock({
      actionKey: "harvest",
      ownerToken: "tok-B",
      txHash: "0x" + "99".repeat(32),
      account: acc,
      chainId: 31337,
      timestamp: Date.now() + 1000,
      lockVersion: 2,
      status: "pending",
    });
    assert.equal(staleWrite, false, "Stale lockVersion must be rejected");

    // Stale tabB tries with expectedLockVersion 1 (behind existing 3)
    const staleExpected = tabB.exports.writeTxLock({
      actionKey: "harvest",
      ownerToken: "tok-A",
      txHash: "0x" + "88".repeat(32),
      account: acc,
      chainId: 31337,
      timestamp: Date.now() + 2000,
      expectedLockVersion: 1,
      status: "pending",
    });
    assert.equal(staleExpected, false, "Stale expectedLockVersion must be rejected");

    const cur = tabA.exports.readTxLock("harvest");
    assert.equal(cur.txHash, "0x" + "22".repeat(32), "Newer lock must remain intact");
    assert.equal(cur.lockVersion, 3, "lockVersion must stay at 3");
    console.log("[U-23a] 1. lockVersion write guard PASS");
  }

  // 2. localStorage error -> fail-closed & navigator.locks unavailable fallback
  {
    const storage = createSharedStorage();
    const tab = createTabSandbox(slice, storage, { account: acc, chainId: 31337, hasWebLocks: false });
    let fnCalled = 0;

    // 2a. localStorage.getItem throws -> fail-closed
    storage.throwOnGet = true;
    await assert.rejects(
      () => tab.exports.executeTx("move", null, async () => { fnCalled++; }),
      /localStorage 異常/
    );
    assert.equal(fnCalled, 0, "fn must NOT execute when localStorage.getItem throws");
    storage.throwOnGet = false;

    // 2b. localStorage.setItem throws -> fail-closed
    storage.throwOnSet = true;
    await assert.rejects(
      () => tab.exports.executeTx("move", null, async () => { fnCalled++; }),
      /localStorage 異常/
    );
    assert.equal(fnCalled, 0, "fn must NOT execute when localStorage.setItem throws");
    storage.throwOnSet = false;

    // 2c. navigator.locks unavailable + concurrent ownerToken clobber -> post-write re-verification blocks tx
    storage.clobberAfterSetOwner = "rival-tab-token";
    const res = await tab.exports.executeTx("move", null, async () => { fnCalled++; });
    assert.equal(res, null, "Post-write ownerToken mismatch must block execution");
    assert.equal(fnCalled, 0, "fn must NOT execute when rival tab won localStorage race");
    storage.clobberAfterSetOwner = null;
    storage.map.clear();

    // 2d. navigator.locks unavailable + synchronous inFlightActions blocks double click
    let resolveSlow!: () => void;
    const slowP = new Promise<void>((r) => { resolveSlow = r; });
    const p1 = tab.exports.executeTx("dock", null, async () => {
      fnCalled++;
      await slowP;
      return "ok";
    });
    const p2 = await tab.exports.executeTx("dock", null, async () => {
      fnCalled++;
      return "dup";
    });
    assert.equal(p2, null, "Second concurrent executeTx must be blocked by inFlightActions");
    resolveSlow();
    assert.equal(await p1, "ok");
    assert.equal(fnCalled, 1, "fn must run exactly once");
    console.log("[U-23a] 2. localStorage fail-closed + navigator.locks fallback PASS");
  }

  // 3. Manual reconcile unlock: RPC error (fail-closed), replaced, dropped, still-pending
  {
    const txHash = "0x" + "aa".repeat(32);

    // 3a. RPC unreachable -> fail-closed
    {
      const storage = createSharedStorage();
      const tab = createTabSandbox(slice, storage, {
        account: acc,
        chainId: 31337,
        rpcHandler: async () => { throw new Error("RPC down"); },
      });
      tab.exports.writeTxLock({ actionKey: "explore", ownerToken: "t1", txHash, nonce: 5, account: acc, chainId: 31337, timestamp: Date.now() - 20 * 60_000, status: "pending" });
      const res = await tab.exports.manualReconcileUnlockPendingTxLocks();
      assert.equal(res.unlocked, 0);
      assert.equal(res.rpcFailed, 1);
      assert.ok(tab.exports.readTxLock("explore"), "Lock MUST remain when RPC is unreachable (fail-closed)");
    }

    // 3b. Replaced (receipt === null && chainNonce > txNonce) -> double confirm unlocks
    {
      const storage = createSharedStorage();
      const tab = createTabSandbox(slice, storage, {
        account: acc,
        chainId: 31337,
        confirmResults: [true, true],
        rpcHandler: async (method) => {
          if (method === "eth_getTransactionReceipt") return null;
          if (method === "eth_getTransactionByHash") return null;
          if (method === "eth_getTransactionCount") return "0x7"; // 7 > 5
          return null;
        },
      });
      tab.exports.writeTxLock({ actionKey: "explore", ownerToken: "t2", txHash, nonce: 5, account: acc, chainId: 31337, timestamp: Date.now() - 30_000, status: "pending" });
      const res = await tab.exports.manualReconcileUnlockPendingTxLocks();
      assert.equal(res.unlocked, 1, "Replaced tx should unlock after double confirmation");
      assert.equal(tab.exports.readTxLock("explore"), null);
    }

    // 3c. Replaced but user cancels 2nd confirm -> stays locked
    {
      const storage = createSharedStorage();
      const tab = createTabSandbox(slice, storage, {
        account: acc,
        chainId: 31337,
        confirmResults: [true, false],
        rpcHandler: async (method) => {
          if (method === "eth_getTransactionReceipt") return null;
          if (method === "eth_getTransactionByHash") return null;
          if (method === "eth_getTransactionCount") return "0x7";
          return null;
        },
      });
      tab.exports.writeTxLock({ actionKey: "explore", ownerToken: "t3", txHash, nonce: 5, account: acc, chainId: 31337, timestamp: Date.now() - 30_000, status: "pending" });
      const res = await tab.exports.manualReconcileUnlockPendingTxLocks();
      assert.equal(res.unlocked, 0);
      assert.ok(tab.exports.readTxLock("explore"), "Must stay locked when user declines 2nd confirm");
    }

    // 3d. Dropped (receipt === null && txObj === null && age > 10 min) -> double confirm unlocks
    {
      const storage = createSharedStorage();
      const tab = createTabSandbox(slice, storage, {
        account: acc,
        chainId: 31337,
        confirmResults: [true, true],
        rpcHandler: async (method) => {
          if (method === "eth_getTransactionReceipt") return null;
          if (method === "eth_getTransactionByHash") return null;
          if (method === "eth_getTransactionCount") return "0x5"; // same nonce
          return null;
        },
      });
      tab.exports.writeTxLock({ actionKey: "explore", ownerToken: "t4", txHash, nonce: 5, account: acc, chainId: 31337, timestamp: Date.now() - 11 * 60_000, status: "pending" });
      const res = await tab.exports.manualReconcileUnlockPendingTxLocks();
      assert.equal(res.unlocked, 1, "Dropped tx (>10m, no tx on RPC) should unlock after double confirmation");
      assert.equal(tab.exports.readTxLock("explore"), null);
    }

    // 3e. Still pending (< 10 min, chainNonce == txNonce) -> stays locked
    {
      const storage = createSharedStorage();
      const tab = createTabSandbox(slice, storage, {
        account: acc,
        chainId: 31337,
        confirmResults: [true, true],
        rpcHandler: async (method) => {
          if (method === "eth_getTransactionReceipt") return null;
          if (method === "eth_getTransactionByHash") return null;
          if (method === "eth_getTransactionCount") return "0x5";
          return null;
        },
      });
      tab.exports.writeTxLock({ actionKey: "explore", ownerToken: "t5", txHash, nonce: 5, account: acc, chainId: 31337, timestamp: Date.now() - 60_000, status: "pending" });
      const res = await tab.exports.manualReconcileUnlockPendingTxLocks();
      assert.equal(res.unlocked, 0);
      assert.equal(res.stillPending, 1);
      assert.ok(tab.exports.readTxLock("explore"), "Fresh pending tx (<10m, same nonce) must stay locked");
    }

    console.log("[U-23a] 3. Manual reconcile unlock (RPC fail-closed / replaced / dropped / pending) PASS");
  }

  // 4. Real sendTx inside executeTx persists actual eth_sendTransaction hash (no stubbed sendTx)
  {
    const storage = createSharedStorage();
    const realHash = "0x" + "cd".repeat(32);
    const tab = createTabSandbox(slice, storage, {
      account: acc,
      chainId: 31337,
      rpcHandler: async (method) => {
        if (method === "eth_requestAccounts") return [acc];
        if (method === "eth_getTransactionCount") return "0x3";
        if (method === "eth_sendTransaction") return realHash;
        return null;
      },
    });
    let observedHash = "";
    let observedLockedHash = "";
    await tab.exports.executeTx("realSend", null, async (ctx: any) => {
      observedHash = await ctx.sendTx("0x" + "12".repeat(20), "0xdeadbeef", "0x5208");
      observedLockedHash = tab.exports.readTxLock("realSend")?.txHash || "";
    });
    assert.equal(observedHash, realHash, "Real sendTx must return hash from eth_sendTransaction");
    assert.equal(observedLockedHash, realHash, "Real sendTx must persist txHash in tx_lock while in-flight");
    assert.equal(tab.exports.readTxLock("realSend"), null, "Completed executeTx must clear tx_lock");
    console.log("[U-23a] 4. Real sendTx inside executeTx (no stub) PASS");
  }

  console.log("ALL U-23a TESTS PASSED");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
