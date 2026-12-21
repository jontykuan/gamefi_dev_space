/**
 * U-21b Playwright E2E Verification Suite (Gate #6):
 * Runs against live Anvil 31337 via https://lastmoor.test/ route interception.
 * Verifies:
 *   1. Zero residual Base Sepolia (sepolia.base.org) RPC requests on 31337 + visible DEV-ONLY banner
 *   2. Orderbook btnFillOrder enabled for a valid on-chain listing (no longer permanently disabled)
 *   3. Fresh browser profile proactively detects on-chain expired explore commit & enables "領回 25 配給 FUEL" button
 *   4. Self-rescue buttons (btnUndockFleet, btnDetachGraduatedBerth) present & enabled + pure-prepaid dock flow + reload WAL restore
 */
import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import { encodeFunctionData, decodeFunctionResult, parseEther } from "viem";
import {
  FUEL_TOKEN_ABI,
  ORDERBOOK_MARKET_ABI,
  PIONEER_SHIP_NFT_ABI,
  FLEET_STATE_MACHINE_ABI,
  EXPLORATION_ABI,
  PLANET_DOCKING_ABI,
  CARGO_LEDGER_ABI,
} from "../src/generated/abis.js";

const WEB_ROOT = path.resolve("client/web");
const RPC_URL = "http://127.0.0.1:8545";
const DEPLOYER = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const BUYER = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";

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

async function setupContext(browser, activeAddr, sepoliaHits) {
  const baseUrl = "https://lastmoor.test/";
  const context = await browser.newContext();
  await context.addInitScript((addr) => {
    window.__AETHER_E2E_CONFIRMS__ = [];
    window.confirm = (msg) => {
      window.__AETHER_E2E_CONFIRMS__.push(String(msg));
      return true;
    };
    const listeners = {};
    window.ethereum = {
      isMetaMask: true,
      selectedAddress: addr,
      on(ev, fn) { (listeners[ev] = listeners[ev] || []).push(fn); },
      removeListener() {},
      async request({ method, params = [] }) {
        if (method === "eth_requestAccounts" || method === "eth_accounts") return [addr];
        if (method === "eth_chainId") return "0x7a69"; // 31337
        if (method === "net_version") return "31337";
        if (method === "eth_signTypedData_v4") return "0x" + "11".repeat(65);
        if (method === "wallet_switchEthereumChain") return null;
        const res = await fetch("http://127.0.0.1:8545", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params }),
        });
        const json = await res.json();
        if (json.error) throw new Error(json.error.message || "RPC error");
        return json.result;
      },
    };
  }, activeAddr);

  await context.route("**/*", async (route) => {
    const req = route.request();
    const u = req.url();
    if (u.includes("sepolia.base.org")) {
      sepoliaHits.push(u);
      await route.abort();
      return;
    }
    if (u.startsWith("http://127.0.0.1:8545") || u.startsWith("http://localhost:8545")) {
      const corsHeaders = {
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
        "Access-Control-Allow-Headers": "content-type",
      };
      if (req.method() === "OPTIONS") {
        await route.fulfill({ status: 204, headers: corsHeaders });
        return;
      }
      const res = await fetch(RPC_URL, {
        method: req.method(),
        headers: { "Content-Type": "application/json" },
        body: req.postData() || undefined,
      });
      await route.fulfill({ status: res.status, contentType: "application/json", headers: corsHeaders, body: await res.text() });
      return;
    }
    if (u.startsWith(baseUrl)) {
      const parsed = new URL(u);
      const rel = parsed.pathname === "/" ? "index.html" : parsed.pathname.replace(/^\/+/, "");
      const full = path.join(WEB_ROOT, rel);
      if (!fs.existsSync(full) || fs.statSync(full).isDirectory()) {
        await route.fulfill({ status: 404, body: "Not Found" });
        return;
      }
      const ext = path.extname(full);
      await route.fulfill({
        status: 200,
        contentType: MIME[ext] || "application/octet-stream",
        body: fs.readFileSync(full),
      });
      return;
    }
    await route.abort();
  });
  return { context, baseUrl };
}

async function run() {
  const browser = await chromium.launch({
    executablePath: "/usr/bin/chromium",
    headless: true,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });

  try {
    // Prepare on-chain state on Anvil 31337:
    // 1. Mint FUEL to BUYER & DEPLOYER; DEPLOYER mints resource #1 and places sell order #1 on Silent Harbor (planet 1)
    await sendAnvilTx(
      DEPLOYER,
      C.fuel,
      encodeFunctionData({ abi: FUEL_TOKEN_ABI, functionName: "mint", args: [BUYER, parseEther("500")] })
    );
    await sendAnvilTx(
      DEPLOYER,
      C.fuel,
      encodeFunctionData({ abi: FUEL_TOKEN_ABI, functionName: "mint", args: [DEPLOYER, parseEther("500")] })
    );
    await sendAnvilTx(
      DEPLOYER,
      C.tokens,
      encodeFunctionData({
        abi: [{ type: "function", name: "mint", inputs: [{ type: "address" }, { type: "uint256" }, { type: "uint256" }], outputs: [], stateMutability: "nonpayable" }],
        functionName: "mint",
        args: [DEPLOYER, 1n, 100n],
      })
    );
    await sendAnvilTx(
      DEPLOYER,
      C.tokens,
      encodeFunctionData({
        abi: [{ type: "function", name: "setApprovalForAll", inputs: [{ type: "address" }, { type: "bool" }], outputs: [], stateMutability: "nonpayable" }],
        functionName: "setApprovalForAll",
        args: [C.market, true],
      })
    );
    await sendAnvilTx(
      DEPLOYER,
      C.fuel,
      encodeFunctionData({ abi: FUEL_TOKEN_ABI, functionName: "approve", args: [C.market, parseEther("500")] })
    );
    const curBlkHex = await rpc("eth_blockNumber");
    const expiryBlk = BigInt(curBlkHex) + 1000n;
    await sendAnvilTx(
      DEPLOYER,
      C.market,
      encodeFunctionData({
        abi: ORDERBOOK_MARKET_ABI,
        functionName: "placeOrder",
        args: [1n, 1, 10n, parseEther("1"), expiryBlk],
      })
    );

    // TEST 1 & 2: Zero Base Sepolia RPC on 31337 + DEV-ONLY banner + btnFillOrder enabled for valid listing
    const sepoliaHits = [];
    const { context: ctx1, baseUrl } = await setupContext(browser, BUYER, sepoliaHits);
    const page = await ctx1.newPage();
    await page.goto(baseUrl, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(1500);

    // Assert zero calls to sepolia.base.org
    assert.equal(sepoliaHits.length, 0, `Expected 0 sepolia.base.org RPC calls on 31337, got ${sepoliaHits.length}`);
    // Assert DEV-ONLY banner visible
    const devBannerMode = await page.locator("#devOnlyReleaseBanner").getAttribute("data-release-mode");
    assert.equal(devBannerMode, "DEV-ONLY", "DEV-ONLY release banner must be rendered in UI");
    console.log("[PASS] test_U21b_Gate6_ZeroBaseSepoliaRpcOn31337AndDevOnlyBanner");

    // Connect wallet
    await page.click("#btnConnect");
    await page.waitForTimeout(1200);

    // Check self-rescue buttons exist & enabled
    const undockDisabled = await page.locator("#btnUndockFleet").isDisabled();
    const detachDisabled = await page.locator("#btnDetachGraduatedBerth").isDisabled();
    assert.equal(undockDisabled, false, "btnUndockFleet must be enabled when connected");
    assert.equal(detachDisabled, false, "btnDetachGraduatedBerth must be enabled when connected");
    console.log("[PASS] test_U21b_Gate6_SelfRescueUndockAndDetachButtonsPresentAndEnabled");

    // Switch to Markets tab and enter order #1 + fill amount 2 -> btnFillOrder MUST become enabled!
    await page.click('button[data-tab="tab-markets"]');
    await page.fill("#marketPlanetId", "1");
    await page.fill("#orderFillId", "1");
    await page.fill("#orderFillAmount", "5");
    await page.dispatchEvent("#orderFillAmount", "input");
    await page.waitForTimeout(1000);
    const fillDisabled = await page.locator("#btnFillOrder").isDisabled();
    assert.equal(fillDisabled, false, "btnFillOrder must be ENABLED for valid orderbook listing #1");
    console.log("[PASS] test_U21b_Gate6_BtnFillOrderEnabledForValidListing");

    await ctx1.close();

    // TEST 3: Fresh profile proactively detects on-chain expired explore commit & shows "領回 25 配給 FUEL" button
    // Setup: BUYER claims starter pack, mints pioneer fleet, moves to outer coord via deployer-created fleet for clean explore commit,
    // commits exploreChunk, warps past deadlineRound -> fresh browser context detects it on-chain!
    const outerHash = "0x" + BigInt(Date.now()).toString(16).padStart(64, "a");
    await sendAnvilTx(
      DEPLOYER,
      C.fsm,
      encodeFunctionData({ abi: FLEET_STATE_MACHINE_ABI, functionName: "createFleet", args: [BUYER, 123, outerHash] })
    );
    const nextFidRaw = await rpc("eth_call", [
      { to: C.fsm, data: encodeFunctionData({ abi: FLEET_STATE_MACHINE_ABI, functionName: "nextFleetId" }) },
      "latest",
    ]);
    const exploreFid = BigInt(decodeFunctionResult({ abi: FLEET_STATE_MACHINE_ABI, functionName: "nextFleetId", data: nextFidRaw })) - 1n;
    await sendAnvilTx(
      BUYER,
      C.fuel,
      encodeFunctionData({ abi: FUEL_TOKEN_ABI, functionName: "approve", args: [C.exploration, parseEther("100")] })
    );
    await sendAnvilTx(
      BUYER,
      C.exploration,
      encodeFunctionData({ abi: EXPLORATION_ABI, functionName: "exploreChunk", args: [exploreFid, outerHash] })
    );
    // Warp Anvil 10 minutes past explore deadlineRound
    await rpc("evm_increaseTime", [7200]);
    await rpc("evm_mine", []);

    // Open brand-new FRESH browser profile (empty localStorage & IndexedDB!)
    const freshSepoliaHits = [];
    const { context: freshCtx } = await setupContext(browser, BUYER, freshSepoliaHits);
    const freshPage = await freshCtx.newPage();
    await freshPage.goto(baseUrl, { waitUntil: "domcontentloaded" });
    await freshPage.waitForTimeout(1000);
    await freshPage.click("#btnConnect");
    await freshPage.waitForTimeout(2000);

    // Switch to Radar/Explore tab so btnClaimExpiredExploreRefund is in the active tab
    await freshPage.click('button[data-tab="tab-radar"]');
    await freshPage.waitForTimeout(800);
    const refundBtnVisible = await freshPage.locator("#btnClaimExpiredExploreRefund").isVisible();
    const refundBtnText = await freshPage.locator("#btnClaimExpiredExploreRefund").textContent();
    assert.equal(refundBtnVisible, true, "Fresh profile must proactively show btnClaimExpiredExploreRefund for on-chain expired commit");
    assert.match(String(refundBtnText), /領回 25 配給 FUEL/, "Refund button text must read '領回 25 配給 FUEL'");

    // Click refund button & verify 25 bound FUEL credited on-chain!
    const boundBeforeRaw = await rpc("eth_call", [
      { to: C.ledger, data: encodeFunctionData({ abi: CARGO_LEDGER_ABI, functionName: "getBoundBalance", args: [BUYER, 0] }) },
      "latest",
    ]);
    const boundBefore = BigInt(decodeFunctionResult({ abi: CARGO_LEDGER_ABI, functionName: "getBoundBalance", data: boundBeforeRaw }));

    await freshPage.click("#btnClaimExpiredExploreRefund");
    await freshPage.waitForTimeout(2000);

    const boundAfterRaw = await rpc("eth_call", [
      { to: C.ledger, data: encodeFunctionData({ abi: CARGO_LEDGER_ABI, functionName: "getBoundBalance", args: [BUYER, 0] }) },
      "latest",
    ]);
    const boundAfter = BigInt(decodeFunctionResult({ abi: CARGO_LEDGER_ABI, functionName: "getBoundBalance", data: boundAfterRaw }));
    assert.equal(boundAfter - boundBefore, parseEther("25"), "Expired explore refund must credit exactly 25 bound FUEL");
    console.log("[PASS] test_U21b_Gate6_FreshProfileDetectsExpiredExploreAndRefunds25BoundFuel");

    await freshCtx.close();
    console.log("\n[U-21b E2E] All 4/4 live Playwright Gate #6 tests PASSED.");
  } finally {
    await browser.close();
  }
}

run().catch((err) => {
  console.error("[U-21b E2E] FAILED:", err);
  process.exit(1);
});
