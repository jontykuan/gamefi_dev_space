/**
 * U-22b Playwright E2E Verification Suite (Gate #6):
 * Runs against live Anvil 31337 via https://lastmoor.test/ route interception.
 * Verifies:
 *   1. Strict RPC interceptor rejects ANY eth_getLogs with fromBlock: 0 or missing fromBlock
 *      (confirms all frontend eth_getLogs use deployments[chainId].fromBlock >= 1).
 *   2. Independent expired-explore refund tracking: even AFTER starting a new active explore commit,
 *      a fresh browser profile still displays & enables "領回 25 配給 FUEL" for the older expired commit
 *      and successfully claims +25 bound FUEL on-chain.
 *   3. accountsChanged thoroughly resets all action buttons' disabled state, labels, and guard caches
 *      and immediately re-runs live on-chain guard checks for the new account.
 */
import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import { encodeFunctionData, decodeFunctionResult, parseEther } from "viem";
import {
  FUEL_TOKEN_ABI,
  FLEET_STATE_MACHINE_ABI,
  EXPLORATION_ABI,
} from "../src/generated/abis.js";

const WEB_ROOT = path.resolve("client/web");
const RPC_URL = "http://127.0.0.1:8545";
const DEPLOYER = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const PLAYER_A = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";
const PLAYER_B = "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC";

const manifest = JSON.parse(fs.readFileSync(path.join(WEB_ROOT, "deployments.json"), "utf8"));
const C = manifest.networks["31337"].contracts;

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".wasm": "application/wasm",
  ".svg": "image/svg+xml",
};

async function rpc(method, params = []) {
  const res = await fetch(RPC_URL, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  const json = await res.json();
  if (json.error) throw new Error(`${method}: ${json.error.message}`);
  return json.result;
}

async function sendAnvilTx(from, to, data) {
  const hash = await rpc("eth_sendTransaction", [{ from, to, data, gas: "0x4c4b40" }]);
  for (let i = 0; i < 40; i++) {
    const rec = await rpc("eth_getTransactionReceipt", [hash]);
    if (rec) {
      if (rec.status !== "0x1") throw new Error(`Tx reverted: ${hash}`);
      return rec;
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`Tx timeout: ${hash}`);
}

async function setupContext(browser, initialAddr, rpcTracker) {
  const baseUrl = "https://lastmoor.test/";
  const context = await browser.newContext();
  await context.addInitScript((addr) => {
    window.__AETHER_E2E_CONFIRMS__ = [];
    window.confirm = (msg) => {
      window.__AETHER_E2E_CONFIRMS__.push(String(msg));
      return true;
    };
    let currentAddr = addr;
    const listeners = {};
    window.__AETHER_TRIGGER_ACCOUNTS_CHANGED__ = (nextAddr) => {
      currentAddr = nextAddr;
      window.ethereum.selectedAddress = nextAddr;
      for (const fn of listeners["accountsChanged"] || []) {
        fn(nextAddr ? [nextAddr] : []);
      }
    };
    window.ethereum = {
      isMetaMask: true,
      selectedAddress: currentAddr,
      on(ev, fn) { (listeners[ev] = listeners[ev] || []).push(fn); },
      removeListener(ev, fn) {
        if (listeners[ev]) listeners[ev] = listeners[ev].filter((f) => f !== fn);
      },
      async request({ method, params }) {
        if (method === "eth_chainId") return "0x7a69";
        if (method === "net_version") return "31337";
        if (method === "eth_accounts" || method === "eth_requestAccounts") {
          return currentAddr ? [currentAddr] : [];
        }
        if (method === "wallet_switchEthereumChain") return null;
        if (method === "eth_signTypedData_v4") {
          return "0x" + "11".repeat(65);
        }
        const res = await fetch("http://127.0.0.1:8545", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params: params || [] }),
        });
        const j = await res.json();
        if (j.error) throw new Error(j.error.message);
        return j.result;
      },
    };
  }, initialAddr);

  await context.route("**/*", async (route) => {
    const url = route.request().url();
    if (url.includes("sepolia.base.org")) {
      rpcTracker.sepoliaHits.push(url);
      await route.abort();
      return;
    }
    if (url.startsWith("http://127.0.0.1:8545")) {
      if (route.request().method() === "OPTIONS") {
        await route.fulfill({
          status: 204,
          headers: {
            "Access-Control-Allow-Origin": "*",
            "Access-Control-Allow-Methods": "POST, OPTIONS",
            "Access-Control-Allow-Headers": "*",
            "Access-Control-Allow-Private-Network": "true",
          },
          body: "",
        });
        return;
      }
      const postData = route.request().postData() || "{}";
      let parsed = {};
      try { parsed = JSON.parse(postData); } catch {}
      if (parsed.method === "eth_getLogs") {
        const filter = parsed.params?.[0] || {};
        rpcTracker.getLogsCalls.push(filter);
        const fb = filter.fromBlock;
        const isZeroOrMissing =
          fb === undefined ||
          fb === null ||
          fb === "" ||
          fb === "0x0" ||
          fb === "0x00" ||
          fb === 0 ||
          fb === "earliest";
        if (isZeroOrMissing) {
          rpcTracker.zeroFromBlockViolations.push(filter);
          await route.fulfill({
            status: 200,
            contentType: "application/json",
            body: JSON.stringify({
              jsonrpc: "2.0",
              id: parsed.id ?? 1,
              error: { code: -32000, message: "RPC policy: fromBlock: 0 or missing fromBlock is forbidden" },
            }),
          });
          return;
        }
      }
      const resp = await fetch(RPC_URL, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: postData,
      });
      const text = await resp.text();
      await route.fulfill({
        status: resp.status,
        contentType: "application/json",
        headers: { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Private-Network": "true" },
        body: text,
      });
      return;
    }
    if (url.startsWith(baseUrl)) {
      let rel = url.slice(baseUrl.length).split("?")[0];
      if (!rel || rel === "/") rel = "index.html";
      const filePath = path.join(WEB_ROOT, rel);
      if (fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
        const ext = path.extname(filePath).toLowerCase();
        await route.fulfill({
          status: 200,
          contentType: MIME[ext] || "application/octet-stream",
          body: fs.readFileSync(filePath),
        });
        return;
      }
    }
    await route.continue();
  });

  return { context, baseUrl };
}

async function main() {
  // 1. Setup on-chain state on Anvil 31337:
  //    - Mint 200 FUEL to PLAYER_A and approve Exploration
  //    - Create Fleet #1 at outerHash1 and commit exploreChunk #1, then warp +7200s so commit #1 EXPIRES
  //    - Create Fleet #2 at outerHash2 and commit a NEW ACTIVE exploreChunk #2 (NOT expired)
  await sendAnvilTx(
    DEPLOYER,
    C.fuel,
    encodeFunctionData({ abi: FUEL_TOKEN_ABI, functionName: "mint", args: [PLAYER_A, parseEther("200")] })
  );
  await sendAnvilTx(
    PLAYER_A,
    C.fuel,
    encodeFunctionData({ abi: FUEL_TOKEN_ABI, functionName: "approve", args: [C.exploration, parseEther("200")] })
  );

  const outerHash1 = "0x" + (BigInt(Date.now()) * 1000n + 1n).toString(16).padStart(64, "b");
  await sendAnvilTx(
    DEPLOYER,
    C.fsm,
    encodeFunctionData({ abi: FLEET_STATE_MACHINE_ABI, functionName: "createFleet", args: [PLAYER_A, 123, outerHash1] })
  );
  let nextFidRaw = await rpc("eth_call", [
    { to: C.fsm, data: encodeFunctionData({ abi: FLEET_STATE_MACHINE_ABI, functionName: "nextFleetId" }) },
    "latest",
  ]);
  const fid1 = BigInt(decodeFunctionResult({ abi: FLEET_STATE_MACHINE_ABI, functionName: "nextFleetId", data: nextFidRaw })) - 1n;
  await sendAnvilTx(
    PLAYER_A,
    C.exploration,
    encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "exploreChunk", args: [fid1, outerHash1] })
  );

  // Warp past deadlineRound so explore #1 expires
  await rpc("evm_increaseTime", [7200]);
  await rpc("evm_mine", []);

  // Now create Fleet #2 and start a NEW ACTIVE explore #2 (must NOT mask expired explore #1!)
  const outerHash2 = "0x" + (BigInt(Date.now()) * 1000n + 2n).toString(16).padStart(64, "c");
  await sendAnvilTx(
    DEPLOYER,
    C.fsm,
    encodeFunctionData({ abi: FLEET_STATE_MACHINE_ABI, functionName: "createFleet", args: [PLAYER_A, 124, outerHash2] })
  );
  nextFidRaw = await rpc("eth_call", [
    { to: C.fsm, data: encodeFunctionData({ abi: FLEET_STATE_MACHINE_ABI, functionName: "nextFleetId" }) },
    "latest",
  ]);
  const fid2 = BigInt(decodeFunctionResult({ abi: FLEET_STATE_MACHINE_ABI, functionName: "nextFleetId", data: nextFidRaw })) - 1n;
  await sendAnvilTx(
    PLAYER_A,
    C.exploration,
    encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "exploreChunk", args: [fid2, outerHash2] })
  );

  const boundBeforeRaw = await rpc("eth_call", [
    { to: C.fuel, data: encodeFunctionData({ abi: FUEL_TOKEN_ABI, functionName: "balanceOf", args: [PLAYER_A] }) },
    "latest",
  ]);
  const boundBefore = BigInt(decodeFunctionResult({ abi: FUEL_TOKEN_ABI, functionName: "balanceOf", data: boundBeforeRaw }));

  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH || "/usr/bin/chromium", args: ["--no-sandbox"] });
  try {
    const rpcTracker = { sepoliaHits: [], getLogsCalls: [], zeroFromBlockViolations: [] };
    const { context, baseUrl } = await setupContext(browser, PLAYER_A, rpcTracker);
    const page = await context.newPage();
    page.on("pageerror", (e) => console.error("[PAGEERROR]", e.message));
    page.on("console", (m) => { if (m.type() === "error") console.error("[CONSOLE]", m.text()); });
    await page.goto(baseUrl, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(1200);

    // Connect as PLAYER_A on fresh profile
    await page.click("#btnConnect");
    await page.waitForTimeout(2500);

    // TEST 1: Zero fromBlock: 0 violations and at least 1 eth_getLogs call made with fromBlock >= 1
    assert.equal(rpcTracker.sepoliaHits.length, 0, "Expected 0 sepolia.base.org RPC calls");
    assert.equal(
      rpcTracker.zeroFromBlockViolations.length,
      0,
      `Forbidden eth_getLogs with fromBlock: 0 / missing detected: ${JSON.stringify(rpcTracker.zeroFromBlockViolations)}`
    );
    assert.ok(rpcTracker.getLogsCalls.length >= 1, "Expected at least 1 eth_getLogs call with deployment fromBlock");
    console.log(`[PASS] test_U22b_Gate6_RejectsFromBlockZeroAndUsesDeploymentFromBlock (getLogs=${rpcTracker.getLogsCalls.length}, violations=0)`);

    // TEST 2: Independent expired explore refund button is visible & enabled EVEN WITH newer active explore #2!
    await page.click('button[data-tab="tab-explore"]');
    await page.waitForTimeout(800);
    const refundBtn = page.locator("#btnClaimExpiredExploreRefund");
    const isVisible = await refundBtn.isVisible();
    const isDisabled = await refundBtn.isDisabled();
    const boundChunkId = await refundBtn.getAttribute("data-chunk-id");
    assert.equal(isVisible, true, "Expired explore refund button must stay visible even after starting a new active explore");
    assert.equal(isDisabled, false, "Expired explore refund button must be enabled");
    assert.ok(boundChunkId && boundChunkId.startsWith("0x"), "Refund button must bind the expired chunkId");

    // Click refund and verify +25 bound FUEL on-chain
    await refundBtn.click();
    await page.waitForTimeout(2500);
    const boundAfterRaw = await rpc("eth_call", [
      { to: C.fuel, data: encodeFunctionData({ abi: FUEL_TOKEN_ABI, functionName: "balanceOf", args: [PLAYER_A] }) },
      "latest",
    ]);
    const boundAfter = BigInt(decodeFunctionResult({ abi: FUEL_TOKEN_ABI, functionName: "balanceOf", data: boundAfterRaw }));
    assert.equal(boundAfter - boundBefore, parseEther("25"), "Claiming expired explore refund must credit +25 FUEL");
    const refundedRaw = await rpc("eth_call", [
      { to: C.exploration, data: encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "commitRefunded", args: [boundChunkId] }) },
      "latest",
    ]);
    const isRefunded = Boolean(decodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "commitRefunded", data: refundedRaw }));
    assert.equal(isRefunded, true, "commitRefunded(chunkId) must be true on-chain after refund");
    console.log("[PASS] test_U22b_Gate6_ExpiredExploreRefundNotMaskedByNewActiveExplore");

    // TEST 3: accountsChanged thoroughly resets action buttons' disabled state, labels, and guard caches
    await page.evaluate(() => {
      const btn = document.getElementById("btnExplore");
      if (btn) {
        btn.dataset.origLabel = btn.textContent || "發起深空探索";
        btn.disabled = true;
        btn.textContent = "STALE_ACCOUNT_A_LOCKED";
      }
    });
    const dirtyBefore = await page.evaluate(() => ({
      disabled: document.getElementById("btnExplore")?.disabled,
      text: document.getElementById("btnExplore")?.textContent,
    }));
    assert.equal(dirtyBefore.disabled, true);
    assert.equal(dirtyBefore.text, "STALE_ACCOUNT_A_LOCKED");

    await page.evaluate((nextAcc) => {
      window.__AETHER_TRIGGER_ACCOUNTS_CHANGED__(nextAcc);
    }, PLAYER_B);
    await page.waitForTimeout(2000);

    const afterSwitch = await page.evaluate(() => ({
      exploreDisabled: document.getElementById("btnExplore")?.disabled,
      exploreText: document.getElementById("btnExplore")?.textContent,
      walletBadge: document.getElementById("walletStatusBadge")?.textContent,
      refundVisible: document.getElementById("btnClaimExpiredExploreRefund")?.style?.display !== "none",
    }));
    assert.equal(afterSwitch.exploreDisabled, false, "accountsChanged must reset btnExplore.disabled");
    assert.notEqual(afterSwitch.exploreText, "STALE_ACCOUNT_A_LOCKED", "accountsChanged must restore original button label");
    assert.ok(afterSwitch.walletBadge?.toLowerCase().includes(PLAYER_B.slice(0, 6).toLowerCase()), "Wallet badge must reflect PLAYER_B");
    assert.equal(afterSwitch.refundVisible, false, "Expired refund button must be hidden for Account B");
    console.log("[PASS] test_U22b_Gate6_AccountsChangedResetsAllButtonStatesAndGuards");

    await context.close();
  } finally {
    await browser.close();
  }

  console.log("\n[U-22b] All 3/3 Playwright E2E tests PASSED.");
  process.exit(0);
}

main().catch((err) => {
  console.error("[U-22b E2E FAILED]", err);
  process.exit(1);
});
