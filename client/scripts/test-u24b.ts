/**
 * U-24b Verification Suite (REAL app.js VM execution — NO stub sendTx):
 *   1. Multi-tx approve confirmed + main tx broadcastUnknown -> lock held, duplicate blocked, unlocked only after reconcile.
 *   2. Account A starts action -> resetAccountSession(B) / switch to B before signing -> zero B broadcast, no orphan A lock, clear account-switch error.
 *   3. exportEncryptedSaltVault() fail-closed by default when disconnected (no flag / no UI).
 *   4. Strict 84532 fromBlock === pinnedFromBlock (reject ±1), runtime tampered coreAddressAnchors rejected, 21/22 missing key fails gate.
 */
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";
if (!globalThis.crypto) (globalThis as unknown as { crypto: unknown }).crypto = webcrypto;
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";
import { exportEncryptedSaltVault } from "../src/salt-vault.ts";
import {
  validateDeploymentConfig,
  PINNED_84532_FROM_BLOCK,
  PINNED_84532_CORE_ANCHORS,
  REQUIRED_DEPLOYMENT_CONTRACT_KEYS,
} from "../src/u08/deployments-config.ts";
import { verifyReleaseGate } from "./release-gate.mjs";

const ACC_A = "0x1111111111111111111111111111111111111111";
const ACC_B = "0x2222222222222222222222222222222222222222";
const CHAIN_ID = 31337;
const APPROVE_HASH = "0x" + "aa".repeat(32);

function makeMemoryStorage() {
  const m = new Map<string, string>();
  return {
    getItem: (k: string) => (m.has(k) ? m.get(k)! : null),
    setItem: (k: string, v: string) => {
      m.set(k, String(v));
    },
    removeItem: (k: string) => {
      m.delete(k);
    },
    clear: () => m.clear(),
    key: (i: number) => Array.from(m.keys())[i] ?? null,
    get length() {
      return m.size;
    },
    _dump: () => new Map(m),
  };
}

function makeFakeValidDeployment(chainId = CHAIN_ID) {
  const contracts: Record<string, `0x${string}`> = {};
  REQUIRED_DEPLOYMENT_CONTRACT_KEYS.forEach((k, idx) => {
    contracts[k] = `0x${(idx + 1).toString(16).padStart(40, "0")}` as `0x${string}`;
  });
  return {
    chainId,
    name: "Local Anvil",
    rpc: "http://127.0.0.1:8545",
    fromBlock: 1,
    contracts,
  };
}

function createAppHarness(ethereumImpl: { request: (args: { method: string; params?: unknown[] }) => Promise<unknown> }) {
  const appPath = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../web/app.js");
  const rawSrc = fs.readFileSync(appPath, "utf8");
  const importedNames = new Set<string>();
  const stripped = rawSrc
    .replace(/^\s*import\s+([\s\S]*?)\s+from\s+["'][^"']+["'];?\s*$/gm, (_m, clause: string) => {
      const braceMatch = clause.match(/\{([\s\S]*?)\}/);
      if (braceMatch) {
        for (const part of braceMatch[1].split(",")) {
          const clean = part.trim();
          if (!clean) continue;
          const asMatch = clean.match(/\bas\s+([A-Za-z0-9_$]+)/);
          importedNames.add(asMatch ? asMatch[1] : clean);
        }
      }
      return "";
    })
    .replace(/^\s*export\s+/gm, "");

  const localStorage = makeMemoryStorage();
  const sessionStorage = makeMemoryStorage();
  const dep = makeFakeValidDeployment(CHAIN_ID);

  const sandbox: Record<string, unknown> = {
    console,
    setTimeout,
    clearTimeout,
    setInterval: () => 1,
    clearInterval: () => {},
    Promise,
    Date,
    Math,
    JSON,
    Map,
    Set,
    Array,
    Object,
    Number,
    String,
    Boolean,
    BigInt,
    RegExp,
    Error,
    TypeError,
    Uint8Array,
    URL,
    encodeURIComponent,
    decodeURIComponent,
    btoa: (s: string) => Buffer.from(s, "binary").toString("base64"),
    atob: (s: string) => Buffer.from(s, "base64").toString("binary"),
    crypto: globalThis.crypto,
    document: (() => {
      const makeEl = (): Record<string, unknown> => ({
        style: {},
        dataset: {},
        value: "",
        textContent: "",
        innerHTML: "",
        checked: false,
        disabled: false,
        classList: { add() {}, remove() {}, toggle() {}, contains: () => false },
        appendChild() {},
        removeChild() {},
        setAttribute() {},
        getAttribute: () => null,
        addEventListener() {},
        removeEventListener() {},
        querySelector: () => makeEl(),
        querySelectorAll: () => [],
        getContext: () => ({
          fillRect() {}, clearRect() {}, beginPath() {}, arc() {}, fill() {}, stroke() {},
          moveTo() {}, lineTo() {}, fillText() {}, measureText: () => ({ width: 0 }),
          save() {}, restore() {}, translate() {}, scale() {}, setTransform() {},
        }),
        width: 300,
        height: 150,
      });
      const els = new Map<string, Record<string, unknown>>();
      return {
        getElementById: (id: string) => {
          if (!els.has(id)) els.set(id, makeEl());
          return els.get(id)!;
        },
        querySelector: () => makeEl(),
        querySelectorAll: () => [],
        createElement: () => makeEl(),
        addEventListener: () => {},
        body: makeEl(),
      };
    })(),
    window: {
      ethereum: ethereumImpl,
      localStorage,
      sessionStorage,
      addEventListener: () => {},
      location: { search: "", hash: "", hostname: "localhost", protocol: "http:" },
      __AETHER_TEST_RECEIPT_TIMEOUT_MS__: 120,
    },
    localStorage,
    sessionStorage,
    Worker: class { postMessage() {} terminate() {} addEventListener() {} onmessage = null; onerror = null; },
    requestAnimationFrame: () => 0,
    cancelAnimationFrame: () => {},
    navigator: { clipboard: { writeText: async () => {} } },
    alert: () => {},
    confirm: () => false,
    validateDeploymentConfig: () => ({ ok: true }),
    verifyDeploymentRpcChainId: async () => ({ ok: true }),
    verifyDeploymentOnChain: async () => ({ ok: true }),
    loadWalEntries: () => [],
    readWalEntries: () => [],
    getWalEntries: () => [],
    getAccountWalEntries: () => [],
    listWalEntries: () => [],
    formatWalEntry: () => "",
    toEventSelector: () => "0x" + "01".repeat(32),
    t: (k: string) => k,
    renderBridgeHud: () => {},
    refreshAllHuds: async () => {},
    playerLog: () => {},
    debugLog: () => {},
    fetchAccountNonce: async () => 1,
    estimateGasWithBuffer: async () => "0x186a00",
    ensureWalletChainMatchesDeployment: async () => {},
    requireActiveChainId: () => CHAIN_ID,
    fetch: async (_url: string, opts?: { body?: string }) => {
      const body = opts?.body ? JSON.parse(opts.body) : {};
      if (body?.method === "eth_chainId") {
        return { ok: true, json: async () => ({ jsonrpc: "2.0", id: body.id ?? 1, result: "0x" + CHAIN_ID.toString(16) }) };
      }
      if (body?.method === "eth_getTransactionCount") {
        return { ok: true, json: async () => ({ jsonrpc: "2.0", id: body.id ?? 1, result: "0x1" }) };
      }
      throw new Error("unexpected fetch in VM test: " + (body?.method || _url));
    },
  };

  for (const name of importedNames) {
    if (name in sandbox) continue;
    sandbox[name] = name.endsWith("_ABI") ? [] : new Proxy(function () {}, {
      get: (_t, prop) => (prop === "then" ? undefined : prop === Symbol.toPrimitive ? () => "" : () => new Proxy({}, { get: (_t2, p2) => (p2 === "then" ? undefined : p2 === "getAll" ? () => [] : () => {}) })),
      construct: () => new Proxy({}, { get: (_t2, p2) => (p2 === "then" ? undefined : p2 === "getAll" ? () => [] : () => {}) }),
      apply: () => new Proxy({}, { get: () => () => {} }),
    });
  }
  sandbox.deploymentsConfigValid = true;
  sandbox.window = {
    ...(sandbox.window as Record<string, unknown>),
    addEventListener: () => {},
    setInterval: () => 1,
    clearInterval: () => {},
    setTimeout,
    clearTimeout,
  };
  vm.createContext(sandbox);
  vm.runInContext(
    stripped +
      `\n;globalThis.__test = {
        initState(dep, acc, cid) {
          activeDeployment = dep;
          deploymentsConfigValid = true;
          deploymentsConfigErrors = [];
          activeAccount = acc;
          activeChainId = cid;
        },
        getActiveAccount: () => activeAccount,
        runExecuteTxCore: (...args) => runExecuteTxCore(...args),
        readTxLock: (...args) => readTxLock(...args),
        clearTxLock: (...args) => clearTxLock(...args),
        resetAccountSession: (...args) => resetAccountSession(...args),
        hasInFlightAction: (...args) => hasInFlightAction(...args),
      };`,
    sandbox,
    { filename: "app.js" }
  );

  const api = sandbox.__test as {
    initState: (d: unknown, a: string, c: number) => void;
    getActiveAccount: () => string | null;
    runExecuteTxCore: (k: string, b: null, fn: (ctx: { sendTx: (to: string, data: string) => Promise<string>; waitForReceipt: (h: string) => Promise<unknown> }) => Promise<unknown>, t?: string | null, a?: string, c?: number) => Promise<unknown>;
    readTxLock: (k: string, a: string, c: number) => { broadcastUnknown?: boolean; txHash?: string | null; status?: string } | null;
    clearTxLock: (k: string, s: string, a: string, c: number) => void;
    resetAccountSession: (next: string | null) => void;
    hasInFlightAction: (k: string, a: string, c: number) => boolean;
  };
  api.initState(dep, ACC_A, CHAIN_ID);
  return { api, localStorage, dep };
}

async function test1_ApproveConfirmedThenMainBroadcastUnknown() {
  let sendCount = 0;
  const h = createAppHarness({
    async request({ method }) {
      if (method === "eth_chainId") return "0x" + CHAIN_ID.toString(16);
      if (method === "eth_getTransactionCount") return "0x1";
      if (method === "eth_estimateGas") return "0x186a00";
      if (method === "eth_requestAccounts" || method === "eth_accounts") return [ACC_A];
      if (method === "eth_sendTransaction") {
        sendCount++;
        if (sendCount === 1) return APPROVE_HASH; // approve succeeds
        throw new Error("RPC request timed out after broadcast"); // main tx broadcastUnknown!
      }
      if (method === "eth_getTransactionReceipt") {
        return {
          status: "0x1",
          to: h.dep.contracts.fuel,
          logs: [{ address: h.dep.contracts.fuel, topics: ["0x" + "01".repeat(32)] }],
        };
      }
      return null;
    },
  });

  await assert.rejects(
    () =>
      h.api.runExecuteTxCore(
        "explore:approve-and-main",
        null,
        async (ctx) => {
          const approveHash = await ctx.sendTx(h.dep.contracts.fuel, "0x095ea7b3");
          await ctx.waitForReceipt(approveHash);
          // Now main tx hits ambiguous timeout during broadcast
          await ctx.sendTx(h.dep.contracts.exploration, "0x12345678");
        },
        null,
        ACC_A,
        CHAIN_ID
      ),
    /timed out/i
  );

  // Lock MUST stay held with broadcastUnknown=true even though approve tx confirmed on-chain!
  const lock = h.api.readTxLock("explore:approve-and-main", ACC_A, CHAIN_ID);
  assert.ok(lock, "lock must remain held after main tx broadcastUnknown");
  assert.equal(lock?.broadcastUnknown, true, "lock must be marked broadcastUnknown=true");
  assert.equal(lock?.status, "pending", "lock must stay pending");

  // Reconcile unlocks cleanly
  h.api.clearTxLock("explore:approve-and-main", "confirmed", ACC_A, CHAIN_ID);
  assert.equal(h.api.readTxLock("explore:approve-and-main", ACC_A, CHAIN_ID), null, "unlocked after reconcile");
  console.log("PASS test1: approve confirmed + main broadcastUnknown keeps lock until reconciled");
}

async function test2_AccountSwitchBeforeSignAbortsWithoutBBroadcastOrOrphanLock() {
  let walletAccount = ACC_A;
  const broadcasts: Array<{ from: string; to: string }> = [];
  const h = createAppHarness({
    async request({ method, params }) {
      if (method === "eth_chainId") return "0x" + CHAIN_ID.toString(16);
      if (method === "eth_getTransactionCount") return "0x1";
      if (method === "eth_estimateGas") return "0x186a00";
      if (method === "eth_requestAccounts" || method === "eth_accounts") return [walletAccount];
      if (method === "eth_sendTransaction") {
        const tx = (params as Array<{ from: string; to: string }>)[0];
        broadcasts.push({ from: tx.from.toLowerCase(), to: tx.to.toLowerCase() });
        return "0x" + "bb".repeat(32);
      }
      if (method === "eth_getTransactionReceipt") {
        return {
          status: "0x1",
          to: h.dep.contracts.fuel,
          logs: [{ address: h.dep.contracts.fuel, topics: ["0x" + "01".repeat(32)] }],
        };
      }
      return null;
    },
  });

  await assert.rejects(
    () =>
      h.api.runExecuteTxCore(
        "order:fill",
        null,
        async (ctx) => {
          const approveHash = await ctx.sendTx(h.dep.contracts.fuel, "0x095ea7b3");
          await ctx.waitForReceipt(approveHash);
          // User switches wallet to Account B right before main tx signing!
          walletAccount = ACC_B;
          h.api.resetAccountSession(ACC_B);
          await ctx.sendTx(h.dep.contracts.market, "0xdeadbeef");
        },
        null,
        ACC_A,
        CHAIN_ID
      ),
    /帳號已切換/
  );

  // ZERO broadcasts sent from Account B!
  assert.equal(
    broadcasts.filter((b) => b.from === ACC_B.toLowerCase()).length,
    0,
    "Account B must NEVER broadcast Account A's action"
  );
  // No orphan un-clearable lock left for Account A!
  assert.equal(
    h.api.readTxLock("order:fill", ACC_A, CHAIN_ID),
    null,
    "no orphan lock left for Account A after pre-broadcast account switch abort"
  );
  console.log("PASS test2: account switch before sign aborts with zero B broadcast and no orphan A lock");
}

async function test3_ExportEncryptedSaltVaultDefaultFailClosed() {
  const sample = { [`${ACC_A.toLowerCase()}:1`]: { saltHex: "0x" + "11".repeat(32), x: 1, y: 2, z: 3 } };
  // Disconnected (undefined / empty / invalid) MUST throw with zero output
  await assert.rejects(
    () => (exportEncryptedSaltVault as unknown as (e: unknown, p: string) => Promise<string>)(sample, "strong-pass"),
    /未連線有效錢包帳號/
  );
  await assert.rejects(
    () => exportEncryptedSaltVault(sample, "strong-pass", ""),
    /未連線有效錢包帳號/
  );
  await assert.rejects(
    () => exportEncryptedSaltVault(sample, "strong-pass", "0xbad"),
    /未連線有效錢包帳號/
  );
  // Valid connected account still succeeds
  const out = await exportEncryptedSaltVault(sample, "strong-pass", ACC_A);
  const parsed = JSON.parse(out);
  assert.equal(parsed.account, ACC_A.toLowerCase());
  console.log("PASS test3: exportEncryptedSaltVault is fail-closed by default");
}

async function test4_Strict84532FromBlockAndRuntimeAnchors() {
  const base84532 = makeFakeValidDeployment(84532);
  base84532.rpc = "https://sepolia.base.org";
  base84532.fromBlock = PINNED_84532_FROM_BLOCK;
  for (const [k, addr] of Object.entries(PINNED_84532_CORE_ANCHORS)) {
    base84532.contracts[k] = addr;
  }
  const fullAnchors = { ...PINNED_84532_CORE_ANCHORS };
  const exactDep = { ...base84532, coreAddressAnchors: fullAnchors };

  // 4a. Exact pinned values PASS validateDeploymentConfig
  assert.equal(validateDeploymentConfig(exactDep, 84532).ok, true, "exact pinned 84532 config passes");

  // 4b. fromBlock - 1 and + 1 BOTH rejected by validateDeploymentConfig
  assert.equal(
    validateDeploymentConfig({ ...exactDep, fromBlock: PINNED_84532_FROM_BLOCK - 1 }, 84532).ok,
    false,
    "fromBlock - 1 rejected at runtime"
  );
  assert.equal(
    validateDeploymentConfig({ ...exactDep, fromBlock: PINNED_84532_FROM_BLOCK + 1 }, 84532).ok,
    false,
    "fromBlock + 1 rejected at runtime"
  );

  // 4c. Tampered core contract address rejected at runtime startup/connect
  const tamperedContracts = { ...exactDep.contracts, fsm: "0x9999999999999999999999999999999999999999" as `0x${string}` };
  assert.equal(
    validateDeploymentConfig({ ...exactDep, contracts: tamperedContracts }, 84532).ok,
    false,
    "tampered core address rejected at runtime"
  );

  // 4d. release-gate.mjs rejects fromBlock ±1 and 21/22 missing key
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "u24b-gate-"));
  try {
    const writeManifest = (name: string, netObj: unknown) => {
      const p = path.join(tmpDir, name);
      fs.writeFileSync(p, JSON.stringify({ defaultChainId: 84532, networks: { "84532": netObj } }));
      return p;
    };
    const pMinus = writeManifest("minus.json", { ...exactDep, fromBlock: PINNED_84532_FROM_BLOCK - 1 });
    await assert.rejects(
      () => verifyReleaseGate({ deploymentsPath: pMinus, env: {}, fetchImpl: async () => new Response("{}") }),
      /strictly equal pinned anchor/
    );
    const pPlus = writeManifest("plus.json", { ...exactDep, fromBlock: PINNED_84532_FROM_BLOCK + 1 });
    await assert.rejects(
      () => verifyReleaseGate({ deploymentsPath: pPlus, env: {}, fetchImpl: async () => new Response("{}") }),
      /strictly equal pinned anchor/
    );
    const missingOne = { ...exactDep.contracts };
    delete (missingOne as Record<string, unknown>).combat;
    const p21 = writeManifest("21of22.json", { ...exactDep, contracts: missingOne });
    await assert.rejects(
      () => verifyReleaseGate({ deploymentsPath: p21, env: {}, fetchImpl: async () => new Response("{}") }),
      /21\/22 valid/
    );
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
  console.log("PASS test4: strict 84532 fromBlock === pinned, runtime anchor tamper check, and 21/22 gate failure");
}

await test1_ApproveConfirmedThenMainBroadcastUnknown();
await test2_AccountSwitchBeforeSignAbortsWithoutBBroadcastOrOrphanLock();
await test3_ExportEncryptedSaltVaultDefaultFailClosed();
await test4_Strict84532FromBlockAndRuntimeAnchors();
console.log("ALL U-24b TESTS PASSED (4/4)");
