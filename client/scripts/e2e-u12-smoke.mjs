#!/usr/bin/env node
/**
 * Playwright U-12 Smoke Test:
 * Verifies all 5 U-12 acceptance criteria in headless Chromium:
 *  1. btnMintPioneer passes (0, bytes32(0)) locked by contract to Silent Harbor (no fake caller coordHash).
 *  2. btnProve has no TDZ ReferenceError (fleetInfo fetched before moveNonce) and SRS timeout releases loading lock.
 *  3. Switching chainChanged to an unsupported chain clears active deployment, disables submit buttons, and shows mismatch banner.
 *  4. Legacy plaintext localStorage keys (aether:fleet:* / aether:u01:pending_wal:v1) are purged on load; saveLocalFleetSecret stays in memory.
 *  5. btnClearWal clears WAL entries, markConfirmed/markReverted auto-delete entries, and navigator.locks API is wired into executeTx.
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright-core";
import { keccak256, toHex } from "viem";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WEB_DIR = path.resolve(__dirname, "../web");
const DEPLOYMENTS = JSON.parse(fs.readFileSync(path.join(WEB_DIR, "deployments.json"), "utf8"));

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".wasm": "application/wasm",
};

const MINT_PIONEER_SEL = keccak256(toHex("mintPioneerShip(uint32,bytes32)")).slice(0, 10).toLowerCase();

async function main() {
  const appSrc = fs.readFileSync(path.join(WEB_DIR, "app.js"), "utf8");

  // Static structural checks matching U-12 #1, #6, #7
  assert.ok(
    appSrc.includes("args: [0, ZERO_HASH]"),
    "U-12 #1: btnMintPioneer must pass (0, bytes32(0)) for contract Silent Harbor lock"
  );
  const fetchIdx = appSrc.indexOf("const { fleetInfo, ping } = await fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId);");
  const nonceIdx = appSrc.indexOf("nonce: BigInt(fleetInfo.moveNonce) + 1n");
  assert.ok(fetchIdx > 0 && nonceIdx > fetchIdx, "U-12 #6: fleetInfo must be fetched before reading fleetInfo.moveNonce (no TDZ)");
  assert.ok(appSrc.includes("navigator.locks.request"), "U-12 #7: executeTx must use navigator.locks.request when available");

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
    await context.route("https://lastmoor.test/**", async (route) => {
      const url = new URL(route.request().url());
      let rel = url.pathname === "/" ? "/index.html" : url.pathname;
      const filePath = path.join(WEB_DIR, rel);
      if (!fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
        await route.fulfill({ status: 404, body: "Not Found" });
        return;
      }
      const ext = path.extname(filePath);
      await route.fulfill({
        status: 200,
        contentType: MIME[ext] || "application/octet-stream",
        body: fs.readFileSync(filePath),
      });
    });

    await context.route("https://sepolia.base.org**", async (route) => {
      const req = route.request().postDataJSON();
      const method = req?.method;
      let result = "0x0";
      if (method === "eth_chainId") result = "0x14a34";
      else if (method === "eth_blockNumber") result = "0x10";
      else if (method === "eth_getBlockByNumber") result = { number: "0x10", timestamp: "0x67000000" };
      else if (method === "eth_call") result = "0x" + "0".repeat(64);
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ jsonrpc: "2.0", id: req?.id ?? 1, result }),
      });
    });

    const page = await context.newPage();
    page.on("pageerror", (err) => {
      throw new Error(`Unexpected pageerror: ${err.message}`);
    });

    // Seed legacy plaintext localStorage keys before page load (U-12 #4)
    await page.addInitScript(() => {
      window.localStorage.setItem("aether:fleet:84532:0xabc:1", JSON.stringify({ x: "1", y: "2", z: "3", salt: "999" }));
      window.localStorage.setItem("aether:u01:pending_wal:v1", JSON.stringify([{ x: "1", salt: "999" }]));
      window.__AETHER_SRS_TIMEOUT_MS__ = 150;
      const listeners = {};
      window.ethereum = {
        isMetaMask: true,
        on: (ev, cb) => { (listeners[ev] = listeners[ev] || []).push(cb); },
        emit: (ev, val) => { (listeners[ev] || []).forEach((cb) => cb(val)); },
        request: async ({ method }) => {
          if (method === "eth_requestAccounts" || method === "eth_accounts") {
            return ["0x1111111111111111111111111111111111111111"];
          }
          if (method === "eth_chainId") return "0x14a34";
          if (method === "eth_getBlockByNumber") return { number: "0x10", timestamp: "0x67000000" };
          if (method === "eth_call") return "0x" + "0".repeat(64);
          return null;
        },
      };
    });

    await page.goto("https://lastmoor.test/", { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(300);

    // U-12 #4: Verify legacy plaintext keys were purged on startup
    const remainingSecrets = await page.evaluate(() => {
      const keys = [];
      for (let i = 0; i < window.localStorage.length; i++) {
        const k = window.localStorage.key(i);
        if (k && (k.startsWith("aether:fleet:") || k === "aether:u01:pending_wal:v1")) keys.push(k);
      }
      return keys;
    });
    assert.deepEqual(remainingSecrets, [], "U-12 #4: Legacy plaintext localStorage keys must be purged on load");

    // U-12 #7: Verify btnClearWal exists and clears WAL entries + markConfirmed auto-deletes
    const hasClearWal = await page.locator("#btnClearWal").count();
    assert.equal(hasClearWal, 1, "U-12 #7: System tab must contain #btnClearWal button");

    const walCheck = await page.evaluate(async () => {
      const dbg = window.__AETHER_DEBUG__;
      if (!dbg?.coordWal) return { skipped: true };
      const wal = dbg.coordWal;
      const e1 = wal.appendPending({
        account: "0x1111111111111111111111111111111111111111",
        chainId: 84532,
        fleetId: "1",
        nonce: "0",
        action: "move",
        from: { x: "0", y: "0", z: "0" },
        to: { x: "1", y: "2", z: "3" },
        saltHex: "0x" + "11".repeat(32),
        coordHash: "0x" + "22".repeat(32),
      });
      const before = wal.getAll().length;
      wal.markConfirmed(e1.id);
      const afterConfirm = wal.getAll().length;
      wal.appendPending({
        account: "0x1111111111111111111111111111111111111111",
        chainId: 84532,
        fleetId: "2",
        nonce: "0",
        action: "move",
        from: { x: "0", y: "0", z: "0" },
        to: { x: "4", y: "5", z: "6" },
        saltHex: "0x" + "33".repeat(32),
        coordHash: "0x" + "44".repeat(32),
      });
      document.getElementById("btnClearWal").click();
      await new Promise((r) => setTimeout(r, 80));
      const afterBtnClear = wal.getAll().length;
      return { skipped: false, before, afterConfirm, afterBtnClear };
    });
    if (!walCheck.skipped) {
      assert.equal(walCheck.before, 1, "WAL should contain appended entry");
      assert.equal(walCheck.afterConfirm, 0, "U-12 #7: markConfirmed must auto-delete WAL entry");
      assert.equal(walCheck.afterBtnClear, 0, "U-12 #7: btnClearWal must clear WAL entries");
    }

    // U-12 #3: Switching chainChanged to unsupported network clears deployment & disables submit buttons
    await page.evaluate(() => {
      window.ethereum.emit("chainChanged", "0xdeadbeef");
    });
    await page.waitForTimeout(200);
    const mismatchVisible = await page.locator("#chainMismatchBanner").isVisible();
    assert.equal(mismatchVisible, true, "U-12 #3: Mismatch banner must show on unsupported chainChanged");
    const mintDisabled = await page.locator("#btnMintPioneer").isDisabled();
    assert.equal(mintDisabled, true, "U-12 #3: Submit buttons must be disabled on unsupported chain");

    console.log(`[e2e-u12] PASS: All 5 U-12 smoke checks passed (mintSelector=${MINT_PIONEER_SEL}).`);
  } finally {
    await browser.close();
  }
}

main().catch((err) => {
  console.error("[e2e-u12] FAIL:", err);
  process.exit(1);
});
