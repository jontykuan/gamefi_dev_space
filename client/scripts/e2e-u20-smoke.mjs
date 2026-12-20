import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const WEB_ROOT = path.resolve("client/web");
const RPC_URL = "http://127.0.0.1:8545";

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

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".wasm": "application/wasm",
  ".svg": "image/svg+xml",
};

async function run() {
  const baseUrl = "https://lastmoor.test/";
  const browser = await chromium.launch({
    executablePath: "/usr/bin/chromium",
    headless: true,
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });
  const context = await browser.newContext();

  // Route https://lastmoor.test/* to client/web/* and forward 127.0.0.1:8545 RPC to live Anvil
  await context.route("**/*", async (route) => {
    const req = route.request();
    const u = req.url();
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
      try {
        const res = await fetch(RPC_URL, {
          method: req.method(),
          headers: { "Content-Type": "application/json" },
          body: req.postData() || undefined,
        });
        const body = await res.text();
        await route.fulfill({ status: res.status, contentType: "application/json", headers: corsHeaders, body });
      } catch (err) {
        console.log("[aborted]", u); await route.abort();
      }
      return;
    }
    if (u.includes("crs.aztec") || u.includes("transcript00.dat") || u.includes("g1.dat") || u.includes("g2.dat") || u.includes("grumpkin")) {
      const crsDir = path.join(process.env.HOME || "/home/spark", ".bb-crs");
      let file = path.join(crsDir, "bn254_g1.dat");
      if (u.includes("g2")) file = path.join(crsDir, "bn254_g2.dat");
      else if (u.includes("grumpkin")) file = path.join(crsDir, "grumpkin_g1_v2.flat.dat");
      const buf = fs.readFileSync(file);
      const rangeHdr = req.headers()["range"] || req.headers()["Range"];
      if (rangeHdr && rangeHdr.startsWith("bytes=")) {
        const [startS, endS] = rangeHdr.replace("bytes=", "").split("-");
        const start = Number(startS || 0);
        const end = endS ? Math.min(Number(endS), buf.length - 1) : buf.length - 1;
        const slice = buf.subarray(start, end + 1);
        await route.fulfill({
          status: 206,
          contentType: "application/octet-stream",
          headers: {
            "Access-Control-Allow-Origin": "*",
            "Content-Range": `bytes ${start}-${end}/${buf.length}`,
            "Content-Length": String(slice.length),
          },
          body: slice,
        });
        return;
      }
      await route.fulfill({
        status: 200,
        contentType: "application/octet-stream",
        headers: { "Access-Control-Allow-Origin": "*" },
        body: buf,
      });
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
        headers: {
          "Cross-Origin-Opener-Policy": "same-origin",
          "Cross-Origin-Embedder-Policy": "require-corp",
        },
        body: fs.readFileSync(full),
      });
      return;
    }
    await route.abort();
  });

  const page = await context.newPage();
  await page.addInitScript(() => {
    window.ethereum = {
      isMetaMask: true,
      on() {},
      removeListener() {},
      async request({ method, params = [] }) {
        if (method === "eth_requestAccounts") {
          const r = await fetch("http://127.0.0.1:8545", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_accounts", params: [] }),
          });
          const j = await r.json();
          return j.result;
        }
        if (method === "wallet_switchEthereumChain") return null;
        const r = await fetch("http://127.0.0.1:8545", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
        });
        const j = await r.json();
        if (j.error) throw new Error(j.error.message || JSON.stringify(j.error));
        return j.result;
      },
    };
  });

  const pageErrors = [];
  const dialogMessages = [];
  page.on("pageerror", (err) => { console.error("[pageerror]", err); pageErrors.push(String(err)); });
  page.on("console", (msg) => { if (msg.type() === "error") console.error("[console.error]", msg.text()); });
  page.on("dialog", async (dialog) => {
    dialogMessages.push(dialog.message());
    await dialog.accept();
  });

  try {
    await page.goto(baseUrl, { waitUntil: "domcontentloaded", timeout: 30000 });
    await page.click('button[data-tab="tab-system"]');
    await page.click('button[data-tab="tab-system"]');
    await page.waitForSelector("#networkSelect", { timeout: 15000 });
    await page.selectOption("#networkSelect", "31337");
    await page.click("#btnConnectTop");
    await page.waitForFunction(
      () => {
        const b = document.querySelector("#walletStatusBadge");
        return b && b.textContent && b.textContent.includes("0x");
      },
      { timeout: 15000 }
    );

    // Wait for SRS to be ready
    await page.waitForFunction(
      () => {
        const st = document.querySelector("#srsStatus")?.textContent || "";
        return st.includes("就緒") || st.includes("已預載");
      },
      { timeout: 90000 }
    );

    // Check btnCompleteMove is disabled when no fleet exists
    assert.equal(await page.isDisabled("#btnCompleteMove"), true, "btnCompleteMove must be disabled before mint");

    // Check btnInitiateMove is enabled in same session after SRS + connect
    assert.equal(await page.isDisabled("#btnInitiateMove"), false, "btnInitiateMove must be enabled in same session");

    // Check [-10000, 10000] world bounds validation blocks out-of-range coords
    await page.click('button[data-tab="tab-radar"]');
    await page.fill("#nx", "10001");
    await page.fill("#ny", "0");
    await page.fill("#nz", "0");
    assert.equal(await page.isDisabled("#btnInitiateMove"), true, "btnInitiateMove must be disabled when nx=10001");
    assert.equal(await page.isVisible("#moveCoordWarn"), true, "moveCoordWarn must be visible for out-of-bounds coord");
    await page.fill("#nx", "1");
    assert.equal(await page.isDisabled("#btnInitiateMove"), false, "btnInitiateMove must re-enable for in-bounds coord");
    console.log("[PASS] U-20b bounds [-10000, 10000] validation & btnInitiateMove/btnCompleteMove guards");

    // Step 1: Claim starter pack
    await page.click('button[data-tab="tab-tutorial"]');
    await page.click("#btnClaimStarter");
    await page.waitForFunction(
      () => document.querySelector("#tutBadge1")?.textContent?.trim() === "已完成",
      { timeout: 25000 }
    );
    const activeAfterS1 = await page.evaluate(() =>
      ["tutBadge1", "tutBadge2", "tutBadge3", "tutBadge4"].filter(
        (id) => document.getElementById(id)?.textContent?.trim() === "進行中"
      )
    );
    assert.deepEqual(activeAfterS1, ["tutBadge2"], "Only Step 2 should be active after Step 1");

    // Step 2: Mint pioneer ship
    await page.click("#btnMintPioneer");
    await page.waitForFunction(
      () => document.querySelector("#tutBadge2")?.textContent?.trim() === "已完成",
      { timeout: 30000 }
    );
    const badgesAfterS2 = await page.evaluate(() =>
      ["tutBadge1", "tutBadge2", "tutBadge3", "tutBadge4"].map((id) => document.getElementById(id)?.textContent?.trim())
    );
    assert.deepEqual(badgesAfterS2, ["已完成", "已完成", "進行中", "待解鎖"], "Step 3 and Step 4 must NOT be active simultaneously");
    console.log("[PASS] U-20b Step 1 & Step 2 complete with strictly single active tutorial badge");

    // Step 3 part A: Click btnTutGoExplore -> prefill (1,0,0) -> initiateMove -> warp -> completeMove
    await page.click("#btnTutGoExplore");
    const prefilledDest = await page.evaluate(() => [
      document.getElementById("nx")?.value,
      document.getElementById("ny")?.value,
      document.getElementById("nz")?.value,
    ]);
    assert.deepEqual(prefilledDest, ["1", "0", "0"], "btnTutGoExplore must prefill (1,0,0)");

    await page.click("#btnInitiateMove");
    await page.waitForFunction(
      () => (document.querySelector("#proveLog")?.textContent || "").includes("已成功啟航"),
      { timeout: 120000 }
    );

    await rpc("evm_increaseTime", [600]);
    await rpc("evm_mine", []);
    await page.click("#btnSyncFleet");
    await page.waitForFunction(
      () => !document.querySelector("#btnCompleteMove")?.disabled,
      { timeout: 20000 }
    );
    await page.click("#btnCompleteMove");
    await page.waitForFunction(
      () => document.querySelector("#btnCompleteMove")?.disabled === true,
      { timeout: 25000 }
    );

    await page.click('button[data-tab="tab-tutorial"]');
    await page.click("#btnRefreshTutorial");
    await page.waitForTimeout(800);
    const badge4AfterMove = await page.textContent("#tutBadge4");
    assert.equal(badge4AfterMove?.trim(), "待解鎖", "Step 4 must NOT auto-complete after move");
    console.log("[PASS] U-20b Move to (1,0,0) & completeMove succeeded; Step 4 remains locked until stealth");

    // Step 3 part B: One-click return to Silent Harbor (0,0,0) with salt locked to "0"
    await page.click("#btnTutReturnHarbor");
    const returnVals = await page.evaluate(() => [
      document.getElementById("nx")?.value,
      document.getElementById("ny")?.value,
      document.getElementById("nz")?.value,
      document.getElementById("nsalt")?.value,
    ]);
    assert.deepEqual(returnVals, ["0", "0", "0", "0"], "btnTutReturnHarbor must prefill (0,0,0) and lock nsalt=0");

    await page.click("#btnInitiateMove");
    await page.waitForFunction(
      () => (document.querySelector("#proveLog")?.textContent || "").includes("已成功啟航"),
      { timeout: 120000 }
    );

    await rpc("evm_increaseTime", [600]);
    await rpc("evm_mine", []);
    await page.click("#btnSyncFleet");
    await page.waitForFunction(
      () => !document.querySelector("#btnCompleteMove")?.disabled,
      { timeout: 20000 }
    );
    await page.click("#btnCompleteMove");
    await page.waitForFunction(
      () => document.querySelector("#btnCompleteMove")?.disabled === true,
      { timeout: 25000 }
    );
    console.log("[PASS] U-20b One-click return to Silent Harbor (0,0,0, salt=0) completed");

    // Dock back at Silent Harbor -> must trigger pre-flight cost preview confirmation dialog & succeed on-chain
    dialogMessages.length = 0;
    await page.click('button[data-tab="tab-economy"]');
    await page.click("#btnDockMainPlanet");
    await page.waitForFunction(
      () => (document.querySelector("#economyLog")?.textContent || "").includes("寂靜港") && (document.querySelector("#dockCostPreview")?.textContent || "").includes("新手軌道資格"),
      { timeout: 25000 }
    );
    const hasDockConfirm = dialogMessages.some((m) => m.includes("停泊寂靜港費用預覽") && m.includes("新手軌道資格"));
    assert.equal(hasDockConfirm, true, "btnDockMainPlanet must show pre-flight cost preview confirmation dialog");
    console.log("[PASS] U-20b btnDockMainPlanet pre-flight cost preview confirmation & dock back succeeded");

    // Verify U-20a tx_lock reload reconciliation (no permanent deadlock)
    await page.evaluate(() => {
      localStorage.setItem(
        "aether:tx_lock:31337:0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266:dockMainPlanet",
        JSON.stringify({
          txHash: "0x" + "ab".repeat(32),
          actionKey: "dockMainPlanet",
          ownerToken: "stale-test-token",
          account: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266",
          chainId: 31337,
          nonce: 0,
          createdAt: Date.now() - 60000,
        })
      );
    });
    await page.reload({ waitUntil: "domcontentloaded" });
    await page.click('button[data-tab="tab-system"]');
    await page.waitForSelector("#networkSelect", { timeout: 15000 });
    await page.selectOption("#networkSelect", "31337");
    await page.click("#btnConnectTop");
    await page.waitForTimeout(11000); // allow 3x/3s replaced check to clear stale lock
    const staleLockLeft = await page.evaluate(() =>
      localStorage.getItem("aether:tx_lock:31337:0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266:dockMainPlanet")
    );
    assert.equal(staleLockLeft, null, "Stale tx_lock must be reconciled and cleared after 3x/3s checks on reload");
    console.log("[PASS] U-20a tx_lock reload reconciliation (3x/3s) cleared stale lock");

    assert.equal(pageErrors.length, 0, `Expected 0 pageerrors, got: ${pageErrors.join(" | ")}`);
    console.log("[PASS] ALL U-20a + U-20b Playwright E2E checks passed with 0 pageerrors!");
  } catch (e) { console.log("[DIAG]", await page.evaluate(() => ({ badge: document.querySelector("#walletStatusBadge")?.textContent, srs: document.querySelector("#srsStatus")?.textContent, conn: document.querySelector("#connLog")?.textContent, initDisabled: document.querySelector("#btnInitiateMove")?.disabled }))); throw e; } finally {
    await browser.close();
  }
}

run().catch((err) => {
  console.error("E2E FAILED:", err);
  process.exit(1);
});
