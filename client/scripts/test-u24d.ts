import { webcrypto } from "node:crypto";
if (!globalThis.crypto) {
  (globalThis as any).crypto = webcrypto;
}

import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import vm from "node:vm";

import { exportEncryptedSaltVault } from "../src/salt-vault.ts";
import {
  PINNED_84532_CORE_ANCHORS,
  PINNED_84532_FROM_BLOCK,
  validateDeploymentConfig,
} from "../src/u08/deployments-config.ts";
import { REQUIRED_CONTRACT_KEYS, verifyReleaseGate } from "./release-gate.mjs";

const APP_JS_PATH = path.resolve(process.cwd(), "web/app.js");
const ACC_A = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const ACC_B = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";
const ZERO_ADDR = "0x0000000000000000000000000000000000000000";
const ZERO_ADDR_MIXED = "0x0000000000000000000000000000000000000000".replace("0x", "0X");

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
    _map: m,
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

async function test1_UnhandledAccountAndChainSwitchRace() {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const isDefiniteSrc = extractFn(appSrc, "const PRE_BROADCAST_QUERY_TIMEOUT_MS =", "\nasync function sendTx(");
  const sendTxSrc = extractFn(appSrc, "async function sendTx(", "\nfunction isReceiptSuccess(");

  const storage = makeMemoryStorage();
  const clearedLocks: any[] = [];
  const writtenLocks: any[] = [];
  let walletAccounts = [ACC_A];
  let walletChainHex = "0x14a34"; // 84532
  let broadcastCalls = 0;
  let preQueryShouldThrow = false;
  let onNonceQuery: (() => void) | null = null;
  let nextSendError: any = null;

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
      if (onNonceQuery) onNonceQuery();
      return 7;
    },
    estimateGasWithBuffer: async () => "0x5208",
    clearTxLock: (actionKey: string, reason: string, acc: string, cid: number, tok: string) => {
      clearedLocks.push({ actionKey, reason, acc, cid, tok });
      storage.removeItem(`tx_lock:${cid}:${String(acc).toLowerCase()}:${actionKey}`);
    },
    writeTxLock: (entry: any) => {
      writtenLocks.push(entry);
      storage.setItem(`tx_lock:${entry.chainId}:${String(entry.account).toLowerCase()}:${entry.actionKey}`, JSON.stringify(entry));
    },
    startTxLockPoller: () => {},
    playerLog: () => {},
    rpc: async () => {
      throw new Error("Unexpected fallback rpc call");
    },
    window: {
      ethereum: {
        request: async ({ method }: { method: string }) => {
          if (method === "eth_requestAccounts") return [ACC_A];
          if (method === "eth_accounts") {
            if (preQueryShouldThrow) throw new Error("wallet eth_accounts timed out");
            return [...walletAccounts];
          }
          if (method === "eth_chainId") {
            if (preQueryShouldThrow) throw new Error("wallet eth_chainId timed out");
            return walletChainHex;
          }
          if (method === "eth_sendTransaction") {
            broadcastCalls += 1;
            if (nextSendError) throw nextSendError;
            return "0x" + "1".repeat(64);
          }
          throw new Error(`Unexpected wallet method: ${method}`);
        },
      },
    },
  };

  vm.createContext(sandbox);
  vm.runInContext(`${isDefiniteSrc}\n${sendTxSrc}\nglobalThis.__isDef = isDefinitePreBroadcastError;\nglobalThis.__sendTx = sendTx;`, sandbox);

  // 1a. Unhandled account switch during query phase (activeAccount STILL ACC_A!)
  const ctxA = { actionKey: "move", account: ACC_A, chainId: 84532, ownerToken: "tok-a1" };
  sandbox.writeTxLock({ actionKey: "move", account: ACC_A, chainId: 84532, ownerToken: "tok-a1", status: "pending" });
  onNonceQuery = () => {
    walletAccounts = [ACC_B]; // wallet switched WITHOUT firing accountsChanged!
  };
  await assert.rejects(() => sandbox.__sendTx("0x" + "2".repeat(40), "0x1234", "0x5208", ctxA), /帳號已切換|中斷/);
  assert.equal(broadcastCalls, 0, "Zero broadcasts allowed on unhandled account switch");
  assert.equal(storage.getItem(`tx_lock:84532:${ACC_A.toLowerCase()}:move`), null, "No orphan A lock after unhandled account switch");

  // Retry after switching back to A succeeds cleanly
  walletAccounts = [ACC_A];
  onNonceQuery = null;
  const retryHash = await sandbox.__sendTx("0x" + "2".repeat(40), "0x1234", "0x5208", ctxA);
  assert.equal(retryHash, "0x" + "1".repeat(64));
  assert.equal(broadcastCalls, 1);

  // 1b. Unhandled chain switch during query phase (activeChainId STILL 84532!)
  broadcastCalls = 0;
  clearedLocks.length = 0;
  sandbox.writeTxLock({ actionKey: "harvest", account: ACC_A, chainId: 84532, ownerToken: "tok-c1", status: "pending" });
  onNonceQuery = () => {
    walletChainHex = "0x7a69"; // 31337, WITHOUT firing chainChanged!
  };
  const ctxC = { actionKey: "harvest", account: ACC_A, chainId: 84532, ownerToken: "tok-c1" };
  await assert.rejects(() => sandbox.__sendTx("0x" + "2".repeat(40), "0x1234", "0x5208", ctxC), /網路已切換/);
  assert.equal(broadcastCalls, 0, "Zero broadcasts allowed on unhandled chain switch");
  assert.equal(storage.getItem(`tx_lock:84532:${ACC_A.toLowerCase()}:harvest`), null, "No orphan lock after unhandled chain switch");

  // 1c. Pre-broadcast query throws/times out -> definite pre-broadcast, lock released, NOT broadcastUnknown
  walletChainHex = "0x14a34";
  onNonceQuery = null;
  preQueryShouldThrow = true;
  writtenLocks.length = 0;
  sandbox.writeTxLock({ actionKey: "dock", account: ACC_A, chainId: 84532, ownerToken: "tok-q1", status: "pending" });
  const ctxQ = { actionKey: "dock", account: ACC_A, chainId: 84532, ownerToken: "tok-q1" };
  await assert.rejects(() => sandbox.__sendTx("0x" + "2".repeat(40), "0x1234", "0x5208", ctxQ), (err: any) => {
    return err?.isDefinitePreBroadcast === true;
  });
  assert.equal(broadcastCalls, 0);
  assert.equal(storage.getItem(`tx_lock:84532:${ACC_A.toLowerCase()}:dock`), null, "Pre-broadcast query failure must release lock");
  assert.ok(!writtenLocks.some((l) => l.broadcastUnknown === true), "Pre-broadcast query failure must NOT enter broadcastUnknown");

  // 1d. Error classification (4100, 4901, from/chain mismatch, 4001) vs unknown error
  preQueryShouldThrow = false;
  assert.equal(sandbox.__isDef({ code: 4100, message: "Unauthorized" }), true);
  assert.equal(sandbox.__isDef({ code: 4901, message: "Chain disconnected" }), true);
  assert.equal(sandbox.__isDef({ message: "from address mismatch" }), true);
  assert.equal(sandbox.__isDef({ message: "chain ID mismatch" }), true);
  assert.equal(sandbox.__isDef({ code: 4001, message: "User rejected" }), true);
  assert.equal(sandbox.__isDef({ message: "RPC request timed out" }), false);

  // 4100 thrown by eth_sendTransaction releases lock & does NOT mark broadcastUnknown
  writtenLocks.length = 0;
  sandbox.writeTxLock({ actionKey: "refuel", account: ACC_A, chainId: 84532, ownerToken: "tok-4100", status: "pending" });
  nextSendError = Object.assign(new Error("Unauthorized account"), { code: 4100 });
  const ctx4100 = { actionKey: "refuel", account: ACC_A, chainId: 84532, ownerToken: "tok-4100" };
  await assert.rejects(() => sandbox.__sendTx("0x" + "2".repeat(40), "0x1234", "0x5208", ctx4100), /Unauthorized/);
  assert.equal(storage.getItem(`tx_lock:84532:${ACC_A.toLowerCase()}:refuel`), null, "4100 must release lock");
  assert.ok(!writtenLocks.some((l) => l.broadcastUnknown === true), "4100 must NOT enter broadcastUnknown");

  console.log("PASS test1: unhandled account/chain switch race, pre-query failure, and 4100/4901/mismatch error handling");
}

async function test2_CopySaltBackupGuardsAndAccountSwitchClear() {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf-8");
  const resetSrc = extractFn(appSrc, "function resetAccountSession(", "\nconst resetAccountScopedState =");
  const copySrc = extractFn(appSrc, 'if (el("btnCopySalt")) {', '\nif (el("btnImportSaltFile")');

  const elements: Record<string, any> = {
    saltBackupJson: { value: "" },
    saltVaultLog: { textContent: "" },
    btnCopySalt: { onclick: null },
  };
  let copiedText: string | null = null;
  const sessionStorage = makeMemoryStorage();

  const sandbox: any = {
    console,
    JSON,
    String,
    Object,
    RegExp,
    activeAccount: ACC_A,
    el: (id: string) => elements[id] || null,
    navigator: {
      clipboard: {
        writeText: async (t: string) => {
          copiedText = t;
        },
      },
    },
    inMemoryFleetSecrets: new Map(),
    eip712SaltSession: { clearSession: () => {} },
    coordWal: { clearMemory: () => {} },
    cachedMothballState: {},
    bridgeHudState: {},
    renderBridgeHud: () => {},
    DEFAULT_NEWBIE_ORBIT_SECONDS: 0,
    newbieOrbitRemainingSeconds: 0,
    ACCOUNT_SCOPED_FLEET_INPUTS: [],
    cachedMarketOrders: new Map(),
    renderWalLog: () => {},
    transitCountdownTimer: null,
    window: { sessionStorage },
  };

  vm.createContext(sandbox);
  vm.runInContext(`${resetSrc}\n${copySrc}\nglobalThis.__reset = resetAccountSession;`, sandbox);

  const backupA = await exportEncryptedSaltVault({ [`${ACC_A.toLowerCase()}:1`]: { salt: "0x1", x: 1, y: 2, z: 3 } }, "strong-pass", ACC_A);

  // Zero addresses rejected
  elements.saltBackupJson.value = backupA;
  for (const zero of [ZERO_ADDR, ZERO_ADDR_MIXED]) {
    sandbox.activeAccount = zero;
    copiedText = null;
    await elements.btnCopySalt.onclick();
    assert.equal(copiedText, null, `Zero address ${zero} must not copy backup`);
    assert.match(elements.saltVaultLog.textContent, /零地址|禁止/);
  }

  // Normal account A can copy its own backup
  sandbox.activeAccount = ACC_A;
  copiedText = null;
  await elements.btnCopySalt.onclick();
  assert.equal(copiedText, backupA, "Account A should copy its own backup");

  // Switching to B clears saltBackupJson textbox
  sandbox.__reset(ACC_B);
  assert.equal(elements.saltBackupJson.value, "", "resetAccountSession(B) must clear saltBackupJson");

  // Even if B manually pastes A's backup, B cannot copy A's backup
  elements.saltBackupJson.value = backupA;
  copiedText = null;
  await elements.btnCopySalt.onclick();
  assert.equal(copiedText, null, "Account B must not copy Account A backup");
  assert.match(elements.saltVaultLog.textContent, /不符|禁止/);

  console.log("PASS test2: zero-address copy rejected, switch clears saltBackupJson, B blocked from copying A backup, A works");
}

async function test3_ReleaseGateStrictNumericChainId() {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "u24d-rg-"));
  const writeManifest = (chainIdVal: any, omit = false) => {
    const net: any = makeValid84532Net();
    if (omit) delete net.chainId;
    else net.chainId = chainIdVal;
    const manifest = { defaultChainId: 84532, networks: { "84532": net } };
    const p = path.join(tmpDir, "deployments.json");
    fs.writeFileSync(p, JSON.stringify(manifest), "utf-8");
    return p;
  };

  for (const bad of [
    { label: "31337", val: 31337, omit: false },
    { label: "1", val: 1, omit: false },
    { label: "missing", val: undefined, omit: true },
    { label: '"84532" string', val: "84532", omit: false },
  ]) {
    let rpcCalls = 0;
    const fetchMock = async () => {
      rpcCalls += 1;
      throw new Error("RPC should not have been called");
    };
    const p = writeManifest(bad.val, bad.omit);
    await assert.rejects(
      () => verifyReleaseGate({ deploymentsPath: p, env: {}, fetchImpl: fetchMock as any, stage: "test" }),
      /numeric net\.chainId === 84532/
    );
    assert.equal(rpcCalls, 0, `Bad chainId (${bad.label}) must fail BEFORE any RPC call`);
  }

  // Valid numeric 84532 passes pre-RPC chainId validation and proceeds to RPC call
  let validRpcCalls = 0;
  const pOk = writeManifest(84532, false);
  await assert.rejects(
    () =>
      verifyReleaseGate({
        deploymentsPath: pOk,
        env: {},
        fetchImpl: (async () => {
          validRpcCalls += 1;
          throw new Error("REACHED_RPC");
        }) as any,
        stage: "test",
      }),
    /REACHED_RPC/
  );
  assert.equal(validRpcCalls, 1, "Valid numeric 84532 must pass pre-RPC check and reach RPC");

  fs.rmSync(tmpDir, { recursive: true, force: true });
  console.log("PASS test3: release-gate rejects 31337 / 1 / missing / string '84532' before RPC and allows numeric 84532");
}

async function test4_WalletlessBootRuntimeAnchorValidation() {
  // 4a. No wallet connected, manifestKey="84532", net.chainId downgraded to 31337
  const downgradedNet: any = makeValid84532Net();
  downgradedNet.chainId = 31337;
  const r1 = validateDeploymentConfig(downgradedNet, null, {
    manifestKey: "84532",
    defaultChainId: 84532,
    isProductionBundle: true,
  });
  assert.equal(r1.ok, false, "Downgraded 84532 entry must fail without wallet");
  if (!r1.ok) {
    assert.ok(r1.errors.some((e) => /manifest key|降級|84532/.test(e)));
  }

  // 4b. No wallet connected, production bundle with defaultChainId tampered to 31337
  const localNet: any = makeValid84532Net();
  localNet.chainId = 31337;
  localNet.rpc = "http://127.0.0.1:8545";
  const r2 = validateDeploymentConfig(localNet, null, {
    manifestKey: "31337",
    defaultChainId: 31337,
    isProductionBundle: true,
  });
  assert.equal(r2.ok, false, "Production bundle with tampered defaultChainId=31337 must fail without wallet");
  if (!r2.ok) {
    assert.ok(r2.errors.some((e) => /defaultChainId|84532/.test(e)));
  }

  // 4c. Normal valid 84532 manifest with no wallet connected passes
  const validNet: any = makeValid84532Net();
  const r3 = validateDeploymentConfig(validNet, null, {
    manifestKey: "84532",
    defaultChainId: 84532,
    isProductionBundle: true,
  });
  assert.equal(r3.ok, true, "Normal valid 84532 manifest must load cleanly without wallet");

  console.log("PASS test4: walletless boot rejects downgraded 84532 entry and tampered defaultChainId, accepts valid 84532");
}

async function main() {
  await test1_UnhandledAccountAndChainSwitchRace();
  await test2_CopySaltBackupGuardsAndAccountSwitchClear();
  await test3_ReleaseGateStrictNumericChainId();
  await test4_WalletlessBootRuntimeAnchorValidation();
  console.log("ALL U-24d TESTS PASSED (4/4)");
}

main().catch((err) => {
  console.error("[U-24d] FAILED:", err);
  process.exit(1);
});
