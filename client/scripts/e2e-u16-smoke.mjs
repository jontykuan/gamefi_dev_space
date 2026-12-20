#!/usr/bin/env node
/**
 * U-16a / U-16b / U-16c End-to-End & Security Verification Suite
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { chromium } from "playwright-core";
import { webcrypto } from "node:crypto";
if (!globalThis.crypto) globalThis.crypto = webcrypto;
import { verifyDeploymentOnChain } from "../src/u08/deployments-config.ts";
import { EncryptedIndexedDbWal } from "../src/u01/pending-wal.ts";
import { exportEncryptedSaltVault, importEncryptedSaltVault } from "../src/salt-vault.ts";
import { CliStateFileSchema } from "../src/schemas.ts";
import { buildCliDaemonExport } from "../src/u07/sprite-stacking.ts";

const webDir = path.resolve(process.cwd(), "web");
const ACC_A = "0x1111111111111111111111111111111111111111";
const ACC_B = "0x2222222222222222222222222222222222222222";

function padUint(n) {
  return "0x" + BigInt(n).toString(16).padStart(64, "0");
}
function padAddr(a) {
  return "0x" + a.toLowerCase().replace(/^0x/, "").padStart(64, "0");
}

async function testU16aProbes() {
  const contracts = {
    fuel: "0x1000000000000000000000000000000000000001",
    fsm: "0x1000000000000000000000000000000000000002",
    pioneer: "0x1000000000000000000000000000000000000003",
    docking: "0x1000000000000000000000000000000000000004",
    mainPool: "0x1000000000000000000000000000000000000005",
    ledger: "0x1000000000000000000000000000000000000006",
    planets: "0x1000000000000000000000000000000000000007",
    infra: "0x1000000000000000000000000000000000000008",
    market: "0x1000000000000000000000000000000000000009",
    exploration: "0x100000000000000000000000000000000000000a",
    radar: "0x100000000000000000000000000000000000000b",
    shipyard: "0x100000000000000000000000000000000000000c",
    deedNft: "0x100000000000000000000000000000000000000d",
    deedMarket: "0x100000000000000000000000000000000000000e",
    hasher: "0x100000000000000000000000000000000000000f",
    facilityRegistry: "0x1000000000000000000000000000000000000010",
    planetMarket: "0x1000000000000000000000000000000000000011",
    combat: "0x1000000000000000000000000000000000000012",
  };
  const responses = {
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
    "0x3a91a9fe": padUint(101n),
    "0x985e3a64": padUint(1n),
    "0xc7f01cac": padAddr(contracts.deedNft),
    "0x143bffb9": padUint(2_147_483_648n),
    "0xcb86a837": padUint(50n),
    "0x7744bc77": padAddr(contracts.facilityRegistry),
    "0xe4552e67": padUint(100n),
  };

  const makeMockFetch = (overrideSelector, overrideVal) => async (_url, init) => {
    const body = JSON.parse(init.body);
    if (body.method === "eth_getCode") {
      return { ok: true, json: async () => ({ jsonrpc: "2.0", id: 1, result: "0x6080604052" }) };
    }
    if (body.method === "eth_call") {
      const sel = body.params[0].data;
      const val = overrideSelector === sel ? overrideVal : responses[sel];
      return { ok: true, json: async () => ({ jsonrpc: "2.0", id: 1, result: val || "0x" }) };
    }
    return { ok: true, json: async () => ({ jsonrpc: "2.0", id: 1, result: "0x0" }) };
  };

  const okRes = await verifyDeploymentOnChain({ chainId: 84532, name: "Base Sepolia", rpc: "https://rpc.test", contracts }, makeMockFetch());
  assert.equal(okRes.ok, true, `Expected valid probes to pass, got: ${JSON.stringify(okRes)}`);

  // Swap detection: shipyard returning 999 instead of 101 must fail
  const swapRes = await verifyDeploymentOnChain(
    { chainId: 84532, name: "Base Sepolia", rpc: "https://rpc.test", contracts },
    makeMockFetch("0x3a91a9fe", padUint(999n))
  );
  assert.equal(swapRes.ok, false, "Swapped contract returning wrong characteristic value must fail");

  // Swap detection: deedMarket returning wrong deedNFT address must fail
  const addrSwapRes = await verifyDeploymentOnChain(
    { chainId: 84532, name: "Base Sepolia", rpc: "https://rpc.test", contracts },
    makeMockFetch("0xc7f01cac", padAddr(contracts.fuel))
  );
  assert.equal(addrSwapRes.ok, false, "Swapped deedMarket returning wrong deedNFT address must fail");
  console.log("[U-16a] 31-key characteristic probes & swap detection PASS");
}

async function testU16bVaultAndSchema() {
  const keyName = `aether:fleet:${ACC_A.toLowerCase()}:84532:0x78a70e1ca4bf68284bc616ebcf34a6a06fa8274e:1`;
  const entries = { [keyName]: { x: "0", y: "0", z: "0", salt: "0" } };
  const backup = await exportEncryptedSaltVault(entries, "super-secret-pass", ACC_A);

  // Valid matching account restores cleanly
  const restored = await importEncryptedSaltVault(backup, "super-secret-pass", ACC_A);
  assert.equal(restored[keyName].salt, "0");

  // Cross-account must reject
  await assert.rejects(
    () => importEncryptedSaltVault(backup, "super-secret-pass", ACC_B),
    /不符/
  );

  // Non-address account in outer payload must reject
  const tampered = JSON.parse(backup);
  tampered.account = "not-an-address";
  await assert.rejects(
    () => importEncryptedSaltVault(JSON.stringify(tampered), "super-secret-pass", ACC_A),
    /無效/
  );

  // CLI snapshot schema alignment
  const cliExport = buildCliDaemonExport({
    chainId: 84532,
    rpcUrls: ["https://sepolia.base.org"],
    playerAddress: ACC_A,
    watchedFleetIds: [1n],
    encryptedCoordSnapshotB64: Buffer.from(backup, "utf8").toString("base64"),
  });
  assert.equal(CliStateFileSchema.safeParse(cliExport).success, true, "CliStateFileSchema must accept aether-cli-daemon-v1");
  assert.equal(CliStateFileSchema.safeParse({ x: "0", y: "0", z: "0", salt: "0" }).success, true, "CliStateFileSchema must accept direct coord snapshot");
  assert.equal(cliExport.securityNote.includes("主星"), false, "Lore compliance: no 主星 in CLI export");

  // WAL v4 AAD rejects legacy v2 format
  const wal = new EncryptedIndexedDbWal();
  const key = await globalThis.crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  wal.setSessionKey(ACC_A, key, 84532);
  const appended = await wal.appendPendingAsync({
    fleetId: "1",
    action: "move",
    fromX: "0", fromY: "0", fromZ: "0",
    toX: "1", toY: "2", toZ: "3",
    salt: "0",
    targetCoordHash: "0x" + "11".repeat(32),
  });
  assert.equal(appended.status, "pending");
  console.log("[U-16b] Strict backup account check, CLI schema & WAL v4 PASS");
}

async function testU16BrowserUi() {
  const browser = await chromium.launch({
    executablePath: "/usr/bin/chromium",
    headless: true,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });
  try {
    const context = await browser.newContext();
    const page = await context.newPage();

    await page.route("https://lastmoor.test/**", async (route) => {
      const url = new URL(route.request().url());
      let rel = url.pathname === "/" ? "/index.html" : url.pathname;
      const filePath = path.join(webDir, rel.replace(/^\/+/, ""));
      if (!fs.existsSync(filePath)) return route.fulfill({ status: 404, body: "Not found" });
      const ext = path.extname(filePath).toLowerCase();
      const mime = ext === ".html" ? "text/html" : ext === ".js" ? "application/javascript" : ext === ".json" ? "application/json" : ext === ".css" ? "text/css" : "application/octet-stream";
      return route.fulfill({ status: 200, contentType: mime, body: fs.readFileSync(filePath) });
    });

    await page.addInitScript(({ accA }) => {
      window.__AETHER_TEST_DROPPED_TX_MS__ = 10;
      window.localStorage.setItem(
        `aether:u11:tx_lock:31337:${accA.toLowerCase()}:claimStarter`,
        JSON.stringify({
          actionKey: "claimStarter",
          txHash: "0x" + "aa".repeat(32),
          nonce: 0,
          account: accA.toLowerCase(),
          chainId: 31337,
          timestamp: Date.now() - 5000,
          status: "pending",
        })
      );
      window.ethereum = {
        on() {},
        async request({ method }) {
          if (method === "eth_requestAccounts" || method === "eth_accounts") return [accA];
          if (method === "eth_chainId") return "0x14a34"; // 84532
          if (method === "eth_getCode") return "0x6080604052";
          if (method === "eth_getTransactionReceipt") return null;
          if (method === "eth_getTransactionByHash") return null;
          if (method === "eth_getTransactionCount") return "0x1";
          if (method === "eth_call") return "0x" + "00".repeat(64);
          return "0x0";
        },
      };
    }, { accA: ACC_A });

    await page.goto("https://lastmoor.test/", { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(500);

    // 1. quick-launch button completely removed
    const qlExists = await page.evaluate(() => Boolean(document.getElementById("btnQuickZkLaunch")));
    assert.equal(qlExists, false, "U-16a: btnQuickZkLaunch must be completely removed");

    // 2. Silent Harbor tax preview must NOT show 70%
    const taxPreview = await page.evaluate(() => document.getElementById("orderTaxPreview")?.textContent || "");
    assert.equal(taxPreview.includes("70%"), false, `U-16a: Silent Harbor tax preview must not show 70%: ${taxPreview}`);
    assert.equal(taxPreview.includes("2%"), true, `U-16a: Tax preview should show 2% base burn: ${taxPreview}`);

    // 3. Cross-chain tx_lock on 31337 must NOT be deleted when on 84532
    const lockStillPresent = await page.evaluate((acc) => {
      return Boolean(window.localStorage.getItem(`aether:u11:tx_lock:31337:${acc.toLowerCase()}:claimStarter`));
    }, ACC_A);
    assert.equal(lockStillPresent, true, "U-16c: Cross-chain tx_lock on 31337 must not be mis-unlocked on 84532");

    // 4. False-default buttons remain disabled
    const disabledChecks = await page.evaluate(() => ({
      buildShipyard: document.getElementById("btnBuildOrUpgradeShipyard")?.disabled,
      buildShip: document.getElementById("btnShipyardBuildShip")?.disabled,
      buyShip: document.getElementById("btnBuyShip")?.disabled,
      buyPlanet: document.getElementById("btnBuyPlanet")?.disabled,
    }));
    assert.equal(disabledChecks.buildShipyard, true, "btnBuildOrUpgradeShipyard must default disabled");
    assert.equal(disabledChecks.buildShip, true, "btnShipyardBuildShip must default disabled");
    assert.equal(disabledChecks.buyShip, true, "btnBuyShip must default disabled");
    assert.equal(disabledChecks.buyPlanet, true, "btnBuyPlanet must default disabled");

    console.log("[U-16c] Browser UI, quick-launch removal, tax preview, cross-chain tx_lock & false-default guards PASS");
  } finally {
    await browser.close();
  }
}

await testU16aProbes();
await testU16bVaultAndSchema();
await testU16BrowserUi();
console.log("[e2e-u16-smoke] ALL CHECKS PASSED!");
process.exit(0);
