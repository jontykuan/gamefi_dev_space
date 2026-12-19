import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { privateKeyToAccount } from "viem/accounts";
import {
  loadDeploymentsManifest,
  selectNetworkDeployment,
  UnifiedEip712SaltSession,
  DEFAULT_TUTORIAL_COORDS,
  TACTICAL_HINTS_ZH,
} from "../src/u08/deployments-config.ts";
import { PendingCoordWal } from "../src/u01/pending-wal.ts";

class MemoryStorage {
  private map = new Map<string, string>();
  get length() { return this.map.size; }
  key(i: number) { return Array.from(this.map.keys())[i] ?? null; }
  getItem(k: string) { return this.map.get(k) ?? null; }
  setItem(k: string, v: string) { this.map.set(k, v); }
  removeItem(k: string) { this.map.delete(k); }
  clear() { this.map.clear(); }
}

async function main() {
  // 1. deployments.json auto-loading & zero manual contract address inputs
  const manifest = await loadDeploymentsManifest();
  const baseNet = selectNetworkDeployment(manifest, 84532);
  const anvilNet = selectNetworkDeployment(manifest, 31337);
  assert.equal(baseNet.chainId, 84532);
  assert.ok(baseNet.contracts.pioneer.startsWith("0x"));
  assert.ok(baseNet.contracts.fsm.startsWith("0x"));
  assert.ok(baseNet.contracts.exploration.startsWith("0x"));
  // T2: ensure no fake sequential placeholder addresses remain in deployments.json
  const rawDeployments = fs.readFileSync(path.resolve("web/deployments.json"), "utf8");
  for (const fake of ["12345678", "23456789", "34567890", "0x527D", "0x638E", "0x749F", "0x85A0", "0x96B1", "0xA7C2"]) {
    assert.equal(rawDeployments.includes(fake), false, `Placeholder address leaked: ${fake}`);
  }
  assert.equal(anvilNet.chainId, 31337);
  assert.notEqual(anvilNet.contracts.fsm, baseNet.contracts.fsm);

  // 2. First screen audit: zero manual contract inputs, only wallet connect + 4-step tutorial,
  //    mode/T_ping/CLI/deployments inside #tab-system, collapsed default coords, zero STORY_PLACEHOLDER
  const html = fs.readFileSync(path.resolve("web/index.html"), "utf8");
  const bridgeStart = html.indexOf('id="tab-bridge"');
  const economyStart = html.indexOf('id="tab-economy"');
  const systemStart = html.indexOf('id="tab-system"');
  assert.ok(bridgeStart > 0 && economyStart > bridgeStart && systemStart > economyStart);

  const firstScreenHtml = html.slice(bridgeStart, economyStart);
  const systemTabHtml = html.slice(systemStart);

  // First screen MUST have wallet connect CTA + 4 tutorial steps + collapsed default coords
  assert.ok(firstScreenHtml.includes('id="btnConnect"'));
  assert.ok(firstScreenHtml.includes('id="btnClaimStarter"'));
  assert.ok(firstScreenHtml.includes('id="btnMintPioneer"'));
  assert.ok(firstScreenHtml.includes('id="btnTutGoExplore"'));
  assert.ok(firstScreenHtml.includes('id="btnEnterStealth"'));
  assert.ok(firstScreenHtml.includes('<details id="pioneerAdvancedCoords"'));
  assert.ok(!firstScreenHtml.includes('<details id="pioneerAdvancedCoords" open'));
  assert.ok(firstScreenHtml.includes(`value="${DEFAULT_TUTORIAL_COORDS.x}"`));
  assert.ok(firstScreenHtml.includes(`value="${DEFAULT_TUTORIAL_COORDS.y}"`));
  assert.ok(firstScreenHtml.includes(`value="${DEFAULT_TUTORIAL_COORDS.z}"`));

  // First screen MUST NOT have manual contract inputs, mode/T_ping/CLI, or STORY_PLACEHOLDER
  assert.equal(/id="[a-z]+Contract"/i.test(html), false, "Manual *Contract inputs must be removed");
  assert.equal(firstScreenHtml.includes("btnRunTPing"), false);
  assert.equal(firstScreenHtml.includes("btnExportCliDaemon"), false);
  assert.equal(firstScreenHtml.includes("btnModeTerminal"), false);
  assert.equal(html.includes("STORY_PLACEHOLDER"), false, "STORY_PLACEHOLDER must be replaced with tactical hints");
  assert.ok(firstScreenHtml.includes("data-i18n=\"tutorial.step1.system\""));

  // System tab MUST house mode/T_ping/CLI/deployments
  assert.ok(systemTabHtml.includes("btnModeTactical"));
  assert.ok(systemTabHtml.includes("btnModeTerminal"));
  assert.ok(systemTabHtml.includes("btnRunTPing"));
  assert.ok(systemTabHtml.includes("btnExportCliDaemon"));
  assert.ok(systemTabHtml.includes("deploymentsAddressTable"));

  // 3. generateRandomSalt completely removed from web/app.js
  const appJs = fs.readFileSync(path.resolve("web/app.js"), "utf8");
  assert.equal(appJs.includes("generateRandomSalt"), false, "generateRandomSalt must be removed");

  // 4. Incognito re-sign deterministically restores identical salt + WAL persists before broadcast
  const acct = privateKeyToAccount(
    "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
  );
  const signer = {
    signTypedData: (td: any) => acct.signTypedData(td),
  };

  const storage1 = new MemoryStorage();
  const wal1 = new PendingCoordWal(storage1);
  const session1 = new UnifiedEip712SaltSession();

  const mintRes = await session1.deriveAndRecordWal({
    signer,
    chainId: 84532,
    wal: wal1,
    fleetId: 1n,
    nonce: 0n,
    action: "stealth_register",
    from: { x: 0, y: 0, z: 0 },
    to: DEFAULT_TUTORIAL_COORDS,
    computeCoordHash: async (_x, _y, _z, sh) => `0x${sh.slice(2).padStart(64, "0")}`,
  });
  assert.equal(wal1.getUnresolved().length, 1, "WAL must record pending entry before tx broadcast");

  // Simulate incognito / fresh browser (empty storage + fresh session)
  const storage2 = new MemoryStorage();
  const wal2 = new PendingCoordWal(storage2);
  const session2 = new UnifiedEip712SaltSession();
  const recovered = await session2.deriveAndRecordWal({
    signer,
    chainId: 84532,
    wal: wal2,
    fleetId: 1n,
    nonce: 0n,
    action: "stealth_register",
    from: { x: 0, y: 0, z: 0 },
    to: DEFAULT_TUTORIAL_COORDS,
    computeCoordHash: async (_x, _y, _z, sh) => `0x${sh.slice(2).padStart(64, "0")}`,
  });

  assert.equal(recovered.saltHex, mintRes.saltHex, "Incognito EIP-712 re-sign must restore identical saltHex");
  assert.equal(recovered.saltDecimal, mintRes.saltDecimal);
  console.log("U-08a PASS: deployments.json auto-load, clean first screen, zero generateRandomSalt, incognito EIP-712 salt recovery + WAL verified.");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
