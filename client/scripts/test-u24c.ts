/**
 * U-24c Verification Suite (strictly the 3 requested fixes):
 *   1. Account A starts action, switches to B during async query phase right before broadcast
 *      -> zero broadcast, A has NO orphan lock (immediately cleared), clear account-switch error.
 *   2. exportEncryptedSaltVault(..., "strong-pass", "0x0000000000000000000000000000000000000000")
 *      -> MUST throw and produce zero output (case-insensitive).
 *   3. Tamper 84532 manifest chainId to 31337 -> runtime rejects connection immediately,
 *      cannot skip 84532 pinned anchor / fromBlock checks.
 */
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";
if (!globalThis.crypto) (globalThis as unknown as { crypto: unknown }).crypto = webcrypto;
import fs from "node:fs";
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

const ACC_A = "0x1111111111111111111111111111111111111111";
const ACC_B = "0x2222222222222222222222222222222222222222";
const ZERO_ADDR = "0x0000000000000000000000000000000000000000";
const CHAIN_ID = 31337;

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
  };
}

function makeFakeValidDeployment(chainId = CHAIN_ID) {
  const contracts: Record<string, `0x${string}`> = {};
  REQUIRED_DEPLOYMENT_CONTRACT_KEYS.forEach((k, idx) => {
    contracts[k] = `0x${(idx + 1).toString(16).padStart(40, "0")}` as `0x${string}`;
  });
  return {
    chainId,
    name: chainId === 84532 ? "Base Sepolia" : "Local Anvil",
    rpc: chainId === 84532 ? "https://sepolia.base.org" : "http://127.0.0.1:8545",
    fromBlock: chainId === 84532 ? PINNED_84532_FROM_BLOCK : 1,
    contracts,
  };
}

function createAppHarness(opts: {
  onFetchNonce?: () => Promise<number>;
  onSendTransaction?: (params: unknown[]) => Promise<string>;
}) {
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

  const ethereumImpl = {
    async request({ method, params }: { method: string; params?: unknown[] }) {
      if (method === "eth_chainId") return "0x" + CHAIN_ID.toString(16);
      if (method === "eth_requestAccounts" || method === "eth_accounts") return [ACC_A];
      if (method === "eth_getTransactionCount") {
        const n = opts.onFetchNonce ? await opts.onFetchNonce() : 1;
        return "0x" + n.toString(16);
      }
      if (method === "eth_estimateGas") return "0x186a00";
      if (method === "eth_sendTransaction") {
        if (opts.onSendTransaction) return opts.onSendTransaction(params || []);
        throw new Error("eth_sendTransaction MUST NOT be called");
      }
      return null;
    },
  };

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
    document: {
      getElementById: (id: string) => {
        if (!els.has(id)) els.set(id, makeEl());
        return els.get(id)!;
      },
      querySelector: () => makeEl(),
      querySelectorAll: () => [],
      createElement: () => makeEl(),
      addEventListener: () => {},
      body: makeEl(),
    },
    window: {
      ethereum: ethereumImpl,
      localStorage,
      sessionStorage,
      addEventListener: () => {},
      setInterval: () => 1,
      clearInterval: () => {},
      setTimeout,
      clearTimeout,
      location: { search: "", hash: "", hostname: "localhost", protocol: "http:" },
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
    t: (k: string) => k,
    fetch: async (_url: string, fetchOpts?: { body?: string }) => {
      const body = fetchOpts?.body ? JSON.parse(fetchOpts.body) : {};
      if (body?.method === "eth_getTransactionCount") {
        const n = opts.onFetchNonce ? await opts.onFetchNonce() : 1;
        return { ok: true, json: async () => ({ jsonrpc: "2.0", id: body.id ?? 1, result: "0x" + n.toString(16) }) };
      }
      if (body?.method === "eth_chainId") {
        return { ok: true, json: async () => ({ jsonrpc: "2.0", id: body.id ?? 1, result: "0x" + CHAIN_ID.toString(16) }) };
      }
      throw new Error("unexpected fetch in U-24c test: " + (body?.method || _url));
    },
  };

  for (const name of importedNames) {
    if (name in sandbox) continue;
    sandbox[name] = name.endsWith("_ABI")
      ? []
      : new Proxy(function () {}, {
          get: (_t, prop) =>
            prop === "then"
              ? undefined
              : prop === Symbol.toPrimitive
                ? () => ""
                : () => new Proxy({}, { get: (_t2, p2) => (p2 === "then" ? undefined : p2 === "getAll" ? () => [] : () => {}) }),
          construct: () =>
            new Proxy({}, { get: (_t2, p2) => (p2 === "then" ? undefined : p2 === "getAll" ? () => [] : () => {}) }),
          apply: () =>
            new Proxy({}, { get: (_t2, p2) => (p2 === "then" ? undefined : p2 === "getAll" ? () => [] : () => {}) }),
        });
  }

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
        switchAccount(next) { activeAccount = next; },
        runExecuteTxCore: (...args) => runExecuteTxCore(...args),
        readTxLock: (...args) => readTxLock(...args),
      };`,
    sandbox,
    { filename: "app.js" }
  );

  const api = sandbox.__test as {
    initState: (d: unknown, a: string, c: number) => void;
    switchAccount: (next: string) => void;
    runExecuteTxCore: (
      k: string,
      b: null,
      fn: (ctx: { sendTx: (to: string, data: string) => Promise<string> }) => Promise<unknown>,
      t?: string | null,
      a?: string,
      c?: number
    ) => Promise<unknown>;
    readTxLock: (k: string, a: string, c: number) => unknown;
  };
  api.initState(dep, ACC_A, CHAIN_ID);
  return { api, dep };
}

async function test1_AccountSwitchDuringQueryRaceNoBroadcastNoOrphanLock() {
  let broadcastCount = 0;
  let apiRef: ReturnType<typeof createAppHarness>["api"] | null = null;
  const h = createAppHarness({
    onFetchNonce: async () => {
      // Simulate wallet account switching from A to B RIGHT during async nonce query before broadcast!
      apiRef!.switchAccount(ACC_B);
      return 7;
    },
    onSendTransaction: async () => {
      broadcastCount++;
      throw new Error("MUST NOT broadcast after account switch race");
    },
  });
  apiRef = h.api;

  await assert.rejects(
    () =>
      h.api.runExecuteTxCore(
        "dock:extend",
        null,
        async (ctx) => {
          await ctx.sendTx(h.dep.contracts.docking, "0xdeadbeef");
        },
        null,
        ACC_A,
        CHAIN_ID
      ),
    /帳號已切換/
  );

  assert.equal(broadcastCount, 0, "zero broadcast allowed when switched during query phase");
  assert.equal(h.api.readTxLock("dock:extend", ACC_A, CHAIN_ID), null, "A must have NO orphan tx_lock");
  console.log("PASS test1: account switch during query phase aborts with zero broadcast and no orphan A lock");
}

async function test2_ZeroAddressExportRejected() {
  const sample = { [`${ZERO_ADDR}:1`]: { salt: "123456", x: "1", y: "2", z: "3" } };
  await assert.rejects(
    () => exportEncryptedSaltVault(sample, "strong-pass", ZERO_ADDR),
    /零地址/
  );
  await assert.rejects(
    () => exportEncryptedSaltVault(sample, "strong-pass", ZERO_ADDR.toUpperCase().replace("0X", "0x")),
    /零地址/
  );
  console.log("PASS test2: exportEncryptedSaltVault throws on zero address with zero output");
}

async function test3_TamperedManifestChainIdCannotBypass84532Anchors() {
  const valid84532 = makeFakeValidDeployment(84532);
  for (const [k, addr] of Object.entries(PINNED_84532_CORE_ANCHORS)) {
    valid84532.contracts[k] = addr;
  }
  const exact = { ...valid84532, coreAddressAnchors: { ...PINNED_84532_CORE_ANCHORS } };
  assert.equal(validateDeploymentConfig(exact, 84532).ok, true, "legitimate pinned 84532 config passes");

  // Tamper manifest chainId from 84532 -> 31337 and remove coreAddressAnchors
  const downgraded = {
    ...valid84532,
    chainId: 31337,
    fromBlock: 1,
    contracts: makeFakeValidDeployment(31337).contracts,
  };
  const res = validateDeploymentConfig(downgraded, 84532);
  assert.equal(res.ok, false, "downgraded manifest chainId=31337 MUST be rejected when actual chain is 84532");
  const joined = (res.errors || []).join(" | ");
  assert.match(joined, /84532/, "error must mention 84532 anchor enforcement");
  assert.match(joined, /fromBlock|錨點/, "error must enforce pinned fromBlock/anchors even after chainId tamper");
  console.log("PASS test3: tampered manifest chainId=31337 rejected when connected/target chain is 84532");
}

await test1_AccountSwitchDuringQueryRaceNoBroadcastNoOrphanLock();
await test2_ZeroAddressExportRejected();
await test3_TamperedManifestChainIdCannotBypass84532Anchors();
console.log("ALL U-24c TESTS PASSED (3/3)");
