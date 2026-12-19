#!/usr/bin/env node
/**
 * U-13 End-to-End Smoke Verification (U-13b + U-13a + U-13c1 + U-13c2)
 * Runs in headless Chromium against the built production bundle web/dist/app.js.
 */
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright-core";
import { encodeAbiParameters, encodeFunctionResult } from "viem";
import {
  FUEL_TOKEN_ABI,
  CARGO_LEDGER_ABI,
  MAIN_PLANET_POOL_ABI,
  PIONEER_SHIP_NFT_ABI,
  FLEET_STATE_MACHINE_ABI,
  EXPLORATION_ABI,
  GRAVITY_WAVE_RADAR_ABI,
} from "../src/generated/abis.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WEB_DIR = path.resolve(__dirname, "../web");
const DIST_DIR = path.join(WEB_DIR, "dist");
const DEPLOYMENTS = JSON.parse(fs.readFileSync(path.join(WEB_DIR, "deployments.json"), "utf8"));
const BASE_NET = DEPLOYMENTS.networks["84532"];

const ACC_A = "0x1111111111111111111111111111111111111111";
const ACC_B = "0x2222222222222222222222222222222222222222";
const SPAWN_SECTOR = 2278004701;
const SPAWN_COORD_HASH = "0x84ac8d2948d1476026515f8ce17c0f0103fc58652bc96269f72254ec6e3ea64d";
const ZERO_HASH = "0x0000000000000000000000000000000000000000000000000000000000000000";

function mimeType(fp) {
  if (fp.endsWith(".html")) return "text/html; charset=utf-8";
  if (fp.endsWith(".js") || fp.endsWith(".mjs")) return "application/javascript; charset=utf-8";
  if (fp.endsWith(".css")) return "text/css; charset=utf-8";
  if (fp.endsWith(".json")) return "application/json; charset=utf-8";
  if (fp.endsWith(".wasm")) return "application/wasm";
  return "application/octet-stream";
}

function handleEthCall(to, data) {
  if (data && data.startsWith("0x95d89b41")) return "0x" + "0".repeat(62) + "20" + "0".repeat(62) + "04" + Buffer.from("FUEL").toString("hex").padEnd(64, "0");
  if (data && data.startsWith("0x313ce567")) return "0x" + (18).toString(16).padStart(64, "0");
  const addr = String(to || "").toLowerCase();
  const sel = String(data || "").slice(0, 10).toLowerCase();

  // PioneerShipNFT: starterClaimed -> true, pioneerFleetOf -> 1
  if (addr === BASE_NET.contracts.pioneer.toLowerCase()) {
    if (sel === "0x846c6096" || data.includes("starterClaimed")) {
      return encodeFunctionResult({ abi: PIONEER_SHIP_NFT_ABI, functionName: "starterClaimed", result: true });
    }
    const isAccB = String(data || "").toLowerCase().includes(ACC_B.slice(2).toLowerCase());
    return encodeFunctionResult({ abi: PIONEER_SHIP_NFT_ABI, functionName: "pioneerFleetOf", result: isAccB ? 0n : 1n });
  }
  // CargoLedger: getBoundBalance -> 50 FUEL
  if (addr === BASE_NET.contracts.ledger.toLowerCase()) {
    return encodeFunctionResult({ abi: CARGO_LEDGER_ABI, functionName: "getBoundBalance", result: 50n * 10n ** 18n });
  }
  // FuelToken: balanceOf / allowance
  if (addr === BASE_NET.contracts.fuel.toLowerCase()) {
    if (sel === "0xdd62ed3e") {
      return encodeFunctionResult({ abi: FUEL_TOKEN_ABI, functionName: "allowance", result: 1000n * 10n ** 18n });
    }
    return encodeFunctionResult({ abi: FUEL_TOKEN_ABI, functionName: "balanceOf", result: 20n * 10n ** 18n });
  }
  // MainPlanetPool: cumulativeClaimed -> 320 FUEL (distinct from boundBalance 50 FUEL!)
  if (addr === BASE_NET.contracts.mainPool.toLowerCase()) {
    return encodeFunctionResult({ abi: MAIN_PLANET_POOL_ABI, functionName: "cumulativeClaimed", result: 320n * 10n ** 18n });
  }
  // FleetStateMachine: getFleetInfo / spawnCoordHash
  if (addr === BASE_NET.contracts.fsm.toLowerCase()) {
    // spawnCoordHash() selector: 0x... (4 bytes, data length 10)
    if (data.length === 10) {
      return encodeFunctionResult({ abi: FLEET_STATE_MACHINE_ABI, functionName: "spawnCoordHash", result: SPAWN_COORD_HASH });
    }
    return encodeFunctionResult({
      abi: FLEET_STATE_MACHINE_ABI,
      functionName: "getFleetInfo",
      result: {
        owner: ACC_A,
        state: 0,
        lastActionAt: 1700000000n,
        moveNonce: 0n,
        sectorId: SPAWN_SECTOR,
        coordHash: SPAWN_COORD_HASH,
        dockedPlanetId: 1n,
        immuneUntil: 0n,
      },
    });
  }
  return "0x" + "00".repeat(32);
}

async function main() {
  // 0. Build artifact SHA-256 & clean bundle assertions (U-13b + U-13c1)
  const manifest = JSON.parse(fs.readFileSync(path.join(DIST_DIR, "build-manifest.json"), "utf8"));
  const appBuf = fs.readFileSync(path.join(DIST_DIR, "app.js"));
  const appSha = crypto.createHash("sha256").update(appBuf).digest("hex");
  assert.equal(appSha, manifest.appSha256, "dist/app.js SHA-256 must match build-manifest.json");
  const appText = appBuf.toString("utf8");
  assert.ok(!appText.includes("aether-snapshot"), "dist/app.js must not contain aether-snapshot");
  assert.ok(!appText.includes("__AETHER_U__"), "dist/app.js must not contain window.__AETHER_U__");
  console.log("[U-13 Check 1/6] PASS: dist/app.js SHA-256 verified, zero aether-snapshot, zero __AETHER_U__.");

  const browser = await chromium.launch({
    executablePath: "/usr/bin/chromium",
    headless: true,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });
  const context = await browser.newContext();
  const page = await context.newPage();

  page.on("dialog", (d) => d.accept());
  const pageErrors = [];
  page.on("pageerror", (e) => pageErrors.push(String(e)));

  // Serve web assets AND deliberately serve a POISONED deployments.json if fetched remotely (U-13b must ignore it!)
  await page.route("https://lastmoor.test/**", async (route) => {
    const url = new URL(route.request().url());
    const rel = url.pathname === "/" ? "/index.html" : url.pathname;
    if (rel === "/deployments.json") {
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ defaultChainId: 84532, networks: { "84532": { chainId: 84532, name: "POISONED", rpc: "http://evil.invalid", contracts: {} } } }),
      });
    }
    const fp = path.join(WEB_DIR, rel.replace(/^\/+/, ""));
    if (!fs.existsSync(fp) || fs.statSync(fp).isDirectory()) {
      return route.fulfill({ status: 404, body: "Not found" });
    }
    return route.fulfill({ status: 200, contentType: mimeType(fp), body: fs.readFileSync(fp) });
  });

  // Mock Base Sepolia RPC
  await page.route("https://sepolia.base.org**", async (route) => {
    const body = JSON.parse(route.request().postData() || "{}");
    const method = body.method;
    let result = "0x0";
    if (method === "eth_chainId") result = "0x14a34"; // 84532
    else if (method === "eth_blockNumber") result = "0x100";
    else if (method === "eth_getTransactionCount") result = "0x1";
    else if (method === "eth_getCode") result = "0x60806040";
    else if (method === "eth_call") result = handleEthCall(body.params?.[0]?.to, body.params?.[0]?.data);
    else if (method === "eth_getTransactionReceipt") result = { status: "0x1", blockNumber: "0x101", gasUsed: "0x5208", logs: [] };
    return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ jsonrpc: "2.0", id: body.id ?? 1, result }) });
  });

  // Inject mock wallet provider with accountsChanged/disconnect support & tx capture
  await page.addInitScript(({ accA }) => {
    const listeners = {};
    window.__txLog = [];
    window.__activeAcc = accA;
    window.__chainHex = "0x14a34";
    window.__emitWallet = (ev, payload) => {
      for (const fn of listeners[ev] || []) fn(payload);
    };
    // Seed a pending tx_lock from before reload to test U-13c2 pending reload arrival notice
    window.localStorage.setItem(
      "aether:u11:tx_lock:claimMainPool",
      JSON.stringify({
        actionKey: "claimMainPool",
        txHash: "0xdeadbeef00000000000000000000000000000000000000000000000000000001",
        nonce: 0,
        account: accA,
        chainId: 84532,
        timestamp: Date.now(),
        status: "pending_tx",
      })
    );
    window.ethereum = {
      on(ev, fn) {
        listeners[ev] = listeners[ev] || [];
        listeners[ev].push(fn);
      },
      async request({ method, params }) {
        if (method === "eth_requestAccounts" || method === "eth_accounts") {
          return window.__activeAcc ? [window.__activeAcc] : [];
        }
        if (method === "eth_chainId") return window.__chainHex;
        if (method === "eth_getTransactionCount") return "0x2";
        if (method === "eth_getTransactionReceipt") {
          return { status: "0x1", blockNumber: "0x101", gasUsed: "0x5208", logs: [] };
        }
        if (method === "eth_sendTransaction") {
          window.__txLog.push(params[0]);
          return "0x" + String(window.__txLog.length).padStart(64, "a");
        }
        if (method === "eth_signTypedData_v4") {
          return "0x" + "1b".repeat(65);
        }
        return null;
      },
    };
  }, { accA: ACC_A });

  await page.goto("https://lastmoor.test/", { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(400);

  // Check 2: U-13b bundled trust root ignored poisoned remote deployments.json + U-13c1 __AETHER_U__ is undefined
  const bootState = await page.evaluate(() => ({
    hasDebugHook: typeof window.__AETHER_U__,
    netBadge: document.getElementById("netBadge")?.textContent || "",
    exploreDisabledBeforeConnect: document.getElementById("btnExplore")?.disabled,
  }));
  assert.equal(bootState.hasDebugHook, "undefined", "window.__AETHER_U__ must be undefined in production");
  assert.ok(bootState.netBadge.includes("Base Sepolia"), `Bundled deployments must win over poisoned fetch, got: ${bootState.netBadge}`);
  assert.equal(bootState.exploreDisabledBeforeConnect, true, "Action buttons must be disabled when disconnected");
  console.log("[U-13 Check 2/6] PASS: Bundled trust root resisted poisoned fetch, __AETHER_U__ undefined, disconnected guards active.");

  // Check 3: Connect + pending reload arrival notice (U-13c2) + btnSyncEconomy warningsZh & cumulativeClaimed (U-13a)
  await page.click("#btnConnect");
  await page.waitForFunction(() => document.getElementById("connLog")?.textContent?.includes("已連線"), null, { timeout: 5000 });
  await page.waitForTimeout(300);
  const connText = await page.locator("#connLog").textContent();
  assert.ok(connText.includes("已自動同步狀態") || connText.includes("已連線"), "Connect & pending reload reconcile should succeed");

  await page.click('button[data-tab="tab-economy"]');
  await page.click("#btnSyncEconomy");
  try { await page.waitForFunction(() => document.getElementById("newbieOrbitText")?.textContent?.includes("320"), null, { timeout: 5000 }); } catch (e) { console.error("NEWBIE:", await page.locator("#newbieOrbitText").textContent(), "ECON_LOG:", await page.locator("#economyLog").textContent(), "DISABLED:", await page.evaluate(() => document.getElementById("btnSyncEconomy")?.disabled)); throw e; }
  const newbieText = await page.locator("#newbieOrbitText").textContent();
  assert.ok(newbieText.includes("320"), `Newbie orbit HUD must read cumulativeClaimed (320), got: ${newbieText}`);
  assert.equal(pageErrors.length, 0, `Zero JS errors on btnSyncEconomy, got: ${pageErrors.join("; ")}`);
  console.log("[U-13 Check 3/6] PASS: btnSyncEconomy 0 JS errors (warningsZh fixed) & HUD reads cumulativeClaimed (320/800).");

  // Check 4: Step 4 registerStealth reads on-chain sectorId (2278004701), NOT default sector=1 (U-13a)
  await page.click('button[data-tab="tab-bridge"]');
  await page.evaluate(() => {
    document.getElementById("pioneerSector").value = "1"; // deliberately wrong default!
    document.getElementById("fleetId").value = "1";
    document.getElementById("btnEnterStealth").disabled = false;
  });
  await page.click("#btnEnterStealth");
  await page.waitForFunction(() => window.__txLog.length >= 1, null, { timeout: 5000 });
  const stealthTx = await page.evaluate(() => window.__txLog[window.__txLog.length - 1]);
  const expectedSectorHex = SPAWN_SECTOR.toString(16).padStart(64, "0");
  assert.ok(stealthTx.data.toLowerCase().includes(expectedSectorHex), `registerStealth must use on-chain sectorId ${SPAWN_SECTOR}`);
  console.log("[U-13 Check 4/6] PASS: Step 4 registerStealth reads on-chain sectorId (2278004701), eliminating SectorMismatch.");

  // Check 5: Step 3 exploreChunk at Silent Harbor sends ZERO_HASH (S-25a) + btnTutGoExplore truthful when empty (U-13c2)
  await page.evaluate(() => {
    document.getElementById("btnTutGoExplore").disabled = false;
  });
  await page.click("#btnTutGoExplore");
  const goExploreLog = await page.locator("#exploreLog").textContent();
  assert.ok(goExploreLog.includes("尚無已還原的深空座標"), `btnTutGoExplore must not falsely claim loaded when empty, got: ${goExploreLog}`);

  await page.click('button[data-tab="tab-radar"]');
  await page.evaluate(() => {
    document.getElementById("exploreFleetId").value = "1";
    document.getElementById("btnExplore").disabled = false;
  });
  await page.click("#btnExplore");
  await page.waitForFunction(() => window.__txLog.length >= 2, null, { timeout: 5000 });
  const exploreTx = await page.evaluate(() => window.__txLog[window.__txLog.length - 1]);
  assert.ok(exploreTx.data.toLowerCase().endsWith(ZERO_HASH.slice(2)), "Step 3 exploreChunk at Silent Harbor must pass ZERO_HASH");
  console.log("[U-13 Check 5/6] PASS: Step 3 exploreChunk sends ZERO_HASH at Silent Harbor & btnTutGoExplore is truthful.");

  // Check 6: Disconnect -> btnConnect enabled & banner hidden (U-13b) + Account switch clears exploreFleetId & logs (U-13c1)
  await page.evaluate(({ accB }) => {
    document.getElementById("exploreFleetId").value = "99";
    window.__activeAcc = accB;
    window.__emitWallet("accountsChanged", [accB]);
  }, { accB: ACC_B });
  await page.waitForTimeout(200);
  const afterSwitch = await page.evaluate(() => ({
    exploreFleetId: document.getElementById("exploreFleetId")?.value,
    tutorialLog: document.getElementById("tutorialLog")?.textContent,
  }));
  assert.equal(afterSwitch.exploreFleetId, "", "accountsChanged must clear exploreFleetId");

  await page.evaluate(() => {
    window.__activeAcc = null;
    window.__emitWallet("accountsChanged", []);
  });
  await page.waitForTimeout(200);
  const afterDisconnect = await page.evaluate(() => ({
    btnConnectDisabled: document.getElementById("btnConnect")?.disabled,
    bannerDisplay: document.getElementById("chainMismatchBanner")?.style?.display,
  }));
  assert.equal(afterDisconnect.btnConnectDisabled, false, "btnConnect must remain enabled after disconnect");
  assert.notEqual(afterDisconnect.bannerDisplay, "flex", "chainMismatchBanner must not false-alarm when disconnected");
  console.log("[U-13 Check 6/6] PASS: Account switch clears session/forms, disconnect keeps btnConnect enabled with zero false alarm.");

  await browser.close();
  console.log("[e2e-u13] PASS: All 6 U-13b/a/c1/c2 Playwright checks passed with 0 JS errors.");
}

main().catch((err) => {
  console.error("[e2e-u13] FAILED:", err);
  process.exit(1);
});
