import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

import {
  PINNED_84532_CORE_ANCHORS,
  PINNED_84532_FROM_BLOCK,
  validateDeploymentConfig,
  verifyDeploymentOnChain,
  verifyDeploymentRpcChainId,
} from "../src/u08/deployments-config.ts";
import { REQUIRED_CONTRACT_KEYS } from "./release-gate.mjs";

const APP_JS_PATH = path.resolve(process.cwd(), "web/app.js");
const ACC_A = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

function makeMemoryStorage() {
  const m = new Map<string, string>();
  return {
    getItem(k: string) {
      return m.has(k) ? m.get(k)! : null;
    },
    setItem(k: string, v: string) {
      m.set(k, String(v));
    },
    removeItem(k: string) {
      m.delete(k);
    },
  };
}

function makeValid84532Net() {
  const contracts: Record<string, string> = {};
  for (let i = 0; i < REQUIRED_CONTRACT_KEYS.length; i++) {
    const key = REQUIRED_CONTRACT_KEYS[i];
    if (key in PINNED_84532_CORE_ANCHORS) {
      contracts[key] = (PINNED_84532_CORE_ANCHORS as Record<string, string>)[key];
    } else {
      contracts[key] = `0x${(i + 1).toString(16).padStart(40, "a")}`;
    }
  }
  return {
    chainId: 84532,
    name: "Base Sepolia",
    rpc: "https://sepolia.base.org",
    fromBlock: PINNED_84532_FROM_BLOCK,
    coreAddressAnchors: { ...PINNED_84532_CORE_ANCHORS },
    contracts,
  };
}

function extractFn(src: string, startMarker: string, endMarker: string): string {
  const s = src.indexOf(startMarker);
  assert.ok(s >= 0, `Start marker not found: ${startMarker}`);
  const e = src.indexOf(endMarker, s + startMarker.length);
  assert.ok(e >= 0, `End marker not found: ${endMarker}`);
  return src.slice(s, e);
}

async function test1_PreBroadcastUnifiedTimeoutRealPathAndSigningBoundary() {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  // U-24f: Extract REAL ensureRpcMatchesDeployment & ensureWalletChainMatchesDeployment (NO stub!)
  const ensureRpcSrc = extractFn(
    appSrc,
    "async function ensureRpcMatchesDeployment(",
    "\nexport async function initDeploymentsConfig("
  );
  const ensureWalletSrc = extractFn(
    appSrc,
    "async function ensureWalletChainMatchesDeployment(",
    '\nif (el("btnSwitchTargetChain"))'
  );
  const helpersAndIsDef = extractFn(appSrc, "const PRE_BROADCAST_QUERY_TIMEOUT_MS =", "\nasync function sendTx(");
  const sendTxSrc = extractFn(appSrc, "async function sendTx(", "\nfunction isReceiptSuccess(");

  const storage = makeMemoryStorage();
  const inFlight = new Set<string>();
  const scopeKey = (a: string, acc: string, cid: number) => `${cid}:${acc.toLowerCase()}:${a}`;
  let broadcastCalls = 0;
  let hangMode:
    | "none"
    | "early-chainId"
    | "rpc-fetch"
    | "request-accounts"
    | "nonce"
    | "gas"
    | "wallet"
    | "sign-slow" = "none";
  let delayedResolvers: Array<() => void> = [];
  let lastFetchSignal: AbortSignal | undefined;
  let signRejectFn: ((e: any) => void) | null = null;
  const logs: string[] = [];

  const validDep = makeValid84532Net();

  const mockFetch = async (_url: string, init?: RequestInit) => {
    lastFetchSignal = init?.signal ?? undefined;
    if (hangMode === "rpc-fetch") {
      return new Promise<Response>((resolve, reject) => {
        if (init?.signal) {
          init.signal.addEventListener("abort", () => reject(new Error("aborted")), { once: true });
        }
        delayedResolvers.push(() =>
          resolve(
            new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result: "0x14a34" }), {
              status: 200,
              headers: { "content-type": "application/json" },
            })
          )
        );
      });
    }
    return new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result: "0x14a34" }), {
      status: 200,
      headers: { "content-type": "application/json" },
    });
  };

  const sandbox: any = {
    console,
    Math,
    Date,
    Number,
    String,
    Array,
    Boolean,
    Error,
    Promise,
    RegExp,
    parseInt,
    setTimeout,
    clearTimeout,
    AbortController,
    deploymentsConfigValid: true,
    deploymentsConfigErrors: [],
    activeDeployment: validDep,
    verifiedRpcChains: new Set<string>(),
    activeAccount: ACC_A,
    activeChainId: 84532,
    txTargetByHash: new Map(),
    txContextByHash: new Map(),
    updateChainMismatchBanner: () => {},
    t: (k: string) => k,
    verifyDeploymentRpcChainId: (dep: any, _f?: any, signal?: AbortSignal) =>
      verifyDeploymentRpcChainId(dep, mockFetch as any, signal),
    verifyDeploymentOnChain: async (_dep: any, _f?: any, signal?: AbortSignal) => {
      if (signal?.aborted) return { ok: false, error: "aborted" };
      return { ok: true, checkedContracts: [] };
    },
    requireActiveChainId: () => sandbox.activeChainId,
    fetchAccountNonce: async () => {
      if (hangMode === "nonce") {
        return new Promise((resolve) => {
          delayedResolvers.push(() => resolve(1));
        });
      }
      return 1;
    },
    estimateGasWithBuffer: async () => {
      if (hangMode === "gas") {
        return new Promise((resolve) => {
          delayedResolvers.push(() => resolve("0x5208"));
        });
      }
      return "0x5208";
    },
    clearTxLock: (actionKey: string, _reason: string, acc: string, cid: number) => {
      storage.removeItem(`tx_lock:${cid}:${String(acc).toLowerCase()}:${actionKey}`);
    },
    writeTxLock: (entry: any) => {
      storage.setItem(
        `tx_lock:${entry.chainId}:${String(entry.account).toLowerCase()}:${entry.actionKey}`,
        JSON.stringify(entry)
      );
    },
    deleteInFlightAction: (actionKey: string, acc: string, cid: number) => {
      inFlight.delete(scopeKey(actionKey, acc, cid));
    },
    startTxLockPoller: () => {},
    playerLog: (_id: string, msg: string) => logs.push(msg),
    rpc: async () => {
      throw new Error("Unexpected fallback rpc call");
    },
    window: {
      ethereum: {
        request: async ({ method }: { method: string }) => {
          if (method === "eth_chainId") {
            if (hangMode === "early-chainId" || hangMode === "wallet") {
              return new Promise((resolve) => {
                delayedResolvers.push(() => resolve("0x14a34"));
              });
            }
            return "0x14a34";
          }
          if (method === "eth_requestAccounts") {
            if (hangMode === "request-accounts") {
              return new Promise((resolve) => {
                delayedResolvers.push(() => resolve([ACC_A]));
              });
            }
            return [ACC_A];
          }
          if (method === "eth_accounts") {
            if (hangMode === "wallet") {
              return new Promise((resolve) => {
                delayedResolvers.push(() => resolve([ACC_A]));
              });
            }
            return [ACC_A];
          }
          if (method === "eth_sendTransaction") {
            broadcastCalls += 1;
            if (hangMode === "sign-slow") {
              return new Promise((_, reject) => {
                signRejectFn = reject;
              });
            }
            return "0x" + "9".repeat(64);
          }
          throw new Error(`Unexpected wallet method: ${method}`);
        },
      },
    },
  };

  vm.createContext(sandbox);
  vm.runInContext(
    `${ensureRpcSrc}\n${ensureWalletSrc}\n${helpersAndIsDef}\n${sendTxSrc}\nglobalThis.__sendTx = sendTx;\nglobalThis.__DEFAULT_TIMEOUT = PRE_BROADCAST_QUERY_TIMEOUT_MS;`,
    sandbox
  );
  assert.equal(sandbox.__DEFAULT_TIMEOUT, 12_000, "Default timeout constant must be 12_000 ms");

  // 1a. ALL 6 real pre-broadcast hang paths: early eth_chainId, ensureRpcMatchesDeployment fetch,
  // eth_requestAccounts, nonce, gas, and late eth_accounts/eth_chainId
  const hangModes = [
    "early-chainId",
    "rpc-fetch",
    "request-accounts",
    "nonce",
    "gas",
    "wallet",
  ] as const;

  for (const mode of hangModes) {
    hangMode = mode;
    broadcastCalls = 0;
    delayedResolvers = [];
    lastFetchSignal = undefined;
    sandbox.verifiedRpcChains.clear();
    sandbox.deploymentsConfigValid = true;
    sandbox.deploymentsConfigErrors = [];

    const btn = { disabled: true };
    const lockKey = `tx_lock:84532:${ACC_A.toLowerCase()}:act-${mode}`;
    storage.setItem(lockKey, JSON.stringify({ status: "pending", ownerToken: `tok-${mode}` }));
    inFlight.add(scopeKey(`act-${mode}`, ACC_A, 84532));

    const ctx = {
      actionKey: `act-${mode}`,
      account: ACC_A,
      chainId: 84532,
      ownerToken: `tok-${mode}`,
      preBroadcastTimeoutMs: 35,
      btnEl: btn,
      prevDisabled: false,
    };

    await assert.rejects(
      () => sandbox.__sendTx("0x" + "2".repeat(40), "0x1234", mode === "gas" ? "auto" : "0x5208", ctx),
      (err: any) => err?.isDefinitePreBroadcast === true && err?.isPreBroadcastTimeout === true
    );
    assert.equal(storage.getItem(lockKey), null, `${mode} hang must release tx_lock`);
    assert.equal(inFlight.has(scopeKey(`act-${mode}`, ACC_A, 84532)), false, `${mode} hang must release inFlight`);
    assert.equal(btn.disabled, false, `${mode} hang must restore button`);
    assert.equal(broadcastCalls, 0, `${mode} hang must never broadcast`);

    if (mode === "rpc-fetch") {
      assert.ok(lastFetchSignal, "ensureRpcMatchesDeployment fetch must receive AbortSignal");
      assert.equal(lastFetchSignal.aborted, true, "AbortSignal must be aborted on timeout");
    }

    // Even if delayed responses resolve AFTER timeout, eth_sendTransaction is NEVER called
    for (const r of delayedResolvers) r();
    await new Promise((r) => setTimeout(r, 25));
    assert.equal(broadcastCalls, 0, `${mode}: delayed response after timeout must NEVER trigger eth_sendTransaction`);
  }

  // 1b. Recovery after timeout -> player can retry immediately and succeed
  hangMode = "none";
  broadcastCalls = 0;
  sandbox.verifiedRpcChains.clear();
  sandbox.deploymentsConfigValid = true;
  sandbox.deploymentsConfigErrors = [];
  const retryCtx = {
    actionKey: "act-wallet",
    account: ACC_A,
    chainId: 84532,
    ownerToken: "tok-retry",
    preBroadcastTimeoutMs: 50,
  };
  const txHash = await sandbox.__sendTx("0x" + "2".repeat(40), "0x1234", "0x5208", retryCtx);
  assert.equal(txHash, "0x" + "9".repeat(64));
  assert.equal(broadcastCalls, 1);

  // 1c. Slow signing prompt AFTER entering eth_sendTransaction (> preBroadcastTimeoutMs) must NOT auto-release!
  hangMode = "sign-slow";
  broadcastCalls = 0;
  const signBtn = { disabled: true };
  const signLockKey = `tx_lock:84532:${ACC_A.toLowerCase()}:act-sign`;
  storage.setItem(signLockKey, JSON.stringify({ status: "pending", ownerToken: "tok-sign" }));
  inFlight.add(scopeKey("act-sign", ACC_A, 84532));
  const signCtx = {
    actionKey: "act-sign",
    account: ACC_A,
    chainId: 84532,
    ownerToken: "tok-sign",
    preBroadcastTimeoutMs: 30,
    btnEl: signBtn,
    prevDisabled: false,
  };
  const pendingSign = sandbox.__sendTx("0x" + "2".repeat(40), "0x1234", "0x5208", signCtx);
  await new Promise((r) => setTimeout(r, 80));
  assert.notEqual(storage.getItem(signLockKey), null, "Signing phase > timeout MUST keep tx_lock locked");
  assert.equal(inFlight.has(scopeKey("act-sign", ACC_A, 84532)), true, "Signing phase > timeout MUST keep inFlight locked");
  assert.equal(signBtn.disabled, true, "Signing phase > timeout MUST keep button disabled");

  signRejectFn!(new Error("RPC connection dropped during broadcast"));
  await assert.rejects(() => pendingSign, (err: any) => err?.txBroadcastUnknown === true);
  const storedAfterDrop = JSON.parse(storage.getItem(signLockKey)!);
  assert.equal(storedAfterDrop.broadcastUnknown, true);

  console.log(
    "PASS test1: unified pre-broadcast timeout heals all 6 real hang paths (incl. early chainId, rpc fetch AbortSignal, requestAccounts), retry succeeds, signing stays locked"
  );
}

async function test2_WalletlessProductionWhitelistAndEmptyPreferredRejection() {
  const validNet = makeValid84532Net();

  // Direct validateDeploymentConfig checks
  assert.equal(
    validateDeploymentConfig(validNet, null, { manifestKey: "null", defaultChainId: null, isProductionBundle: true }).ok,
    false
  );
  assert.equal(
    validateDeploymentConfig(validNet, null, { manifestKey: "undefined", defaultChainId: undefined, isProductionBundle: true }).ok,
    false
  );
  assert.equal(
    validateDeploymentConfig(validNet, null, { manifestKey: "null", defaultChainId: 84532, isProductionBundle: true }).ok,
    false
  );
  assert.equal(
    validateDeploymentConfig(validNet, null, { manifestKey: "undefined", defaultChainId: 84532, isProductionBundle: true }).ok,
    false
  );
  assert.equal(
    validateDeploymentConfig(validNet, null, { manifestKey: "", defaultChainId: 84532, isProductionBundle: true }).ok,
    false
  );
  assert.equal(
    validateDeploymentConfig(validNet, null, { manifestKey: "84532", defaultChainId: 84532, isProductionBundle: true }).ok,
    true
  );

  // Real initDeploymentsConfig execution under PRODUCTION without wallet
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const initSrc = extractFn(
    appSrc,
    "export async function initDeploymentsConfig(",
    "\nexport function requireActiveChainId("
  );
  const initFnSrc = initSrc.replace("export async function initDeploymentsConfig", "async function initDeploymentsConfig");

  const makeInitSandbox = (manifest: any) => {
    let rpcFetchCalls = 0;
    const sb: any = {
      console,
      Number,
      String,
      Promise,
      setTimeout,
      __AETHER_RELEASE_MODE__: "PRODUCTION",
      window: {}, // no wallet connected
      deploymentsManifest: null,
      activeChainId: null,
      activeDeployment: null,
      lastValidDeployment: null,
      deploymentsConfigValid: true,
      deploymentsConfigErrors: [],
      fetch: async () => {
        rpcFetchCalls += 1;
        throw new Error("RPC fetch must not be called on rejected boot!");
      },
      loadDeploymentsManifest: async () => manifest,
      selectNetworkDeployment: (m: any, k: any) => m.networks[String(k ?? m.defaultChainId)] ?? null,
      applyDeploymentsValidation: (dep: any, exp: any, opts: any) => {
        const res = validateDeploymentConfig(dep, exp, opts);
        if (!res.ok) throw new Error(res.errors.join("; "));
      },
      renderDeploymentsTable: () => {},
      renderWalLog: () => {},
      reconcilePendingTxLocksOnLoad: async () => {},
      ensureRpcMatchesDeployment: async () => {
        rpcFetchCalls += 1;
      },
      debugLog: () => {},
      el: () => null,
      updateChainMismatchBanner: () => {},
    };
    vm.createContext(sb);
    vm.runInContext(`${initFnSrc}\nglobalThis.__init = initDeploymentsConfig;`, sb);
    return { sb, getRpcFetchCalls: () => rpcFetchCalls };
  };

  // All invalid boot scenarios must reject with 0 RPC fetches
  for (const scenario of [
    { label: "defaultChainId=null", manifest: { defaultChainId: null, networks: { "84532": validNet, null: validNet } }, args: [] },
    { label: "defaultChainId=missing", manifest: { networks: { "84532": validNet, undefined: validNet } }, args: [] },
    { label: 'manifestKey="null"', manifest: { defaultChainId: 84532, networks: { "84532": validNet, null: validNet } }, args: ["null"] },
    { label: 'manifestKey="undefined"', manifest: { defaultChainId: 84532, networks: { "84532": validNet, undefined: validNet } }, args: ["undefined"] },
    { label: 'explicit empty preferred ""', manifest: { defaultChainId: 84532, networks: { "84532": validNet } }, args: [""] },
  ]) {
    const { sb, getRpcFetchCalls } = makeInitSandbox(scenario.manifest);
    await assert.rejects(() => sb.__init(...scenario.args));
    assert.equal(getRpcFetchCalls(), 0, `${scenario.label}: RPC fetch calls must be 0`);
  }

  // Normal boot with no args (undefined) loads valid 84532 cleanly
  const { sb: okSb } = makeInitSandbox({ defaultChainId: 84532, networks: { "84532": validNet } });
  await okSb.__init();
  assert.equal(okSb.activeDeployment?.chainId, 84532, "initDeploymentsConfig() with no args must load valid 84532");

  console.log(
    "PASS test2: walletless PRODUCTION whitelist blocks null/missing/'null'/'undefined'/empty preferred '' with 0 RPC fetches and allows no-arg 84532 boot"
  );
}

async function main() {
  await test1_PreBroadcastUnifiedTimeoutRealPathAndSigningBoundary();
  await test2_WalletlessProductionWhitelistAndEmptyPreferredRejection();
  console.log("ALL U-24e/U-24f TESTS PASSED (2/2)");
}

main().catch((err) => {
  console.error("[U-24e/U-24f] FAILED:", err);
  process.exit(1);
});
