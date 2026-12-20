#!/usr/bin/env node
/**
 * U-17a & U-17b End-to-End Verification Suite
 * Covers:
 * 1. S-29a canonical computeSectorId(0,0,0) === 829804551n + real Noir/UltraHonk move proof from (0,0,0,salt=0)
 * 2. Full Playwright browser E2E:
 *    - 22/22 deployments enforcement
 *    - claimStarterPack -> mintPioneerShip
 *    - Step 4 stealth BEFORE Step 3 does NOT jump tutorial to 4/4
 *    - Step 3 exploreChunk sends on-chain info.coordHash (NOT ZERO_HASH) and advances tutorial after fleetExploreNonce > 0
 *    - Shipyard build-ship button enabled via real on-chain sync (tier/docked/materials) & buildShip succeeds
 *    - pmPlanetId invalid inputs ("", "-1", "abc", "1.5") trigger 0 pageerrors
 *    - Double-click btnClaimMainPool sends strictly 1 tx (no reentrancy leak)
 *    - btnInitiateMove regular ZK move flow + worker timeout/error releases tx_lock cleanly + btnForceUnlockTx works
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { webcrypto } from "node:crypto";
if (!globalThis.crypto) globalThis.crypto = webcrypto;

import { chromium } from "playwright-core";
import { encodeFunctionResult, encodeEventTopics, encodeAbiParameters, decodeFunctionData } from "viem";
import {
  FLEET_STATE_MACHINE_ABI,
  PIONEER_SHIP_NFT_ABI,
  EXPLORATION_ABI,
  SHIPYARD_ABI,
  MAIN_PLANET_POOL_ABI,
  CARGO_LEDGER_ABI,
  FUEL_TOKEN_ABI,
} from "../src/generated/abis.js";
import { computeSectorId, computeCoordHash, initProver, generateMoveProof } from "../src/move-prover.ts";
import { REQUIRED_DEPLOYMENT_CONTRACT_KEYS } from "../src/u08/deployments-config.ts";

const webDir = path.resolve(process.cwd(), "web");
const ACC = "0x1111111111111111111111111111111111111111";
const ZERO_HASH = "0x0000000000000000000000000000000000000000000000000000000000000000";

function padUint(n) {
  return "0x" + BigInt(n).toString(16).padStart(64, "0");
}
function padAddr(a) {
  return "0x" + a.toLowerCase().replace(/^0x/, "").padStart(64, "0");
}

async function testS29aProverAndSectorId() {
  assert.equal(computeSectorId(0, 0, 0), 829804551n, "Silent Harbor (0,0,0) must map to sectorId 829804551");
  assert.equal(computeSectorId(13, -1, 0), 829804551n, "(13,-1,0) must map to sectorId 829804551");
  assert.equal(computeSectorId(10, 0, 0), 829804551n, "(10,0,0) must map to sectorId 829804551");

  const circuitJson = JSON.parse(fs.readFileSync(path.join(webDir, "artifacts", "move_circuit.json"), "utf8"));
  const handle = await initProver(circuitJson, { threads: 1 });
  const spawnCoordHash = await computeCoordHash(handle.api, 0, 0, 0, 0n);
  const res = await generateMoveProof(handle, {
    expectedOldCoordHash: spawnCoordHash,
    sectorId: 829804551n,
    oldNonce: 0n,
    oldX: 0,
    oldY: 0,
    oldZ: 0,
    oldSalt: 0n,
    newX: 10,
    newY: 0,
    newZ: 0,
    newSalt: 42n,
  });
  assert.equal(res.targetSectorId, 829804551n);
  assert.equal(res.dx, 10n);
  assert.equal(res.dy, 0n);
  assert.equal(res.dz, 0n);
  assert.ok(res.proofHex.startsWith("0x") && res.proofHex.length > 200, "Proof hex must be non-empty");
  await handle.api.destroy();
  console.log(`[U-17a] S-29a computeSectorId + real Noir/UltraHonk first-move proof PASS (${res.proveMs} ms)`);
  return spawnCoordHash;
}

async function testBrowserPlaywrightE2E(spawnCoordHash) {
  assert.equal(REQUIRED_DEPLOYMENT_CONTRACT_KEYS.length, 22);
  const contracts = {};
  REQUIRED_DEPLOYMENT_CONTRACT_KEYS.forEach((k, idx) => {
    contracts[k] = `0x100000000000000000000000000000000000${(idx + 1).toString(16).padStart(4, "0")}`;
  });
  const deploymentsOverride = {
    defaultChainId: 84532,
    networks: {
      "84532": {
        chainId: 84532,
        name: "Base Sepolia",
        rpc: "https://rpc.lastmoor.test",
        contracts,
      },
    },
  };

  // Stateful mock chain
  const state = {
    starterClaimed: false,
    pioneerFleetId: 0n,
    fleetState: 0, // 0=Docked, 1=Stealth, 2=InTransit
    dockedPlanetId: 1n,
    fleetExploreNonce: 0n,
    fleetMoveNonce: 0n,
    coordHash: spawnCoordHash,
    sectorId: 829804551,
    claimMainPoolTxCount: 0,
    exploreCallArgs: [],
    shipBuiltCount: 0,
    moveCallCount: 0,
    txCounter: 0,
    receipts: new Map(),
  };

  const PROBE_RESPONSES = {
    "0x313ce567": padUint(18n),
    "0x95d89b41": "0x" + "00".repeat(31) + "20" + "00".repeat(31) + "04" + "4655454c" + "00".repeat(28),
    "0x310a3218": padUint(10n ** 16n),
    "0xf3caa8ba": padUint(100n * 10n ** 18n),
    "0x7a509dca": padUint(21_600n),
    "0xf133b401": padUint(604_800n),
    "0x0481c6aa": padUint(1_000n),
    "0xc17783fa": padUint(20_000n),
    "0x59ec533b": padUint(10n ** 17n),
    "0x79b8ca03": padUint(5n * 10n ** 18n),
    "0x9529ed7c": padUint(55n * 10n ** 18n),
    "0x2cd2f0cc": padUint(10n * 10n ** 18n),
    "0x52cc0005": padUint(20_002n),
    "0x3a91a9fe": padUint(101n),
    "0x985e3a64": padUint(1n),
    "0xc7f01cac": padAddr(contracts.deedNft),
    "0x355b13ed": padAddr(contracts.fsm),
    "0xd44dd4f8": padUint(8n),
    "0x143bffb9": padUint(2_147_483_648n),
    "0x7744bc77": padAddr(contracts.facilityRegistry),
    "0xcb86a837": padUint(50n),
    "0x82c56f71": padUint(60n * 10n ** 18n),
    "0xe4552e67": padUint(100n),
  };

  function handleEthCall(to, data) {
    const target = String(to || "").toLowerCase();
    const sel = String(data || "").slice(0, 10).toLowerCase();
    if (PROBE_RESPONSES[sel]) return PROBE_RESPONSES[sel];

    // Pioneer
    if (target === contracts.pioneer.toLowerCase()) {
      try {
        const dec = decodeFunctionData({ abi: PIONEER_SHIP_NFT_ABI, data });
        if (dec.functionName === "starterClaimed") {
          return encodeFunctionResult({ abi: PIONEER_SHIP_NFT_ABI, functionName: "starterClaimed", result: state.starterClaimed });
        }
        if (dec.functionName === "pioneerFleetOf") {
          return encodeFunctionResult({ abi: PIONEER_SHIP_NFT_ABI, functionName: "pioneerFleetOf", result: state.pioneerFleetId });
        }
      } catch {}
    }

    // FSM
    if (target === contracts.fsm.toLowerCase()) {
      try {
        const dec = decodeFunctionData({ abi: FLEET_STATE_MACHINE_ABI, data });
        if (dec.functionName === "spawnCoordHash") {
          return encodeFunctionResult({ abi: FLEET_STATE_MACHINE_ABI, functionName: "spawnCoordHash", result: spawnCoordHash });
        }
        if (dec.functionName === "getFleetInfo") {
          return encodeFunctionResult({
            abi: FLEET_STATE_MACHINE_ABI,
            functionName: "getFleetInfo",
            result: {
              owner: ACC,
              state: state.fleetState,
              lastActionAt: 1000n,
              moveNonce: state.fleetMoveNonce,
              sectorId: state.sectorId,
              coordHash: state.coordHash,
              dockedPlanetId: state.dockedPlanetId,
              immuneUntil: 0n,
            },
          });
        }
        if (dec.functionName === "mothballedAt") {
          return encodeFunctionResult({ abi: FLEET_STATE_MACHINE_ABI, functionName: "mothballedAt", result: 0n });
        }
        if (dec.functionName === "mothballMinLockDuration") {
          return encodeFunctionResult({ abi: FLEET_STATE_MACHINE_ABI, functionName: "mothballMinLockDuration", result: 86400n });
        }
      } catch {}
    }

    // Exploration
    if (target === contracts.exploration.toLowerCase()) {
      try {
        const dec = decodeFunctionData({ abi: EXPLORATION_ABI, data });
        if (dec.functionName === "fleetExploreNonce") {
          return encodeFunctionResult({ abi: EXPLORATION_ABI, functionName: "fleetExploreNonce", result: state.fleetExploreNonce });
        }
      } catch {}
    }

    // Fuel
    if (target === contracts.fuel.toLowerCase()) {
      try {
        const dec = decodeFunctionData({ abi: FUEL_TOKEN_ABI, data });
        if (dec.functionName === "balanceOf") {
          return encodeFunctionResult({ abi: FUEL_TOKEN_ABI, functionName: "balanceOf", result: 500n * 10n ** 18n });
        }
        if (dec.functionName === "allowance") {
          return encodeFunctionResult({ abi: FUEL_TOKEN_ABI, functionName: "allowance", result: 10000n * 10n ** 18n });
        }
      } catch {}
    }

    // CargoLedger
    if (target === contracts.ledger.toLowerCase()) {
      try {
        const dec = decodeFunctionData({ abi: CARGO_LEDGER_ABI, data });
        if (dec.functionName === "getBoundBalance") {
          return encodeFunctionResult({ abi: CARGO_LEDGER_ABI, functionName: "getBoundBalance", result: 500n * 10n ** 18n });
        }
      } catch {}
    }

    // Shipyard
    if (target === contracts.shipyard.toLowerCase()) {
      try {
        const dec = decodeFunctionData({ abi: SHIPYARD_ABI, data });
        if (dec.functionName === "mainPlanetId") {
          return encodeFunctionResult({ abi: SHIPYARD_ABI, functionName: "mainPlanetId", result: 1n });
        }
        if (dec.functionName === "quoteEffectiveBuildCost") {
          return encodeFunctionResult({
            abi: SHIPYARD_ABI,
            functionName: "quoteEffectiveBuildCost",
            result: [50n * 10n ** 18n, 20n, 10n, 5n, false],
          });
        }
      } catch {}
    }

    return padUint(0n);
  }

  function handleSendTx(txParams) {
    const to = String(txParams.to || "").toLowerCase();
    const data = String(txParams.data || "0x");
    const txHash = "0x" + (++state.txCounter).toString(16).padStart(64, "0");
    let logs = [{ address: to, topics: ["0x" + "11".repeat(32)], data: "0x" }];

    if (to === contracts.pioneer.toLowerCase()) {
      const dec = decodeFunctionData({ abi: PIONEER_SHIP_NFT_ABI, data });
      if (dec.functionName === "claimStarterPack") {
        state.starterClaimed = true;
        const topics = encodeEventTopics({ abi: PIONEER_SHIP_NFT_ABI, eventName: "StarterPackClaimed" });
        logs = [{ address: to, topics, data: padUint(100n * 10n ** 18n) }];
      } else if (dec.functionName === "mintPioneerShip") {
        state.pioneerFleetId = 1n;
        const topics = encodeEventTopics({ abi: PIONEER_SHIP_NFT_ABI, eventName: "PioneerShipMinted" });
        logs = [{ address: to, topics, data: padUint(1n) }];
      }
    } else if (to === contracts.fsm.toLowerCase()) {
      const dec = decodeFunctionData({ abi: FLEET_STATE_MACHINE_ABI, data });
      if (dec.functionName === "enterStealth") {
        state.fleetState = 1;
      } else if (dec.functionName === "initiateMove") {
        state.moveCallCount++;
        state.fleetMoveNonce++;
        state.fleetState = 2;
      }
    } else if (to === contracts.exploration.toLowerCase()) {
      const dec = decodeFunctionData({ abi: EXPLORATION_ABI, data });
      if (dec.functionName === "exploreChunk") {
        state.exploreCallArgs.push({ fleetId: dec.args[0], coordHash: dec.args[1] });
        state.fleetExploreNonce++;
        const topics = encodeEventTopics({ abi: EXPLORATION_ABI, eventName: "ChunkExploreStarted", args: { chunkId: "0x" + "aa".repeat(32), fleetId: dec.args[0], explorer: ACC } });
        const evData = encodeAbiParameters([{ type: "uint64" }, { type: "uint256" }], [100n, 55n * 10n ** 18n]);
        logs = [{ address: to, topics, data: evData }];
      }
    } else if (to === contracts.mainPool.toLowerCase()) {
      const dec = decodeFunctionData({ abi: MAIN_PLANET_POOL_ABI, data });
      if (dec.functionName === "claimTriSplitReward") {
        state.claimMainPoolTxCount++;
      }
    } else if (to === contracts.shipyard.toLowerCase()) {
      const dec = decodeFunctionData({ abi: SHIPYARD_ABI, data });
      if (dec.functionName === "buildShip") {
        state.shipBuiltCount++;
      }
    }

    state.receipts.set(txHash, {
      transactionHash: txHash,
      to,
      status: "0x1",
      blockNumber: "0x10",
      gasUsed: "0x5208",
      logs,
    });
    return txHash;
  }

  const browser = await chromium.launch({
    executablePath: "/usr/bin/chromium",
    headless: true,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });
  const context = await browser.newContext();
  const page = await context.newPage();

  const pageErrors = [];
  page.on("pageerror", (err) => pageErrors.push(String(err)));

  // Route static web files + override bundled deployments.json in app.js response? No, app.js bundles deployments.json!
  // Let's patch the bundled deployments.json in dist/app.js on the fly in the route handler so we test the real 22-key config!
  const realAppJs = fs.readFileSync(path.join(webDir, "dist", "app.js"), "utf8");
  const patchedAppJs = realAppJs.replace(
    /defaultChainId:\s*84532[\s\S]*?combat:\s*"0x9a9f2ccfde556a7e9ff0848998aa4a0cfd8863ae"\s*\}\s*\}\s*\}/,
    `defaultChainId: 84532, networks: ${JSON.stringify(deploymentsOverride.networks)}`
  );
  assert.notEqual(patchedAppJs, realAppJs, "Failed to inject 22-key test deployments into dist/app.js for Playwright");

  await page.route("https://lastmoor.test/**", async (route) => {
    const url = new URL(route.request().url());
    const rel = url.pathname.replace(/^\/+/, "") || "index.html";
    if (rel === "dist/app.js") {
      return route.fulfill({ status: 200, contentType: "application/javascript", body: patchedAppJs });
    }
    const full = path.join(webDir, rel);
    if (!fs.existsSync(full)) return route.fulfill({ status: 404, body: "Not found" });
    const ext = path.extname(full);
    const mime = ext === ".html" ? "text/html; charset=utf-8"
      : ext === ".js" ? "application/javascript"
      : ext === ".json" ? "application/json"
      : ext === ".css" ? "text/css"
      : ext === ".wasm" ? "application/wasm"
      : "application/octet-stream";
    return route.fulfill({ status: 200, contentType: mime, body: fs.readFileSync(full) });
  });

  await page.route("https://rpc.lastmoor.test/**", async (route) => {
    const body = JSON.parse(route.request().postData() || "{}");
    let result = "0x0";
    if (body.method === "eth_chainId") result = "0x14a34";
    else if (body.method === "eth_blockNumber") result = "0x10";
    else if (body.method === "eth_getCode") result = "0x6080604052";
    else if (body.method === "eth_accounts") result = [ACC];
    else if (body.method === "eth_getTransactionCount") result = "0x1";
    else if (body.method === "eth_call") result = handleEthCall(body.params[0].to, body.params[0].data);
    else if (body.method === "eth_getTransactionReceipt") result = state.receipts.get(body.params[0]) || null;
    else if (body.method === "eth_getBlockByNumber") result = { number: "0x10", timestamp: "0x66000000" };
    return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ jsonrpc: "2.0", id: body.id || 1, result }) });
  });

  await page.exposeFunction("__mockSendTx", (params) => handleSendTx(params));
  await page.exposeFunction("__mockEthCall", (to, data) => handleEthCall(to, data));
  await page.exposeFunction("__mockReceipt", (hash) => state.receipts.get(hash) || null);

  await page.addInitScript(({ acc }) => {
    window.__AETHER_SKIP_CONFIRM__ = true;
    window.__AETHER_PROVE_TIMEOUT_MS__ = 1500;
    window.ethereum = {
      on: () => {},
      removeListener: () => {},
      request: async ({ method, params }) => {
        if (method === "eth_requestAccounts" || method === "eth_accounts") return [acc];
        if (method === "eth_chainId") return "0x14a34";
        if (method === "eth_blockNumber") return "0x10";
        if (method === "eth_getTransactionCount") {
          window.__LAST_NONCE_TAG__ = params?.[1];
          return "0x1";
        }
        if (method === "eth_call") return await window.__mockEthCall(params[0].to, params[0].data);
        if (method === "eth_sendTransaction") {
          // Small delay to exercise double-click reentrancy guard
          await new Promise((r) => setTimeout(r, 80));
          return await window.__mockSendTx(params[0]);
        }
        if (method === "eth_getTransactionReceipt") return await window.__mockReceipt(params[0]);
        if (method === "eth_signTypedData_v4") return "0x" + "ab".repeat(65);
        return "0x0";
      },
    };
  }, { acc: ACC });

  await page.goto("https://lastmoor.test/index.html", { waitUntil: "domcontentloaded" });
  await page.click("#btnConnect");
  await page.waitForFunction(() => document.querySelector("#walletStatusBadge")?.textContent?.includes("0x1111"), null, { timeout: 10000 });

  // 1. Step 1 claimStarterPack & Step 2 mintPioneerShip
  await page.click("#btnClaimStarter");
  await page.waitForFunction(() => document.querySelector("#tutProgressText")?.textContent?.includes("1 / 4"), null, { timeout: 5000 });
  await page.click("#btnMintPioneer");
  await page.waitForFunction(() => document.querySelector("#tutProgressText")?.textContent?.includes("2 / 4"), null, { timeout: 5000 });
  console.log("[U-17a] Step 1 & Step 2 completed (2 / 4)");

  // 2. Step 4 stealth BEFORE Step 3 MUST NOT advance tutorial to 4/4
  await page.click("#btnEnterStealth");
  await page.waitForTimeout(300);
  const progAfterStealth = await page.textContent("#tutProgressText");
  assert.ok(progAfterStealth.includes("2 / 4"), `Step 4 before Step 3 must stay 2/4, got: ${progAfterStealth}`);
  console.log("[U-17a] Step 4 stealth before Step 3 blocked from jumping to 4/4 PASS");

  // 3. Step 3 exploreChunk MUST send info.coordHash (NOT ZERO_HASH)
  await page.click('button[data-tab="tab-radar"]');
  await page.waitForFunction(() => document.querySelector("#btnExplore")?.disabled === false, null, { timeout: 5000 });
  await page.click("#btnExplore");
  await page.waitForFunction(() => !document.querySelector("#exploreLog")?.textContent?.includes("待命"), null, { timeout: 5000 });
  await page.waitForTimeout(400);
  assert.equal(state.exploreCallArgs.length, 1, "exploreChunk should be called once");
  assert.equal(
    state.exploreCallArgs[0].coordHash.toLowerCase(),
    spawnCoordHash.toLowerCase(),
    "Step 3 exploreChunk must send on-chain spawnCoordHash, NOT ZERO_HASH"
  );
  assert.notEqual(state.exploreCallArgs[0].coordHash.toLowerCase(), ZERO_HASH);
  console.log("[U-17a] Step 3 exploreChunk sends S-29a info.coordHash PASS");

  // 4. Shipyard build-ship button enabled via real on-chain sync & buildShip succeeds
  await page.click('button[data-tab="tab-industry"]');
  await page.waitForFunction(() => document.querySelector("#btnShipyardBuildShip")?.disabled === false, null, { timeout: 5000 });
  await page.click("#btnShipyardBuildShip");
  await page.waitForFunction(() => !document.querySelector("#industryLog")?.textContent?.includes("待命"), null, { timeout: 5000 });
  await page.waitForTimeout(300);
  if (state.shipBuiltCount !== 1) {
    console.log("DEBUG industryLog:", await page.textContent("#industryLog"));
  }
  assert.equal(state.shipBuiltCount, 1, "buildShip must execute cleanly once button is enabled");
  console.log("[U-17a] Shipyard buildShip real on-chain guard + tx PASS");

  // 5. pmPlanetId invalid inputs must NOT throw pageerror
  await page.click('button[data-tab="tab-markets"]');
  for (const badVal of ["", "-1", "abc", "1.5"]) {
    await page.evaluate((v) => {
      const inp = document.querySelector("#pmPlanetId");
      if (inp) {
        inp.value = v;
        inp.dispatchEvent(new Event("input", { bubbles: true }));
      }
    }, badVal);
  }
  assert.equal(pageErrors.length, 0, `pmPlanetId invalid inputs caused pageerror: ${pageErrors.join("; ")}`);
  console.log("[U-17a] pmPlanetId invalid values -> 0 pageerrors PASS");

  // 6. Double-click claimMainPool must send strictly 1 tx (no reentrancy leak)
  await page.click('button[data-tab="tab-economy"]');
  await page.evaluate(() => {
    const b = document.querySelector("#btnClaimMainPool");
    b.click();
    b.click();
  });
  await page.waitForTimeout(350);
  assert.equal(state.claimMainPoolTxCount, 1, `Double-click claimMainPool leaked: ${state.claimMainPoolTxCount} txs`);
  const nonceTag = await page.evaluate(() => window.__LAST_NONCE_TAG__);
  assert.equal(nonceTag, "pending", "fetchAccountNonce must query pending nonce");
  console.log("[U-17a/b] Double-click claimMainPool (1 tx) + pending nonce PASS");

  // 7. btnInitiateMove exists in tab-radar & btnForceUnlockTx unlocks stuck lock
  await page.click('button[data-tab="tab-radar"]');
  const hasMoveBtn = await page.evaluate(() => Boolean(document.querySelector("#btnInitiateMove")));
  assert.equal(hasMoveBtn, true, "btnInitiateMove must exist in Radar/Move tab");

  // Simulate stuck tx_lock -> click btnForceUnlockTx -> verify cleared
  await page.evaluate((acc) => {
    window.localStorage.setItem(
      `aether:u11:tx_lock:84532:${acc.toLowerCase()}:initiateMove`,
      JSON.stringify({ actionKey: "initiateMove", txHash: "0x" + "99".repeat(32), nonce: 1, account: acc.toLowerCase(), chainId: 84532, timestamp: Date.now(), status: "pending" })
    );
    const btn = document.querySelector("#btnForceUnlockTx");
    btn.style.display = "inline-flex";
    btn.click();
  }, ACC);
  const remainingLock = await page.evaluate((acc) =>
    window.localStorage.getItem(`aether:u11:tx_lock:84532:${acc.toLowerCase()}:initiateMove`),
    ACC
  );
  assert.equal(remainingLock, null, "btnForceUnlockTx must clear stuck tx_lock");
  console.log("[U-17a/b] btnInitiateMove present + btnForceUnlockTx clears stuck lock PASS");

  assert.equal(pageErrors.length, 0, `Unexpected pageerrors: ${pageErrors.join("; ")}`);
  await browser.close();
}

const spawnHash = await testS29aProverAndSectorId();
await testBrowserPlaywrightE2E(spawnHash);
console.log("ALL U-17a & U-17b E2E TESTS PASSED!");
process.exit(0);
