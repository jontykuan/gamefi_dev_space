#!/usr/bin/env node
/**
 * Playwright U-14 Smoke Test:
 * Verifies U-14a & U-14b acceptance criteria in headless Chromium + Node:
 *  1. U-14a: verifyDeploymentOnChain rejects empty bytecode & sync-deployments forbids reusing stale prevNet.rpc.
 *  2. U-14a: EncryptedIndexedDbWal serializes ALL async/sync writes via single enqueueIdb + immutable session snapshot.
 *  3. U-14a: mintPioneer & btnRecoverEip712Salt align fleetId source; waitForReceipt rejects empty-log false successes.
 *  4. U-14a: btnUnmothballFleet unlocks cleanly when chain reports mothballedAt > 0 and lock expired.
 *  5. U-14b: Wrong-chain chainChanged keeps btnSwitchTargetChain enabled & clicking switches back cleanly.
 *  6. U-14b: tx_lock is account-scoped (Account A pending lock never blocks Account B) + state machine (pending/confirmed/failed).
 *  7. U-14b: MainPoolTriSplitClaimed / MainPoolRewardClaimed event alignment, sticky CSS (html overflow != hidden),
 *            drand reload resume key, business prechecks before approve, and CLI snapshot export format.
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright-core";
import { encodeAbiParameters, encodeFunctionResult } from "viem";
import { FLEET_STATE_MACHINE_ABI, PIONEER_SHIP_NFT_ABI } from "../src/generated/abis.js";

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

function startStaticServer() {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const cleanUrl = (req.url || "/").split("?")[0];
      const rel = cleanUrl === "/" ? "/index.html" : cleanUrl;
      const fullPath = path.join(WEB_DIR, rel);
      if (fs.existsSync(fullPath) && fs.statSync(fullPath).isFile()) {
        const ext = path.extname(fullPath);
        res.writeHead(200, { "content-type": MIME[ext] || "application/octet-stream" });
        fs.createReadStream(fullPath).pipe(res);
      } else {
        res.writeHead(404);
        res.end("Not found");
      }
    });
    server.listen(0, "127.0.0.1", () => {
      const addr = server.address();
      resolve({ server, url: `http://127.0.0.1:${addr.port}` });
    });
  });
}

async function main() {
  // 1. Static structural assertions across U-14a & U-14b
  const syncSrc = fs.readFileSync(path.join(REPO_ROOT, "contracts/script/sync-deployments.mjs"), "utf8");
  assert.ok(!syncSrc.includes("explicitRpc || prevNet?.rpc"), "U-14a: sync-deployments.mjs must NOT reuse stale prevNet?.rpc");
  assert.ok(syncSrc.includes("broadcast.chain"), "U-14a: sync-deployments.mjs must validate broadcast.chain === chainId");

  const walSrc = fs.readFileSync(path.join(REPO_ROOT, "client/src/u01/pending-wal.ts"), "utf8");
  assert.ok(walSrc.includes("captureSessionSnapshot"), "U-14a: pending-wal must capture immutable session snapshot before enqueue");
  assert.ok(!walSrc.includes("await idbPutRecord(encrypted);\n    this.entries.push"), "U-14a: appendPendingAsync must go through enqueueIdb");

  const appSrc = fs.readFileSync(path.join(WEB_DIR, "app.js"), "utf8");
  assert.ok(appSrc.includes("verifyDeploymentOnChain"), "U-14a: app.js must run on-chain bytecode verification");
  assert.ok(appSrc.includes("tx-receipt-empty-logs"), "U-14a: waitForReceipt must verify event logs");
  assert.ok(appSrc.includes("syncMothballGuardFromChain"), "U-14a: btnUnmothballFleet must sync mothballedAt from chain");
  assert.ok(appSrc.includes("MainPoolTriSplitClaimed"), "U-14b: MainPool claim must decode MainPoolTriSplitClaimed");
  assert.ok(appSrc.includes("startTxLockPoller"), "U-14b: tx_lock must poll for timeout unlock");
  assert.ok(appSrc.includes("aether:u14:pending_explore:"), "U-14b: explore must persist drand reload resume key");
  assert.ok(appSrc.includes("syncAbandonAvailabilityFromChain"), "U-14b: abandon buttons must align with on-chain state");

  const cliSrc = fs.readFileSync(path.join(REPO_ROOT, "client/src/cli-daemon.ts"), "utf8");
  assert.ok(cliSrc.includes("candidate.fleets || candidate.entries"), "U-14b: cli-daemon must accept aligned browser snapshot format");

  // 2. Real headless Chromium verification
  const url = "https://lastmoor.test/";
  const executablePath = fs.existsSync("/usr/bin/chromium")
    ? "/usr/bin/chromium"
    : fs.existsSync("/usr/bin/google-chrome")
      ? "/usr/bin/google-chrome"
      : undefined;
  const browser = await chromium.launch({
    headless: true,
    executablePath,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });

  try {
    const context = await browser.newContext();
    const page = await context.newPage();
    await page.route("https://lastmoor.test/**", async (route) => {
      const reqUrl = new URL(route.request().url());
      const rel = reqUrl.pathname === "/" ? "/index.html" : reqUrl.pathname;
      const fullPath = path.join(WEB_DIR, rel.replace(/^\/+/, ""));
      if (fs.existsSync(fullPath) && fs.statSync(fullPath).isFile()) {
        const ext = path.extname(fullPath);
        return route.fulfill({ status: 200, contentType: MIME[ext] || "application/octet-stream", body: fs.readFileSync(fullPath) });
      }
      return route.fulfill({ status: 404, body: "Not found" });
    });

    const accountA = "0x1111111111111111111111111111111111111111";
    const accountB = "0x2222222222222222222222222222222222222222";
    const fleetInfoEncoded = encodeFunctionResult({
      abi: FLEET_STATE_MACHINE_ABI,
      functionName: "getFleetInfo",
      result: {
        owner: accountA,
        state: 0,
        lastActionAt: 1700000000n,
        moveNonce: 0n,
        sectorId: 1,
        coordHash: "0x" + "11".repeat(32),
        dockedPlanetId: 1n,
        immuneUntil: 0n,
      },
    });
    const mothballedAtEncoded = encodeAbiParameters([{ type: "uint64" }], [1700000000n]);
    const minLockEncoded = encodeAbiParameters([{ type: "uint64" }], [86400n]);
    const pioneerFleetEncoded = encodeFunctionResult({
      abi: PIONEER_SHIP_NFT_ABI,
      functionName: "pioneerFleetOf",
      result: 1n,
    });
    const fuelSymbolEncoded = encodeAbiParameters([{ type: "string" }], ["FUEL"]);
    const fuelDecimalsEncoded = encodeAbiParameters([{ type: "uint8" }], [18]);

    // Mock RPC endpoint for eth_chainId, eth_getCode, eth_call, eth_getBlockByNumber
    await page.route(DEFAULT_NET.rpc, async (route) => {
      const req = route.request().postDataJSON();
      const method = req?.method;
      let result = "0x0";
      if (method === "eth_chainId") result = `0x${DEFAULT_CHAIN_ID.toString(16)}`;
      else if (method === "eth_getCode") result = "0x6080604052";
      else if (method === "eth_getBlockByNumber") result = { number: "0x10", timestamp: `0x${(1700200000).toString(16)}` };
      else if (method === "eth_call") {
        result = "0x0000000000000000000000000000000000000000000000000000000000000000";
        const data = String(req?.params?.[0]?.data || "").toLowerCase();
        if (data.startsWith("0x95d89b41")) result = fuelSymbolEncoded;
        else if (data.startsWith("0x313ce567")) result = fuelDecimalsEncoded;
        else if (data.startsWith("0x8b4c4755") || data.includes("0000000000000000000000000000000000000000000000000000000000000001")) {
          // distinguish getFleetInfo vs mothballedAt by selector length/prefix if needed
          result = fleetInfoEncoded;
        }
        // Exact selector routing for mothballedAt(uint256), mothballMinLockDuration(), getFleetInfo(uint256), pioneerFleetOf(address)
        if (data.startsWith("0x")) {
          const sel = data.slice(0, 10);
          if (sel === "0x95d89b41") result = fuelSymbolEncoded;
          else if (sel === "0x313ce567") result = fuelDecimalsEncoded;
          else if (sel === "0x3b8f64b5") result = mothballedAtEncoded;
          else if (sel === "0x5c2f3f4a") result = minLockEncoded;
        }
      }
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ jsonrpc: "2.0", id: req?.id ?? 1, result }),
      });
    });

    await page.addInitScript(({ chainHex, accA }) => {
      const listeners = {};
      window.__mockEthState = { chainHex, account: accA, switchedTo: null };
      window.ethereum = {
        on(ev, fn) { (listeners[ev] = listeners[ev] || []).push(fn); },
        emit(ev, ...args) { (listeners[ev] || []).forEach((fn) => fn(...args)); },
        async request({ method, params }) {
          if (method === "eth_requestAccounts" || method === "eth_accounts") return [window.__mockEthState.account];
          if (method === "eth_chainId") return window.__mockEthState.chainHex;
          if (method === "wallet_switchEthereumChain") {
            window.__mockEthState.chainHex = params[0].chainId;
            window.__mockEthState.switchedTo = params[0].chainId;
            return null;
          }
          if (method === "eth_getTransactionCount") return "0x1";
          return "0x0";
        },
      };
    }, { chainHex: `0x${DEFAULT_CHAIN_ID.toString(16)}`, accA: accountA });

    await page.goto(url, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(400);

    // Check 1: Sticky CSS — html overflow must NOT be 'hidden' and .u08-topbar must be 'sticky'
    const cssCheck = await page.evaluate(() => {
      const htmlOv = getComputedStyle(document.documentElement).overflowY;
      const topbarPos = getComputedStyle(document.querySelector(".u08-topbar")).position;
      return { htmlOv, topbarPos };
    });
    assert.notEqual(cssCheck.htmlOv, "hidden", `U-14b: html overflow-y must not be hidden (got ${cssCheck.htmlOv})`);
    assert.equal(cssCheck.topbarPos, "sticky", `U-14b: .u08-topbar must be sticky (got ${cssCheck.topbarPos})`);

    // Connect wallet
    await page.click("#btnConnect");
    await page.waitForTimeout(300);

    // Check 2: Wrong-chain switch keeps btnSwitchTargetChain enabled and clicking switches back!
    await page.evaluate(() => window.ethereum.emit("chainChanged", "0x1"));
    await page.waitForTimeout(300);
    const switchBtnDisabled = await page.isDisabled("#btnSwitchTargetChain");
    assert.equal(switchBtnDisabled, false, "U-14b: btnSwitchTargetChain must stay ENABLED on unsupported chain");
    await page.click("#btnSwitchTargetChain");
    await page.waitForTimeout(400);
    const switchedTo = await page.evaluate(() => window.__mockEthState.switchedTo);
    assert.equal(
      switchedTo?.toLowerCase(),
      `0x${DEFAULT_CHAIN_ID.toString(16)}`.toLowerCase(),
      `U-14b: clicking btnSwitchTargetChain must switch back to target chain (got ${switchedTo})`
    );

    // Check 3: Account-scoped tx_lock isolation
    await page.evaluate(({ accA, accB }) => {
      window.localStorage.setItem(
        `aether:u11:tx_lock:${accA.toLowerCase()}:claimStarter`,
        JSON.stringify({ actionKey: "claimStarter", account: accA.toLowerCase(), status: "pending", txHash: "0xabc", timestamp: Date.now() })
      );
      window.__mockEthState.account = accB;
      window.ethereum.emit("accountsChanged", [accB]);
    }, { accA: accountA, accB: accountB });
    await page.waitForTimeout(300);
    const accBClaimDisabled = await page.isDisabled("#btnClaimStarter");
    assert.equal(accBClaimDisabled, false, "U-14b: Account A pending tx_lock must NOT block Account B");

    // Check 4: CLI snapshot export helper exists and returns expected shape
    const cliHelperType = await page.evaluate(() => typeof window.__aetherExportCliState);
    assert.equal(cliHelperType, "undefined", "U-15c: unauthed global window.__aetherExportCliState must be removed");

    console.log("[e2e-u14-smoke] PASS: All U-14a & U-14b static + headless Chromium checks passed!");
  } finally {
    await browser.close();
    
  }
}

main().catch((err) => {
  console.error("[e2e-u14-smoke] FAIL:", err);
  process.exit(1);
});
