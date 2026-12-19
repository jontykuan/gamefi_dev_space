#!/usr/bin/env node
import { spawn, execSync } from "child_process";
import fs from "fs";
import path from "path";
import { fileURLToPath } from "url";
import { chromium } from "playwright-core";
import { createPublicClient, http, parseAbi } from "viem";
import { resolveLocalRpcUrl } from "../src/rpc-config.ts";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const clientDir = path.resolve(__dirname, "..");
const repoDir = path.resolve(clientDir, "..");
const contractsDir = path.join(repoDir, "contracts");
const webDir = path.join(clientDir, "web");

const ANVIL_PK = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";
const ANVIL_ADDR = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const RPC_URL = resolveLocalRpcUrl();
const RPC_PORT = new URL(RPC_URL).port || "8545";

// Quicknet genesis = 1692803367, period = 3.
// Round 1000 is at 1692803367 + 1000*3 = 1692806367; targetRoundAfter(1) == 1000 when block.timestamp is in [1692806361, 1692806363].
// We start Anvil 7200s earlier so after warping +2h for MainPool accrual, exploreChunk lands right on Round 1000!
const QUICKNET_GENESIS = 1692803367;
const QUICKNET_PERIOD = 3;
const WARP_HOURS = 36;
const WARP_SECONDS = WARP_HOURS * 3600;
const START_TIMESTAMP = QUICKNET_GENESIS + 998 * QUICKNET_PERIOD - (WARP_SECONDS + 120);

// Authentic drand Quicknet Round 1000 48-byte compressed BLS12-381 G1 signature.
// Computed directly from the uncompressed EIP-2537 G1 point in FullPlayerJourneyAndLens.t.sol:
// x = 0x144679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39
// y = 0x11f92e4521ef54f047b64b85fa98db2d46f0f44add1f60b93f8a0dbddd63b34f238657c2d93aed18b90bddd60a01b6d2
// y > BLS_P/2 => compressed flag = 0x80 | 0x20 = 0xA0 -> first byte 0x14 | 0xA0 = 0xB4
const BLS_P =
  0x1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaabn;
const ROUND1000_X =
  0x144679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39n;
const ROUND1000_Y =
  0x11f92e4521ef54f047b64b85fa98db2d46f0f44add1f60b93f8a0dbddd63b34f238657c2d93aed18b90bddd60a01b6d2n;
const ROUND1000_COMPRESSED_SIG = (() => {
  const bytes = Buffer.from(ROUND1000_X.toString(16).padStart(96, "0"), "hex");
  bytes[0] |= 0x80; // compressed bit
  if (ROUND1000_Y > (BLS_P - 1n) >> 1n) {
    bytes[0] |= 0x20; // lexicographically larger y bit
  }
  return bytes.toString("hex");
})();

async function rpcCall(method, params = []) {
  const res = await fetch(RPC_URL, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  const json = await res.json();
  if (json.error) throw new Error(`RPC ${method} failed: ${json.error.message || JSON.stringify(json.error)}`);
  return json.result;
}

async function waitForAnvil(timeoutMs = 15000) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    try {
      const chainId = await rpcCall("eth_chainId");
      if (chainId) return;
    } catch {
      // retry
    }
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`Timed out waiting for Anvil at ${RPC_URL}`);
}

function getMime(filePath) {
  if (filePath.endsWith(".html")) return "text/html; charset=utf-8";
  if (filePath.endsWith(".js") || filePath.endsWith(".mjs")) return "application/javascript; charset=utf-8";
  if (filePath.endsWith(".json")) return "application/json; charset=utf-8";
  if (filePath.endsWith(".css")) return "text/css; charset=utf-8";
  if (filePath.endsWith(".wasm")) return "application/wasm";
  return "application/octet-stream";
}

function assert(cond, msg) {
  if (!cond) throw new Error(`E2E-ANVIL FAIL: ${msg}`);
}

const foundryBin = path.join(process.env.HOME || "", ".foundry/bin");
const anvilBin = fs.existsSync(path.join(foundryBin, "anvil")) ? path.join(foundryBin, "anvil") : "anvil";
const forgeBin = fs.existsSync(path.join(foundryBin, "forge")) ? path.join(foundryBin, "forge") : "forge";

const deploymentsPath = path.join(webDir, "deployments.json");
const deploymentsBackup = fs.readFileSync(deploymentsPath, "utf8");

let anvilProc;
let browser;

try {
  // 0. Ensure web/dist/app.js is freshly built
  execSync("node scripts/build-web.mjs", { cwd: clientDir, stdio: "inherit" });

  // 1. Start local Anvil node (Prague hardfork for EIP-2537 BLS12-381)
  anvilProc = spawn(
    anvilBin,
    ["--hardfork", "prague", "--port", RPC_PORT, "--chain-id", "31337", "--timestamp", String(START_TIMESTAMP), "--silent"],
    { stdio: "ignore" }
  );
  await waitForAnvil();

  // 2. Deploy full contract suite via DeployAether.s.sol
  execSync(
    `${forgeBin} script script/DeployAether.s.sol:DeployAether --rpc-url ${RPC_URL} --broadcast --private-key ${ANVIL_PK} --sig "run(address)" ${ANVIL_ADDR}`,
    { cwd: contractsDir, stdio: "pipe", env: { ...process.env, PATH: `${foundryBin}:${process.env.PATH}` } }
  );

  // 3. Sync deployments.json for chain 31337
  execSync(`node script/sync-deployments.mjs 31337`, {
    cwd: contractsDir,
    stdio: "pipe",
    env: { ...process.env, ANVIL_RPC_URL: RPC_URL },
  });

  const deployments = JSON.parse(fs.readFileSync(deploymentsPath, "utf8"));
  const addrs = deployments.networks["31337"].contracts;
  assert(addrs?.pioneer && addrs?.docking && addrs?.mainPool && addrs?.ledger && addrs?.recipeEngine && addrs?.exploration,
    "Synced 31337 deployments.json missing required contracts");

  const publicClient = createPublicClient({ transport: http(RPC_URL) });

  // Also grab DirectionTokens address from RecipeEngine so we can assert ERC-1155 balances directly on-chain
  const tokensAddr = await publicClient.readContract({
    address: addrs.recipeEngine,
    abi: parseAbi(["function resourceTokens() view returns (address)"]),
    functionName: "resourceTokens",
  });

  const LEDGER_READ_ABI = parseAbi([
    "function getBoundBalance(address user, uint16 assetId) view returns (uint256)",
    "function getFleetCargo(uint256 fleetId, uint16 resourceId) view returns (uint256)",
  ]);
  const TOKENS_READ_ABI = parseAbi(["function balanceOf(address account, uint256 id) view returns (uint256)"]);
  const rosterAddr = await publicClient.readContract({
    address: addrs.shipyard,
    abi: parseAbi(["function fleetRoster() view returns (address)"]),
    functionName: "fleetRoster",
  });
  const ROSTER_READ_ABI = parseAbi([
    "function isShipBound(uint256 fleetId, uint256 shipIndex) view returns (bool)",
    "function getFleetHullModels(uint256 fleetId) view returns (uint16[])",
  ]);
  const FSM_READ_ABI = parseAbi([
    "function getFleetInfo(uint256 fleetId) view returns ((address owner, uint8 state, uint64 lastActionAt, uint64 moveNonce, uint32 sectorId, bytes32 coordHash, uint256 dockedPlanetId, uint64 immuneUntil))",
  ]);

  // 4. Launch Playwright headless Chromium
  browser = await chromium.launch({
    executablePath: "/usr/bin/chromium",
    headless: true,
    args: ["--no-sandbox", "--disable-setuid-sandbox", "--disable-web-security", "--disable-features=BlockInsecurePrivateNetworkRequests,PrivateNetworkAccessSendPreflights,PrivateNetworkAccessRespectPreflightResults"],
  });
  const context = await browser.newContext();
  const page = await context.newPage();

  const http404s = [];
  const pageErrors = [];
  let drandPrimaryHit = 0;
  let drandBackupHit = 0;

  page.on("pageerror", (err) => { pageErrors.push(String(err)); console.error("[pageerror]", err); });
  page.on("console", (msg) => { if (msg.type() === "error") console.error("[console.error]", msg.text()); });

  // Serve client/web files cleanly over https://lastmoor.test/** (avoiding VM Chromium localhost policy block)
  await page.route("https://lastmoor.test/**", async (route) => {
    const reqUrl = new URL(route.request().url());
    const relPath = reqUrl.pathname === "/" ? "index.html" : reqUrl.pathname.replace(/^\/+/, "");
    const absPath = path.join(webDir, relPath);
    if (!fs.existsSync(absPath) || fs.statSync(absPath).isDirectory()) {
      http404s.push(reqUrl.pathname);
      await route.fulfill({ status: 404, body: "Not found" });
      return;
    }
    await route.fulfill({
      status: 200,
      contentType: getMime(absPath),
      body: fs.readFileSync(absPath),
    });
  });

  // Forward browser RPC fetch calls to live Anvil node
  await page.route(`${RPC_URL}**`, async (route) => {
    const req = route.request();
    const corsHeaders = {
      "access-control-allow-origin": "*",
      "access-control-allow-methods": "POST, GET, OPTIONS",
      "access-control-allow-headers": "content-type",
      "access-control-allow-private-network": "true",
    };
    if (req.method() === "OPTIONS") {
      await route.fulfill({ status: 204, headers: corsHeaders });
      return;
    }
    const res = await fetch(RPC_URL, {
      method: req.method(),
      headers: { "content-type": "application/json" },
      body: req.postData() || undefined,
    });
    const text = await res.text();
    await route.fulfill({ status: res.status, headers: corsHeaders, contentType: "application/json", body: text });
  });

  // Intercept drand Quicknet calls: fail api.drand.sh once to prove dual-endpoint failover to drand.cloudflare.com,
  // returning the REAL Quicknet Round 1000 compressed BLS12-381 signature verified on-chain by DrandQuicknetBeacon!
  await page.route("https://api.drand.sh/**", async (route) => {
    drandPrimaryHit++;
    await route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ error: "simulated primary timeout" }) });
  });
  await page.route("https://drand.cloudflare.com/**", async (route) => {
    drandBackupHit++;
    const match = route.request().url().match(/\/public\/(\d+)/);
    const round = match ? Number(match[1]) : 1000;
    await rpcCall("evm_increaseTime", [6]);
    await rpcCall("evm_mine", []);
    await route.fulfill({
      status: 200,
      contentType: "application/json",
      body: JSON.stringify({
        round,
        randomness: "00".repeat(32),
        signature: ROUND1000_COMPRESSED_SIG,
      }),
    });
  });

  // Bridge window.ethereum to live Anvil account #0 via Node RPC
  let mockChainIdHex = "0x7a69";
  let txCountDuringMismatch = 0;
  await page.exposeFunction("__anvilWalletRequest", async (method, params) => {
    if (method === "eth_requestAccounts" || method === "eth_accounts") {
      return [ANVIL_ADDR];
    }
    if (method === "eth_chainId") {
      return mockChainIdHex;
    }
    if (method === "wallet_switchEthereumChain") {
      throw new Error("User rejected chain switch");
    }
    if (method === "eth_signTypedData_v4") {
      const [addr, typedDataStr] = params;
      const typedData = typeof typedDataStr === "string" ? JSON.parse(typedDataStr) : typedDataStr;
      return await rpcCall("eth_signTypedData_v4", [addr, typedData]);
    }
    if (method === "eth_sendTransaction") {
      if (mockChainIdHex !== "0x7a69") txCountDuringMismatch++;
      const tx = { ...params[0], from: ANVIL_ADDR };
      return await rpcCall("eth_sendTransaction", [tx]);
    }
    return await rpcCall(method, params || []);
  });

  await page.addInitScript(() => {
    window.ethereum = {
      isMetaMask: true,
      request: async ({ method, params }) => window.__anvilWalletRequest(method, params || []),
      on: () => {},
      removeListener: () => {},
    };
  });

  // Load page and verify dist/app.js loaded with 0 404s
  await page.goto("https://lastmoor.test/", { waitUntil: "networkidle" });
  assert(http404s.length === 0, `Unexpected 404 assets: ${http404s.join(", ")}`);

  // Connect wallet on first screen (auto-detects chain 31337 from deployments.json)
  await page.click("#btnConnect");
  await page.waitForFunction(() => {
    const t = document.querySelector("#walletStatusBadge")?.textContent || "";
    return t.includes("0xf39F") || t.includes("31337");
  }, null, { timeout: 10000 });

  // Assert zero parenthesized English function names in all buttons
  const badButtons = await page.evaluate(() =>
    Array.from(document.querySelectorAll("button"))
      .map((b) => b.textContent?.trim() || "")
      .filter((txt) => /\([A-Za-z_][A-Za-z0-9_→\s]*\)/.test(txt))
  );
  assert(badButtons.length === 0, `Found parenthesized English function names on buttons: ${badButtons.join(" | ")}`);

  // STEP 1: 教學 — 領取新手啟動包
  await page.click("#btnClaimStarter");
  await page.waitForFunction(() => (document.querySelector("#tutorialLog")?.textContent || "").includes("起始補給 100 FUEL"), null, { timeout: 15000 });
  const boundFuelAfterStarter = await publicClient.readContract({
    address: addrs.ledger,
    abi: LEDGER_READ_ABI,
    functionName: "getBoundBalance",
    args: [ANVIL_ADDR, 0],
  });
  assert(boundFuelAfterStarter === 100n * 10n ** 18n, `Expected 100 FUEL bound after starter pack, got ${boundFuelAfterStarter}`);

  // STEP 2: 教學 — 整備開拓者號 (EIP-712 salt + WAL + mintPioneerShip)
  await page.click("#btnMintPioneer");
  await page.waitForFunction(() => {
    const txt = document.querySelector("#tutorialLog")?.textContent || "";
    return txt.includes("開拓者號已完成整備");
  }, null, { timeout: 15000 });
  const fleetAfterMint = await publicClient.readContract({
    address: addrs.fsm,
    abi: FSM_READ_ABI,
    functionName: "getFleetInfo",
    args: [1n],
  });
  assert(fleetAfterMint.owner.toLowerCase() === ANVIL_ADDR.toLowerCase(), "Fleet #1 not owned by Anvil account #0 after mint");

  // STEP 3: 停泊寂靜港 + 開始領池 + Anvil 時間推進 2 小時 + 領取領主池
  await page.click('[data-tab="tab-economy"]');
  await page.click("#btnDockMainPlanet");
  await page.waitForFunction(() => (document.querySelector("#economyLog")?.textContent || "").includes("停泊"), null, { timeout: 15000 });
  const fleetAfterDock = await publicClient.readContract({
    address: addrs.fsm,
    abi: FSM_READ_ABI,
    functionName: "getFleetInfo",
    args: [1n],
  });
  assert(fleetAfterDock.dockedPlanetId === 1n, `Expected dockedPlanetId=1, got ${fleetAfterDock.dockedPlanetId}`);

  await page.click("#btnStartMainPool");
  await page.waitForFunction(() => (document.querySelector("#economyLog")?.textContent || "").includes("領主池"), null, { timeout: 15000 });

  // Claim in two 18h cycles so each claim fits inside Pioneer's 400-weight cargo cap (144*2 + 72*1 = 360 <= 400)
  for (let cycle = 0; cycle < 2; cycle++) {
    const prevBoundFuel = await publicClient.readContract({
      address: addrs.ledger,
      abi: LEDGER_READ_ABI,
      functionName: "getBoundBalance",
      args: [ANVIL_ADDR, 0],
    });
    const blk = await rpcCall("eth_getBlockByNumber", ["latest", false]);
    const ts = Number(BigInt(blk.timestamp));
    await rpcCall("evm_setNextBlockTimestamp", [ts + WARP_SECONDS / 2]);
    await rpcCall("evm_mine", []);
    await page.click("#btnClaimMainPool");
    const deadline = Date.now() + 15000;
    while (Date.now() < deadline) {
      const curBoundFuel = await publicClient.readContract({
        address: addrs.ledger,
        abi: LEDGER_READ_ABI,
        functionName: "getBoundBalance",
        args: [ANVIL_ADDR, 0],
      });
      if (curBoundFuel > prevBoundFuel) break;
      await new Promise((r) => setTimeout(r, 200));
    }
  }

  const boundSiliconAfterClaim = await publicClient.readContract({
    address: addrs.ledger,
    abi: LEDGER_READ_ABI,
    functionName: "getBoundBalance",
    args: [ANVIL_ADDR, 1],
  });
  const boundCrystalAfterClaim = await publicClient.readContract({
    address: addrs.ledger,
    abi: LEDGER_READ_ABI,
    functionName: "getBoundBalance",
    args: [ANVIL_ADDR, 2],
  });
  assert(boundSiliconAfterClaim > 0n && boundCrystalAfterClaim > 0n,
    `Expected bound Silicon & Crystal > 0 after MainPool claim, got sil=${boundSiliconAfterClaim}, cry=${boundCrystalAfterClaim}`);

  // STEP 4 (S-20 #1): 嘗試卸貨配給礦物必須被合約拒絕（ERC-1155 維持 0，封堵卸貨洗白洞）
  await page.evaluate(() => { const el = document.querySelector("#economyLog"); if (el) el.textContent = "[系統] 測試配給卸貨攔截..."; });
  await page.selectOption("#unloadResourceId", "1");
  await page.fill("#unloadAmount", "1");
  await page.click("#btnOneClickUnload");
  await page.waitForFunction(() => {
    const t = document.querySelector("#economyLog")?.textContent || "";
    return t.includes("失敗") || t.includes("未通過") || t.includes("無法");
  }, null, { timeout: 15000 });

  const silTokenAfterUnload = await publicClient.readContract({
    address: tokensAddr,
    abi: TOKENS_READ_ABI,
    functionName: "balanceOf",
    args: [ANVIL_ADDR, 1n],
  });
  assert(silTokenAfterUnload === 0n, `S-20 #1 FAIL: Expected Silicon ERC-1155 === 0 when unloading bound mineral, got ${silTokenAfterUnload}`);

  // STEP 5 (S-20 #2 & #7): 檢查精煉混用配給提示，並驗證 REC-01 精煉產出強制入 boundBalance（布林污染）
  const refineNotice = await page.evaluate(() => {
    const n = document.querySelector("#refineBoundNotice");
    return { display: n ? getComputedStyle(n).display : "none", text: n?.textContent?.trim() || "" };
  });
  assert(
    refineNotice.display !== "none" && refineNotice.text.includes("本次操作將動用配給資源，產出將標記為配給（不可轉售）"),
    `S-20 #7 FAIL: Missing visible refineBoundNotice, got ${JSON.stringify(refineNotice)}`
  );

  await page.selectOption("#recRecipeSelect", "1");
  await page.fill("#recBatchCount", "1");
  await page.click("#btnExecuteRefine");
  await page.waitForFunction(() => { const t = document.querySelector("#economyLog")?.textContent || ""; return t.includes("精煉完成") || t.includes("失敗"); }, null, { timeout: 15000 });

  const axisXId = await publicClient.readContract({
    address: addrs.recipeEngine,
    abi: parseAbi(["function AXIS_X() view returns (uint16)"]),
    functionName: "AXIS_X",
  });
  const axisXBound = await publicClient.readContract({
    address: addrs.ledger,
    abi: LEDGER_READ_ABI,
    functionName: "getBoundBalance",
    args: [ANVIL_ADDR, axisXId],
  });
  const axisXToken = await publicClient.readContract({
    address: tokensAddr,
    abi: TOKENS_READ_ABI,
    functionName: "balanceOf",
    args: [ANVIL_ADDR, BigInt(axisXId)],
  });
  assert(axisXBound >= 100n && axisXToken === 0n, `S-20 #2 FAIL: Expected Axis X >= 100 in bound and 0 in ERC-1155, got bound=${axisXBound}, token=${axisXToken}`);

  // STEP 5b: 精煉 REC-05 海克斯鋼 (30 batches -> 30 HexSteel purely from bound resources)
  await page.evaluate(() => { const el = document.querySelector("#economyLog"); if (el) el.textContent = "[系統] 等待 REC-05 精煉..."; });
  await page.selectOption("#recRecipeSelect", "5");
  await page.fill("#recBatchCount", "30");
  await page.click("#btnExecuteRefine");
  await page.waitForFunction(() => {
    const t = document.querySelector("#economyLog")?.textContent || "";
    return t.includes("精煉完成") || t.includes("失敗");
  }, null, { timeout: 15000 });
  const rec5Log = await page.locator("#economyLog").textContent();
  assert(rec5Log.includes("精煉完成"), `REC-05 craft failed: ${rec5Log}`);
  const boundHexSteel = await publicClient.readContract({
    address: addrs.ledger,
    abi: LEDGER_READ_ABI,
    functionName: "getBoundBalance",
    args: [ANVIL_ADDR, 4],
  });
  const tokenHexSteel = await publicClient.readContract({
    address: tokensAddr,
    abi: TOKENS_READ_ABI,
    functionName: "balanceOf",
    args: [ANVIL_ADDR, 4n],
  });
  const totalHexSteel = boundHexSteel + tokenHexSteel;
  assert(boundHexSteel >= 30n && tokenHexSteel === 0n, `S-20 #2 FAIL: Expected >= 30 HexSteel in bound and 0 tradable, got bound=${boundHexSteel}, token=${tokenHexSteel}`);

  // STEP 5c (S-20 #5 & #7): 驗證造船混用配給提示 + buildShip 造第二艦 (#101) 標記為 isShipBound == true
  await page.click('[data-tab="tab-industry"]');
  const buildShipNotice = await page.evaluate(() => {
    const n = document.querySelector("#buildShipBoundNotice");
    return { display: n ? getComputedStyle(n).display : "none", text: n?.textContent?.trim() || "" };
  });
  assert(
    buildShipNotice.display !== "none" && buildShipNotice.text.includes("本次操作將動用配給資源，產出將標記為配給（不可轉售）"),
    `S-20 #7 FAIL: Missing visible buildShipBoundNotice, got ${JSON.stringify(buildShipNotice)}`
  );
  await page.selectOption("#shipHullModelSelect", "101");
  await page.fill("#shipBuildFleetId", "1");
  await page.click("#btnShipyardBuildShip");
  await page.waitForFunction(() => {
    const t = document.querySelector("#industryLog")?.textContent || "";
    return t.includes("船廠造船完成") || t.includes("失敗");
  }, null, { timeout: 15000 });
  const indLogTxt = await page.locator("#industryLog").textContent();
  assert(indLogTxt.includes("船廠造船完成"), `2nd ship build failed: ${indLogTxt}`);

  const hullModels = await publicClient.readContract({
    address: rosterAddr,
    abi: ROSTER_READ_ABI,
    functionName: "getFleetHullModels",
    args: [1n],
  });
  const shipCount = BigInt(hullModels.length);
  assert(shipCount === 2n && Number(hullModels[1]) === 101, `Expected 2 ships (2nd=101) in fleet #1, got ${JSON.stringify(hullModels)}`);
  const secondShipBound = await publicClient.readContract({
    address: rosterAddr,
    abi: ROSTER_READ_ABI,
    functionName: "isShipBound",
    args: [1n, 1n],
  });
  assert(secondShipBound === true, "S-20 #5 FAIL: Expected 2nd ship built with bound resources to be marked isShipBound=true");

  // STEP 5c-2 (S-20 #5 & #7): dismantleShip(fleetId=1, shipIndex=1) 拆解第二艦（確認開拓者號 index 0 完好，且回收退回 boundBalance）
  const boundHexBeforeDismantle = await publicClient.readContract({
    address: addrs.ledger,
    abi: LEDGER_READ_ABI,
    functionName: "getBoundBalance",
    args: [ANVIL_ADDR, 4],
  });
  await page.evaluate(() => { const el = document.querySelector("#industryLog"); if (el) el.textContent = "[系統] 等待拆解第二艦..."; });
  await page.fill("#dismantleFleetId", "1");
  await page.fill("#dismantleShipIndex", "1");
  await page.click("#btnDismantleShip");
  await page.waitForFunction(() => {
    const t = document.querySelector("#industryLog")?.textContent || "";
    return t.includes("拆船完成") || t.includes("失敗");
  }, null, { timeout: 15000 });
  const dismantleLogTxt = await page.locator("#industryLog").textContent();
  assert(dismantleLogTxt.includes("拆船完成"), `S-20 #7 FAIL: dismantleShip(1, 1) failed: ${dismantleLogTxt}`);

  const hullModelsAfterDismantle = await publicClient.readContract({
    address: rosterAddr,
    abi: ROSTER_READ_ABI,
    functionName: "getFleetHullModels",
    args: [1n],
  });
  assert(
    hullModelsAfterDismantle.length === 1 && Number(hullModelsAfterDismantle[0]) === Number(hullModels[0]),
    `S-20 #7 FAIL: Expected Pioneer (index 0) intact after dismantling index 1, got ${JSON.stringify(hullModelsAfterDismantle)}`
  );
  const boundHexAfterDismantle = await publicClient.readContract({
    address: addrs.ledger,
    abi: LEDGER_READ_ABI,
    functionName: "getBoundBalance",
    args: [ANVIL_ADDR, 4],
  });
  const tokenHexAfterDismantle = await publicClient.readContract({
    address: tokensAddr,
    abi: TOKENS_READ_ABI,
    functionName: "balanceOf",
    args: [ANVIL_ADDR, 4n],
  });
  assert(
    boundHexAfterDismantle > boundHexBeforeDismantle && tokenHexAfterDismantle === 0n,
    `S-20 #5 FAIL: Expected dismantle refund strictly to boundBalance, got bound ${boundHexBeforeDismantle}->${boundHexAfterDismantle}, token=${tokenHexAfterDismantle}`
  );

  // STEP 5d: 驗證棄船高風險確認視窗 & 物資市場稅額預覽與掛單簿刷新
  await page.click("#btnOpenAbandonModal");
  const modalOpen = await page.evaluate(() => document.querySelector("#abandonConfirmModal")?.classList.contains("open"));
  assert(modalOpen === true, "Expected abandon high-risk confirmation modal to open");
  await page.click("#btnCancelAbandonAction");

  await page.click('[data-tab="tab-markets"]');
  await page.click("#btnRefreshOrderbook");
  const taxPreviewTxt = await page.locator("#orderTaxPreview").textContent();
  assert(taxPreviewTxt.includes("預估實收") && taxPreviewTxt.includes("5 FUEL"), `Missing order tax preview: ${taxPreviewTxt}`);

  // STEP 6: 探索 (exploreChunk -> drand dual-endpoint failover -> finalizeExplore with real BLS12-381 verification)
  // Align next block timestamp to 1692806361 so targetRoundAfter(1) == 1000
  const blkPreExplore = await rpcCall("eth_getBlockByNumber", ["latest", false]);
  const curTs2 = Number(BigInt(blkPreExplore.timestamp));
  if (curTs2 < QUICKNET_GENESIS + 998 * QUICKNET_PERIOD) {
    await rpcCall("evm_setNextBlockTimestamp", [QUICKNET_GENESIS + 998 * QUICKNET_PERIOD]);
  }
  await page.click('[data-tab="tab-radar"]');
  await page.click("#btnExplore");
  await page.waitForFunction(() => {
    const dbg = document.querySelector("#systemDebugLog")?.textContent || "";
    return dbg.includes("[explore-finalized]") || dbg.includes("[explore-error]");
  }, null, { timeout: 25000 });
  const expDbg = await page.locator("#systemDebugLog").textContent();
  assert(expDbg.includes("[explore-finalized]") && expDbg.includes('"finalizeStatus":"0x1"'), `Explore finalize failed: ${expDbg.slice(-500)}`);
  assert(drandPrimaryHit >= 1 && drandBackupHit >= 1,
    `Expected drand dual-endpoint failover (primary>=1 & backup>=1), got primary=${drandPrimaryHit}, backup=${drandBackupHit}`);

  // STEP 6b (T2): 驗證錢包切至錯誤鏈時，sendTx 強制攔截且不送出交易
  mockChainIdHex = "0x1";
  await page.click('[data-tab="tab-economy"]');
  await page.evaluate(() => { const el = document.querySelector("#economyLog"); if (el) el.textContent = "[系統] 測試跨鏈防護..."; });
  await page.click("#btnClaimMainPool");
  await page.waitForFunction(() => {
    const t = document.querySelector("#economyLog")?.textContent || "";
    return t.includes("鏈") || t.includes("切換") || t.includes("失敗");
  }, null, { timeout: 10000 });
  assert(txCountDuringMismatch === 0, `T2 FAIL: Expected 0 tx sent during chain mismatch, got ${txCountDuringMismatch}`);
  mockChainIdHex = "0x7a69";

  // Final Narrative & HUD integrity assertions across all visible player logs
  const logsAudit = await page.evaluate(() => {
    const ids = ["tutorialLog", "economyLog", "industryLog", "marketLog", "exploreLog"];
    const texts = ids.map((id) => ({ id, text: document.querySelector(`#${id}`)?.textContent || "" }));
    const hudText = document.querySelector("#bridgeHudBar")?.textContent || "";
    return { texts, hudText };
  });

  const forbidden = ["coordHash", "UltraHonk", "$FUEL", "主星"];
  for (const { id, text } of logsAudit.texts) {
    assert(text.includes("[系統]") || text.includes("[輔助駕駛]"), `${id} missing [系統]/[輔助駕駛] prefix: ${text}`);
    for (const bad of forbidden) {
      assert(!text.includes(bad), `${id} leaked forbidden term "${bad}": ${text}`);
    }
  }
  assert(logsAudit.hudText.includes("FUEL") && !logsAudit.hudText.includes("$FUEL"), `HUD text malformed: ${logsAudit.hudText}`);
  assert(pageErrors.length === 0, `Uncaught page errors: ${pageErrors.join(" | ")}`);

  console.log(
    `E2E-ANVIL S-20 PASS: StarterPack(100 FUEL) -> MintPioneer(#1) -> Dock(#1) -> MainPoolClaim(sil=${boundSiliconAfterClaim},cry=${boundCrystalAfterClaim}) -> UnloadCargo(erc1155=${silTokenAfterUnload}) -> CraftREC01(axisX=${axisXBound + axisXToken}) -> CraftREC05(hex=${totalHexSteel}) -> PureBoundShip2(count=${shipCount},bound=${secondShipBound}) -> Explore+Finalize(drand failover ${drandPrimaryHit}->${drandBackupHit}) | 0 404s | 0 leaks.`
  );
} finally {
  if (browser) await browser.close().catch(() => {});
  if (anvilProc && !anvilProc.killed) anvilProc.kill("SIGTERM");
  // Restore deployments.json to clean tracked baseline
  fs.writeFileSync(deploymentsPath, deploymentsBackup, "utf8");
}
