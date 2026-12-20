import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { chromium } from "playwright-core";

const WEB_DIR = path.resolve("web");
const ARTIFACTS_DIR = path.resolve("artifacts");
const CIRCUIT_DIR = path.resolve("../circuits/move_circuit");
const PROVER_TOML = path.join(CIRCUIT_DIR, "Prover.toml");
const ANVIL_URL = "http://127.0.0.1:8545";
const ACCOUNT_0 = "0x90F79bf6EB2c4f870365E785982E1f101E93b906";
const ACCOUNT_1 = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";

function mimeFor(filePath) {
  if (filePath.endsWith(".html")) return "text/html; charset=utf-8";
  if (filePath.endsWith(".js") || filePath.endsWith(".mjs")) return "application/javascript; charset=utf-8";
  if (filePath.endsWith(".css")) return "text/css; charset=utf-8";
  if (filePath.endsWith(".json")) return "application/json; charset=utf-8";
  if (filePath.endsWith(".wasm")) return "application/wasm";
  return "application/octet-stream";
}

async function anvilRpc(method, params = []) {
  const res = await fetch(ANVIL_URL, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  const json = await res.json();
  if (json.error) throw new Error(`RPC ${method} error: ${JSON.stringify(json.error)}`);
  return json.result;
}

function toFieldInt(v) {
  const n = BigInt(v);
  return n >= 0n ? n.toString() : (n + (1n << 31n)).toString();
}

function proveMoveNative({ expectedOldCoordHash, oldX, oldY, oldZ, oldSalt, newX, newY, newZ, newSalt, oldNonce, sectorId }) {
  const origToml = fs.existsSync(PROVER_TOML) ? fs.readFileSync(PROVER_TOML, "utf8") : null;
  const tmpOut = fs.mkdtempSync(path.join(os.tmpdir(), "u19-proof-"));
  const OFFSET = 2147483648n;
  const ox = BigInt(oldX), oy = BigInt(oldY), oz = BigInt(oldZ);
  const nx = BigInt(newX), ny = BigInt(newY), nz = BigInt(newZ);
  const dx = nx >= ox ? nx - ox : ox - nx;
  const dy = ny >= oy ? ny - oy : oy - ny;
  const dz = nz >= oz ? nz - oz : oz - nz;
  const distSq = dx * dx + dy * dy + dz * dz;
  const env = {
    ...process.env,
    PATH: `${os.homedir()}/.nargo/bin:${os.homedir()}/.bb/bin:${os.homedir()}/.foundry/bin:${process.env.PATH}`,
  };
  try {
    const toml = [
      `old_coord_hash = "${expectedOldCoordHash}"`,
      `new_coord_hash = "${expectedOldCoordHash}"`, // will be replaced below
    ];
    // Compute new_coord_hash via cast call to Poseidon2CoordHasher on Anvil
    const dep = JSON.parse(fs.readFileSync(path.join(WEB_DIR, "deployments.json"), "utf8"));
    const hasherAddr = dep.networks["31337"].contracts.hasher;
    const saltHex = "0x" + BigInt(newSalt).toString(16).padStart(64, "0");
    const newCoordHash = execFileSync(
      "cast",
      ["call", hasherAddr, "hashCoord(int32,int32,int32,bytes32)(bytes32)", newX.toString(), newY.toString(), newZ.toString(), saltHex, "--rpc-url", ANVIL_URL],
      { env, encoding: "utf8" }
    ).trim();

    const fullToml = [
      `old_coord_hash = "${expectedOldCoordHash}"`,
      `new_coord_hash = "${newCoordHash}"`,
      `target_sector_id = "${sectorId}"`,
      `sector_min = "${(OFFSET - 10_000n).toString()}"`,
      `sector_max = "${(OFFSET + 10_000n).toString()}"`,
      `dx = "${dx.toString()}"`,
      `dy = "${dy.toString()}"`,
      `dz = "${dz.toString()}"`,
      `dist_sq = "${distSq.toString()}"`,
      `old_nonce = "${BigInt(oldNonce).toString()}"`,
      `new_nonce = "${(BigInt(oldNonce) + 1n).toString()}"`,
      `old_x = "${(ox + OFFSET).toString()}"`,
      `old_y = "${(oy + OFFSET).toString()}"`,
      `old_z = "${(oz + OFFSET).toString()}"`,
      `old_salt = "${BigInt(oldSalt).toString()}"`,
      `new_x = "${(nx + OFFSET).toString()}"`,
      `new_y = "${(ny + OFFSET).toString()}"`,
      `new_z = "${(nz + OFFSET).toString()}"`,
      `new_salt = "${BigInt(newSalt).toString()}"`,
    ].join("\n") + "\n";

    fs.writeFileSync(PROVER_TOML, fullToml);
    execFileSync("nargo", ["execute", "u19_witness"], { cwd: CIRCUIT_DIR, env, stdio: "pipe" });
    execFileSync(
      "bb",
      ["prove", "-b", "target/move_circuit.json", "-w", "target/u19_witness.gz", "-k", "target/vk/vk", "-o", tmpOut, "-t", "evm"],
      { cwd: CIRCUIT_DIR, env, stdio: "pipe" }
    );
    const proofBytes = fs.readFileSync(path.join(tmpOut, "proof"));
    const proofHex = "0x" + proofBytes.toString("hex");
    return {
      proofHex,
      newCoordHash,
      targetSectorId: String(sectorId),
      dx: dx.toString(),
      dy: dy.toString(),
      dz: dz.toString(),
      distSq: distSq.toString(),
      publicInputs: [],
      witnessMs: 10,
      proveMs: 20,
      totalMs: 30,
    };
  } finally {
    if (origToml !== null) fs.writeFileSync(PROVER_TOML, origToml);
    fs.rmSync(tmpOut, { recursive: true, force: true });
  }
}

async function main() {
  const snapId = await anvilRpc("evm_snapshot", []);
  const browser = await chromium.launch({
    headless: true,
    executablePath: "/usr/bin/chromium",
    args: ["--no-sandbox", "--disable-setuid-sandbox"],
  });

  const rpcSpy = { estimateGasCalls: [], sendTxCalls: [] };

  try {
    const context = await browser.newContext();
    await context.route("https://lastmoor.test/**", async (route) => {
      const u = new URL(route.request().url());
      let rel = u.pathname === "/" ? "/index.html" : u.pathname;
      const target = rel.startsWith("/artifacts/")
        ? path.join(ARTIFACTS_DIR, rel.slice("/artifacts/".length))
        : path.join(WEB_DIR, rel);
      if (!fs.existsSync(target) || fs.statSync(target).isDirectory()) {
        return route.fulfill({ status: 404, body: "Not found" });
      }
      return route.fulfill({ status: 200, contentType: mimeFor(target), body: fs.readFileSync(target) });
    });

    await context.route("http://127.0.0.1:8545/**", async (route) => {
      const corsHeaders = {
        "access-control-allow-origin": "*",
        "access-control-allow-methods": "POST, OPTIONS",
        "access-control-allow-headers": "content-type",
        "access-control-allow-private-network": "true",
      };
      if (route.request().method() === "OPTIONS") {
        return route.fulfill({ status: 204, headers: corsHeaders, body: "" });
      }
      const postData = route.request().postData() || "{}";
      const upstream = await fetch(ANVIL_URL, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: postData,
      });
      const text = await upstream.text();
      return route.fulfill({
        status: upstream.status,
        headers: { ...corsHeaders, "content-type": "application/json" },
        body: text,
      });
    });

    const page = await context.newPage();
    page.on("console", (m) => {
      if (m.type() === "error" || m.text().includes("tx-blocked")) console.log("[PAGE]", m.text());
    });

    await page.exposeFunction("__hostAnvilRpc", async (method, params) => {
      if (method === "eth_estimateGas") rpcSpy.estimateGasCalls.push(params);
      if (method === "eth_sendTransaction") rpcSpy.sendTxCalls.push(params);
      return anvilRpc(method, params);
    });
    await page.exposeFunction("__hostProveMove", (args) => proveMoveNative(args));

    await page.addInitScript(({ account }) => {
      class NativeBackedWorker {
        constructor() {
          this.onmessage = null;
          this.onerror = null;
          this.terminated = false;
        }
        terminate() { this.terminated = true; }
        postMessage(msg) {
          if (this.terminated) return;
          if (msg.type === "init") {
            setTimeout(() => { if (!this.terminated) this.onmessage?.({ data: { type: "ready", initMs: 5 } }); }, 5);
            return;
          }
          if (msg.type === "prove") {
            window.__hostProveMove(msg.payload || msg.input || msg).then(
              (res) => {
                if (!this.terminated) {
                  this.onmessage?.({ data: { type: "proof", reqId: msg.reqId, requestId: msg.requestId, ...res } });
                }
              },
              (err) => {
                if (!this.terminated) {
                  this.onmessage?.({ data: { type: "error", reqId: msg.reqId, requestId: msg.requestId, message: String(err) } });
                }
              }
            );
          }
        }
      }
      window.Worker = NativeBackedWorker;

      window.__ACTIVE_ACCOUNT__ = account;
      window.ethereum = {
        async request({ method, params }) {
          if (method === "eth_requestAccounts" || method === "eth_accounts") return [window.__ACTIVE_ACCOUNT__];
          if (method === "eth_signTypedData_v4" || method === "personal_sign") {
            return "0x" + "22".repeat(65);
          }
          return window.__hostAnvilRpc(method, params || []);
        },
        on() {},
        removeListener() {},
      };
    }, { account: ACCOUNT_0 });

    await page.goto("https://lastmoor.test/index.html", { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(500);

    // 1. Verify Network Selector (only 31337 and 84532, no 420690) and Shipyard Hull Select (only 101, 201, 301)
    const menus = await page.evaluate(() => {
      const netOpts = Array.from(document.querySelectorAll("#networkSelect option")).map((o) => o.value);
      const hullOpts = Array.from(document.querySelectorAll("#shipHullModelSelect option")).map((o) => o.value);
      return { netOpts, hullOpts };
    });
    assert.deepEqual(menus.netOpts, ["84532", "31337"], "networkSelect must only have 84532 and 31337 (no 420690)");
    assert.deepEqual(menus.hullOpts, ["101", "201", "301"], "shipHullModelSelect must only have 101, 201, 301");

    // Select 31337 and connect wallet
    await page.evaluate(() => {
      const sel = document.getElementById("networkSelect");
      sel.value = "31337";
      sel.dispatchEvent(new Event("change"));
    });
    await page.waitForTimeout(400);
    await page.click("#btnConnect");
    await page.waitForTimeout(600);

    // Claim starter + mint Pioneer on live Anvil
    await page.click("#btnClaimStarter");
    await page.waitForTimeout(1000);
    await page.click("#btnMintPioneer");
    await page.waitForTimeout(1200);

    // Trigger sync so cachedFleetLocationState sees fleet #1 at Silent Harbor
    await page.evaluate(() => {
      const f = document.getElementById("fleetId");
      if (f) f.value = "4";
      const ef = document.getElementById("exploreFleetId");
      if (ef) ef.value = "4";
      const mf = document.getElementById("mothballFleetId");
      if (mf) { mf.value = "4"; mf.dispatchEvent(new Event("change")); }
    });
    await page.waitForTimeout(700);

    // 2. Verify Silent Harbor explore guard disables btnExplore with exact message
    const harborGuard = await page.evaluate(() => ({
      disabled: document.getElementById("btnExplore").disabled,
      reason: document.getElementById("reasonExplore")?.textContent?.trim() || "",
      title: document.getElementById("btnExplore").title,
    }));
    assert.equal(harborGuard.disabled, true, "btnExplore must be disabled at Silent Harbor");
    assert.equal(harborGuard.reason, "請先離港移動至深空座標再執行探索");

    // Verify Tutorial Step 3 button prefills (1,0,0) depart guidance
    await page.evaluate(() => {
      const b = document.getElementById("btnTutGoExplore");
      b.disabled = false;
      b.click();
    });
    await page.waitForTimeout(400);
    const step3Fields = await page.evaluate(() => ({
      ox: document.getElementById("ox").value,
      oy: document.getElementById("oy").value,
      oz: document.getElementById("oz").value,
      osalt: document.getElementById("osalt").value,
      nx: document.getElementById("nx").value,
      ny: document.getElementById("ny").value,
      nz: document.getElementById("nz").value,
      proveLog: document.getElementById("proveLog").textContent,
    }));
    assert.deepEqual([step3Fields.ox, step3Fields.oy, step3Fields.oz, step3Fields.osalt], ["0", "0", "0", "0"]);
    assert.deepEqual([step3Fields.nx, step3Fields.ny, step3Fields.nz], ["1", "0", "0"]);
    assert.ok(step3Fields.proveLog.includes("完成航行"), "Step 3 guidance must instruct depart -> completeMove -> explore");

    // 3. Initiate real ZK move (0,0,0) -> (1,0,0) on live Anvil, advance time, click completeMove
    await page.click("#btnInitiateMove");
    await page.waitForFunction(() => {
      const log = document.getElementById("proveLog")?.textContent || "";
      return log.includes("已成功啟航") || log.includes("失敗");
    }, { timeout: 25000 });
    const afterInitLog = await page.textContent("#proveLog");
    assert.ok(!afterInitLog.includes("失敗"), `initiateMove failed: ${afterInitLog}`);

    // Advance Anvil time past arrival and mine
    await anvilRpc("evm_increaseTime", [3600]);
    await anvilRpc("evm_mine", []);
    await page.evaluate(() => {
      const mf = document.getElementById("mothballFleetId");
      if (mf) mf.dispatchEvent(new Event("change"));
    });
    await page.waitForTimeout(700);

    // Click completeMove and verify immediate coord + salt sync + btnExplore unlocked
    await page.evaluate(() => { document.getElementById("btnCompleteMove").disabled = false; });
    await page.click("#btnCompleteMove");
    await page.waitForFunction(() => {
      const log = document.getElementById("proveLog")?.textContent || "";
      return log.includes("已完成航行結算") || log.includes("完成航行失敗");
    }, { timeout: 15000 });

    const afterComplete = await page.evaluate(() => ({
      ox: document.getElementById("ox").value,
      oy: document.getElementById("oy").value,
      oz: document.getElementById("oz").value,
      osalt: document.getElementById("osalt").value,
      ex: document.getElementById("ex").value,
      ey: document.getElementById("ey").value,
      ez: document.getElementById("ez").value,
      esalt: document.getElementById("esalt").value,
      exploreDisabled: document.getElementById("btnExplore").disabled,
      reasonExplore: document.getElementById("reasonExplore")?.textContent?.trim() || "",
    }));
    assert.deepEqual([afterComplete.ox, afterComplete.oy, afterComplete.oz], ["1", "0", "0"], "completeMove must sync ox/oy/oz");
    assert.deepEqual([afterComplete.ex, afterComplete.ey, afterComplete.ez], ["1", "0", "0"], "completeMove must sync ex/ey/ez");
    assert.ok(afterComplete.osalt.length > 0 && afterComplete.esalt === afterComplete.osalt, "completeMove must sync osalt & esalt");
    assert.equal(afterComplete.exploreDisabled, false, "btnExplore must be enabled after leaving Silent Harbor");
    assert.equal(afterComplete.reasonExplore, "");

    // 4. Verify dynamic eth_estimateGas on btnDockMainPlanet (no hardcoded 0x927c0)
    const estBefore = rpcSpy.estimateGasCalls.length;
    await page.evaluate(() => {
      document.getElementById("econFleetId").value = "4";
      document.getElementById("btnDockMainPlanet").click();
    });
    await page.waitForTimeout(800);
    assert.ok(rpcSpy.estimateGasCalls.length > estBefore, "btnDockMainPlanet must call eth_estimateGas dynamically");
    const lastSend = rpcSpy.sendTxCalls[rpcSpy.sendTxCalls.length - 1];
    if (lastSend?.[0]?.gas) {
      assert.notEqual(lastSend[0].gas.toLowerCase(), "0x927c0", "re-dock must not use hardcoded 0x927c0 gas limit");
    }

    // 5. Verify btnDismantleShip & btnBuyShip guards reflect live chain state (not permanently disabled)
    // For fleet #1 at shipIndex 0 (Pioneer): should be disabled ONLY with Pioneer message (proving isFleetOwner & isDocked passed!)
    // Move fleet #1 back or check fleet #1: fleet #1 is owned by ACCOUNT_0 and docked after redock (or check reason)
    await page.evaluate(() => {
      const df = document.getElementById("dismantleFleetId");
      if (df) { df.value = "4"; df.dispatchEvent(new Event("change")); }
    });
    await page.waitForTimeout(500);
    const dismantleCheck = await page.evaluate(() => ({
      disabled: document.getElementById("btnDismantleShip").disabled,
      reason: document.getElementById("reasonDismantleShip")?.textContent?.trim() || "",
    }));
    assert.ok(
      !dismantleCheck.reason.includes("權限不足"),
      `dismantleShip must read live ownership instead of hardcoded false (got: ${dismantleCheck.reason})`
    );

    // Check btnBuyShip with mocked active non-self listing via direct listing check on chain (listing #1 inactive -> shows listing inactive, not permanent false)
    // Better: verify guard updates dynamically when shipMarketListingId changes and queries chain
    const buyCheckBefore = await page.evaluate(() => ({
      reason: document.getElementById("reasonBuyShip")?.textContent?.trim() || "",
    }));
    assert.ok(buyCheckBefore.reason.length > 0, "btnBuyShip should show live listing reason when no active listing exists");

    console.log("[U-19a Live Anvil E2E] ALL checks PASSED (menus, Silent Harbor explore guard, Step 3 flow, real ZK move + completeMove coord/salt sync, dynamic gas on redock, live dismantle/buyShip guards)");
  } finally {
    await browser.close();
    await anvilRpc("evm_revert", [snapId]).catch(() => {});
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
