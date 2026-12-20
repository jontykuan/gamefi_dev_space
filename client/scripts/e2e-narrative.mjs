#!/usr/bin/env node
/**
 * Playwright E2E Narrative & Gameplay Verification:
 * Walks through Wallet Connect -> Tutorial Steps 1-4 -> Silent Harbor Dock ->
 * Main Pool Claim -> One-Click Unload Cargo in real headless Chromium.
 *
 * Asserts:
 *  - Tutorial Steps 1-4 read from zh-TW.json, Step 3 hours = ceil remaining hours, Step 2-4 have no monologue.
 *  - formatPlaintextExposureNotice (A-H) & formatRollingWindowNotice wired and working.
 *  - Every non-empty line in player-facing logs starts with [系統] or [輔助駕駛].
 *  - Zero occurrences of coordHash, UltraHonk, $FUEL, or 主星 in player logs and Tabs 1-5 DOM.
 *  - Technical telemetry (txHash / coordHash) is isolated in Tab 6 #systemDebugLog.
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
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

function startStaticServer(rootDir) {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const cleanUrl = (req.url || "/").split("?")[0];
      const relPath = cleanUrl === "/" ? "index.html" : cleanUrl.replace(/^\/+/, "");
      const filePath = path.join(rootDir, relPath);
      if (!filePath.startsWith(rootDir) || !fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
        res.writeHead(404);
        res.end("Not Found");
        return;
      }
      const ext = path.extname(filePath);
      res.writeHead(200, { "Content-Type": MIME[ext] || "application/octet-stream" });
      fs.createReadStream(filePath).pipe(res);
    });
    server.listen(0, "127.0.0.1", () => {
      const addr = server.address();
      resolve({ server, url: `http://localhost:${addr.port}` });
    });
  });
}

function sel(sig) {
  return keccak256(toHex(sig)).slice(0, 10).toLowerCase();
}

const SELECTORS = {
  starterClaimed: sel("starterClaimed(address)"),
  pioneerFleetOf: sel("pioneerFleetOf(address)"),
  getFleetInfo: sel("getFleetInfo(uint256)"),
  hashCoord: sel("hashCoord(int32,int32,int32,bytes32)"),
  allowance: sel("allowance(address,address)"),
  balanceOf: sel("balanceOf(address)"),
  getBoundBalance: sel("getBoundBalance(address,uint16)"),
  computeChunkId: sel("computeChunkIdFromHash(bytes32)"),
  commits: sel("commits(bytes32)"),
  claimStarterPack: sel("claimStarterPack()"),
  mintPioneerShip: sel("mintPioneerShip(uint32,bytes32)"),
  exploreChunk: sel("exploreChunk(uint256,bytes32)"),
  finalizeExplore: sel("finalizeExplore(bytes32,bytes)"),
  registerStealth: sel("registerStealth(uint32,uint256)"),
  dockAtPlanet: sel("dockAtPlanet(uint256,uint256,uint256,uint256)"),
  claimTriSplitReward: sel("claimTriSplitReward()"),
  unloadCargo: sel("unloadCargo(uint256,uint256,uint16,uint256)"),
};

const PLAYER_FORBIDDEN = ["coordHash", "UltraHonk", "$FUEL", "主星"];

function assertPlayerLogClean(label, text) {
  assert.ok(text && text.trim().length > 0, `${label} must not be empty`);
  const lines = text
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean);
  for (const line of lines) {
    assert.ok(
      line.startsWith("[系統]") || line.startsWith("[輔助駕駛]"),
      `${label} line must start with [系統] or [輔助駕駛], got: ${line}`
    );
    for (const bad of PLAYER_FORBIDDEN) {
      assert.ok(!line.includes(bad), `${label} leaked forbidden term "${bad}": ${line}`);
    }
  }
}

async function main() {
  const executablePath = fs.existsSync("/usr/bin/chromium")
    ? "/usr/bin/chromium"
    : fs.existsSync("/usr/bin/google-chrome")
      ? "/usr/bin/google-chrome"
      : undefined;

  const server = { close() {} };
  const url = "https://lastmoor.test/";
  const browser = await chromium.launch({
    headless: true,
    executablePath,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });

  try {
    const context = await browser.newContext();
    const page = await context.newPage();
    page.on("dialog", (d) => d.accept());

    // Pre-encoded ABI responses for the mock provider
    const mockAccount = "0x72cc12D6783f635E6C4b2530EE13A70F3403CD38";
    const mockHashCoord = "0x1111111111111111111111111111111111111111111111111111111111111111";
    const mockChunkId = "0x2222222222222222222222222222222222222222222222222222222222222222";
    const mockSignature = "0x" + "ab".repeat(64) + "1b";

    const encBoolFalse = encodeAbiParameters([{ type: "bool" }], [false]);
    const encBoolTrue = encodeAbiParameters([{ type: "bool" }], [true]);
    const encUint0 = encodeAbiParameters([{ type: "uint256" }], [0n]);
    const encUint1 = encodeAbiParameters([{ type: "uint256" }], [1n]);
    const encFuel100 = encodeAbiParameters([{ type: "uint256" }], [100n * 10n ** 18n]);
    const encAllowance = encodeAbiParameters([{ type: "uint256" }], [10_000n * 10n ** 18n]);
    const encBytes32Hash = encodeAbiParameters([{ type: "bytes32" }], [mockHashCoord]);
    const encBytes32Chunk = encodeAbiParameters([{ type: "bytes32" }], [mockChunkId]);
    const encCommit = encodeAbiParameters(
      [
        { type: "address" },
        { type: "uint256" },
        { type: "uint32" },
        { type: "uint32" },
        { type: "uint64" },
        { type: "uint64" },
        { type: "uint16" },
        { type: "bytes32" },
        { type: "bool" },
      ],
      [mockAccount, 1n, 1, 1, 1000n, 1300n, 2000, mockHashCoord, false]
    );
    const encFleetActive = encodeAbiParameters(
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
          owner: mockAccount,
          state: 0,
          lastActionAt: 1700000000n,
          moveNonce: 0n,
          sectorId: 1,
          coordHash: mockHashCoord,
          dockedPlanetId: 1n,
          immuneUntil: 0n,
        },
      ]
    );
    const encFleetStealth = encodeAbiParameters(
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
          owner: mockAccount,
          state: 1,
          lastActionAt: 1700000000n,
          moveNonce: 1n,
          sectorId: 1,
          coordHash: mockHashCoord,
          dockedPlanetId: 0n,
          immuneUntil: 0n,
        },
      ]
    );

    // Serve client/web files directly over https://lastmoor.test/ (works under strict browser URL policies)
    await page.route("https://lastmoor.test/**", async (route) => {
      const reqUrl = new URL(route.request().url());
      const relPath = reqUrl.pathname === "/" ? "index.html" : reqUrl.pathname.replace(/^\/+/, "");
      const filePath = path.join(WEB_DIR, relPath);
      if (!filePath.startsWith(WEB_DIR) || !fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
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

    // Mock Base Sepolia JSON-RPC POSTs by delegating to the page's mock window.ethereum state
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

    // Mock drand Quicknet API for deterministic Step 3 exploration
    await page.route("**/public/**", async (route) => {
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({
          round: 1000,
          signature: "b44679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39",
        }),
      });
    });

    // Inject mock EIP-1193 wallet before page scripts run
    await page.addInitScript(
      ({
        SELECTORS,
        mockAccount,
        mockSignature,
        encBoolFalse,
        encBoolTrue,
        encUint0,
        encUint1,
        encFuel100,
        encAllowance,
        encBytes32Hash,
        encBytes32Chunk,
        encCommit,
        encFleetActive,
        encFleetStealth,
      }) => {
        const state = {
          starterClaimed: false,
          pioneerMinted: false,
          stealthRegistered: false,
          txCount: 0,
          txToByHash: {},
        };
        window.ethereum = {
          isMetaMask: true,
          async request({ method, params }) {
            if (method === "eth_requestAccounts" || method === "eth_accounts") {
              return [mockAccount];
            }
            if (method === "eth_chainId") {
              return "0x14a34"; // 84532 Base Sepolia
            }
            if (method === "eth_blockNumber") {
              return "0x100";
            }
            if (method === "eth_getCode") return "0x60806040";
            if (method === "eth_getBlockByNumber") {
              return { number: "0x100", timestamp: "0x6553f100" };
            }
            if (method === "eth_signTypedData_v4") {
              return mockSignature;
            }
            if (method === "eth_call") {
              const data = (params?.[0]?.data || "").toLowerCase();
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
              if (PROBE_MAP[sig]) return PROBE_MAP[sig];
              if (sig === SELECTORS.starterClaimed) return state.starterClaimed ? encBoolTrue : encBoolFalse;
              if (sig === SELECTORS.pioneerFleetOf) return state.pioneerMinted ? encUint1 : encUint0;
              if (sig === SELECTORS.getFleetInfo) return state.stealthRegistered ? encFleetStealth : encFleetActive;
              if (sig === SELECTORS.hashCoord) return encBytes32Hash;
              if (sig === SELECTORS.allowance) return encAllowance;
              if (sig === SELECTORS.balanceOf) return encFuel100;
              if (sig === SELECTORS.getBoundBalance) return encFuel100;
              if (sig === SELECTORS.computeChunkId) return encBytes32Chunk;
              if (sig === SELECTORS.commits) return encCommit;
              return encUint0;
            }
            if (method === "eth_sendTransaction") {
              const data = (params?.[0]?.data || "").toLowerCase();
              const sig = data.slice(0, 10);
              state.txCount += 1;
              if (sig === SELECTORS.claimStarterPack) state.starterClaimed = true;
              if (sig === SELECTORS.mintPioneerShip) state.pioneerMinted = true;
              if (sig === SELECTORS.registerStealth) state.stealthRegistered = true;
              if (params?.[0]?.to && params[0].to.toLowerCase() !== "0x0000000000000000000000000000000000000000" && state.stealthRegistered && sig !== SELECTORS.registerStealth) state.stealthRegistered = false;
              const h = "0x" + state.txCount.toString(16).padStart(64, "a");
              state.txToByHash[h] = (params?.[0]?.to || "0x0000000000000000000000000000000000000001").toLowerCase();
              return h;
            }
            if (method === "eth_getTransactionReceipt") {
              const txTo = state.txToByHash[String(params?.[0] || "")] || "0x0000000000000000000000000000000000000001";
              return {
                status: "0x1",
                to: txTo,
                blockNumber: "0x101",
                gasUsed: "0x5208",
                logs: [
                  { address: txTo, topics: ["0x0f9f452ac5dee8099c462196b83fae3ed78117e0c582adde675b84a36a55665f"], data: "0x" },
                  { address: txTo, topics: ["0xa7fb8aa53f2530056220fa5d1f82d5fe13b51c5c9f4ab38921dac1facd97572b"], data: "0x" },
                  { address: txTo, topics: ["0xc87709aa87b7cf3284e43032d42721bd6254a63530189f1a6b94feb2ff563e7e"], data: "0x" },
                  { address: txTo, topics: ["0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925"], data: "0x" },
                  { address: txTo, topics: ["0x9bcf2fe7b7e58ad086f8f012c8cd4538a1cb3d8b46005d857135c0bb4db3cd20"], data: "0x" },
                ],
              };
            }
            return null;
          },
        };
      },
      {
        SELECTORS,
        mockAccount,
        mockSignature,
        encBoolFalse,
        encBoolTrue,
        encUint0,
        encUint1,
        encFuel100,
        encAllowance,
        encBytes32Hash,
        encBytes32Chunk,
        encCommit,
        encFleetActive,
        encFleetStealth,
      }
    );

    await page.goto(url, { waitUntil: "networkidle" });

    // 0. Verify Tutorial 4 steps hydrated from zh-TW.json, Step 3 hours=336 (ceil), Step 2-4 no monologue
    const step1Sys = await page.locator("#tutStep1System").textContent();
    const step1Mono = await page.locator("#tutStep1Monologue").textContent();
    const step2Sys = await page.locator("#tutStep2System").textContent();
    const step3Sys = await page.locator("#tutStep3System").textContent();
    const step4Sys = await page.locator("#tutStep4System").textContent();
    const step4Cop = await page.locator("#tutStep4Copilot").textContent();

    assert.ok(step1Sys.includes("[系統] 偵測未撤離的宇航員"));
    assert.ok(step1Mono.includes("哪來的開拓者號"));
    assert.ok(step2Sys.includes("[系統] 開拓者號已完成整備。"));
    assert.ok(step3Sys.includes("[系統] 你在寂靜港的停泊保護只剩 336 hrs。"), `Unexpected step3: ${step3Sys}`);
    assert.ok(step4Sys.includes("[系統] 脫離寂靜港通訊範圍。"));
    assert.ok(step4Cop.includes("[輔助駕駛]"));
    assert.equal(await page.locator("#tutStep2Monologue, #tutStep3Monologue, #tutStep4Monologue").count(), 0);

    // Verify all A-H formatPlaintextExposureNotice & formatRollingWindowNotice via window.lastmoorStrings
    const exposureCheck = await page.evaluate(() => {
      const api = window.lastmoorStrings;
      const notices = ["A", "B", "C", "D", "E", "F", "G", "H"].map((c) => api.formatPlaintextExposureNotice(c));
      const rolling = api.formatRollingWindowNotice("2026-12-21 12:00");
      const ceilCheck = api.computeNewbieOrbitRemainingHours(3601); // 2 hrs
      return { notices, rolling, ceilCheck };
    });
    assert.equal(exposureCheck.notices.length, 8);
    for (const n of exposureCheck.notices) {
      assert.ok(n.startsWith("[輔助駕駛]"), `Exposure notice must start with [輔助駕駛]: ${n}`);
    }
    assert.equal(
      exposureCheck.rolling,
      "[輔助駕駛] 寂靜港已記錄本艦識別碼，下次重算時間為 2026-12-21 12:00。"
    );
    assert.equal(exposureCheck.ceilCheck, 2);

    // 1. Connect Wallet
    await page.click("#btnConnect");
    try { await page.waitForFunction(() => document.getElementById("connLog")?.textContent?.includes("已連線"), { timeout: 5000 }); } catch (e) { console.error("CONN_LOG:", await page.locator("#connLog").textContent()); console.error("DEBUG_LOG:", await page.locator("#systemDebugLog").textContent()); throw e; }
    assertPlayerLogClean("connLog", await page.locator("#connLog").textContent());

    // 2. Step 1: Claim Starter Pack
    await page.click("#btnClaimStarter");
    await page.waitForFunction(() => document.getElementById("tutorialLog")?.textContent?.includes("起始補給 100 FUEL"));
    assertPlayerLogClean("tutorialLog (step1)", await page.locator("#tutorialLog").textContent());

    // 3. Step 2: Mint Pioneer
    await page.click("#btnMintPioneer");
    await page.waitForFunction(() => document.getElementById("tutorialLog")?.textContent?.includes("開拓者號已完成整備"));
    assertPlayerLogClean("tutorialLog (step2)", await page.locator("#tutorialLog").textContent());

    // 4. Step 3: Go Explore -> Explore Chunk + Finalize
    await page.click("#btnTutGoExplore");
    await page.click('button[data-tab="tab-radar"]');
    await page.click("#btnExplore");
    try { await page.waitForFunction(() => document.getElementById("exploreLog")?.textContent?.includes("探索完成"), { timeout: 5000 }); } catch (e) { console.error("EXPLORE_LOG:", await page.locator("#exploreLog").textContent()); console.error("DEBUG_LOG:", await page.locator("#systemDebugLog").textContent()); throw e; }
    const exploreLogText = await page.locator("#exploreLog").textContent();
    assertPlayerLogClean("exploreLog (step3)", exploreLogText);
    assert.ok(exploreLogText.includes("B. 探索星域區塊"), "Explore log must include [輔助駕駛] exposure B notice");

    // 5. Step 4: Enter Stealth
    await page.click('button[data-tab="tab-bridge"]');
    await page.click("#btnEnterStealth");
    await page.waitForFunction(() => document.getElementById("tutorialLog")?.textContent?.includes("已進入靜默模式"));
    assertPlayerLogClean("tutorialLog (step4)", await page.locator("#tutorialLog").textContent());

    // 6. Economy: Dock at 寂靜港 + Claim Main Pool + One-Click Unload Cargo
    await page.click('button[data-tab="tab-economy"]');
    await page.click("#btnDockMainPlanet");
    await page.waitForFunction(() => document.getElementById("economyLog")?.textContent?.includes("寂靜港已記錄本艦識別碼"));
    const dockText = await page.locator("#economyLog").textContent();
    assertPlayerLogClean("economyLog (dock)", dockText);
    assert.ok(dockText.includes("A. 停泊公開星球"), "Dock log must include [輔助駕駛] exposure A notice");
    assert.ok(dockText.includes("寂靜港已記錄本艦識別碼，下次重算時間為"), "Dock log must include rolling window notice");

    await page.click("#btnClaimMainPool");
    await page.waitForFunction(() => document.getElementById("economyLog")?.textContent?.includes("已領取寂靜港主池產出"));
    assertPlayerLogClean("economyLog (claimMainPool)", await page.locator("#economyLog").textContent());

    await page.click("#btnOneClickUnload");
    await page.waitForFunction(() => document.getElementById("economyLog")?.textContent?.includes("一鍵卸貨完成"));
    const unloadText = await page.locator("#economyLog").textContent();
    assertPlayerLogClean("economyLog (unload)", unloadText);
    assert.ok(unloadText.includes("矽鐵"), `Unload log should use resource name 矽鐵, got: ${unloadText}`);

    // 7. Scan ALL player-facing tabs (Tabs 1-5) for forbidden terms
    const tabsText = await page.evaluate(() => {
      const ids = ["tab-bridge", "tab-economy", "tab-radar", "tab-industry", "tab-markets"];
      return ids.map((id) => document.getElementById(id)?.innerText || "").join("\n");
    });
    for (const bad of PLAYER_FORBIDDEN) {
      assert.ok(!tabsText.includes(bad), `Visible player UI (Tabs 1-5) leaked forbidden term "${bad}"`);
    }

    // 7b. Assert zero parenthesized English contract function names in Tabs 1-5
    const fnParensMatch = tabsText.match(/（[a-z][A-Za-z0-9]*(?:\s*(?:→|->)\s*[a-z][A-Za-z0-9]*)*）/g);
    assert.equal(fnParensMatch, null, `Player UI leaked parenthesized function names: ${fnParensMatch}`);

    // 7c. Assert Radar & Explore Salt fields are collapsed inside <details>
    const saltCollapsed = await page.evaluate(() => ({
      radarExists: Boolean(document.getElementById("radarSaltAdvanced")),
      radarOpen: Boolean(document.getElementById("radarSaltAdvanced")?.open),
      exploreExists: Boolean(document.getElementById("exploreSaltAdvanced")),
      exploreOpen: Boolean(document.getElementById("exploreSaltAdvanced")?.open),
    }));
    assert.equal(saltCollapsed.radarExists, true);
    assert.equal(saltCollapsed.radarOpen, false, "Radar Salt details must start collapsed");
    assert.equal(saltCollapsed.exploreExists, true);
    assert.equal(saltCollapsed.exploreOpen, false, "Explore Salt details must start collapsed");

    // 7d. Assert persistent topbar HUD synced across tabs
    const hudSnap = await page.evaluate(() => ({
      visible: Boolean(document.getElementById("bridgeHudBar")?.offsetParent !== null),
      fleet: document.getElementById("hudFleetId")?.textContent?.trim(),
      dock: document.getElementById("hudDockStatus")?.textContent?.trim(),
      bound: document.getElementById("hudBoundFuel")?.textContent?.trim(),
      tradable: document.getElementById("hudTradableFuel")?.textContent?.trim(),
    }));
    assert.equal(hudSnap.visible, true, "Persistent HUD must be visible in topbar");
    assert.equal(hudSnap.fleet, "#1", `HUD fleet expected #1, got ${hudSnap.fleet}`);
    assert.ok(hudSnap.dock && hudSnap.dock !== "未連線", `HUD dock status should be synced, got ${hudSnap.dock}`);
    assert.equal(hudSnap.bound, "100 FUEL", `HUD bound FUEL expected 100 FUEL, got ${hudSnap.bound}`);
    assert.equal(hudSnap.tradable, "100 FUEL", `HUD tradable FUEL expected 100 FUEL, got ${hudSnap.tradable}`);

    // 8. Verify technical telemetry WAS routed to Tab 6 #systemDebugLog
    const debugText = await page.locator("#systemDebugLog").textContent();
    assert.ok(debugText.includes("txHash") && debugText.includes("coordHash"), "System debug log should capture technical telemetry");

    console.log("E2E-NARRATIVE PASS: Tutorial 1-4 + Dock + MainPool Claim + Unload verified in headless Chromium; all player logs use [系統]/[輔助駕駛] with 0 leaks of coordHash/UltraHonk/$FUEL/主星.");
  } finally {
    await browser.close();
    server.close();
  }
}

main().catch((err) => {
  console.error("E2E-NARRATIVE FAIL:", err);
  process.exit(1);
});
