import { webcrypto } from "node:crypto";
if (!globalThis.crypto) (globalThis as unknown as { crypto: Crypto }).crypto = webcrypto as unknown as Crypto;
import assert from "node:assert/strict";
import { keccak256, toHex, type Hex } from "viem";
import {
  deriveDeterministicSaltFromSignature,
  exportEncryptedCoordSnapshotB64,
  importEncryptedCoordSnapshotB64,
} from "../src/u01/eip712-vault.ts";
import { PendingCoordWal } from "../src/u01/pending-wal.ts";
import { translateContractError } from "../src/u01/error-translator.ts";
import { BridgeShellController } from "../src/u02/shell-controller.ts";
import {
  createDefaultRadarViewport,
  filterRadarPoints,
  RadarZkFlightLoop,
  computeLocalCoordCommitment,
} from "../src/u03/radar-zk-loop.ts";
import {
  buildNewbieOrbitView,
  buildRollingDockingView,
  evaluateSplitBalanceSpend,
  quoteRec04Refining,
  buildDualLayerDurabilityView,
} from "../src/u04/economy-durability.ts";
import {
  buildCoordVisibilityModal,
  IndustrialFacilitiesController,
} from "../src/u05/industrial-facilities.ts";
import {
  buildOrderbookTaxWarning,
  evaluateShipMarketListing,
  partitionPlanetListings,
  PlanetMarketFlow,
  buildPaymentEscrowView,
  previewCombatLoot,
  buildTowModalView,
} from "../src/u06/markets-combat.ts";
import {
  VisualAssetRegistry,
  LowAngleSpriteStackRenderer,
  runTPingBenchmark,
  buildCliDaemonExport,
} from "../src/u07/sprite-stacking.ts";

const WAD = 10n ** 18n;

// 1. Sprite Stacking rAF pause test (Tactical -> Terminal -> Hidden -> Tactical)
const registry = new VisualAssetRegistry();
assert.ok(registry.get("ship:pioneer"));
assert.ok(registry.get("planet:public_port"));

let nextHandle = 1;
let scheduledCb: ((ts: number) => void) | null = null;
let docHidden = false;
let cancelledCount = 0;

const renderer = new LowAngleSpriteStackRenderer({
  registry,
  ctx: null,
  rafHost: {
    requestAnimationFrame(cb) {
      scheduledCb = cb;
      return nextHandle++;
    },
    cancelAnimationFrame() {
      cancelledCount += 1;
      scheduledCb = null;
    },
    isDocumentHidden: () => docHidden,
  },
});

renderer.setEntities([
  { id: "f1", assetId: "ship:pioneer", x: 100, y: 100, angleRad: 0.4 },
  { id: "p1", assetId: "planet:main", x: 320, y: 180, angleRad: 0 },
]);
renderer.start();
assert.equal(renderer.isRunning(), true);
scheduledCb?.(16);
scheduledCb?.(32);
assert.equal(renderer.getRafTicks(), 2);

// Switch to Terminal mode -> MUST pause rAF immediately
renderer.setBridgeMode("terminal");
assert.equal(renderer.isRunning(), false);
assert.equal(renderer.getPauseReason(), "terminal_mode");
assert.equal(scheduledCb, null);
assert.ok(cancelledCount >= 1);

// Switch back to Tactical, then hide document -> MUST pause rAF
renderer.setBridgeMode("tactical");
assert.equal(renderer.isRunning(), true);
docHidden = true;
renderer.onVisibilityChange();
assert.equal(renderer.isRunning(), false);
assert.equal(renderer.getPauseReason(), "document_hidden");

// Restore visibility -> resumes
docHidden = false;
renderer.onVisibilityChange();
assert.equal(renderer.isRunning(), true);
scheduledCb?.(48);
assert.equal(renderer.getRafTicks(), 3);

// 2. T_ping benchmark + CLI daemon export
const tping = await runTPingBenchmark(async () => {
  await Promise.resolve();
}, 10, 500);
assert.equal(tping.samplesMs.length, 10);
assert.equal(tping.withinSla, true);

// 3. 10-Player Full-Chain Regression Stress Test (U-01 -> U-07)
const PLAYER_COUNT = 10;
const results = await Promise.all(
  Array.from({ length: PLAYER_COUNT }, async (_, idx) => {
    const pNum = idx + 1;
    const addr = `0x${pNum.toString(16).padStart(40, "0")}` as Hex;
    const store = new Map<string, string>();
    const storageLike = {
      getItem: (k: string) => store.get(k) ?? null,
      setItem: (k: string, v: string) => {
        store.set(k, v);
      },
      removeItem: (k: string) => {
        store.delete(k);
      },
    };

    // U-01: EIP-712 salt + Base64 snapshot + WAL + error translation
    const fakeSig = keccak256(toHex(`player-${pNum}-eip712-sig`));
    const saltA = deriveDeterministicSaltFromSignature(fakeSig, pNum, 0);
    const saltB = deriveDeterministicSaltFromSignature(fakeSig, pNum, 0);
    assert.equal(saltA, saltB, "cross-browser salt must match");

    const snapB64 = await exportEncryptedCoordSnapshotB64(
      { [`fleet:${pNum}`]: { x: pNum * 10, y: pNum * 5, z: 0, salt: saltA } },
      `pass-${pNum}`
    );
    const restored = await importEncryptedCoordSnapshotB64(snapB64, `pass-${pNum}`);
    assert.ok(restored[`fleet:${pNum}`]);

    const wal = new PendingCoordWal(storageLike);
    const translated = translateContractError({ message: "PlanetNotPublic(1)" });
    assert.ok(translated.reasonZh.includes("公開"));

    // U-02: Bridge shell + keep-alive tabs
    const shell = new BridgeShellController();
    shell.setCenterMode("terminal");
    shell.selectTab("industry");
    shell.selectTab("market");
    assert.equal(shell.isTabMounted("industry"), true);

    // U-03: Radar + ZK Flight + coordHash-locked explore
    const vp = createDefaultRadarViewport();
    const visible = filterRadarPoints(
      [{ id: `f-${pNum}`, label: `艦隊 ${pNum}`, x: pNum * 10, y: 0, z: 0, layer: "own_fleets" }],
      vp
    );
    assert.equal(visible.length, 1);

    const loop = new RadarZkFlightLoop(
      wal,
      {
        async proveMove(inp) {
          return {
            proof: "0x1234",
            publicInputs: [],
            targetCoordHash: computeLocalCoordCommitment(inp.newX, inp.newY, inp.newZ, inp.newSalt),
          };
        },
      },
      {
        async submitMoveProof() {
          return {
            txHash: keccak256(toHex(`tx-${pNum}`)),
            waitReceipt: async () => ({ status: "success" as const }),
          };
        },
      }
    );
    const flight = await loop.executeQuickFlight({
      fleetId: BigInt(pNum),
      from: { x: 0n, y: 0n, z: 0n, salt: saltA },
      to: { x: BigInt(pNum * 10), y: 20n, z: 5n, salt: saltA },
    });
    assert.equal(flight.stages[flight.stages.length - 1], "confirmed");

    // U-04: Newbie / Rolling docking / Bound-vs-Tradable / REC-04 / Durability
    const newbie = buildNewbieOrbitView({
      accountAgeSeconds: pNum * 5 * 86400,
      cumulativeClaimedFuelWei: BigInt(pNum * 100) * WAD,
      yieldRateBps: pNum >= 9 ? 800 : 5000,
    });
    const dock = buildRollingDockingView({
      dockedHoursLast14d: pNum * 20,
      continuousAwayHours: 0,
      isCurrentlyDockedOnMain: true,
      inNewbieOrbit: newbie.inNewbieOrbit,
    });
    assert.ok(dock.statusLabel.length > 0);
    const split = evaluateSplitBalanceSpend(
      "FUEL",
      { tradableWei: 10n * WAD, boundWei: 100n * WAD },
      50n * WAD,
      "tradable_only"
    );
    assert.equal(split.sufficient, false);
    const rec04 = quoteRec04Refining({
      amountWei: 200n,
      hasNeutronCentrifuge: true,
      siliconBalance: { tradableWei: 50n, boundWei: 0n },
    });
    assert.equal(rec04.siliconTaxWei, 30n);
    const dur = buildDualLayerDurabilityView({
      currentDurability: 50,
      currentMaxDurability: 80,
      initialMaxDurability: 100,
      repairCount: 1,
      maxRepairCount: 5,
      isPioneer: false,
    });
    assert.ok(!dur.summaryText.includes("HP"));

    // U-05: Industrial facilities
    const visModal = buildCoordVisibilityModal({
      planetId: BigInt(100 + pNum),
      isOwner: true,
      currentlyPublic: false,
      isListedOnPlanetMarket: false,
    });
    assert.equal(visModal.canToggle, true);
    const indCtrl = new IndustrialFacilitiesController({
      async readShipyardTierQuote(planetId, targetLevel) {
        return {
          planetId,
          currentLevel: 0,
          targetLevel,
          discountBps: 800,
          upgradeSiliconCostWei: 100n * WAD,
          upgradeFuelCostWei: 50n * WAD,
          maintenanceSiliconPer24hWei: 5n * WAD,
          maintenanceFuelPer24hWei: 10n * WAD,
        };
      },
      async readShipBuildQuote(planetId, shipClass) {
        return {
          planetId,
          shipClass,
          shipyardLevel: 1,
          appliedDiscountBps: 800,
          siliconCostWei: 80n * WAD,
          fuelCostWei: 40n * WAD,
          crystalCostWei: 10n * WAD,
        };
      },
      async readDismantleQuote(fleetId, planetId) {
        return {
          fleetId,
          planetId,
          atProShipyard: true,
          siliconNetRecoveryWei: 40n * WAD,
          fuelNetRecoveryWei: 15n * WAD,
          mineralBurnTaxWei: 4n * WAD,
          ownerFuelTaxWei: 2n * WAD,
          totalRecoveryRatioBps: 6000,
        };
      },
      async readMaintenanceAndMothball() {
        return {
          activeFleetCount: 2,
          mothballedFleetCount: 1,
          progressiveMultiplierBps: 10000,
          totalMaintenanceFuelPer24hWei: 20n * WAD,
          totalMaintenanceSiliconPer24hWei: 10n * WAD,
          mothballUnlockAtSec: 0,
        };
      },
      async buildOrUpgradeShipyard() {
        return { txHash: "0x01" };
      },
      async buildShipAtShipyard() {
        return { txHash: "0x02", fleetId: BigInt(1000 + pNum) };
      },
      async dismantleShip() {
        return { txHash: "0x03" };
      },
      async mothballFleet() {
        return { txHash: "0x04", unlockAtSec: 86400 };
      },
      async unmothballFleet() {
        return { txHash: "0x05" };
      },
    });
    const dis = await indCtrl.getDismantlePanel(BigInt(pNum), BigInt(100 + pNum));
    assert.equal(dis.withinAntiArbitrageCap, true);

    // U-06: 4 Markets + Combat/Tow
    assert.equal(
      buildOrderbookTaxWarning({ isMainPlanet: true, mainPlanetHighTaxEnabled: true, inMainPlanetSector: true })
        .burnTaxBps,
      7000
    );
    assert.equal(
      evaluateShipMarketListing({ isFirstPurchaseShip: true, shipMarketTaxBps: 300, isMothballed: false })
        .canListOrTransfer,
      false
    );
    const { active } = partitionPlanetListings([
      {
        listingId: BigInt(pNum),
        planetId: BigInt(100 + pNum),
        seller: addr,
        currentOwner: addr,
        isApprovedForMarket: true,
        isPlanetCoordsPublic: true,
        isMainPlanet: false,
        priceFuelWei: 250n * WAD,
        shipyardLevel: 1,
        activeFacilitiesCount: 2,
      },
    ]);
    assert.equal(active.length, 1);
    const pm = new PlanetMarketFlow({
      async approvePlanet() {
        return { txHash: "0x11" };
      },
      async listPlanet() {
        return { txHash: "0x12", listingId: BigInt(pNum) };
      },
      async buyPlanet() {
        return { txHash: "0x13" };
      },
      async cancelPlanetListing() {
        return { txHash: "0x14" };
      },
      async pruneListing() {
        return { txHash: "0x15" };
      },
    });
    await pm.buyWithGuards(active[0]);
    assert.equal(
      buildPaymentEscrowView({
        escrowId: BigInt(pNum),
        payer: addr,
        payee: addr,
        targetPlanetId: BigInt(100 + pNum),
        amountFuelWei: 10n * WAD,
        deadlineSec: 1000,
        nowSec: 500,
        isPayeeDockedAtTarget: true,
        settled: false,
      }).canRelease,
      true
    );
    assert.ok(previewCombatLoot({ winnerRemaining: 5, winnerSent: 10, loserRemaining: 2, loserSent: 10, minOneTruncationEnabled: true }).lootRatioBps >= 1000);
    assert.equal(
      buildTowModalView({ fleetId: BigInt(pNum), durabilityPct: 15, fuelWei: 1n, isDocked: false, nearestPortLabel: "主星港" }).needsTow,
      true
    );

    // U-07: CLI daemon export
    const cli = buildCliDaemonExport({
      chainId: 84532,
      rpcUrls: ["https://sepolia.base.org"],
      playerAddress: addr,
      watchedFleetIds: [BigInt(pNum)],
      encryptedCoordSnapshotB64: snapB64,
    });
    assert.equal(cli.schema, "aether-cli-daemon-v1");
    return pNum;
  })
);

assert.equal(results.length, PLAYER_COUNT);
console.log(
  `U-07 PASS: VisualAssetRegistry, LowAngleSpriteStackRenderer (rAF pauses in terminal/hidden), T_ping (median=${tping.medianMs}ms, p95=${tping.p95Ms}ms), CLI export, and ${PLAYER_COUNT}-player full-chain U-01..U-07 regression verified.`
);
