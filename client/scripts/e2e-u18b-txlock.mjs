#!/usr/bin/env node
/**
 * U-18b Dynamic Playwright Test:
 * 1. waitForReceipt RPC throw keeps tx_lock pending with real txHash & blocks double-click
 * 2. Reconcile poller unlocks tx_lock cleanly once on-chain receipt confirms
 * 3. Two concurrent actions (btnClaimStarter + btnClaimMainPool) never cross-contaminate ctx and persist >=2 distinct real txHashes
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { chromium } from "playwright-core";

const webDir = path.resolve(process.cwd(), "web");
const ACC = "0x1111111111111111111111111111111111111111";

const CONTRACTS = {
  fuel: "0x1000000000000000000000000000000000000001",
  tokens: "0x1000000000000000000000000000000000000002",
  fsm: "0x1000000000000000000000000000000000000003",
  pioneer: "0x1000000000000000000000000000000000000004",
  docking: "0x1000000000000000000000000000000000000005",
  mainPool: "0x1000000000000000000000000000000000000006",
  ledger: "0x1000000000000000000000000000000000000007",
  planets: "0x1000000000000000000000000000000000000008",
  infra: "0x1000000000000000000000000000000000000009",
  market: "0x100000000000000000000000000000000000000a",
  exploration: "0x100000000000000000000000000000000000000b",
  radar: "0x100000000000000000000000000000000000000c",
  shipyard: "0x100000000000000000000000000000000000000d",
  deedNft: "0x100000000000000000000000000000000000000e",
  deedMarket: "0x100000000000000000000000000000000000000f",
  hasher: "0x1000000000000000000000000000000000000010",
  facilityRegistry: "0x1000000000000000000000000000000000000011",
  planetMarket: "0x1000000000000000000000000000000000000012",
  combat: "0x1000000000000000000000000000000000000013",
  gameConfig: "0x1000000000000000000000000000000000000014",
  recipeEngine: "0x1000000000000000000000000000000000000015",
  roster: "0x1000000000000000000000000000000000000016",
  lens: "0x1000000000000000000000000000000000000017",
  escrow: "0x1000000000000000000000000000000000000018",
  shipRepair: "0x1000000000000000000000000000000000000019",
};

const padU = (n) => "0x" + BigInt(n).toString(16).padStart(64, "0");
const padA = (a) => "0x" + a.toLowerCase().replace(/^0x/, "").padStart(64, "0");

const PROBES = {
  "0x313ce567": padU(18n),
  "0x95d89b41": "0x" + "00".repeat(31) + "20" + "00".repeat(31) + "04" + "4655454c" + "00".repeat(28),
  "0x310a3218": padU(10n ** 16n),
  "0xf3caa8ba": padU(100n * 10n ** 18n),
  "0x7a509dca": padU(21600n),
  "0xf133b401": padU(604800n),
  "0x0481c6aa": padU(1000n),
  "0xc17783fa": padU(20000n),
  "0x59ec533b": padU(10n ** 17n),
  "0x79b8ca03": padU(5n * 10n ** 18n),
  "0x9529ed7c": padU(55n * 10n ** 18n),
  "0x2cd2f0cc": padU(10n * 10n ** 18n),
  "0x3a91a9fe": padU(101n),
  "0x985e3a64": padU(1n),
  "0xc7f01cac": padA(CONTRACTS.deedNft),
  "0x143bffb9": padU(2147483648n),
  "0xcb86a837": padU(50n),
  "0x7744bc77": padA(CONTRACTS.facilityRegistry),
  "0xe4552e67": padU(100n),
  "0x52cc0005": padU(20002n),
  "0x355b13ed": padA(CONTRACTS.fsm),
  "0xd44dd4f8": padU(8n),
  "0x82c56f71": padU(60n * 10n ** 18n),
  "0xf047bd85": padU(10001n),
  "0xc8b72f8f": padU(64n),
  "0xdb250536": padU(16n),
};

async function main() {
  const realAppJs = fs.readFileSync(path.join(webDir, "dist", "app.js"), "utf8");
  const deploymentsOverride = {
    networks: {
      "84532": {
        chainId: 84532,
        name: "Base Sepolia",
        rpc: "https://rpc.lastmoor.test",
        contracts: CONTRACTS,
      },
    },
  };
  const patchedAppJs = realAppJs.replace(
    /defaultChainId:\s*84532[\s\S]*?combat:\s*"0x9a9f2ccfde556a7e9ff0848998aa4a0cfd8863ae"\s*\}\s*\}\s*\}/,
    `defaultChainId: 84532, networks: ${JSON.stringify(deploymentsOverride.networks)}`
  );
  assert.notEqual(patchedAppJs, realAppJs, "Failed to inject 22-key test deployments into dist/app.js");

  const browser = await chromium.launch({
    executablePath: "/usr/bin/chromium",
    headless: true,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });

  try {
    const context = await browser.newContext();
    const page = await context.newPage();

    await page.route("https://lastmoor.test/**", async (route) => {
      const u = new URL(route.request().url());
      const rel = u.pathname.replace(/^\/+/, "") || "index.html";
      if (rel === "dist/app.js") {
        return route.fulfill({ status: 200, contentType: "application/javascript", body: patchedAppJs });
      }
      const fullPath = path.join(webDir, rel);
      if (!fs.existsSync(fullPath) || fs.statSync(fullPath).isDirectory()) {
        return route.fulfill({ status: 404, body: "Not found" });
      }
      const ext = path.extname(fullPath);
      const mime = ext === ".html" ? "text/html; charset=utf-8"
        : ext === ".js" ? "application/javascript"
        : ext === ".json" ? "application/json"
        : ext === ".css" ? "text/css"
        : "application/octet-stream";
      return route.fulfill({ status: 200, contentType: mime, body: fs.readFileSync(fullPath) });
    });

    await page.route("https://rpc.lastmoor.test/**", async (route) => {
      const body = JSON.parse(route.request().postData() || "{}");
      let result = "0x0";
      if (body.method === "eth_chainId") result = "0x14a34";
      else if (body.method === "eth_getCode") result = "0x6080604052";
      else if (body.method === "eth_blockNumber") result = "0x64";
      else if (body.method === "eth_call") {
        const sel = String(body.params?.[0]?.data || "").toLowerCase().slice(0, 10);
        result = PROBES[sel] || ("0x" + "0".repeat(64));
      }
      return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ jsonrpc: "2.0", id: body.id ?? 1, result }) });
    });

    await page.addInitScript(({ acc, probes }) => {
      window.__AETHER_TEST_RECEIPT_TIMEOUT_MS__ = 150;
      const state = {
        sendCount: 0,
        sentHashes: [],
        receiptBehavior: "null",
        receiptMap: {},
        nonce: 5,
      };
      window.__U18B_MOCK__ = state;

      window.ethereum = {
        isMetaMask: true,
        on: () => {},
        removeListener: () => {},
        async request({ method, params }) {
          if (method === "eth_chainId") return "0x14a34";
          if (method === "eth_accounts" || method === "eth_requestAccounts") return [acc];
          if (method === "eth_getTransactionCount") return "0x" + state.nonce.toString(16);
          if (method === "eth_getCode") return "0x6080604052";
          if (method === "eth_blockNumber") return "0x64";
          if (method === "eth_call") {
            const sel = String(params?.[0]?.data || "").toLowerCase().slice(0, 10);
            return probes[sel] || ("0x" + "0".repeat(64));
          }
          if (method === "eth_sendTransaction") {
            state.sendCount++;
            const hash = "0x" + String(state.sendCount).padStart(64, "a");
            state.sentHashes.push({ hash, to: params?.[0]?.to, data: params?.[0]?.data });
            return hash;
          }
          if (method === "eth_getTransactionByHash") {
            const h = params?.[0];
            if (state.sentHashes.some((x) => x.hash === h)) {
              return { hash: h, from: acc, nonce: "0x" + state.nonce.toString(16) };
            }
            return null;
          }
          if (method === "eth_getTransactionReceipt") {
            const h = params?.[0];
            if (state.receiptMap[h]) return state.receiptMap[h];
            if (state.receiptBehavior === "throw_once") {
              state.receiptBehavior = "null";
              throw new Error("RPC 502 Bad Gateway");
            }
            return null;
          }
          return null;
        },
      };
    }, { acc: ACC, probes: PROBES });

    await page.goto("https://lastmoor.test/", { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(800);

    // Connect wallet
    await page.evaluate(() => document.getElementById("btnConnect")?.click());
    await page.waitForTimeout(600);

    // Test 1: waitForReceipt throws RPC error -> tx_lock stays pending with real txHash & blocks double-click
    await page.evaluate(() => {
      window.__U18B_MOCK__.receiptBehavior = "throw_once";
      const b = document.getElementById("btnClaimStarter");
      if (b) { b.disabled = false; b.click(); }
    });
    await page.waitForTimeout(400);

    const afterRpcThrow = await page.evaluate((acc) => {
      const key = `aether:u11:tx_lock:84532:${acc.toLowerCase()}:claimStarter`;
      const raw = window.localStorage.getItem(key);
      const b = document.getElementById("btnClaimStarter");
      return {
        lock: raw ? JSON.parse(raw) : null,
        btnDisabled: b ? b.disabled : null,
        sendCount: window.__U18B_MOCK__.sendCount,
      };
    }, ACC);

    assert.ok(afterRpcThrow.lock, "tx_lock must remain persisted after waitForReceipt RPC throw");
    assert.equal(afterRpcThrow.lock.status, "pending", "tx_lock status must remain pending");
    assert.match(afterRpcThrow.lock.txHash || "", /^0x[0-9a-f]{64}$/i, "real txHash must be persisted in tx_lock");
    assert.equal(afterRpcThrow.btnDisabled, true, "button must remain disabled while pending");

    // Attempt double-click -> must be blocked
    const sendsBefore = afterRpcThrow.sendCount;
    await page.evaluate(() => {
      const b = document.getElementById("btnClaimStarter");
      if (b) { b.disabled = false; b.click(); }
    });
    await page.waitForTimeout(300);
    const sendsAfter = await page.evaluate(() => window.__U18B_MOCK__.sendCount);
    assert.equal(sendsAfter, sendsBefore, "double-click must be blocked while tx_lock is pending");

    // Test 2: Confirm tx on-chain -> reconcile poller unlocks tx_lock
    await page.evaluate((txHash) => {
      window.__U18B_MOCK__.receiptMap[txHash] = {
        status: "0x1",
        transactionHash: txHash,
        logs: [{ address: "0x1000000000000000000000000000000000000004", topics: ["0x" + "1".repeat(64)], data: "0x" }],
      };
    }, afterRpcThrow.lock.txHash);

    let unlocked = false;
    for (let i = 0; i < 20; i++) {
      await page.waitForTimeout(500);
      const raw = await page.evaluate((acc) => {
        return window.localStorage.getItem(`aether:u11:tx_lock:84532:${acc.toLowerCase()}:claimStarter`);
      }, ACC);
      if (!raw) { unlocked = true; break; }
    }
    assert.equal(unlocked, true, "reconcile poller must clear tx_lock once receipt confirms on-chain");

    // Test 3: Two concurrent actions -> no ctx cross-contamination & >=2 distinct real txHashes persisted
    await page.evaluate(() => {
      window.__U18B_MOCK__.receiptBehavior = "null";
      const b1 = document.getElementById("btnClaimStarter");
      const b2 = document.getElementById("btnClaimMainPool");
      if (b1) b1.disabled = false;
      if (b2) b2.disabled = false;
      b1?.click();
      b2?.click();
    });
    await page.waitForTimeout(500);

    const concurrentLocks = await page.evaluate(() => {
      const locks = {};
      for (let i = 0; i < window.localStorage.length; i++) {
        const k = window.localStorage.key(i);
        if (k && k.startsWith("aether:u11:tx_lock:")) {
          locks[k] = JSON.parse(window.localStorage.getItem(k));
        }
      }
      return { locks, sentHashes: window.__U18B_MOCK__.sentHashes };
    });

    const hashSet = new Set(
      Object.values(concurrentLocks.locks)
        .map((l) => l.txHash)
        .filter(Boolean)
    );
    assert.ok(hashSet.size >= 2, `Expected >=2 distinct persisted txHashes for concurrent actions, got ${hashSet.size}`);
    console.log("[U-18b tx_lock] ALL 3 Playwright dynamic tests PASSED (RPC throw retention, double-click block + poller unlock, concurrent ctx isolation)");
  } finally {
    await browser.close();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
