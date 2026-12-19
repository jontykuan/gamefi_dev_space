#!/usr/bin/env node
/**
 * Playwright U-11 Smoke Test:
 * Verifies all 4 U-11 acceptance criteria in headless Chromium:
 *  1. Cross-tab lock (2 pages sharing localStorage/BroadcastChannel) + receipt-timeout non-unlock until on-chain nonce/receipt resolves.
 *  2. Strict empty-input rejection on dismantleShip + 5 remaining handlers (never sending index 0 for ""), while allowing explicit "0".
 *  3. Account switch (accountsChanged) clears EIP-712 salt session, derived key, salt inputs & WAL memory, and refreshes all 3 HUD blocks.
 *  4. Encrypted IndexedDB WAL stores zero plaintext deep-space coords or salt + EIP-712 verifyingContract is non-zero matching deployments.json + deployments.json zero-address validation rejects invalid config.
 */
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright-core";
import { encodeAbiParameters, keccak256, toHex } from "viem";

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

function sel(sig) {
  return keccak256(toHex(sig)).slice(0, 10).toLowerCase();
}

const SELECTORS = {
  pioneerFleetOf: sel("pioneerFleetOf(address)"),
  getFleetInfo: sel("getFleetInfo(uint256)"),
  getBoundBalance: sel("getBoundBalance(address,uint16)"),
  balanceOf: sel("balanceOf(address)"),
  starterClaimed: sel("starterClaimed(address)"),
  hashCoord: sel("hashCoord(int32,int32,int32,bytes32)"),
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

    const encUint0 = encodeAbiParameters([{ type: "uint256" }], [0n]);
    const encUint1 = encodeAbiParameters([{ type: "uint256" }], [1n]);
    const encFuel500 = encodeAbiParameters([{ type: "uint256" }], [500n * 10n ** 18n]);
    const encFuel120 = encodeAbiParameters([{ type: "uint256" }], [120n * 10n ** 18n]);
    const encBoolTrue = encodeAbiParameters([{ type: "bool" }], [true]);
    const encBoolFalse = encodeAbiParameters([{ type: "bool" }], [false]);
    const encHash = encodeAbiParameters([{ type: "bytes32" }], ["0x" + "ab".repeat(32)]);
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
          sectorId: 2278004701,
          coordHash: "0x" + "11".repeat(32),
          dockedPlanetId: 1n,
          immuneUntil: 0n,
        },
      ]
    );

    // Shared mock chain state across tabs
    const state = {
      account: ACCOUNT_A,
      nonce: 5,
      receiptMode: "success", // "success" | "timeout"
      sentTxs: [],
      signedTypedData: [],
    };

    async function setupPage(page) {
      await page.route("https://lastmoor.test/**", async (route) => {
        const url = new URL(route.request().url());
        let rel = decodeURIComponent(url.pathname);
        if (rel === "/") rel = "/index.html";
        const filePath = path.join(WEB_DIR, rel);
        if (!fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
          return route.fulfill({ status: 404, body: "Not Found" });
        }
        const ext = path.extname(filePath);
        if (rel === "/deployments.json") {
          const patched = JSON.parse(fs.readFileSync(filePath, "utf8"));
          patched.networks["84532"].contracts.shipyard = "0x1111111111111111111111111111111111111111";
          return route.fulfill({
            status: 200,
            contentType: "application/json; charset=utf-8",
            body: JSON.stringify(patched),
          });
        }
        return route.fulfill({
          status: 200,
          contentType: MIME[ext] || "application/octet-stream",
          body: fs.readFileSync(filePath),
        });
      });

      await page.route("https://sepolia.base.org**", async (route) => {
        const body = route.request().postDataJSON();
        const method = body?.method;
        const params = body?.params || [];
        let result = "0x0";
        if (method === "eth_chainId") result = "0x14a34";
        else if (method === "eth_blockNumber") result = "0x10";
        else if (method === "eth_getBlockByNumber") result = { number: "0x10", timestamp: "0x6553f100" };
        else if (method === "eth_accounts") result = [state.account];
        else if (method === "eth_getTransactionCount") result = `0x${state.nonce.toString(16)}`;
        else if (method === "eth_call") {
          const data = String(params[0]?.data || "").toLowerCase();
          const s = data.slice(0, 10);
          const isAccA = state.account.toLowerCase() === ACCOUNT_A.toLowerCase();
          if (s === SELECTORS.pioneerFleetOf) result = isAccA ? encUint1 : encUint0;
          else if (s === SELECTORS.getFleetInfo) result = encFleetA;
          else if (s === SELECTORS.getBoundBalance) result = isAccA ? encFuel500 : encFuel120;
          else if (s === SELECTORS.balanceOf) result = isAccA ? encFuel500 : encUint0;
          else if (s === SELECTORS.starterClaimed) result = isAccA ? encBoolTrue : encBoolFalse;
          else if (s === SELECTORS.hashCoord) result = encHash;
          else result = encUint0;
        } else if (method === "eth_getTransactionReceipt") {
          result = state.receiptMode === "timeout" ? null : { status: "0x1", transactionHash: params[0], logs: [] };
        }
        return route.fulfill({
          status: 200,
          contentType: "application/json",
          body: JSON.stringify({ jsonrpc: "2.0", id: body?.id ?? 1, result }),
        });
      });

      await page.exposeFunction("__u11WalletRequest", async (method, params) => {
        if (method === "eth_chainId") return "0x14a34";
        if (method === "eth_requestAccounts" || method === "eth_accounts") return [state.account];
        if (method === "eth_getTransactionCount") return `0x${state.nonce.toString(16)}`;
        if (method === "eth_sendTransaction") {
          const txHash = "0x" + String(state.sentTxs.length + 1).padStart(64, "a");
          state.sentTxs.push({ txHash, tx: params[0] });
          return txHash;
        }
        if (method === "eth_getTransactionReceipt") {
          if (state.receiptMode === "timeout") return null;
          return { status: "0x1", transactionHash: params[0], logs: [] };
        }
        if (method === "eth_signTypedData_v4") {
          const parsed = JSON.parse(params[1]);
          state.signedTypedData.push(parsed);
          return "0x" + (state.account.toLowerCase() === ACCOUNT_A.toLowerCase() ? "12" : "34").repeat(65);
        }
        return null;
      });

      await page.addInitScript(() => {
        const listeners = {};
        window.__emitEthEvent = (evt, payload) => {
          for (const fn of listeners[evt] || []) fn(payload);
        };
        window.ethereum = {
          request: ({ method, params }) => window.__u11WalletRequest(method, params || []),
          on: (evt, fn) => {
            if (!listeners[evt]) listeners[evt] = [];
            listeners[evt].push(fn);
          },
          removeListener: () => {},
        };
      });

      await page.goto("https://lastmoor.test/", { waitUntil: "networkidle" });
      await page.waitForFunction(() => window.__AETHER_U__?.u11?.isDeploymentsValid?.() === true, { timeout: 10000 });
      await page.click("#btnConnectTop");
      await page.waitForTimeout(250);
    }

    const page1 = await context.newPage();
    const page2 = await context.newPage();
    await setupPage(page1);
    await setupPage(page2);

    // =========================================================================
    // Test 2 (run first while clean): Strict empty-input rejection on dismantleShip + 5 handlers
    // =========================================================================
    const sentBeforeEmpty = state.sentTxs.length;
    await page1.evaluate(() => {
      document.getElementById("dismantleFleetId").value = "1";
      const idxEl = document.getElementById("dismantleShipIndex") || document.getElementById("dismantleUnitId");
      if (idxEl) idxEl.value = "";
      document.getElementById("indPlanetId").value = "";
      document.getElementById("shipBuildFleetId").value = "";
      document.getElementById("mothballFleetId").value = "";
    });

    for (const btnId of [
      "btnDismantleShip",
      "btnTogglePlanetPublic",
      "btnBuildOrUpgradeShipyard",
      "btnShipyardBuildShip",
      "btnMothballFleet",
      "btnUnmothballFleet",
    ]) {
      await page1.evaluate((id) => {
        const b = document.getElementById(id);
        if (b) {
          b.disabled = false;
          b.click();
        }
      }, btnId);
      await page1.waitForTimeout(80);
    }
    assert.equal(state.sentTxs.length, sentBeforeEmpty, "All 6 empty-input handlers must send 0 txs (never coerce '' -> 0)");

    // Explicit "0" on dismantleShipIndex MUST be accepted
    await page1.evaluate(() => {
      document.getElementById("dismantleFleetId").value = "1";
      const idxEl = document.getElementById("dismantleShipIndex") || document.getElementById("dismantleUnitId");
      if (idxEl) idxEl.value = "0";
      const b = document.getElementById("btnDismantleShip");
      b.disabled = false;
      b.click();
    });
    await page1.waitForTimeout(250);
    assert.equal(state.sentTxs.length, sentBeforeEmpty + 1, "Explicit index '0' on dismantleShip must succeed");
    console.log("[PASS] U-11 #9: dismantleShip + 5 handlers reject empty '' (0 txs), accept explicit '0'");

    // =========================================================================
    // Test 1: Cross-tab lock + receipt timeout non-unlock until nonce advances
    // =========================================================================
    state.receiptMode = "timeout";
    const sentBeforeTimeout = state.sentTxs.length;
    await page1.evaluate(() => {
      window.__AETHER_TEST_RECEIPT_TIMEOUT_MS__ = 120;
      document.getElementById("dismantleFleetId").value = "1";
      const idxEl = document.getElementById("dismantleShipIndex") || document.getElementById("dismantleUnitId");
      if (idxEl) idxEl.value = "0";
      const b = document.getElementById("btnDismantleShip");
      b.disabled = false;
      b.click();
    });
    await page1.waitForTimeout(350);
    assert.equal(state.sentTxs.length, sentBeforeTimeout + 1, "Tab 1 sent exactly 1 tx before timeout");

    const lockAfterTimeout = await page1.evaluate(() => window.__AETHER_U__.u11.readTxLock("dismantleShip"));
    assert.ok(lockAfterTimeout && lockAfterTimeout.status === "timeout_pending" && lockAfterTimeout.txHash, "Lock must stay timeout_pending with txHash");
    assert.equal(lockAfterTimeout.nonce, 5, "Lock must record pre-send nonce");
    const tab1BtnDisabled = await page1.evaluate(() => document.getElementById("btnDismantleShip").disabled);
    assert.equal(tab1BtnDisabled, true, "Tab 1 button must remain disabled after receipt timeout");

    // Tab 2 tries to execute same action while nonce is still 5 and receipt is null -> MUST be blocked!
    await page2.evaluate(() => {
      document.getElementById("dismantleFleetId").value = "1";
      const idxEl = document.getElementById("dismantleShipIndex") || document.getElementById("dismantleUnitId");
      if (idxEl) idxEl.value = "0";
      const b = document.getElementById("btnDismantleShip");
      b.disabled = false;
      b.click();
    });
    await page2.waitForTimeout(250);
    assert.equal(state.sentTxs.length, sentBeforeTimeout + 1, "Tab 2 MUST be blocked by cross-tab timeout_pending lock (0 duplicate tx)");

    // Advance on-chain nonce (5 -> 6) and restore receipt mode -> Tab 2 resolves lock and proceeds
    state.nonce = 6;
    state.receiptMode = "success";
    await page2.evaluate(() => {
      const b = document.getElementById("btnDismantleShip");
      b.disabled = false;
      b.click();
    });
    await page2.waitForTimeout(300);
    assert.equal(state.sentTxs.length, sentBeforeTimeout + 2, "Once on-chain nonce advances, lock unlocks and new tx succeeds");
    console.log("[PASS] U-11 #8: Cross-tab lock blocks Tab 2 & timeout keeps lock until on-chain nonce/receipt confirms");

    // =========================================================================
    // Test 4: EIP-712 verifyingContract lock + Encrypted IndexedDB WAL (zero plaintext) + deployments validation
    // =========================================================================
    const expectedFsm = DEPLOYMENTS.networks["84532"].contracts.fsm.toLowerCase();
    const walRes = await page1.evaluate(async () => {
      const u11 = window.__AETHER_U__.u11;
      const dep = u11.getActiveDeployment();
      const { saltHex, walEntry } = await u11.eip712SaltSession.deriveAndRecordWal({
        signer: {
          async signTypedData(td) {
            return window.ethereum.request({ method: "eth_signTypedData_v4", params: ["0x72cc12D6783f635E6C4b2530EE13A70F3403CD38", JSON.stringify(td)] });
          },
        },
        chainId: dep.chainId,
        verifyingContract: dep.contracts.fsm,
        account: "0x72cc12D6783f635E6C4b2530EE13A70F3403CD38",
        wal: u11.coordWal,
        fleetId: 1n,
        nonce: 7n,
        action: "move",
        from: { x: 10, y: 20, z: 30 },
        to: { x: 7777, y: -8888, z: 9999 },
        computeCoordHash: async () => "0x" + "cd".repeat(32),
      });

      // Inspect raw IndexedDB & localStorage for any plaintext leak
      const rawIdb = await new Promise((resolve, reject) => {
        const req = indexedDB.open("aether_u11_encrypted_wal", 1);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("wal_records", "readonly");
          const getAll = tx.objectStore("wal_records").getAll();
          getAll.onsuccess = () => {
            db.close();
            resolve(getAll.result);
          };
          getAll.onerror = () => reject(getAll.error);
        };
        req.onerror = () => reject(req.error);
      });

      const localDump = JSON.stringify(window.localStorage);
      const invalidCheck = u11.validateDeploymentConfig({
        ...dep,
        contracts: { ...dep.contracts, fsm: "0x0000000000000000000000000000000000000000" },
      });

      return { saltHex, walEntryId: walEntry.id, rawIdb, localDump, invalidCheck };
    });

    assert.ok(state.signedTypedData.length >= 1, "EIP-712 signTypedData must have been called");
    const lastTypedData = state.signedTypedData[state.signedTypedData.length - 1];
    assert.equal(
      lastTypedData.domain.verifyingContract.toLowerCase(),
      expectedFsm,
      "EIP-712 verifyingContract must match deployed FleetStateMachine address (never 0x000...000)"
    );
    assert.notEqual(
      lastTypedData.domain.verifyingContract.toLowerCase(),
      "0x0000000000000000000000000000000000000000",
      "EIP-712 verifyingContract must NOT be zero address"
    );

    const idbJson = JSON.stringify(walRes.rawIdb);
    assert.ok(walRes.rawIdb.length >= 1 && walRes.rawIdb[0].ciphertext && walRes.rawIdb[0].iv, "IndexedDB WAL must store AES-GCM iv & ciphertext");
    assert.ok(!idbJson.includes("7777") && !idbJson.includes("-8888") && !idbJson.includes("9999"), "IndexedDB WAL must contain ZERO plaintext deep-space coords");
    assert.ok(!idbJson.includes(walRes.saltHex), "IndexedDB WAL must contain ZERO plaintext salt");
    assert.ok(!walRes.localDump.includes("7777") && !walRes.localDump.includes(walRes.saltHex), "localStorage must contain ZERO plaintext WAL coords/salt");
    assert.equal(walRes.invalidCheck.ok, false, "deployments.json validation must reject zero-address contracts");
    console.log("[PASS] U-11 #11: IndexedDB WAL encrypted via WebCrypto AES-GCM (0 plaintext coords/salt), EIP-712 verifyingContract locked to FSM, deployments validation rejects zero addresses");

    // =========================================================================
    // Test 3: Account switch clears EIP-712 salt + derived key + WAL memory & refreshes all 3 HUD blocks
    // =========================================================================
    await page1.evaluate(() => {
      if (document.getElementById("osalt")) document.getElementById("osalt").value = "123456789";
      if (document.getElementById("esalt")) document.getElementById("esalt").value = "987654321";
    });
    const hasSigBefore = await page1.evaluate(() => window.__AETHER_U__.u11.eip712SaltSession.hasCachedSignature());
    assert.equal(hasSigBefore, true, "Account A should have cached EIP-712 session before switch");

    state.account = ACCOUNT_B;
    await page1.evaluate((nextAcc) => window.__emitEthEvent("accountsChanged", [nextAcc]), ACCOUNT_B);
    await page1.waitForTimeout(400);

    const afterSwitch = await page1.evaluate(() => ({
      hasSig: window.__AETHER_U__.u11.eip712SaltSession.hasCachedSignature(),
      hasWalKey: window.__AETHER_U__.u11.eip712SaltSession.getCachedWalKey() !== null,
      walMemCount: window.__AETHER_U__.u11.coordWal.getAll().length,
      osalt: document.getElementById("osalt")?.value ?? "",
      esalt: document.getElementById("esalt")?.value ?? "",
      hudBound: document.getElementById("hudBoundFuel")?.textContent ?? "",
      splitSummary: document.getElementById("splitFuelSummary")?.textContent ?? "",
      newbieOrbitText: document.getElementById("newbieOrbitText")?.textContent ?? "",
    }));

    assert.equal(afterSwitch.hasSig, false, "accountsChanged MUST clear cached EIP-712 signature");
    assert.equal(afterSwitch.hasWalKey, false, "accountsChanged MUST clear derived AES-GCM WAL key");
    assert.equal(afterSwitch.walMemCount, 0, "accountsChanged MUST clear decrypted WAL memory");
    assert.equal(afterSwitch.osalt, "", "accountsChanged MUST clear osalt input");
    assert.equal(afterSwitch.esalt, "", "accountsChanged MUST clear esalt input");
    assert.ok(afterSwitch.hudBound.includes("120"), `Topbar HUD must refresh to Account B (120 FUEL), got: ${afterSwitch.hudBound}`);
    assert.ok(afterSwitch.splitSummary.includes("120"), `Economy splitFuelSummary HUD must refresh to Account B (120 FUEL), got: ${afterSwitch.splitSummary}`);
    assert.ok(afterSwitch.newbieOrbitText.includes("120"), `Newbie orbit HUD must refresh to Account B (120 FUEL), got: ${afterSwitch.newbieOrbitText}`);
    console.log("[PASS] U-11 #10: accountsChanged wipes EIP-712 salt/key/WAL memory & refreshes all 3 HUD sections");

    console.log("[e2e-u11-smoke] ALL 4 U-11 PLAYWRIGHT CRITERIA PASSED!");
  } finally {
    await browser.close();
  }
}

main().catch((err) => {
  console.error("[e2e-u11-smoke] FAILED:", err);
  process.exit(1);
});
