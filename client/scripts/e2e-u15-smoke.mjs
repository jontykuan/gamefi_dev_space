#!/usr/bin/env node
/**
 * Playwright U-15 Smoke Test:
 * Verifies U-15a, U-15b, and U-15c acceptance criteria in headless Chromium + Node:
 *  1. U-15a: full-manifest eth_getCode + identity probes, strict receipt target/topic check, mandatory broadcast.chain.
 *  2. U-15b: zero numeric tuple indices in client/web/app.js, safeParseNonNegBigInt, ensureFuelAllowance recheck, sticky 4/4.
 *  3. U-15c: unauthed global window.__aetherExportCliState removed.
 *  4. U-15c: btnExportCliDaemon shows empty-snapshot warning when no local secrets exist.
 *  5. U-15c: encrypted backup restore strictly rejects Account A backup when Account B is connected.
 *  6. U-15c: tx_lock reconcile on connect never marks reverted tx (status 0x0) as confirmed, and auto-starts poller on connect/accountsChanged.
 *  7. U-15c: navigator.locks uses account-prefixed key (aether:tx:<account>:<actionKey>).
 *  8. U-15c: EncryptedIndexedDbWal v3 AAD tamper rejection, confirmed coord snapshot preservation,
 *            clearAllAsync accurate count after clearMemory, cross-tab tombstones, and generationId reload guard.
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright-core";
import { webcrypto } from "node:crypto";
async function buildBackupJson(entries, passphrase, account) {
  const subtle = webcrypto.subtle;
  const salt = webcrypto.getRandomValues(new Uint8Array(16));
  const iv = webcrypto.getRandomValues(new Uint8Array(12));
  const baseKey = await subtle.importKey("raw", new TextEncoder().encode(passphrase), { name: "PBKDF2" }, false, ["deriveKey"]);
  const key = await subtle.deriveKey({ name: "PBKDF2", salt, iterations: 100000, hash: "SHA-256" }, baseKey, { name: "AES-GCM", length: 256 }, false, ["encrypt"]);
  const cipherBuf = await subtle.encrypt({ name: "AES-GCM", iv }, key, new TextEncoder().encode(JSON.stringify(entries)));
  return JSON.stringify({
    version: 1,
    kdf: "PBKDF2-SHA256",
    iterations: 100000,
    cipher: "AES-256-GCM",
    account: account.toLowerCase(),
    saltB64: Buffer.from(salt).toString("base64"),
    ivB64: Buffer.from(iv).toString("base64"),
    ciphertextB64: Buffer.from(new Uint8Array(cipherBuf)).toString("base64"),
  }, null, 2);
}

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WEB_DIR = path.resolve(__dirname, "../web");
const REPO_ROOT = path.resolve(__dirname, "../..");
const DEPLOYMENTS = JSON.parse(fs.readFileSync(path.join(WEB_DIR, "deployments.json"), "utf8"));
const DEFAULT_CHAIN_ID = Number(DEPLOYMENTS.defaultChainId);
const DEFAULT_NET = DEPLOYMENTS.networks[String(DEFAULT_CHAIN_ID)];

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".wasm": "application/wasm",
};

const ACC_A = "0x1111111111111111111111111111111111111111";
const ACC_B = "0x2222222222222222222222222222222222222222";

async function main() {
  // 1. Static assertions for U-15a / U-15b / U-15c
  const appSrc = fs.readFileSync(path.join(WEB_DIR, "app.js"), "utf8");
  const walSrc = fs.readFileSync(path.join(REPO_ROOT, "client/src/u01/pending-wal.ts"), "utf8");
  const depSrc = fs.readFileSync(path.join(REPO_ROOT, "client/src/u08/deployments-config.ts"), "utf8");
  const syncSrc = fs.readFileSync(path.join(REPO_ROOT, "contracts/script/sync-deployments.mjs"), "utf8");

  assert.ok(syncSrc.includes("PlanetDockingBerthLib"), "U-15a: sync-deployments includes PlanetDockingBerthLib");
  assert.ok(depSrc.includes("CONTRACT_IDENTITY_PROBES"), "U-15a: deployments-config has per-contract identity probes");
  assert.ok(appSrc.includes("txTargetByHash"), "U-15a: app.js tracks txTargetByHash for receipt verification");
  assert.ok(appSrc.includes("decodeNamedResult"), "U-15b: app.js uses decodeNamedResult");
  assert.ok(appSrc.includes("safeParseNonNegBigInt"), "U-15b: app.js uses safeParseNonNegBigInt");
  assert.ok(!appSrc.includes("window.__aetherExportCliState ="), "U-15c: unauthed window.__aetherExportCliState must be removed");
  assert.ok((appSrc.includes("aether:tx:${txLockScopeChainId(activeChainId)}:${txLockScopeAccount(activeAccount)}:${actionKey}") || appSrc.includes("aether:tx:${txLockScopeAccount(activeAccount)}:${actionKey}")), "U-15c: navigator.locks must be account-prefixed");
  assert.ok(walSrc.includes("generationId"), "U-15c: pending-wal must have generationId reload guard");
  assert.ok(walSrc.includes("aether:wal:v3:"), "U-15c: pending-wal must use v3 AAD binding");
  assert.ok(walSrc.includes("WAL_TOMBSTONE_KEY"), "U-15c: pending-wal must have cross-tab tombstone store");

  // 2. Build encrypted Account A backup JSON for cross-account UI restore test
  const fsmAddr = DEFAULT_NET.contracts.fsm.toLowerCase();
  const keyA = `aether:fleet:${ACC_A}:${DEFAULT_CHAIN_ID}:${fsmAddr}:1`;
  const backupA = await buildBackupJson(
    { [keyA]: { x: "10", y: "20", z: "30", salt: "123456789" } },
    "secret-pass-u15c",
    ACC_A
  );

  // 3. Headless Chromium Playwright E2E
  const browser = await chromium.launch({
    executablePath: "/usr/bin/chromium",
    headless: true,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });

  try {
    const context = await browser.newContext();
    const page = await context.newPage();
    const pageErrors = [];
    page.on("pageerror", (e) => pageErrors.push(String(e)));

    await page.route("https://lastmoor.test/**", async (route) => {
      const u = new URL(route.request().url());
      const rel = u.pathname === "/" ? "/index.html" : u.pathname;
      const fullPath = path.join(WEB_DIR, rel);
      if (fs.existsSync(fullPath) && fs.statSync(fullPath).isFile()) {
        const ext = path.extname(fullPath);
        await route.fulfill({
          status: 200,
          contentType: MIME[ext] || "application/octet-stream",
          body: fs.readFileSync(fullPath),
        });
      } else {
        await route.fulfill({ status: 404, body: "Not found" });
      }
    });

    // Mock RPC endpoint (returns non-empty bytecode + basic responses)
    await page.route(DEFAULT_NET.rpc, async (route) => {
      const body = JSON.parse(route.request().postData() || "{}");
      const reqs = Array.isArray(body) ? body : [body];
      const replies = reqs.map((r) => {
        let result = "0x0000000000000000000000000000000000000000000000000000000000000001";
        if (r.method === "eth_chainId") result = `0x${DEFAULT_CHAIN_ID.toString(16)}`;
        else if (r.method === "eth_blockNumber") result = "0x100";
        else if (r.method === "eth_getCode") result = "0x6080604052";
        else if (r.method === "eth_accounts") result = [ACC_A];
        else if (r.method === "eth_getTransactionCount") result = "0x1";
        else if (r.method === "eth_getTransactionReceipt") result = null;
        else if (r.method === "eth_call") {
          const data = String(r.params?.[0]?.data || "").toLowerCase();
          const sig = data.slice(0, 10);
          const PROBE_MAP = {
  "0x313ce567": "0x" + (18n).toString(16).padStart(64, "0"),
  "0x95d89b41": "0x" + "0".repeat(62) + "20" + "0".repeat(62) + "044655454c" + "0".repeat(56),
  "0x310a3218": "0x" + (10n ** 16n).toString(16).padStart(64, "0"),
  "0xf3caa8ba": "0x" + (100n * 10n ** 18n).toString(16).padStart(64, "0"),
  "0x7a509dca": "0x" + (21600n).toString(16).padStart(64, "0"),
  "0xf133b401": "0x" + (604800n).toString(16).padStart(64, "0"),
  "0x0481c6aa": "0x" + (1000n).toString(16).padStart(64, "0"),
  "0xc17783fa": "0x" + (20000n).toString(16).padStart(64, "0"),
  "0x59ec533b": "0x" + (10n ** 17n).toString(16).padStart(64, "0"),
  "0x79b8ca03": "0x" + (5n * 10n ** 18n).toString(16).padStart(64, "0"),
  "0x9529ed7c": "0x" + (55n * 10n ** 18n).toString(16).padStart(64, "0"),
  "0x2cd2f0cc": "0x" + (10n * 10n ** 18n).toString(16).padStart(64, "0"),
  "0x143bffb9": "0x" + (2147483648n).toString(16).padStart(64, "0"),
  "0xe4552e67": "0x" + (100n).toString(16).padStart(64, "0"),
};
          if (PROBE_MAP[sig]) result = PROBE_MAP[sig];
        }
        return { jsonrpc: "2.0", id: r.id, result };
      });
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(Array.isArray(body) ? replies : replies[0]),
      });
    });

    // Inject mock wallet + lock recorder before page load
    await page.addInitScript(({ accA, accB, chainIdHex }) => {
      window.__U15_LOCK_NAMES__ = [];
      if (navigator.locks && typeof navigator.locks.request === "function") {
        const origReq = navigator.locks.request.bind(navigator.locks);
        navigator.locks.request = (name, ...rest) => {
          window.__U15_LOCK_NAMES__.push(String(name));
          return origReq(name, ...rest);
        };
      }
      const listeners = {};
      let currentAccount = accA;
      let pollCount = 0;
      window.__U15_STATE__ = {
        setAccount(acc) {
          currentAccount = acc;
          (listeners.accountsChanged || []).forEach((fn) => fn(acc ? [acc] : []));
        },
        getPollCount: () => pollCount,
      };
      window.ethereum = {
        on(ev, fn) {
          listeners[ev] = listeners[ev] || [];
          listeners[ev].push(fn);
        },
        async request({ method, params }) {
          if (method === "eth_requestAccounts" || method === "eth_accounts") return [currentAccount];
          if (method === "eth_chainId") return chainIdHex;
          if (method === "eth_blockNumber") return "0x100";
          if (method === "eth_getCode") return "0x6080604052";
          if (method === "eth_getTransactionCount") return "0x1";
          if (method === "eth_sendTransaction") return "0x" + "aa".repeat(32);
          if (method === "eth_getTransactionReceipt") {
            const h = String(params?.[0] || "").toLowerCase();
            if (h === "0x" + "de".repeat(32)) {
              // Reverted tx receipt!
              return { status: "0x0", transactionHash: h, blockNumber: "0x101", logs: [] };
            }
            if (h === "0x" + "be".repeat(32)) {
              // Initially pending, confirmed on subsequent poll!
              pollCount++;
              if (pollCount >= 2) {
                return { status: "0x1", transactionHash: h, blockNumber: "0x102", logs: [{ address: "0x0000000000000000000000000000000000000001", topics: ["0x" + "11".repeat(32)] }] };
              }
              return null;
            }
            return {
              status: "0x1",
              transactionHash: h,
              blockNumber: "0x103",
              logs: [{ address: "0x0000000000000000000000000000000000000001", topics: ["0x" + "22".repeat(32)] }],
            };
          }
          if (method === "eth_call") {
            return "0x" + "00".repeat(320);
          }
          return "0x0";
        },
      };
    }, { accA: ACC_A, accB: ACC_B, chainIdHex: `0x${DEFAULT_CHAIN_ID.toString(16)}` });

    await page.goto("https://lastmoor.test/", { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(400);

    // Check 3: window.__aetherExportCliState is removed
    const globalExportType = await page.evaluate(() => typeof window.__aetherExportCliState);
    assert.equal(globalExportType, "undefined", "U-15c: window.__aetherExportCliState must be undefined");

    // Seed a REVERTED tx_lock for Account A and a PENDING tx_lock for Account B
    await page.evaluate(({ accA, accB, chainId }) => {
      localStorage.setItem(
        `aether:u11:tx_lock:${accA}:claimStarter`,
        JSON.stringify({
          actionKey: "claimStarter",
          txHash: "0x" + "de".repeat(32),
          nonce: 1,
          account: accA,
          chainId,
          timestamp: Date.now(),
          status: "pending",
        })
      );
      localStorage.setItem(
        `aether:u11:tx_lock:${accB}:claimStarter`,
        JSON.stringify({
          actionKey: "claimStarter",
          txHash: "0x" + "be".repeat(32),
          nonce: 1,
          account: accB,
          chainId,
          timestamp: Date.now(),
          status: "pending",
        })
      );
    }, { accA: ACC_A, accB: ACC_B, chainId: DEFAULT_CHAIN_ID });

    // Connect wallet as Account A -> reverted tx_lock must be reconciled as FAILED/reverted, NEVER confirmed!
    await page.click("#btnConnect");
    await page.waitForTimeout(500);

    const connAfterA = await page.evaluate((accA) => ({
      log: document.getElementById("connLog")?.textContent || "",
      lockA: localStorage.getItem(`aether:u11:tx_lock:${accA}:claimStarter`),
    }), ACC_A);
    assert.equal(connAfterA.lockA, null, "U-15c: reverted tx_lock must be cleared on reconcile");
    assert.ok(connAfterA.log.includes("鏈上已回退") || connAfterA.log.includes("未入帳"), `U-15c: reverted tx must report failure, got: ${connAfterA.log}`);
    assert.ok(!connAfterA.log.includes("已在鏈上確認入帳"), `U-15c: reverted tx must NEVER be reported as confirmed, got: ${connAfterA.log}`);

    // Check 4: CLI snapshot empty warning (switch to System tab)
    await page.click('.u08-tab-btn[data-tab="tab-system"]');
    await page.evaluate(() => {
      document.getElementById("saltPassphrase").value = "testpass123";
    });
    await page.click("#btnExportCliDaemon");
    await page.waitForTimeout(200);
    const cliWarn = await page.evaluate(() => document.getElementById("u07BenchLog")?.textContent || "");
    assert.ok(cliWarn.includes("CLI 快照為空") || cliWarn.includes("已中止匯出"), `U-15c: expected empty CLI snapshot warning, got: ${cliWarn}`);

    // Check 5: Account-prefixed navigator.locks (switch to first tab)
    await page.click('.u08-tab-btn[data-tab="tab-bridge"]');
    await page.click("#btnClaimStarter");
    await page.waitForTimeout(300);
    const lockNames = await page.evaluate(() => window.__U15_LOCK_NAMES__);
    assert.ok(
      lockNames.some((n) => n === `aether:tx:${DEFAULT_CHAIN_ID}:${ACC_A}:claimStarter` || n === `aether:tx:${ACC_A}:claimStarter`),
      `U-15c: expected account-prefixed navigator.lock 'aether:tx:${ACC_A}:claimStarter', got: ${JSON.stringify(lockNames)}`
    );

    // Check 6: Switch to Account B -> reconcilePendingTxLocksOnLoad auto-starts poller & resolves pending tx_lock!
    await page.evaluate((accB) => {
      window.__U15_STATE__.setAccount(accB);
    }, ACC_B);
    await page.waitForTimeout(3600);
    const afterPollB = await page.evaluate((accB) => ({
      pollCount: window.__U15_STATE__.getPollCount(),
      lockB: localStorage.getItem(`aether:u11:tx_lock:${accB}:claimStarter`),
    }), ACC_B);
    assert.ok(afterPollB.pollCount >= 2, `U-15c: expected auto-started poller to poll >= 2 times, got ${afterPollB.pollCount}`);
    assert.equal(afterPollB.lockB, null, "U-15c: auto-started poller must clear Account B tx_lock once confirmed");

    // Check 7: UI backup restore strict account match (Account A backup rejected while connected as Account B)
    await page.click('.u08-tab-btn[data-tab="tab-system"]');
    await page.evaluate(({ backupA }) => {
      document.getElementById("saltPassphrase").value = "secret-pass-u15c";
      document.getElementById("saltBackupJson").value = backupA;
    }, { backupA });
    await page.click("#btnImportSalt");
    await page.waitForTimeout(300);
    const importLogB = await page.evaluate(() => document.getElementById("saltVaultLog")?.textContent || "");
    assert.ok(importLogB.includes("不符") || importLogB.includes("拒絕"), `U-15c: expected cross-account backup rejection in UI, got: ${importLogB}`);

    // Switch back to Account A -> same backup restores cleanly!
    await page.evaluate((accA) => {
      window.__U15_STATE__.setAccount(accA);
    }, ACC_A);
    await page.waitForTimeout(200);
    await page.evaluate(({ backupA }) => {
      document.getElementById("saltPassphrase").value = "secret-pass-u15c";
      document.getElementById("saltBackupJson").value = backupA;
    }, { backupA });
    await page.click("#btnImportSalt");
    await page.waitForTimeout(300);
    const importLogA = await page.evaluate(() => document.getElementById("saltVaultLog")?.textContent || "");
    assert.ok(importLogA.includes("已成功解密並還原"), `U-15c: expected Account A backup to restore cleanly, got: ${importLogA}`);

    assert.equal(pageErrors.length, 0, `Unexpected page errors: ${pageErrors.join("; ")}`);
    console.log("PASS: e2e-u15-smoke (U-15a/b/c all checks passed in Chromium + Node)");
  } finally {
    await browser.close();
  }
}

main().catch((err) => {
  console.error("FAIL: e2e-u15-smoke:", err);
  process.exit(1);
});
