import { webcrypto } from "node:crypto";
if (!globalThis.crypto) {
  (globalThis as any).crypto = webcrypto;
}

import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import vm from "node:vm";

import {
  exportEncryptedSaltVault,
  importEncryptedSaltVault,
  restoreAetherSecretsToStorage,
} from "../src/salt-vault.ts";
import { exportEncryptedCoordSnapshotB64 } from "../src/u01/eip712-vault.ts";
import { validateDeploymentConfig } from "../src/u08/deployments-config.ts";
import {
  PINNED_84532_CORE_ANCHORS,
  PINNED_84532_FROM_BLOCK,
  verifyReleaseGate,
} from "./release-gate.mjs";

const ROOT = path.resolve(process.cwd(), "..");
const APP_JS_PATH = path.join(ROOT, "client/web/app.js");
const DEPLOYMENTS_PATH = path.join(ROOT, "client/web/deployments.json");

const ACC_A = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const ACC_B = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";
const FSM_ADDR = "0x78a70e1ca4Bf68284bc616ebCf34a6A06fA8274e";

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
  getItem(k: string): string | null;
  setItem(k: string, v: string): void;
  removeItem(k: string): void;
  key(i: number): string | null;
  readonly length: number;
}

function createSharedStorage(): MockStorage {
  const map = new Map<string, string>();
  return {
    map,
    throwOnGet: false,
    throwOnSet: false,
    getItem(k: string) {
      if (this.throwOnGet) throw new Error("QuotaExceededError / Storage disabled");
      return map.has(k) ? map.get(k)! : null;
    },
    setItem(k: string, v: string) {
      if (this.throwOnSet) throw new Error("QuotaExceededError / Storage disabled");
      map.set(k, v);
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
}

function createAppSandbox(
  slice: string,
  storage: MockStorage,
  opts: {
    account: string;
    chainId: number;
    rpcHandler?: (method: string, params: unknown[]) => Promise<unknown>;
    ethHandler?: (method: string, params: unknown[]) => Promise<unknown>;
  }
) {
  const logs: string[] = [];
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
    confirm: () => true,
    ethereum: {
      request: async ({ method, params }: { method: string; params: unknown[] }) => {
        if (method === "eth_accounts" || method === "eth_requestAccounts") {
          return [opts.account];
        }
        if (method === "eth_chainId") {
          return "0x" + opts.chainId.toString(16);
        }
        if (opts.ethHandler) return opts.ethHandler(method, params);
        if (opts.rpcHandler) return opts.rpcHandler(method, params);
        return Promise.reject(new Error("no ethereum handler"));
      },
    },
  };

  const context: Record<string, unknown> = {
    window: windowObj,
    navigator: {},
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
    playerLog: (_id: string, msg: unknown) =>
      logs.push(Array.isArray(msg) ? msg.join(" | ") : String(msg)),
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
      TX_LOCK_STALE_MS,
      txLockStorageKey,
      readTxLock,
      writeTxLock,
      clearTxLock,
      executeTx,
      sendTx,
      memoryTxLocks,
      inFlightActions,
      hasInFlightAction,
      setActiveAccount: (acc) => { activeAccount = acc; },
      getActiveAccount: () => activeAccount,
    };`;
  vm.createContext(context);
  vm.runInContext(wrapped, context);
  return { exports: context.__exports as Record<string, any>, logs, btnEls };
}

async function runTest(name: string, fn: () => Promise<void>) {
  await fn();
  console.log(`[PASS] ${name}`);
}

async function main() {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const slice = extractTxLockSlice(appSrc);

  // 1. tx_lock P0 #1: Broadcast unknown stays locked (never auto-expires); explicit user reject unlocks
  await runTest("test_U24_P0_1_BroadcastUnknownStaysLockedAndUserRejectUnlocks", async () => {
    const storage = createSharedStorage();
    let mode: "timeout" | "reject" = "timeout";
    const tab = createAppSandbox(slice, storage, {
      account: ACC_A,
      chainId: 31337,
      ethHandler: async (method) => {
        if (method === "eth_sendTransaction") {
          if (mode === "timeout") {
            throw new Error("Failed to fetch: gateway timeout");
          }
          const rej: any = new Error("User rejected the request.");
          rej.code = 4001;
          throw rej;
        }
        if (method === "eth_getTransactionReceipt") return null;
        return null;
      },
    });

    const btn = { disabled: false };
    await assert.rejects(
      () =>
        tab.exports.executeTx("move", btn, async (ctx: any) =>
          ctx.sendTx("0x1111111111111111111111111111111111111111", "0xdeadbeef", "0x0")
        ),
      /Failed to fetch/i
    );

    const rec = tab.exports.readTxLock("move");
    assert.ok(rec, "Lock record must persist on broadcast-unknown error");
    assert.equal(rec.broadcastUnknown, true, "Lock must be flagged broadcastUnknown: true");
    assert.equal(rec.status, "pending", "Status must remain pending while broadcastUnknown is true");
    assert.equal(btn.disabled, true, "Button must remain disabled after broadcast-unknown error");

    // Age the timestamp past TX_LOCK_STALE_MS: broadcast_unknown must NEVER auto-expire
    const key = tab.exports.txLockStorageKey("move");
    const aged = { ...rec, timestamp: Date.now() - 20 * 60_000 };
    storage.map.set(key, JSON.stringify(aged));
    tab.exports.memoryTxLocks.set(key, aged);

    let duplicateRan = 0;
    const dupRes = await tab.exports.executeTx("move", btn, async () => {
      duplicateRan++;
      return "should-not-run";
    });
    assert.equal(dupRes, null, "Duplicate executeTx must be blocked while broadcastUnknown lock is held");
    assert.equal(duplicateRan, 0, "Callback must NOT execute while broadcastUnknown lock is held");

    // In contrast, explicit user rejection (code 4001) on another action unlocks cleanly
    mode = "reject";
    const btnDock = { disabled: false };
    await assert.rejects(
      () =>
        tab.exports.executeTx("dock", btnDock, async (ctx: any) =>
          ctx.sendTx("0x1111111111111111111111111111111111111111", "0x1234", "0x0")
        ),
      /User rejected/i
    );
    assert.equal(tab.exports.readTxLock("dock"), null, "Explicit 4001 user rejection must clear lock");
    assert.equal(btnDock.disabled, false, "Button must re-enable after explicit 4001 user rejection");
  });

  // 2. tx_lock P0 #2: Strictly local ctx, zero global activeTxContextsByAction, concurrent actions isolated
  await runTest("test_U24_P0_2_LocalCtxOnlyAndConcurrentActionsIsolated", async () => {
    assert.equal(
      appSrc.includes("activeTxContextsByAction"),
      false,
      "Global activeTxContextsByAction must be completely removed from app.js"
    );

    const storage = createSharedStorage();
    let txCounter = 0;
    const hashes = ["0x" + "aa".repeat(32), "0x" + "bb".repeat(32)];
    let releaseMoveSend!: () => void;
    const moveSendGate = new Promise<void>((r) => {
      releaseMoveSend = r;
    });

    const tab = createAppSandbox(slice, storage, {
      account: ACC_A,
      chainId: 31337,
      ethHandler: async (method) => {
        if (method === "eth_sendTransaction") {
          const idx = txCounter++;
          return hashes[idx];
        }
        return null;
      },
      rpcHandler: async (method) => {
        if (method === "eth_getTransactionReceipt") {
          return { status: "0x1", blockNumber: "0x10" };
        }
        return null;
      },
    });

    const pMove = tab.exports.executeTx("move", null, async (ctx: any) => {
      await moveSendGate;
      return ctx.sendTx("0x1111111111111111111111111111111111111111", "0x01", "0x0");
    });

    const pDock = tab.exports.executeTx("dock", null, async (ctx: any) => {
      const h = await ctx.sendTx("0x2222222222222222222222222222222222222222", "0x02", "0x0");
      releaseMoveSend();
      return h;
    });

    const [hMove, hDock] = await Promise.all([pMove, pDock]);
    assert.equal(hDock, hashes[0], "dock must receive its own tx hash via local ctx");
    assert.equal(hMove, hashes[1], "move must receive its own tx hash via local ctx");
  });

  // 3. tx_lock P0 #3: Account switch preserves Account A's inFlightActions while allowing Account B
  await runTest("test_U24_P0_3_AccountSwitchPreservesInFlightActions", async () => {
    // Verify resetAccountSession in app.js does NOT clear inFlightActions or txContextByHash
    const resetIdx = appSrc.indexOf("function resetAccountSession(");
    const resetEnd = appSrc.indexOf("\n}\n", resetIdx);
    assert.ok(resetIdx > 0 && resetEnd > resetIdx, "Could not locate resetAccountSession in app.js");
    const resetBody = appSrc.slice(resetIdx, resetEnd);
    assert.equal(resetBody.includes("inFlightActions.clear()"), false, "resetAccountSession must NOT clear inFlightActions");
    assert.equal(resetBody.includes("txContextByHash.clear()"), false, "resetAccountSession must NOT clear txContextByHash");

    const storage = createSharedStorage();
    const tab = createAppSandbox(slice, storage, { account: ACC_A, chainId: 31337 });

    let releaseA!: () => void;
    const gateA = new Promise<void>((r) => {
      releaseA = r;
    });
    let ranA = 0;
    let ranB = 0;

    // Account A starts slow harvest
    const pA = tab.exports.executeTx("harvest", null, async () => {
      ranA++;
      await gateA;
      return "done-A";
    });

    // Switch to Account B while Account A is in-flight
    tab.exports.setActiveAccount(ACC_B);
    const resB = await tab.exports.executeTx("harvest", null, async () => {
      ranB++;
      return "done-B";
    });
    assert.equal(resB, "done-B", "Account B must be able to execute harvest independently");
    assert.equal(ranB, 1);

    // Switch back to Account A while Account A's original harvest is STILL in-flight
    tab.exports.setActiveAccount(ACC_A);
    const dupA = await tab.exports.executeTx("harvest", null, async () => {
      ranA++;
      return "dup-A";
    });
    assert.equal(dupA, null, "Duplicate harvest for Account A must be blocked after A->B->A switch");
    assert.equal(ranA, 1, "Account A callback must NOT re-enter while original inFlight is active");

    releaseA();
    assert.equal(await pA, "done-A");
  });

  // 4. tx_lock P0 #4: localStorage failure retains lock in memoryTxLocks, logs error, and stays fail-closed
  await runTest("test_U24_P0_4_LocalStorageFailureRetainsMemoryLockAndLogsError", async () => {
    const storage = createSharedStorage();
    const tab = createAppSandbox(slice, storage, {
      account: ACC_A,
      chainId: 31337,
      ethHandler: async (method) => {
        if (method === "eth_sendTransaction") {
          // Simulate localStorage failing right after broadcast starts / errors
          storage.throwOnSet = true;
          throw new Error("ETIMEDOUT: RPC connection dropped");
        }
        return null;
      },
    });

    const btn = { disabled: false };
    await assert.rejects(
      () =>
        tab.exports.executeTx("explore", btn, async (ctx: any) =>
          ctx.sendTx("0x3333333333333333333333333333333333333333", "0xabcd", "0x0")
        ),
      /ETIMEDOUT/i
    );

    const key = tab.exports.txLockStorageKey("explore");
    const memRec = tab.exports.memoryTxLocks.get(key);
    assert.ok(memRec, "memoryTxLocks must retain lock when localStorage.setItem fails");
    assert.equal(memRec.broadcastUnknown, true, "Retained memory lock must preserve broadcastUnknown: true");
    assert.ok(
      tab.logs.some((l) => /localStorage|記憶體鎖定/.test(l)),
      "Must explicitly log error when localStorage write fails"
    );

    // Even after localStorage recovers, memory lock keeps blocking duplicate click
    storage.throwOnSet = false;
    let dupRan = 0;
    const dupRes = await tab.exports.executeTx("explore", btn, async () => {
      dupRan++;
      return "dup";
    });
    assert.equal(dupRes, null, "Duplicate executeTx must remain blocked by retained memoryTxLocks");
    assert.equal(dupRan, 0);
  });

  // 5. Disconnected secret export blocked + outer & inner account verified on restore
  await runTest("test_U24_DisconnectedExportBlockedAndOuterInnerAccountVerified", async () => {
    const recA = {
      [`aether:fleet:${ACC_A.toLowerCase()}:31337:${FSM_ADDR}:1`]: {
        x: "1",
        y: "2",
        z: "3",
        salt: "42",
        account: ACC_A.toLowerCase(),
        chainId: 31337,
      },
    };

    // 5a. exportEncryptedSaltVault with requireAccount: true rejects when disconnected
    await assert.rejects(
      () => exportEncryptedSaltVault(recA, "pass1234", null, { requireAccount: true }),
      /未連線有效錢包帳號/
    );
    await assert.rejects(
      () => exportEncryptedCoordSnapshotB64(recA, "pass1234", ""),
      /未連線有效錢包帳號/
    );

    // 5b. exportEncryptedSaltVault rejects cross-account inner record
    const mixedRecs = {
      ...recA,
      [`aether:fleet:${ACC_B.toLowerCase()}:31337:${FSM_ADDR}:2`]: {
        x: "4",
        y: "5",
        z: "6",
        salt: "99",
        account: ACC_B.toLowerCase(),
        chainId: 31337,
      },
    };
    await assert.rejects(
      () => exportEncryptedSaltVault(mixedRecs, "pass1234", ACC_A, { requireAccount: true }),
      /跨帳號/
    );

    // 5c. Valid export succeeds when connected
    const vaultJson = await exportEncryptedSaltVault(recA, "pass1234", ACC_A, { requireAccount: true });

    // 5d. Tampered outer account rejected by importEncryptedSaltVault
    const tamperedOuter = JSON.parse(vaultJson);
    tamperedOuter.account = ACC_B.toLowerCase();
    await assert.rejects(
      () => importEncryptedSaltVault(JSON.stringify(tamperedOuter), "pass1234", ACC_A),
      /帳號.*不符/
    );
    // Even if expectedAccount matches tampered outer (ACC_B), inner rec.account is still ACC_A -> MUST REJECT!
    await assert.rejects(
      () => importEncryptedSaltVault(JSON.stringify(tamperedOuter), "pass1234", ACC_B),
      /內層|不符/
    );

    // 5e. restoreAetherSecretsToStorage validates both outer and inner account atomically
    const mockStore = createSharedStorage();
    assert.throws(
      () => restoreAetherSecretsToStorage(mockStore as any, recA, ACC_A, ACC_B),
      /外層帳號/
    );
    assert.equal(mockStore.map.size, 0, "Failed outer-account restore must write 0 keys");

    const tamperedInner = {
      [`aether:fleet:${ACC_A.toLowerCase()}:31337:${FSM_ADDR}:1`]: {
        x: "1",
        y: "2",
        z: "3",
        salt: "42",
        account: ACC_B.toLowerCase(),
        chainId: 31337,
      },
    };
    assert.throws(
      () => restoreAetherSecretsToStorage(mockStore as any, tamperedInner, ACC_A, ACC_A),
      /內層帳號/
    );
    assert.equal(mockStore.map.size, 0, "Failed inner-account restore must write 0 keys");

    // 5f. Real vm execution of app.js restoreInMemoryFleetSecrets: outer & inner check
    const fnStart = appSrc.indexOf("function restoreInMemoryFleetSecrets(");
    const fnEnd = appSrc.indexOf("\n}\n", fnStart) + 2;
    assert.ok(fnStart > 0 && fnEnd > fnStart, "Could not locate restoreInMemoryFleetSecrets in app.js");
    const restoreSlice = appSrc.slice(fnStart, fnEnd);
    const inMem = new Map<string, unknown>();
    const restoreCtx: Record<string, unknown> = {
      activeAccount: ACC_A,
      activeChainId: 31337,
      activeDeployment: { chainId: 31337 },
      inMemoryFleetSecrets: inMem,
      extractChainIdFromFleetSecretKey: () => 31337,
      getContract: () => FSM_ADDR,
      storageKey: (fid: string) => `aether:fleet:${ACC_A.toLowerCase()}:31337:${FSM_ADDR}:${fid}`,
      Map,
      Object,
      String,
      Number,
      Error,
    };
    vm.createContext(restoreCtx);
    vm.runInContext(restoreSlice + "\nthis.__restore = restoreInMemoryFleetSecrets;", restoreCtx);
    const restoreFn = restoreCtx.__restore as (e: any, exp: any, outer: any) => number;

    assert.throws(() => restoreFn(recA, ACC_A, ACC_B), /外層帳號/);
    assert.throws(() => restoreFn(tamperedInner, ACC_A, ACC_A), /內層帳號/);
    assert.equal(inMem.size, 0, "Rejected restore must not mutate inMemoryFleetSecrets");
    assert.equal(restoreFn(recA, ACC_A, ACC_A), 1, "Matching outer+inner account must restore 1 record");
    assert.ok(inMem.size >= 1);

    // 5g. Verify UI export buttons guard disconnected state
    for (const btnId of ["btnExportSalt", "btnCopySalt", "btnExportCliDaemon"]) {
      const idx = appSrc.indexOf(`if (el("${btnId}"))`);
      assert.ok(idx > 0, `Missing handler for ${btnId}`);
      const snippet = appSrc.slice(idx, idx + 600);
      assert.ok(
        snippet.includes("activeAccount") && /禁止.*匯出/.test(snippet),
        `${btnId} must block export when disconnected`
      );
    }
  });

  // 6. deployments.json hardcoded 84532 fromBlock (72481997) & 12 coreAddressAnchors enforced
  await runTest("test_U24_Deployments84532FromBlockAndCoreAnchorsEnforced", async () => {
    const manifest = JSON.parse(fs.readFileSync(DEPLOYMENTS_PATH, "utf8"));
    const net84532 = manifest.networks["84532"];
    assert.equal(net84532.fromBlock, PINNED_84532_FROM_BLOCK, "84532 fromBlock must be pinned to 72481997");
    assert.equal(PINNED_84532_FROM_BLOCK, 72481997);
    assert.ok(net84532.coreAddressAnchors, "84532 must define coreAddressAnchors");
    for (const [k, addr] of Object.entries(PINNED_84532_CORE_ANCHORS)) {
      assert.equal(
        String(net84532.coreAddressAnchors[k]).toLowerCase(),
        String(addr).toLowerCase(),
        `84532 coreAddressAnchors.${k} must match pinned anchor`
      );
      assert.equal(
        String(net84532.contracts[k]).toLowerCase(),
        String(addr).toLowerCase(),
        `84532 contracts.${k} must match pinned anchor`
      );
    }

    // 6a. validateDeploymentConfig rejects missing/zero fromBlock or tampered coreAddressAnchors
    const badFromBlock = structuredClone(net84532);
    badFromBlock.fromBlock = 0;
    const res1 = validateDeploymentConfig(badFromBlock);
    assert.equal(res1.ok, false);
    assert.ok(res1.errors.some((e) => /fromBlock/i.test(e)));

    const badAnchor = structuredClone(net84532);
    badAnchor.coreAddressAnchors.fsm = "0x1111111111111111111111111111111111111111";
    const res2 = validateDeploymentConfig(badAnchor);
    assert.equal(res2.ok, false);
    assert.ok(res2.errors.some((e) => /核心地址錨點|coreAddressAnchors/i.test(e)));

    // 6b. verifyReleaseGate rejects tampered 84532 fromBlock & tampered coreAddressAnchors
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "aether-u24-gate-"));
    try {
      const fake1Path = path.join(tmpDir, "bad-fromblock.json");
      const fake1 = {
        defaultChainId: 84532,
        networks: {
          "84532": {
            chainId: 84532,
            name: "Base Sepolia",
            rpc: "https://sepolia.base.org",
            fromBlock: 12345,
            coreAddressAnchors: { ...PINNED_84532_CORE_ANCHORS },
            contracts: { ...manifest.networks["31337"].contracts, ...PINNED_84532_CORE_ANCHORS },
          },
        },
      };
      fs.writeFileSync(fake1Path, JSON.stringify(fake1, null, 2));
      await assert.rejects(
        () => verifyReleaseGate({ deploymentsPath: fake1Path, env: {}, stage: "test-u24-fromblock" }),
        /fromBlock.*72481997/i
      );

      const fake2Path = path.join(tmpDir, "bad-anchor.json");
      const fake2 = structuredClone(fake1);
      fake2.networks["84532"].fromBlock = 72481997;
      fake2.networks["84532"].contracts.fsm = "0x1111111111111111111111111111111111111111";
      fs.writeFileSync(fake2Path, JSON.stringify(fake2, null, 2));
      await assert.rejects(
        () => verifyReleaseGate({ deploymentsPath: fake2Path, env: {}, stage: "test-u24-anchor" }),
        /fsm.*anchor|pinned anchor/i
      );
    } finally {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  console.log("\n[U-24] All 6/6 tests PASSED.");
  process.exit(0);
}

main().catch((err) => {
  console.error("[U-24] FAILED:", err);
  process.exit(1);
});
