import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { privateKeyToAccount } from "viem/accounts";
import { keccak256, encodePacked, type Hex } from "viem";
import { formatFuel, parseFuel } from "../src/u08/fuel-units.ts";
import {
  estimateQuickFlight,
  runFullNewAccountEconomyAndRadarJourney,
} from "../src/u08/economy-radar-controller.ts";
import { UnifiedEip712SaltSession, DEFAULT_TUTORIAL_COORDS } from "../src/u08/deployments-config.ts";
import { PendingCoordWal } from "../src/u01/pending-wal.ts";

class MemoryStorage {
  private map = new Map<string, string>();
  get length() { return this.map.size; }
  key(i: number) { return Array.from(this.map.keys())[i] ?? null; }
  getItem(k: string) { return this.map.get(k) ?? null; }
  setItem(k: string, v: string) { this.map.set(k, v); }
  removeItem(k: string) { this.map.delete(k); }
}

async function main() {
  // 1. $FUEL formatUnits / parseUnits strict round-trip & raw wei rejection
  assert.equal(formatFuel(100n * 10n ** 18n), "100 $FUEL");
  assert.equal(formatFuel(12_500_000_000_000_000_000n), "12.5 $FUEL");
  assert.equal(parseFuel("100"), 100n * 10n ** 18n);
  assert.equal(parseFuel("12.5 $FUEL"), 12_500_000_000_000_000_000n);
  assert.throws(() => parseFuel("100000000000000000000"), /禁止輸入原始最小單位數值/);

  // 2. HTML audit: zero raw wei labels/inputs, real DOM buttons for Economy + Radar Quick-Flight
  const html = fs.readFileSync(path.resolve("web/index.html"), "utf8");
  assert.equal(/\bwei\b/i.test(html), false, "index.html must not contain raw wei labels or inputs");
  for (const id of [
    "btnDockMainPlanet",
    "btnStartMainPool",
    "btnClaimMainPool",
    "newbieOrbitBar",
    "btnOneClickUnload",
    "recRecipeSelect",
    "btnExecuteRefine",
    "btnStartOuterHarvest",
    "btnClaimOuterHarvest",
    "radarCanvas",
    "radarZSlider",
    "quickFlightBar",
    "btnQuickZkLaunch",
  ]) {
    assert.ok(html.includes(`id="${id}"`), `Missing U-08b DOM element: #${id}`);
  }

  // 3. Quick-flight disabled guards (SRS not ready / insufficient fuel)
  const noSrs = estimateQuickFlight({
    from: { x: 0, y: 0, z: 0 },
    to: { x: 100, y: 0, z: 0 },
    availableFuelWei: 100n * 10n ** 18n,
    isSrsReady: false,
  });
  assert.ok(noSrs.disabledReasonZh.includes("SRS"));

  const lowFuel = estimateQuickFlight({
    from: { x: 0, y: 0, z: 0 },
    to: { x: 100, y: 0, z: 0 },
    availableFuelWei: 1n * 10n ** 18n,
    isSrsReady: true,
  });
  assert.equal(lowFuel.canAffordFuel, false);
  assert.ok(lowFuel.disabledReasonZh.includes("燃料不足"));

  // 4. Full New-Account Unbroken Journey:
  //    Claim Starter -> Mint Pioneer -> Dock Main -> Main Pool -> Unload -> REC Refine -> Radar Launch -> Explore
  const acct = privateKeyToAccount(
    "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
  );
  const signer = { signTypedData: (td: any) => acct.signTypedData(td) };
  const wal = new PendingCoordWal(new MemoryStorage());
  const saltSession = new UnifiedEip712SaltSession();
  const trace: string[] = [];

  const result = await runFullNewAccountEconomyAndRadarJourney({
    signer,
    chainId: 84532,
    wal,
    saltSession,
    startCoord: DEFAULT_TUTORIAL_COORDS,
    radarTarget: { x: 116, y: 32, z: 48 },
    adapters: {
      claimStarterPack: async () => { trace.push("claimStarter"); return "0x1111" as Hex; },
      mintPioneerShip: async () => { trace.push("mintPioneer"); return { txHash: "0x2222" as Hex, fleetId: 1n }; },
      dockAtMainPlanet: async () => { trace.push("dockMain"); return "0x3333" as Hex; },
      startMainPool: async () => { trace.push("startMainPool"); return "0x4444" as Hex; },
      claimMainPool: async () => {
        trace.push("claimMainPool");
        return { txHash: "0x5555" as Hex, fuelWei: 25n * 10n ** 18n, silicon: 40n, carbon: 20n };
      },
      unloadCargo: async () => { trace.push("unloadCargo"); return "0x6666" as Hex; },
      executeRefine: async () => { trace.push("refine"); return "0x7777" as Hex; },
      proveAndLaunchMove: async () => { trace.push("zkLaunch"); return "0x8888" as Hex; },
      exploreChunk: async (_f, x, y, z, s) => {
        trace.push("explore");
        return {
          txHash: "0x9999" as Hex,
          chunkId: keccak256(encodePacked(["int32", "int32", "int32", "bytes32"], [x, y, z, s])),
        };
      },
      computeCoordHash: async (x, y, z, s) =>
        keccak256(encodePacked(["int32", "int32", "int32", "bytes32"], [x, y, z, s])),
    },
  });

  assert.deepEqual(trace, [
    "claimStarter",
    "mintPioneer",
    "dockMain",
    "startMainPool",
    "claimMainPool",
    "unloadCargo",
    "refine",
    "zkLaunch",
    "explore",
  ]);
  assert.equal(result.fleetId, 1n);
  assert.equal(result.walConfirmedCount, 2);
  assert.equal(result.flightEst.distance, 100);
  assert.equal(result.flightEst.fuelDisplay, "5 $FUEL");

  console.log("U-08b PASS: Economy Main Loop DOM, Radar Quick-Flight + ZK Launch, $FUEL formatUnits/parseUnits (zero wei), and unbroken new-account journey verified.");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
