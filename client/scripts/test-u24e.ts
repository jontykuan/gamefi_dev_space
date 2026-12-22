import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

import {
  PINNED_84532_CORE_ANCHORS,
  PINNED_84532_FROM_BLOCK,
  validateDeploymentConfig,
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

async function test1_PreBroadcastTimeoutAndRetryAndSigningBoundary() {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const helpersAndIsDef = extractFn(appSrc, "const PRE_BROADCAST_QUERY_TIMEOUT_MS =", "\nasync function sendTx(");
  const sendTxSrc = extractFn(appSrc, "async function sendTx(", "\nfunction isReceiptSuccess(");

  const storage = makeMemoryStorage();
  const inFlight = new Set<string>();
  const scopeKey = (a: string, acc: string, cid: number) => `${cid}:${acc.toLowerCase()}:${a}`;
  let broadcastCalls = 0;
  let hangMode: "none" | "nonce" | "gas" | "wallet" | "sign-slow" = "none";
  let delayedWalletResolve: (() => void) | null = null;
  let signRejectFn: ((e: any) => void) | null = null;
  const logs: string[] = [];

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
    deploymentsConfigValid: true,
    deploymentsConfigErrors: [],
    activeAccount: ACC_A,
    activeChainId: 84532,
    txTargetByHash: new Map(),
    txContextByHash: new Map(),
    ensureWalletChainMatchesDeployment: async () => true,
    requireActiveChainId: () => sandbox.activeChainId,
    fetchAccountNonce: async () => {
      if (hangMode === "nonce") return new Promise(() => {});
      return 1;
    },
    estimateGasWithBuffer: async () => {
      if (hangMode === "gas") return new Promise(() => {});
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
          if (method === "eth_requestAccounts") return [ACC_A];
          if (method === "eth_accounts") {
            if (hangMode === "wallet") {
              return new Promise((resolve) => {
                delayedWalletResolve = () => resolve([ACC_A]);
              });
            }
            return [ACC_A];
          }
          if (method === "eth_chainId") {
            if (hangMode === "wallet") return new Promise(() => {});
            return "0x14a34";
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
    `${helpersAndIsDef}\n${sendTxSrc}\nglobalThis.__sendTx = sendTx;\nglobalThis.__DEFAULT_TIMEOUT = PRE_BROADCAST_QUERY_TIMEOUT_MS;`,
    sandbox
  );
  assert.equal(sandbox.__DEFAULT_TIMEOUT, 12_000, "Default timeout constant must be 12_000 ms");

  // 1a. Permanent hang on nonce, gas, and eth_accounts/eth_chainId -> releases tx_lock, inFlight, button; 0 broadcasts
  for (const mode of ["nonce", "gas", "wallet"] as const) {
    hangMode = mode;
    broadcastCalls = 0;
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

    // Even if delayed wallet response arrives later, eth_sendTransaction is never called
    if (mode === "wallet" && delayedWalletResolve) {
      delayedWalletResolve();
      await new Promise((r) => setTimeout(r, 20));
      assert.equal(broadcastCalls, 0, "Delayed response after timeout must NEVER trigger eth_sendTransaction");
    }
  }

  // 1b. Recovery after timeout -> player can retry immediately and succeed
  hangMode = "none";
  broadcastCalls = 0;
  const retryCtx = {
    actionKey: "act-wallet",
    account: ACC_A,
    chainId: 84532,
    ownerToken: "tok-retry",
    preBroadcastTimeoutMs: 35,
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
  await new Promise((r) => setTimeout(r, 80)); // longer than 30ms pre-broadcast timeout
  assert.notEqual(storage.getItem(signLockKey), null, "Signing phase > timeout MUST keep tx_lock locked");
  assert.equal(inFlight.has(scopeKey("act-sign", ACC_A, 84532)), true, "Signing phase > timeout MUST keep inFlight locked");
  assert.equal(signBtn.disabled, true, "Signing phase > timeout MUST keep button disabled");

  // Unknown error after slow signing keeps lock with broadcastUnknown=true
  signRejectFn!(new Error("RPC connection dropped during broadcast"));
  await assert.rejects(() => pendingSign, (err: any) => err?.txBroadcastUnknown === true);
  const storedAfterDrop = JSON.parse(storage.getItem(signLockKey)!);
  assert.equal(storedAfterDrop.broadcastUnknown, true);

  console.log("PASS test1: pre-broadcast timeout releases lock/inFlight/button (0 broadcasts), retry succeeds, signing phase stays locked");
}

async function test2_WalletlessProductionWhitelistBlocksNullBypass() {
  const validNet = makeValid84532Net();

  // Case 1: defaultChainId = null
  const rNullDefault = validateDeploymentConfig(validNet, null, {
    manifestKey: "null",
    defaultChainId: null,
    isProductionBundle: true,
  });
  assert.equal(rNullDefault.ok, false, "defaultChainId=null must fail in PRODUCTION");

  // Case 2: defaultChainId missing (undefined)
  const rMissingDefault = validateDeploymentConfig(validNet, null, {
    manifestKey: "undefined",
    defaultChainId: undefined,
    isProductionBundle: true,
  });
  assert.equal(rMissingDefault.ok, false, "defaultChainId=undefined must fail in PRODUCTION");

  // Case 3: manifestKey = "null" even if defaultChainId is 84532
  const rNullKey = validateDeploymentConfig(validNet, null, {
    manifestKey: "null",
    defaultChainId: 84532,
    isProductionBundle: true,
  });
  assert.equal(rNullKey.ok, false, 'manifestKey="null" must fail in PRODUCTION');

  // Case 4: manifestKey = "undefined" even if defaultChainId is 84532
  const rUndefinedKey = validateDeploymentConfig(validNet, null, {
    manifestKey: "undefined",
    defaultChainId: 84532,
    isProductionBundle: true,
  });
  assert.equal(rUndefinedKey.ok, false, 'manifestKey="undefined" must fail in PRODUCTION');

  // Case 5: Normal valid 84532 passes
  const rOk = validateDeploymentConfig(validNet, null, {
    manifestKey: "84532",
    defaultChainId: 84532,
    isProductionBundle: true,
  });
  assert.equal(rOk.ok, true, "Normal valid 84532 manifest must load cleanly in PRODUCTION");

  // Also verify initDeploymentsConfig invokes 0 RPC fetches when validation fails
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const initSrc = extractFn(appSrc, "export async function initDeploymentsConfig(", "\nexport function requireActiveChainId(");
  const initFnSrc = initSrc.replace("export async function initDeploymentsConfig", "async function initDeploymentsConfig");

  for (const scenario of [
    { label: "defaultChainId=null", manifest: { defaultChainId: null, networks: { "84532": validNet, null: validNet } } },
    { label: "defaultChainId=missing", manifest: { networks: { "84532": validNet, undefined: validNet } } },
    { label: 'manifestKey="null"', manifest: { defaultChainId: 84532, networks: { "84532": validNet, null: validNet } }, pref: "null" },
    { label: 'manifestKey="undefined"', manifest: { defaultChainId: 84532, networks: { "84532": validNet, undefined: validNet } }, pref: "undefined" },
  ]) {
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
        throw new Error("RPC fetch must not be called!");
      },
      loadDeploymentsManifest: async () => scenario.manifest,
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
    await assert.rejects(() => sb.__init((scenario as any).pref ?? null));
    assert.equal(rpcFetchCalls, 0, `${scenario.label}: RPC fetch calls must be 0`);
  }

  console.log("PASS test2: walletless PRODUCTION whitelist blocks null/missing/'null'/'undefined' with 0 RPC fetches and allows valid 84532");
}

async function main() {
  await test1_PreBroadcastTimeoutAndRetryAndSigningBoundary();
  await test2_WalletlessProductionWhitelistBlocksNullBypass();
  console.log("ALL U-24e TESTS PASSED (2/2)");
}

main().catch((err) => {
  console.error("[U-24e] FAILED:", err);
  process.exit(1);
});
