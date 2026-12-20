import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { chromium } from "playwright-core";

const WEB_DIR = path.resolve("web");
const ARTIFACTS_DIR = path.resolve("artifacts");

function mimeFor(filePath) {
  if (filePath.endsWith(".html")) return "text/html; charset=utf-8";
  if (filePath.endsWith(".js") || filePath.endsWith(".mjs")) return "application/javascript; charset=utf-8";
  if (filePath.endsWith(".css")) return "text/css; charset=utf-8";
  if (filePath.endsWith(".json")) return "application/json; charset=utf-8";
  if (filePath.endsWith(".wasm")) return "application/wasm";
  return "application/octet-stream";
}

function encUint(v) {
  return "0x" + BigInt(v).toString(16).padStart(64, "0");
}

function encAddr(addr) {
  return "0x" + String(addr).replace(/^0x/i, "").toLowerCase().padStart(64, "0");
}

async function main() {
  const deployments = JSON.parse(fs.readFileSync(path.join(WEB_DIR, "deployments.json"), "utf8"));
  const dep31337 = deployments.networks?.["31337"]?.contracts || {};
  const probeAnswers = {
    "0x313ce567": encUint(18n),
    "0x310a3218": encUint(10n ** 16n),
    "0xf3caa8ba": encUint(100n * 10n ** 18n),
    "0x7a509dca": encUint(21_600n),
    "0xf133b401": encUint(604_800n),
    "0x0481c6aa": encUint(1_000n),
    "0xc17783fa": encUint(20_000n),
    "0x59ec533b": encUint(10n ** 17n),
    "0x79b8ca03": encUint(5n * 10n ** 18n),
    "0x9529ed7c": encUint(55n * 10n ** 18n),
    "0x2cd2f0cc": encUint(10n * 10n ** 18n),
    "0x52cc0005": encUint(20_002n),
    "0x3a91a9fe": encUint(101n),
    "0x985e3a64": encUint(1n),
    "0xc7f01cac": encAddr(dep31337.deedNft),
    "0x355b13ed": encAddr(dep31337.fsm),
    "0xd44dd4f8": encUint(8n),
    "0x143bffb9": encUint(2_147_483_648n),
    "0x7744bc77": encAddr(dep31337.facilityRegistry),
    "0xdb250536": encUint(16n),
    "0xcb86a837": encUint(50n),
    "0x82c56f71": encUint(60n * 10n ** 18n),
    "0xe4552e67": encUint(100n),
    "0xf047bd85": encUint(10_001n),
    "0xc8b72f8f": encUint(64n),
    "0x40b68327": encUint(11n),
    "0x70119021": encUint(7n),
    "0xcfcfb346": encUint(3_000n),
    "0x5f5d0655": encUint(1n),
    "0x0050b5ae": encUint(864_000n),
  };

  const browser = await chromium.launch({
    headless: true,
    executablePath: "/usr/bin/chromium",
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });

  try {
    const context = await browser.newContext();
    await context.route("https://lastmoor.test/**", async (route) => {
      const u = new URL(route.request().url());
      let rel = u.pathname === "/" ? "/index.html" : u.pathname;
      const target = rel.startsWith("/artifacts/")
        ? path.join(ARTIFACTS_DIR, rel.slice("/artifacts/".length))
        : path.join(WEB_DIR, rel);
      if (!fs.existsSync(target) || fs.statSync(target).isDirectory()) {
        return route.fulfill({ status: 404, body: "Not found" });
      }
      return route.fulfill({ status: 200, contentType: mimeFor(target), body: fs.readFileSync(target) });
    });

    const rpcState = { receiptResolved: false, txHash: "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" };
    await context.route("http://127.0.0.1:8545/**", async (route) => {
      const corsHeaders = {
        "access-control-allow-origin": "*",
        "access-control-allow-methods": "POST, OPTIONS",
        "access-control-allow-headers": "content-type",
        "access-control-allow-private-network": "true",
      };
      if (route.request().method() === "OPTIONS") {
        return route.fulfill({ status: 204, headers: corsHeaders, body: "" });
      }
      const body = JSON.parse(route.request().postData() || "{}");
      const handleOne = (req) => {
        const { id, method, params } = req;
        let result = null;
        if (method === "eth_chainId") result = "0x7a69";
        else if (method === "eth_blockNumber") result = "0x10";
        else if (method === "eth_getCode") result = "0x6000";
        else if (method === "eth_getTransactionCount") result = "0x1";
        else if (method === "eth_getBalance") result = "0x1000000000000000000";
        else if (method === "eth_estimateGas") result = "0x5208";
        else if (method === "eth_call") {
          const data = String(params?.[0]?.data || "").toLowerCase();
          const sel = data.slice(0, 10);
          result = probeAnswers[sel] || ("0x" + "00".repeat(256));
        } else if (method === "eth_getTransactionReceipt") {
          result = rpcState.receiptResolved
            ? { status: "0x1", transactionHash: rpcState.txHash, logs: [] }
            : null;
        } else if (method === "eth_signTypedData_v4" || method === "personal_sign") return "0x" + "11".repeat(65);
          if (method === "eth_getTransactionByHash") {
          result = { hash: rpcState.txHash, nonce: "0x1" };
        }
        return { jsonrpc: "2.0", id, result };
      };
      const payload = Array.isArray(body) ? body.map(handleOne) : handleOne(body);
      return route.fulfill({
        status: 200,
        headers: { ...corsHeaders, "content-type": "application/json" },
        body: JSON.stringify(payload),
      });
    });

    const page = await context.newPage();
    page.on("console", (m) => { if (m.text().includes("tx-blocked")) console.log("[PAGE]", m.text()); });
    const TEST_ACCOUNT = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

    await page.addInitScript(({ account, answers }) => {
      window.__WORKER_SPY__ = {
        created: 0,
        terminated: 0,
        instances: [],
        proveRequests: [],
        mode: "hang-first",
      };
      class MockWorker {
        constructor(url, opts) {
          this.url = url;
          this.opts = opts;
          this.idx = ++window.__WORKER_SPY__.created;
          this.terminated = false;
          this.onmessage = null;
          this.onerror = null;
          this.onmessageerror = null;
          window.__WORKER_SPY__.instances.push(this);
        }
        terminate() {
          this.terminated = true;
          window.__WORKER_SPY__.terminated++;
        }
        postMessage(msg) {
          if (this.terminated) return;
          if (msg.type === "init") {
            setTimeout(() => {
              if (!this.terminated) this.onmessage?.({ data: { type: "ready", initMs: 5 } });
            }, 5);
            return;
          }
          if (msg.type === "prove") {
            window.__WORKER_SPY__.proveRequests.push({ workerIdx: this.idx, reqId: msg.reqId, requestId: msg.requestId });
            if (window.__WORKER_SPY__.mode === "hang-first" && this.idx === 1) {
              return;
            }
            if (window.__WORKER_SPY__.mode === "stale-then-fresh") {
              setTimeout(() => {
                if (this.terminated) return;
                this.onmessage?.({
                  data: {
                    type: "proof",
                    reqId: msg.requestId - 1,
                    requestId: msg.requestId - 1,
                    proofHex: "0xdeadbeef",
                    newCoordHash: "0x000000000000000000000000000000000000000000000000000000000000dead",
                    targetSectorId: "1",
                    dx: "1", dy: "0", dz: "0", distSq: "1",
                    publicInputs: [],
                    witnessMs: 1, proveMs: 1, totalMs: 2,
                  },
                });
              }, 10);
              setTimeout(() => {
                if (this.terminated) return;
                this.onmessage?.({
                  data: {
                    type: "proof",
                    reqId: msg.requestId,
                    requestId: msg.requestId,
                    proofHex: "0x12345678",
                    newCoordHash: "0x000000000000000000000000000000000000000000000000000000000000cafe",
                    targetSectorId: "1",
                    dx: "1", dy: "0", dz: "0", distSq: "1",
                    publicInputs: [],
                    witnessMs: 1, proveMs: 1, totalMs: 2,
                  },
                });
              }, 35);
            }
          }
        }
      }
      window.Worker = MockWorker;
      window.__AETHER_PROVE_TIMEOUT_MS__ = 120;
      window.__AETHER_TX_TIMEOUT_MS__ = 150;

      window.__ETH_SPY__ = {
        sendTxCount: 0,
        receiptResolved: false,
        txHash: "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      };
      window.ethereum = {
        async request({ method, params }) {
          if (method === "eth_requestAccounts" || method === "eth_accounts") return [account];
          if (method === "eth_chainId") return "0x7a69";
          if (method === "eth_blockNumber") return "0x10";
          if (method === "eth_getCode") return "0x6000";
          if (method === "eth_getTransactionCount") return "0x1";
          if (method === "eth_getBalance") return "0x1000000000000000000";
          if (method === "eth_estimateGas") return "0x5208";
          if (method === "eth_call") {
            const sel = String(params?.[0]?.data || "").toLowerCase().slice(0, 10);
            return answers[sel] || ("0x" + "00".repeat(256));
          }
          if (method === "eth_sendTransaction") {
            window.__ETH_SPY__.sendTxCount++;
            return window.__ETH_SPY__.txHash;
          }
          if (method === "eth_signTypedData_v4" || method === "personal_sign") return "0x" + "11".repeat(65);
          if (method === "eth_getTransactionReceipt") {
            if (!window.__ETH_SPY__.receiptResolved) return null;
            return { status: "0x1", transactionHash: window.__ETH_SPY__.txHash, logs: [] };
          }
          if (method === "eth_getTransactionByHash") {
            return { hash: window.__ETH_SPY__.txHash, nonce: "0x1" };
          }
          return null;
        },
        on() {},
        removeListener() {},
      };
    }, { account: TEST_ACCOUNT, answers: probeAnswers });

    await page.goto("https://lastmoor.test/index.html", { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(400);

    await page.evaluate(() => {
      const sel = document.getElementById("networkSelect");
      if (sel) {
        sel.value = "31337";
        sel.dispatchEvent(new Event("change"));
      }
    });
    await page.waitForTimeout(400);
    await page.click("#btnConnect");
    await page.waitForTimeout(500);

    // Test 1: Synchronous tx_lock acquisition before first await + concurrent double-click block + no auto-clear on timeout
    const lockTest = await page.evaluate(async () => {
      const btn = document.getElementById("btnClaimStarter");
      btn.disabled = false;
      btn.click();
      const lockKeysSync = Object.keys(localStorage).filter((k) => k.includes("tx_lock") && k.includes("claimStarter"));
      btn.click();
      await new Promise((r) => setTimeout(r, 350));
      const lockKeysAfterTimeout = Object.keys(localStorage).filter((k) => k.includes("tx_lock") && k.includes("claimStarter"));
      const lockValAfterTimeout = lockKeysAfterTimeout.length ? JSON.parse(localStorage.getItem(lockKeysAfterTimeout[0])) : null;
      return {
        sendTxCount: window.__ETH_SPY__.sendTxCount,
        syncLockPresent: lockKeysSync.length > 0,
        lockPersistedAfterTimeout: lockKeysAfterTimeout.length > 0,
        lockTxHash: lockValAfterTimeout?.txHash || null,
        btnDisabledAfterTimeout: btn.disabled,
      };
    });
    assert.equal(lockTest.syncLockPresent, true, "tx_lock must be written synchronously before first await");
    assert.equal(lockTest.sendTxCount, 1, "two concurrent clicks must send at most 1 transaction");
    assert.equal(lockTest.lockPersistedAfterTimeout, true, "tx_lock must NOT auto-clear on receipt timeout");
    assert.equal(lockTest.btnDisabledAfterTimeout, true, "button must stay locked after receipt timeout");

    // Clear lock via simulated receipt confirmation on next poll
    rpcState.receiptResolved = true;
    await page.evaluate(() => { window.__ETH_SPY__.receiptResolved = true; });
    await page.waitForTimeout(3300);
    const afterReconcile = await page.evaluate(() => {
      const keys = Object.keys(localStorage).filter((k) => k.includes("tx_lock") && k.includes("claimStarter"));
      return { remainingLocks: keys.length, btnDisabled: document.getElementById("btnClaimStarter").disabled };
    });
    assert.equal(afterReconcile.remainingLocks, 0, "reconcile poller must unlock once receipt confirms");
    assert.equal(afterReconcile.btnDisabled, false, "button must unlock after reconcile confirms receipt");

    // Test 2: ZK Worker timeout -> immediate terminate() + recreate fresh Worker instance + strict requestId filtering
    const workerTest = await page.evaluate(async () => {
      const btnMove = document.getElementById("btnInitiateMove");
      const setVal = (id, v) => { const e = document.getElementById(id); if (e) e.value = v; };
      setVal("fleetId", "1");
      setVal("ox", "0"); setVal("oy", "0"); setVal("oz", "0"); setVal("osalt", "0");
      setVal("nx", "1"); setVal("ny", "0"); setVal("nz", "0");
      btnMove.disabled = false;
      const beforeCreated = window.__WORKER_SPY__.created;
      const beforeTerm = window.__WORKER_SPY__.terminated;
      btnMove.click();
      await new Promise((r) => setTimeout(r, 320));
      const afterTimeoutCreated = window.__WORKER_SPY__.created;
      const afterTimeoutTerm = window.__WORKER_SPY__.terminated;
      const firstWorkerTerminated = window.__WORKER_SPY__.instances[0]?.terminated === true;

      window.__WORKER_SPY__.mode = "stale-then-fresh";
      window.__AETHER_PROVE_TIMEOUT_MS__ = 2000;
      window.__ETH_SPY__.receiptResolved = true;
      btnMove.disabled = false;
      btnMove.click();
      await new Promise((r) => setTimeout(r, 250));
      const reqs = window.__WORKER_SPY__.proveRequests.slice();
      return { beforeCreated, beforeTerm, afterTimeoutCreated, afterTimeoutTerm, firstWorkerTerminated, reqs };
    });
    assert.equal(workerTest.firstWorkerTerminated, true, "hung worker must be terminated on timeout");
    assert.ok(workerTest.afterTimeoutTerm >= workerTest.beforeTerm + 1, "terminate() must be called on timeout");
    assert.ok(workerTest.afterTimeoutCreated >= workerTest.beforeCreated + 1, "fresh Worker must be recreated on timeout");
    assert.ok(workerTest.reqs.length >= 2 && workerTest.reqs[1].requestId > workerTest.reqs[0].requestId, "requestId must be strictly monotonic");

    // Test 4: UI CLI snapshot JSON export includes connected account field
    const cliTest = await page.evaluate(async () => {
      localStorage.setItem("aether:fleet:0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266:31337:0x2222222222222222222222222222222222222222:1", JSON.stringify({ x: "1", y: "0", z: "0", salt: "0x1234" }));
      const passEl = document.getElementById("saltPassphrase");
      if (passEl) passEl.value = "my-secret-pass";
      const btn = document.getElementById("btnExportCliDaemon");
      btn.click();
      await new Promise((r) => setTimeout(r, 200));
      const raw = document.getElementById("u07BenchLog")?.textContent || "";
      return JSON.parse(raw);
    });
    assert.equal(cliTest.schema, "aether-cli-daemon-v1");
    assert.equal(cliTest.account.toLowerCase(), TEST_ACCOUNT.toLowerCase(), "CLI snapshot JSON must include connected account");
    assert.equal(cliTest.playerAddress.toLowerCase(), TEST_ACCOUNT.toLowerCase());

    console.log("[U-19b Browser E2E] ALL tx_lock sync, ZK worker terminate/recreate/requestId, and CLI export account tests PASSED");
  } finally {
    await browser.close();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
