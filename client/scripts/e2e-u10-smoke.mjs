#!/usr/bin/env node
/**
 * Playwright U-10 Smoke Test:
 * Verifies all 5 U-10 acceptance criteria in headless Chromium:
 *  1. Simulated tx revert (status 0x0) -> UI shows error, NEVER prints success log.
 *  2. Empty / "abc" in refine batch & Deed price -> blocked client-side, 0 wallet tx calls.
 *  3. 10 rapid clicks on refine button -> exactly 1 tx triggered, button disabled while in-flight.
 *  4. accountsChanged switch (Account A -> Account B) -> HUD & fleet inputs reset, zero stale fleet #1.
 *  5. btnBuyShip -> calls Shipyard.buyListedShip(uint256,uint256) matching contract ABI cleanly.
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright-core";
import { encodeAbiParameters, keccak256, toHex } from "viem";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WEB_DIR = path.resolve(__dirname, "../web");

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".wasm": "application/wasm",
};

function sel(sig) {
  return keccak256(toHex(sig)).slice(0, 10).toLowerCase();
}

const SELECTORS = {
  pioneerFleetOf: sel("pioneerFleetOf(address)"),
  getFleetInfo: sel("getFleetInfo(uint256)"),
  getBoundBalance: sel("getBoundBalance(address,uint16)"),
  balanceOf: sel("balanceOf(address)"),
  starterClaimed: sel("starterClaimed(address)"),
  buyListedShip: sel("buyListedShip(uint256,uint256)"),
  craft: sel("craft(uint16,uint256,uint256,bool)"),
};

const ACCOUNT_A = "0x72cc12D6783f635E6C4b2530EE13A70F3403CD38";
const ACCOUNT_B = "0x9999999999999999999999999999999999999999";

async function main() {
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

    const encUint0 = encodeAbiParameters([{ type: "uint256" }], [0n]);
    const encUint1 = encodeAbiParameters([{ type: "uint256" }], [1n]);
    const encFuel500 = encodeAbiParameters([{ type: "uint256" }], [500n * 10n ** 18n]);
    const encBoolTrue = encodeAbiParameters([{ type: "bool" }], [true]);
    const encBoolFalse = encodeAbiParameters([{ type: "bool" }], [false]);
    const encFleetA = encodeAbiParameters(
      [
        {
          type: "tuple",
          components: [
            { name: "owner", type: "address" },
            { name: "state", type: "uint8" },
            { name: "lastActionAt", type: "uint64" },
            { name: "moveNonce", type: "uint64" },
            { name: "sectorId", type: "uint32" },
            { name: "coordHash", type: "bytes32" },
            { name: "dockedPlanetId", type: "uint256" },
            { name: "immuneUntil", type: "uint64" },
          ],
        },
      ],
      [
        {
          owner: ACCOUNT_A,
          state: 0,
          lastActionAt: 1700000000n,
          moveNonce: 0n,
          sectorId: 1,
          coordHash: "0x1111111111111111111111111111111111111111111111111111111111111111",
          dockedPlanetId: 1n,
          immuneUntil: 0n,
        },
      ]
    );

    await page.route("https://lastmoor.test/**", async (route) => {
      const reqUrl = new URL(route.request().url());
      const relPath = reqUrl.pathname === "/" ? "index.html" : reqUrl.pathname.replace(/^\/+/, "");
      const filePath = path.join(WEB_DIR, relPath);
      if (!filePath.startsWith(WEB_DIR) || !fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
        await route.fulfill({ status: 404, body: "Not Found" });
        return;
      }
      // Inject mock addresses for undeployed Base Sepolia modules during smoke test
      if (relPath.endsWith("deployments.json")) {
        const manifest = JSON.parse(fs.readFileSync(filePath, "utf8"));
        const c = manifest.networks["84532"].contracts;
        c.recipeEngine = c.recipeEngine || "0x1111111111111111111111111111111111111001";
        c.shipyard = c.shipyard || "0x1111111111111111111111111111111111111002";
        c.deedMarket = c.deedMarket || "0x1111111111111111111111111111111111111003";
        c.deedNft = c.deedNft || "0x1111111111111111111111111111111111111004";
        await route.fulfill({
          status: 200,
          contentType: "application/json; charset=utf-8",
          body: JSON.stringify(manifest),
        });
        return;
      }
      const ext = path.extname(filePath);
      await route.fulfill({
        status: 200,
        contentType: MIME[ext] || "application/octet-stream",
        body: fs.readFileSync(filePath),
      });
    });

    await page.route("https://sepolia.base.org**", async (route) => {
      try {
        if (page.isClosed()) {
          await route.abort().catch(() => {});
          return;
        }
        const body = JSON.parse(route.request().postData() || "{}");
        const result = await page.evaluate(
          ({ method, params }) => window.ethereum.request({ method, params }),
          { method: body.method, params: body.params || [] }
        );
        await route.fulfill({
          status: 200,
          contentType: "application/json",
          body: JSON.stringify({ jsonrpc: "2.0", id: body.id ?? 1, result }),
        });
      } catch {
        await route.abort().catch(() => {});
      }
    });

    await page.addInitScript(
      ({ SELECTORS, ACCOUNT_A, ACCOUNT_B, encUint0, encUint1, encFuel500, encBoolTrue, encBoolFalse, encFleetA }) => {
        const listeners = new Map();
        let currentAccount = ACCOUNT_A;
        let txCounter = 0;

        window.__txCalls = [];
        window.__nextReceiptStatus = "0x1";
        window.__receiptDelayMs = 0;

        window.__emitEthEvent = (eventName, payload) => {
          if (eventName === "accountsChanged") {
            currentAccount = Array.isArray(payload) && payload.length > 0 ? payload[0] : null;
          }
          const fns = listeners.get(eventName) || [];
          for (const fn of fns) fn(payload);
        };

        window.ethereum = {
          on(eventName, fn) {
            if (!listeners.has(eventName)) listeners.set(eventName, []);
            listeners.get(eventName).push(fn);
          },
          removeListener(eventName, fn) {
            const arr = listeners.get(eventName) || [];
            listeners.set(eventName, arr.filter((x) => x !== fn));
          },
          async request({ method, params = [] }) {
            if (method === "eth_requestAccounts" || method === "eth_accounts") {
              return currentAccount ? [currentAccount] : [];
            }
            if (method === "eth_chainId") {
              return "0x14a34"; // 84532 Base Sepolia
            }
            if (method === "eth_blockNumber") {
              return "0x100";
            }
            if (method === "eth_sendTransaction") {
              txCounter += 1;
              const tx = params[0] || {};
              window.__txCalls.push({ to: tx.to, data: tx.data, from: tx.from });
              return "0x" + String(txCounter).padStart(64, "a");
            }
            if (method === "eth_getTransactionReceipt") {
              const txHash = params[0];
              if (window.__receiptDelayMs > 0) {
                await new Promise((r) => setTimeout(r, window.__receiptDelayMs));
              }
              return {
                transactionHash: txHash,
                status: window.__nextReceiptStatus,
                blockNumber: "0x101",
              };
            }
            if (method === "eth_call") {
              const data = String(params[0]?.data || "").toLowerCase();
              const sig = data.slice(0, 10);
              const isAccB = data.includes(ACCOUNT_B.slice(2).toLowerCase());
              if (sig === SELECTORS.pioneerFleetOf) {
                return isAccB ? encUint0 : encUint1;
              }
              if (sig === SELECTORS.getFleetInfo) {
                return encFleetA;
              }
              if (sig === SELECTORS.getBoundBalance || sig === SELECTORS.balanceOf) {
                return isAccB ? encUint0 : encFuel500;
              }
              if (sig === SELECTORS.starterClaimed) {
                return isAccB ? encBoolFalse : encBoolTrue;
              }
              return encUint0;
            }
            return "0x0";
          },
        };
      },
      { SELECTORS, ACCOUNT_A, ACCOUNT_B, encUint0, encUint1, encFuel500, encBoolTrue, encBoolFalse, encFleetA }
    );

    await page.goto("https://lastmoor.test/", { waitUntil: "networkidle" });

    // Connect Wallet as Account A
    await page.click("#btnConnect");
    await page.waitForFunction(() => document.getElementById("hudFleetId")?.textContent?.trim() === "#1", {
      timeout: 10000,
    });

    // =========================================================================
    // 1. Simulated tx revert (status 0x0) -> UI shows error, NEVER prints success
    // =========================================================================
    await page.evaluate(() => {
      window.__txCalls = [];
      window.__nextReceiptStatus = "0x0";
      window.__receiptDelayMs = 30;
      document.getElementById("economyLog").textContent = "";
      document.getElementById("econFleetId").value = "1";
      document.getElementById("recBatchCount").value = "1";
      const btn = document.getElementById("btnExecuteRefine");
      btn.disabled = false;
      btn.click();
    });
    await page.waitForFunction(
      () => {
        const log = document.getElementById("economyLog")?.textContent || "";
        const btn = document.getElementById("btnExecuteRefine");
        return log.trim().length > 0 && !btn.disabled;
      },
      { timeout: 10000 }
    );
    const revertTxCount = await page.evaluate(() => window.__txCalls.length);
    assert.equal(revertTxCount, 1, `Revert test must have sent 1 tx, got ${revertTxCount}`);
    const revertLog = await page.locator("#economyLog").textContent();
    assert.ok(!revertLog.includes("精煉完成"), `Revert test must NEVER print success, got: ${revertLog}`);
    assert.ok(
      revertLog.includes("失敗") || revertLog.includes("未通過") || revertLog.includes("回滾"),
      `Revert test must show failure message, got: ${revertLog}`
    );
    console.log("[U-10 Check 1/5] PASS: Simulated tx revert (status 0x0) blocked success log and showed error.");

    // =========================================================================
    // 2. Empty or "abc" in refine / Deed price -> blocked client-side, 0 tx calls
    // =========================================================================
    for (const badVal of ["", "   ", "abc", "0", "-5"]) {
      await page.evaluate((val) => {
        window.__txCalls = [];
        document.getElementById("economyLog").textContent = "";
        document.getElementById("econFleetId").value = "1";
        document.getElementById("recBatchCount").value = val;
        const btn = document.getElementById("btnExecuteRefine");
        btn.disabled = false;
        btn.click();
      }, badVal);
      await page.waitForTimeout(60);
      const txCount = await page.evaluate(() => window.__txCalls.length);
      assert.equal(txCount, 0, `Refine with "${badVal}" must not trigger wallet tx`);
      const errText = await page.locator("#economyLog").textContent();
      assert.ok(errText.includes("失敗") || errText.includes("正整數"), `Expected validation error for refine "${badVal}", got: ${errText}`);
    }

    for (const badPrice of ["", "abc", "0", "-10"]) {
      await page.evaluate((val) => {
        window.__txCalls = [];
        document.getElementById("deedMarketLog").textContent = "";
        document.getElementById("deedTokenId").value = "1";
        const priceEl = document.getElementById("deedPriceFuel") || document.getElementById("deedPriceWei");
        if (priceEl) priceEl.value = val;
        const btn = document.getElementById("btnListDeed");
        btn.disabled = false;
        btn.click();
      }, badPrice);
      await page.waitForTimeout(60);
      const txCount = await page.evaluate(() => window.__txCalls.length);
      assert.equal(txCount, 0, `ListDeed with price "${badPrice}" must not trigger wallet tx`);
      const errText = await page.locator("#deedMarketLog").textContent();
      assert.ok(errText.includes("失敗") || errText.includes("大於 0"), `Expected validation error for deed price "${badPrice}", got: ${errText}`);
    }
    console.log("[U-10 Check 2/5] PASS: Empty/'abc'/invalid inputs blocked client-side with 0 wallet tx.");

    // =========================================================================
    // 3. 10 rapid clicks on refine -> only 1 tx triggered, button stays disabled
    // =========================================================================
    const rapidState = await page.evaluate(async () => {
      window.__txCalls = [];
      window.__nextReceiptStatus = "0x1";
      window.__receiptDelayMs = 350;
      document.getElementById("economyLog").textContent = "";
      document.getElementById("econFleetId").value = "1";
      document.getElementById("recBatchCount").value = "1";
      const btn = document.getElementById("btnExecuteRefine");
      btn.disabled = false;
      for (let i = 0; i < 10; i++) {
        btn.click();
      }
      await new Promise((r) => setTimeout(r, 50));
      return { disabledMidFlight: btn.disabled, callsMidFlight: window.__txCalls.length };
    });
    assert.equal(rapidState.disabledMidFlight, true, "Button must be disabled while tx is in-flight");
    await page.waitForFunction(
      () => {
        const btn = document.getElementById("btnExecuteRefine");
        const log = document.getElementById("economyLog")?.textContent || "";
        return !btn.disabled && log.includes("精煉完成");
      },
      { timeout: 10000 }
    );
    const rapidTxCount = await page.evaluate(() => window.__txCalls.length);
    assert.equal(rapidTxCount, 1, `10 rapid clicks must trigger exactly 1 tx, got ${rapidTxCount}`);
    console.log("[U-10 Check 3/5] PASS: 10 rapid clicks triggered exactly 1 tx with button disabled mid-flight.");

    // =========================================================================
    // 4. accountsChanged switch -> HUD refreshes immediately, zero stale fleets
    // =========================================================================
    await page.evaluate((accB) => {
      window.__emitEthEvent("accountsChanged", [accB]);
    }, ACCOUNT_B);
    await page.waitForFunction(
      () => document.getElementById("hudFleetId")?.textContent?.trim() === "無自有艦隊",
      { timeout: 10000 }
    );
    const postSwitch = await page.evaluate(() => ({
      hudFleetId: document.getElementById("hudFleetId")?.textContent?.trim(),
      econFleetId: document.getElementById("econFleetId")?.value,
      badge: document.getElementById("walletStatusBadge")?.textContent?.trim(),
    }));
    assert.equal(postSwitch.hudFleetId, "無自有艦隊", "HUD must show 無自有艦隊 for Account B");
    assert.equal(postSwitch.econFleetId, "", "Account-scoped econFleetId must be cleared on account switch");
    assert.ok(postSwitch.badge.startsWith("0x9999"), `Wallet badge must reflect Account B, got: ${postSwitch.badge}`);
    console.log("[U-10 Check 4/5] PASS: accountsChanged cleared stale fleet #1 and refreshed HUD to Account B.");

    // =========================================================================
    // 5. btnBuyShip -> calls Shipyard.buyListedShip(uint256,uint256) matching ABI
    // =========================================================================
    await page.evaluate(() => {
      window.__txCalls = [];
      window.__nextReceiptStatus = "0x1";
      window.__receiptDelayMs = 20;
      document.getElementById("shipMarketLog").textContent = "";
      document.getElementById("shipMarketListingId").value = "7";
      document.getElementById("shipBuyTargetFleetId").value = "2";
      const btn = document.getElementById("btnBuyShip");
      btn.disabled = false;
      btn.click();
    });
    await page.waitForFunction(
      () => {
        const btn = document.getElementById("btnBuyShip");
        const log = document.getElementById("shipMarketLog")?.textContent || "";
        return !btn.disabled && log.trim().length > 0;
      },
      { timeout: 10000 }
    );
    const buyShipResult = await page.evaluate(() => ({
      calls: window.__txCalls,
      log: document.getElementById("shipMarketLog")?.textContent || "",
    }));
    assert.equal(buyShipResult.calls.length, 1, `btnBuyShip must trigger 1 tx, got ${buyShipResult.calls.length}`);
    const actualSelector = String(buyShipResult.calls[0].data || "").slice(0, 10).toLowerCase();
    assert.equal(
      actualSelector,
      SELECTORS.buyListedShip,
      `btnBuyShip must encode buyListedShip(uint256,uint256) (${SELECTORS.buyListedShip}), got ${actualSelector}`
    );
    assert.ok(!buyShipResult.log.includes("失敗"), `btnBuyShip must succeed without ABI error, got: ${buyShipResult.log}`);
    console.log(`[U-10 Check 5/5] PASS: btnBuyShip encoded buyListedShip(uint256,uint256) (${actualSelector}) cleanly.`);

    console.log("[e2e-u10-smoke] ALL 5/5 ACCEPTANCE CHECKS PASSED.");
  } finally {
    await browser.close();
  }
}

main().catch((err) => {
  console.error("[e2e-u10-smoke] FAILED:", err);
  process.exit(1);
});
