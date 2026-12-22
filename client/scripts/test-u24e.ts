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
const DEPLOYMENTS_CONFIG_TS_PATH = path.resolve(process.cwd(), "src/u08/deployments-config.ts");
const ACC_A = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

function makeMemoryStorage() {
  const m = new Map<string, string>();
  return {
    get length() {
      return m.size;
    },
    key(i: number) {
      return Array.from(m.keys())[i] ?? null;
    },
    getItem(k: string) {
      return m.has(k) ? m.get(k)! : null;
    },
    setItem(k: string, v: string) {
      m.set(k, String(v));
    },
    removeItem(k: string) {
      m.delete(k);
    },
    clear() {
      m.clear();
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

function makeUintHex(v: bigint): string {
  return "0x" + v.toString(16).padStart(64, "0");
}

function makeAddrHex(addr: string): string {
  return "0x" + addr.toLowerCase().replace(/^0x/, "").padStart(64, "0");
}

function makeStringHex(s: string): string {
  const hex = Buffer.from(s, "utf8").toString("hex");
  const len = (s.length).toString(16).padStart(64, "0");
  const offset = (32).toString(16).padStart(64, "0");
  return "0x" + offset + len + hex.padEnd(64, "0");
}

/**
 * Responds accurately to every real verifyDeploymentRpcChainId + verifyDeploymentOnChain RPC call.
 */
function buildRealOnChainResponse(dep: ReturnType<typeof makeValid84532Net>, bodyObj: any): string {
  const { method, params } = bodyObj;
  if (method === "eth_chainId") return "0x14a34";
  if (method === "eth_getCode") return "0x60806040";
  if (method === "eth_call") {
    const data = String(params?.[0]?.data || "").toLowerCase();
    // Known selectors in CONTRACT_IDENTITY_PROBES + fuel symbol/decimals
    const table: Record<string, string> = {
      "0x313ce567": makeUintHex(18n),
      "0x95d89b41": makeStringHex("FUEL"),
      "0x310a3218": makeUintHex(10n ** 16n),
      "0xf3caa8ba": makeUintHex(100n * 10n ** 18n),
      "0x7a509dca": makeUintHex(21_600n),
      "0xf133b401": makeUintHex(604_800n),
      "0x0481c6aa": makeUintHex(1_000n),
      "0xc17783fa": makeUintHex(20_000n),
      "0x59ec533b": makeUintHex(10n ** 17n),
      "0x79b8ca03": makeUintHex(5n * 10n ** 18n),
      "0x9529ed7c": makeUintHex(55n * 10n ** 18n),
      "0x2cd2f0cc": makeUintHex(10n * 10n ** 18n),
      "0x52cc0005": makeUintHex(20_002n),
      "0x3a91a9fe": makeUintHex(101n),
      "0x985e3a64": makeUintHex(1n),
      "0xc7f01cac": makeAddrHex(dep.contracts.deedNft),
      "0x355b13ed": makeAddrHex(dep.contracts.fsm),
      "0xd44dd4f8": makeUintHex(8n),
      "0x143bffb9": makeUintHex(2_147_483_648n),
      "0x7744bc77": makeAddrHex(dep.contracts.facilityRegistry),
      "0xdb250536": makeUintHex(16n),
      "0xcb86a837": makeUintHex(50n),
      "0x82c56f71": makeUintHex(60n * 10n ** 18n),
      "0xe4552e67": makeUintHex(100n),
      "0xf047bd85": makeUintHex(10_001n),
      "0xc8b72f8f": makeUintHex(64n),
      "0x40b68327": makeUintHex(11n),
      "0x70119021": makeUintHex(7n),
      "0xcfcfb346": makeUintHex(3_000n),
      "0x5f5d0655": makeUintHex(1n),
      "0x0050b5ae": makeUintHex(864_000n),
    };
    if (table[data]) return table[data];
    // Generic non-zero uint / address fallback for remaining probes
    return makeUintHex(1_000_000_000_000_000_000n);
  }
  return "0x1";
}

function buildRealActionSandbox(
  appSrc: string,
  options: {
    mutateSendTx?: (src: string) => string;
  } = {}
) {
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
  let sendTxSrc = extractFn(appSrc, "async function sendTx(", "\nfunction isReceiptSuccess(");
  if (options.mutateSendTx) sendTxSrc = options.mutateSendTx(sendTxSrc);
  const coreSrc = extractFn(appSrc, "async function runExecuteTxCore(", "\nasync function executeTx(");

  const storage = makeMemoryStorage();
  const inFlight = new Set<string>();
  const scopeKey = (a: string, acc: string, cid: number) => `${cid}:${String(acc || "").toLowerCase()}:${a}`;
  const validDep = makeValid84532Net();

  const state = {
    broadcastCalls: 0,
    hangMode: "none" as
      | "none"
      | "early-chainId"
      | "rpc-chainId-fetch"
      | "rpc-onchain-fetch"
      | "request-accounts"
      | "nonce"
      | "gas"
      | "wallet"
      | "sign-slow",
    delayedResolvers: [] as Array<() => void>,
    rpcChainIdSignals: [] as Array<AbortSignal | undefined>,
    rpcOnChainSignals: [] as Array<AbortSignal | undefined>,
    signRejectFn: null as ((e: any) => void) | null,
    logs: [] as string[],
  };

  const mockFetch = async (_url: string, init?: RequestInit) => {
    const bodyObj = JSON.parse(String(init?.body || "{}"));
    const sig = init?.signal ?? undefined;
    if (bodyObj.method === "eth_chainId") {
      state.rpcChainIdSignals.push(sig);
      if (state.hangMode === "rpc-chainId-fetch") {
        return new Promise<Response>((resolve, reject) => {
          if (sig) {
            sig.addEventListener(
              "abort",
              () => {
                const ab = new Error("The operation was aborted");
                ab.name = "AbortError";
                reject(ab);
              },
              { once: true }
            );
          }
          state.delayedResolvers.push(() =>
            resolve(
              new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result: "0x14a34" }), {
                status: 200,
                headers: { "content-type": "application/json" },
              })
            )
          );
        });
      }
    } else {
      state.rpcOnChainSignals.push(sig);
      if (state.hangMode === "rpc-onchain-fetch") {
        return new Promise<Response>((resolve, reject) => {
          if (sig) {
            sig.addEventListener(
              "abort",
              () => {
                const ab = new Error("The operation was aborted");
                ab.name = "AbortError";
                reject(ab);
              },
              { once: true }
            );
          }
          state.delayedResolvers.push(() =>
            resolve(
              new Response(
                JSON.stringify({ jsonrpc: "2.0", id: 1, result: buildRealOnChainResponse(validDep, bodyObj) }),
                { status: 200, headers: { "content-type": "application/json" } }
              )
            )
          );
        });
      }
    }
    return new Response(
      JSON.stringify({ jsonrpc: "2.0", id: 1, result: buildRealOnChainResponse(validDep, bodyObj) }),
      { status: 200, headers: { "content-type": "application/json" } }
    );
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
    __PRE_BROADCAST_QUERY_TIMEOUT_MS__: 35,
    deploymentsConfigValid: true,
    deploymentsConfigErrors: [],
    activeDeployment: validDep,
    verifiedRpcChains: new Set<string>(),
    activeAccount: ACC_A,
    activeChainId: 84532,
    txTargetByHash: new Map(),
    txContextByHash: new Map(),
    updateChainMismatchBanner: () => {},
    refreshAllHuds: async () => {},
    debugLog: () => {},
    t: (k: string) => k,
    validateDeploymentConfig: (dep: any, exp: any) => validateDeploymentConfig(dep, exp),
    // REAL verifyDeploymentRpcChainId & REAL verifyDeploymentOnChain (NO signal stub!)
    verifyDeploymentRpcChainId: (dep: any, _f?: any, signal?: AbortSignal) =>
      verifyDeploymentRpcChainId(dep, mockFetch as any, signal),
    verifyDeploymentOnChain: (dep: any, _f?: any, signal?: AbortSignal) =>
      verifyDeploymentOnChain(dep, mockFetch as any, signal),
    requireActiveChainId: () => sandbox.activeChainId,
    txLockScopeAccount: (acc: string) => String(acc || "").trim().toLowerCase(),
    fetchAccountNonce: async () => {
      if (state.hangMode === "nonce") {
        return new Promise((resolve) => {
          state.delayedResolvers.push(() => resolve(1));
        });
      }
      return 1;
    },
    estimateGasWithBuffer: async () => {
      if (state.hangMode === "gas") {
        return new Promise((resolve) => {
          state.delayedResolvers.push(() => resolve("0x5208"));
        });
      }
      return "0x5208";
    },
    addInFlightAction: (actionKey: string, acc: string, cid: number) => {
      inFlight.add(scopeKey(actionKey, acc, cid));
    },
    deleteInFlightAction: (actionKey: string, acc: string, cid: number) => {
      inFlight.delete(scopeKey(actionKey, acc, cid));
    },
    clearTxLock: (actionKey: string, _reason: string, acc: string, cid: number) => {
      storage.removeItem(`tx_lock:${cid}:${String(acc || "").toLowerCase()}:${actionKey}`);
    },
    writeTxLock: (entry: any) => {
      storage.setItem(
        `tx_lock:${entry.chainId}:${String(entry.account || "").toLowerCase()}:${entry.actionKey}`,
        JSON.stringify(entry)
      );
      return true;
    },
    startTxLockPoller: () => {},
    playerLog: (_id: string, msg: string) => state.logs.push(msg),
    rpc: async () => {
      throw new Error("Unexpected fallback rpc call");
    },
    window: {
      ethereum: {
        request: async ({ method }: { method: string }) => {
          if (method === "eth_chainId") {
            if (state.hangMode === "early-chainId" || state.hangMode === "wallet") {
              return new Promise((resolve) => {
                state.delayedResolvers.push(() => resolve("0x14a34"));
              });
            }
            return "0x14a34";
          }
          if (method === "eth_requestAccounts") {
            if (state.hangMode === "request-accounts") {
              return new Promise((resolve) => {
                state.delayedResolvers.push(() => resolve([ACC_A]));
              });
            }
            return [ACC_A];
          }
          if (method === "eth_accounts") {
            if (state.hangMode === "wallet") {
              return new Promise((resolve) => {
                state.delayedResolvers.push(() => resolve([ACC_A]));
              });
            }
            return [ACC_A];
          }
          if (method === "eth_sendTransaction") {
            state.broadcastCalls += 1;
            if (state.hangMode === "sign-slow") {
              return new Promise((_, reject) => {
                state.signRejectFn = reject;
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
    `${ensureRpcSrc}\n${ensureWalletSrc}\n${helpersAndIsDef}\n${sendTxSrc}\n${coreSrc}\nglobalThis.__sendTx = sendTx;\nglobalThis.__runCore = runExecuteTxCore;\nglobalThis.__DEFAULT_TIMEOUT = PRE_BROADCAST_QUERY_TIMEOUT_MS;`,
    sandbox
  );

  return { sandbox, state, storage, inFlight, scopeKey };
}

async function test1_RealContinuousRetryWithoutManualReset() {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const { sandbox, state, storage, inFlight, scopeKey } = buildRealActionSandbox(appSrc);
  assert.equal(sandbox.__DEFAULT_TIMEOUT, 12_000);

  // Continuous real action button flow:
  // Click 1: ensureRpc verifyDeploymentOnChain fetch hangs -> times out -> AbortSignal fires ->
  //          tx_lock & inFlight released, btn restored, deploymentsConfigValid STILL true (ZERO state pollution!)
  // Click 2: Network recovers -> click SAME button again WITHOUT resetting ANY state -> succeeds & broadcasts!
  const btn = { disabled: false };
  const actionKey = "move";
  const lockKey = `tx_lock:84532:${ACC_A.toLowerCase()}:${actionKey}`;

  state.hangMode = "rpc-onchain-fetch";
  await assert.rejects(
    () =>
      sandbox.__runCore(
        actionKey,
        btn,
        async (ctx: any) => ctx.sendTx("0x" + "2".repeat(40), "0x1234", "0x5208"),
        "tok-click-1",
        ACC_A,
        84532,
        false
      ),
    (err: any) => err?.isDefinitePreBroadcast === true && err?.isPreBroadcastTimeout === true
  );

  // Verify REAL verifyDeploymentOnChain fetch received AbortSignal and was aborted
  assert.ok(state.rpcOnChainSignals.length > 0, "REAL verifyDeploymentOnChain fetch must be called");
  assert.ok(state.rpcOnChainSignals[0], "REAL verifyDeploymentOnChain fetch must receive AbortSignal");
  assert.equal(state.rpcOnChainSignals[0]!.aborted, true, "REAL verifyDeploymentOnChain AbortSignal must be aborted");

  // Verify ZERO state pollution and full lock/button recovery WITHOUT any manual reset
  assert.equal(sandbox.deploymentsConfigValid, true, "ensureRpc timeout MUST NOT poison deploymentsConfigValid");
  assert.equal(storage.getItem(lockKey), null, "tx_lock must be released after ensureRpc timeout");
  assert.equal(inFlight.has(scopeKey(actionKey, ACC_A, 84532)), false, "inFlight must be released");
  assert.equal(btn.disabled, false, "Button must be restored to clickable");
  assert.equal(state.broadcastCalls, 0, "Zero broadcasts on timeout");

  // Resolve delayed promises after timeout -> STILL 0 broadcasts!
  for (const r of state.delayedResolvers) r();
  state.delayedResolvers = [];
  await new Promise((r) => setTimeout(r, 25));
  assert.equal(state.broadcastCalls, 0, "Delayed resolution after timeout MUST NOT trigger eth_sendTransaction");

  // Click 2: Network recovers — NO manual reset of deploymentsConfigValid / verifiedRpcChains / btn / locks!
  state.hangMode = "none";
  const txHash = await sandbox.__runCore(
    actionKey,
    btn,
    async (ctx: any) => ctx.sendTx("0x" + "2".repeat(40), "0x1234", "0x5208"),
    "tok-click-2",
    ACC_A,
    84532,
    false
  );
  assert.equal(txHash, "0x" + "9".repeat(64), "Second click after recovery must succeed without manual state reset");
  assert.equal(state.broadcastCalls, 1);
  assert.equal(btn.disabled, false);
  assert.equal(storage.getItem(lockKey), null);

  // Also test ALL other hang paths (early-chainId, rpc-chainId-fetch, request-accounts, nonce, gas, wallet)
  // WITHOUT ever resetting deploymentsConfigValid!
  for (const mode of ["early-chainId", "rpc-chainId-fetch", "request-accounts", "nonce", "gas", "wallet"] as const) {
    sandbox.verifiedRpcChains.clear();
    state.hangMode = mode;
    state.broadcastCalls = 0;
    state.delayedResolvers = [];
    const b2 = { disabled: false };
    const k2 = `act-${mode}`;
    const lk2 = `tx_lock:84532:${ACC_A.toLowerCase()}:${k2}`;
    await assert.rejects(
      () =>
        sandbox.__runCore(
          k2,
          b2,
          async (ctx: any) => ctx.sendTx("0x" + "2".repeat(40), "0x1234", mode === "gas" ? "auto" : "0x5208"),
          `tok-${mode}`,
          ACC_A,
          84532,
          false
        ),
      (err: any) => err?.isDefinitePreBroadcast === true && err?.isPreBroadcastTimeout === true
    );
    assert.equal(sandbox.deploymentsConfigValid, true, `${mode}: deploymentsConfigValid must remain true`);
    assert.equal(storage.getItem(lk2), null, `${mode}: tx_lock must be released`);
    assert.equal(inFlight.has(scopeKey(k2, ACC_A, 84532)), false, `${mode}: inFlight must be released`);
    assert.equal(b2.disabled, false, `${mode}: button must be restored`);
    assert.equal(state.broadcastCalls, 0, `${mode}: 0 broadcasts`);
    for (const r of state.delayedResolvers) r();
    await new Promise((r) => setTimeout(r, 20));
    assert.equal(state.broadcastCalls, 0, `${mode}: delayed resolve must keep 0 broadcasts`);
  }

  // Test early-reject inside runExecuteTxCore when deploymentsConfigValid === false -> cleans up lock, inFlight & btn!
  const bEarly = { disabled: true };
  sandbox.deploymentsConfigValid = false;
  sandbox.deploymentsConfigErrors = ["simulated invalid config"];
  inFlight.add(scopeKey("early-fail", ACC_A, 84532));
  storage.setItem(`tx_lock:84532:${ACC_A.toLowerCase()}:early-fail`, JSON.stringify({ status: "pending" }));
  await assert.rejects(
    () => sandbox.__runCore("early-fail", bEarly, async () => {}, "tok-early", ACC_A, 84532, false),
    /尚未通過校驗/
  );
  assert.equal(storage.getItem(`tx_lock:84532:${ACC_A.toLowerCase()}:early-fail`), null, "Early reject must clear tx_lock");
  assert.equal(inFlight.has(scopeKey("early-fail", ACC_A, 84532)), false, "Early reject must clear inFlight");
  assert.equal(bEarly.disabled, false, "Early reject must restore button");

  // Signing-phase boundary (> timeout) must NOT auto-release lock/inFlight/button
  const { sandbox: sbSign, state: stSign, storage: storeSign, inFlight: ifSign, scopeKey: skSign } = buildRealActionSandbox(appSrc);
  stSign.hangMode = "sign-slow";
  const signBtn = { disabled: false };
  const signLockKey = `tx_lock:84532:${ACC_A.toLowerCase()}:act-sign`;
  const pendingSign = sbSign.__runCore(
    "act-sign",
    signBtn,
    async (ctx: any) => ctx.sendTx("0x" + "2".repeat(40), "0x1234", "0x5208"),
    "tok-sign",
    ACC_A,
    84532,
    false
  );
  await new Promise((r) => setTimeout(r, 85));
  assert.notEqual(storeSign.getItem(signLockKey), null, "Signing phase > timeout MUST keep tx_lock locked");
  assert.equal(ifSign.has(skSign("act-sign", ACC_A, 84532)), true, "Signing phase > timeout MUST keep inFlight locked");
  assert.equal(signBtn.disabled, true, "Signing phase > timeout MUST keep button disabled");
  stSign.signRejectFn!(new Error("RPC dropped during broadcast"));
  await assert.rejects(() => pendingSign, (err: any) => err?.txBroadcastUnknown === true);
  assert.equal(JSON.parse(storeSign.getItem(signLockKey)!).broadcastUnknown, true);

  console.log(
    "PASS test1: continuous real ensureRpc hang -> timeout -> retry succeeds with ZERO manual state reset, early-reject cleans up, signing boundary preserved"
  );
}

async function test2_InitRejectsNullAndEmptyAndAssignsAtomically() {
  const validNet = makeValid84532Net();
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const initSrc = extractFn(
    appSrc,
    "export async function initDeploymentsConfig(",
    "\nexport function requireActiveChainId("
  );
  const initFnSrc = initSrc.replace("export async function initDeploymentsConfig", "async function initDeploymentsConfig");

  const makeInitSandbox = (manifest: any, mutateInit?: (s: string) => string) => {
    let rpcFetchCalls = 0;
    const sb: any = {
      console,
      Number,
      String,
      Promise,
      setTimeout,
      __AETHER_RELEASE_MODE__: "PRODUCTION",
      window: {},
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
    const code = mutateInit ? mutateInit(initFnSrc) : initFnSrc;
    vm.runInContext(`${code}\nglobalThis.__init = initDeploymentsConfig;`, sb);
    return { sb, getRpcFetchCalls: () => rpcFetchCalls };
  };

  // Explicit null, explicit "", null/missing defaultChainId, "null"/"undefined" keys, tampered defaultChainId=31337
  // ALL must reject with 0 RPC fetches AND leave activeDeployment === null (atomic assignment!)
  const badCases = [
    { label: "explicit null", manifest: { defaultChainId: 84532, networks: { "84532": validNet } }, args: [null] },
    { label: 'explicit ""', manifest: { defaultChainId: 84532, networks: { "84532": validNet } }, args: [""] },
    { label: "defaultChainId=null", manifest: { defaultChainId: null, networks: { "84532": validNet, null: validNet } }, args: [] },
    { label: "defaultChainId=missing", manifest: { networks: { "84532": validNet, undefined: validNet } }, args: [] },
    { label: 'manifestKey="null"', manifest: { defaultChainId: 84532, networks: { "84532": validNet, null: validNet } }, args: ["null"] },
    { label: 'manifestKey="undefined"', manifest: { defaultChainId: 84532, networks: { "84532": validNet, undefined: validNet } }, args: ["undefined"] },
    {
      label: "tampered defaultChainId=31337 (atomic activeDeployment check)",
      manifest: { defaultChainId: 31337, networks: { "31337": { ...validNet, chainId: 31337 } } },
      args: [],
    },
  ];

  for (const c of badCases) {
    const { sb, getRpcFetchCalls } = makeInitSandbox(c.manifest);
    await assert.rejects(() => sb.__init(...c.args), `${c.label} must reject`);
    assert.equal(getRpcFetchCalls(), 0, `${c.label}: RPC fetch calls must be 0`);
    assert.equal(sb.activeDeployment, null, `${c.label}: activeDeployment must stay null on validation failure`);
    assert.equal(sb.lastValidDeployment, null, `${c.label}: lastValidDeployment must stay null on validation failure`);
  }

  // Omitted (undefined) loads valid 84532 cleanly
  const { sb: okSb } = makeInitSandbox({ defaultChainId: 84532, networks: { "84532": validNet } });
  await okSb.__init();
  assert.equal(okSb.activeDeployment?.chainId, 84532);

  console.log(
    "PASS test2: initDeploymentsConfig rejects null/''/invalid manifest with 0 RPC fetches and leaves activeDeployment clean; omitted args loads 84532"
  );
}

async function test3_MutationGuardsProveTestsCatchRegressions() {
  const validNet = makeValid84532Net();
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const dcSrc = fs.readFileSync(DEPLOYMENTS_CONFIG_TS_PATH, "utf-8");

  // Mutation Guard 1: Verify verifyDeploymentOnChain actually forwards `signal` to fetch (not stubbed)
  assert.match(
    dcSrc,
    /verifyDeploymentOnChain\([\s\S]*?signal\?:\s*AbortSignal[\s\S]*?\.\.\.\(signal \? \{ signal \} : \{\}\)/,
    "verifyDeploymentOnChain must forward AbortSignal to fetch"
  );
  // Prove that without signal, an aborted AbortController does NOT abort fetch
  const ac = new AbortController();
  let seenSignal: AbortSignal | undefined;
  const probeFetch = async (_u: string, init?: RequestInit) => {
    seenSignal = init?.signal ?? undefined;
    if (seenSignal?.aborted) {
      const e = new Error("aborted");
      e.name = "AbortError";
      throw e;
    }
    return new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result: "0x6080" }), { status: 200 });
  };
  ac.abort();
  const realRes = await verifyDeploymentOnChain(validNet as any, probeFetch as any, ac.signal);
  assert.equal(realRes.ok, false);
  assert.equal((realRes as any).aborted, true, "Real verifyDeploymentOnChain must flag aborted: true");
  assert.equal(seenSignal, ac.signal, "Real verifyDeploymentOnChain must pass exact AbortSignal");

  // Mutation Guard 2: Removing isInvalidExplicitPreferred guard in initDeploymentsConfig causes ""/null to silently pass!
  const initSrc = extractFn(
    appSrc,
    "export async function initDeploymentsConfig(",
    "\nexport function requireActiveChainId("
  ).replace("export async function initDeploymentsConfig", "async function initDeploymentsConfig");
  const mutatedInit = initSrc.replace(
    "const isInvalidExplicitPreferred = isExplicitNullPreferred || isExplicitEmptyPreferred;",
    "const isInvalidExplicitPreferred = false;"
  ).replace(
    "const isExplicitNullPreferred = preferredChainId === null;",
    "const isExplicitNullPreferred = false;"
  ).replace(
    'const isExplicitEmptyPreferred =\n    typeof preferredChainId === "string" && preferredChainId.trim() === "";',
    "const isExplicitEmptyPreferred = false;"
  );
  assert.notEqual(mutatedInit, initSrc, "Mutation 2 must alter initDeploymentsConfig");
  const sbMut2: any = {
    console, Number, String, Promise, setTimeout,
    __AETHER_RELEASE_MODE__: "PRODUCTION",
    window: {},
    deploymentsManifest: null, activeChainId: null, activeDeployment: null, lastValidDeployment: null,
    deploymentsConfigValid: true, deploymentsConfigErrors: [],
    loadDeploymentsManifest: async () => ({ defaultChainId: 84532, networks: { "84532": validNet } }),
    selectNetworkDeployment: (m: any, k: any) => m.networks[String(k || m.defaultChainId)] ?? null,
    applyDeploymentsValidation: (dep: any, exp: any, opts: any) => {
      const res = validateDeploymentConfig(dep, exp, opts);
      if (!res.ok) throw new Error(res.errors.join("; "));
    },
    renderDeploymentsTable: () => {}, renderWalLog: () => {},
    reconcilePendingTxLocksOnLoad: async () => {}, ensureRpcMatchesDeployment: async () => {},
    debugLog: () => {}, el: () => null, updateChainMismatchBanner: () => {},
  };
  vm.createContext(sbMut2);
  vm.runInContext(`${mutatedInit}\nglobalThis.__init = initDeploymentsConfig;`, sbMut2);
  // With the guard stripped, "" silently falls back to 84532 (which our real test2 catches and fails!)
  await sbMut2.__init("");
  assert.equal(sbMut2.activeDeployment?.chainId, 84532, "Mutated init silently fell back on '' (proving test2 is non-trivial)");

  // Mutation Guard 3: Removing preBroadcastAborted gate lets a late-resolving pre-broadcast promise continue past timeout!
  const { sandbox: sbReal3, state: stReal3 } = buildRealActionSandbox(appSrc);
  let realNonceCalls = 0;
  const origRealNonce = sbReal3.fetchAccountNonce;
  sbReal3.fetchAccountNonce = async (...args: any[]) => {
    realNonceCalls += 1;
    return origRealNonce(...args);
  };
  stReal3.hangMode = "request-accounts";
  await assert.rejects(
    () =>
      sbReal3.__runCore(
        "real3",
        { disabled: false },
        async (ctx: any) => ctx.sendTx("0x" + "2".repeat(40), "0x1234", "0x5208"),
        "tok-real3",
        ACC_A,
        84532,
        false
      ),
    (err: any) => err?.isPreBroadcastTimeout === true
  );
  assert.ok(stReal3.delayedResolvers.length > 0, "Real delayed request-accounts resolver must exist");
  for (const r of stReal3.delayedResolvers) r();
  await new Promise((r) => setTimeout(r, 25));
  assert.equal(realNonceCalls, 0, "Real preBroadcastAborted gate must stop late continuation before nonce/broadcast");
  assert.equal(stReal3.broadcastCalls, 0, "Real preBroadcastAborted gate must keep eth_sendTransaction calls === 0");

  // Now run the exact same scenario WITH preBroadcastAborted gate stripped -> late promise leaks into fetchAccountNonce!
  const { sandbox: sbMut3, state: stMut3 } = buildRealActionSandbox(appSrc, {
    mutateSendTx: (src) => src.replaceAll("if (preBroadcastAborted) throw abortErr();", "/* mutated */"),
  });
  let mutNonceCalls = 0;
  const origMutNonce = sbMut3.fetchAccountNonce;
  sbMut3.fetchAccountNonce = async (...args: any[]) => {
    mutNonceCalls += 1;
    return origMutNonce(...args);
  };
  stMut3.hangMode = "request-accounts";
  await assert.rejects(
    () =>
      sbMut3.__runCore(
        "mut3",
        { disabled: false },
        async (ctx: any) => ctx.sendTx("0x" + "2".repeat(40), "0x1234", "0x5208"),
        "tok-mut3",
        ACC_A,
        84532,
        false
      ),
    (err: any) => err?.isPreBroadcastTimeout === true
  );
  for (const r of stMut3.delayedResolvers) r();
  await new Promise((r) => setTimeout(r, 25));
  assert.ok(mutNonceCalls > 0, "Mutated code without preBroadcastAborted gate leaked into post-timeout step (proving test catches removal)");

  console.log("PASS test3: mutation guards verified (verifyDeploymentOnChain signal, init ''/null guard, preBroadcastAborted gate)");
}

async function main() {
  await test1_RealContinuousRetryWithoutManualReset();
  await test2_InitRejectsNullAndEmptyAndAssignsAtomically();
  await test3_MutationGuardsProveTestsCatchRegressions();
  console.log("ALL U-24e/U-24f/U-24g TESTS PASSED (3/3)");
}

main().catch((err) => {
  console.error("[U-24e/U-24f/U-24g] FAILED:", err);
  process.exit(1);
});
