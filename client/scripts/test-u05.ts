import assert from "node:assert/strict";
import {
  buildCoordVisibilityModal,
  IndustrialFacilitiesController,
  type IndustrialChainAdapter,
} from "../src/u05/industrial-facilities.ts";

const WAD = 10n ** 18n;

// 1. Public/Private visibility toggle modal (warns plaintext anchor + blocks hiding while listed)
const blockedHide = buildCoordVisibilityModal({
  planetId: 7n,
  isOwner: true,
  currentlyPublic: true,
  isListedOnPlanetMarket: true,
});
assert.equal(blockedHide.canToggle, false);
assert.ok(blockedHide.disabledReason?.includes("PlanetMarket"));
assert.ok(blockedHide.plaintextAnchorWarning.includes("無法隱藏鏈上已公開的明文錨點"));

const okPublic = buildCoordVisibilityModal({
  planetId: 7n,
  isOwner: true,
  currentlyPublic: false,
  isListedOnPlanetMarket: false,
});
assert.equal(okPublic.canToggle, true);
assert.equal(okPublic.targetPublic, true);

// 2. Full industrial lifecycle: Build Lv1 -> Upgrade Lv2 -> Build Ship -> Dismantle (<65%) -> Mothball (24h lock)
//    Verify strictly ZERO frontend self-calculation (values echoed verbatim from chain adapter)
let shipyardLevel: 0 | 1 | 2 | 3 = 0;
let activeFleets = 4; // 4-7 => 1.5x
let mothballedFleets = 0;
let unlockAtSec = 0;

const mockChain: IndustrialChainAdapter = {
  async readShipyardTierQuote(planetId, targetLevel) {
    // Contract-authoritative parameterized quotes (arbitrary non-formula numbers to prove zero local math)
    const table = {
      1: { discountBps: 800, sil: 123n * WAD, fuel: 456n * WAD, mSil: 5n * WAD, mFuel: 10n * WAD },
      2: { discountBps: 2000, sil: 377n * WAD, fuel: 844n * WAD, mSil: 10n * WAD, mFuel: 25n * WAD },
      3: { discountBps: 3500, sil: 999n * WAD, fuel: 1999n * WAD, mSil: 20n * WAD, mFuel: 60n * WAD },
    }[targetLevel];
    return {
      planetId,
      currentLevel: shipyardLevel,
      targetLevel,
      discountBps: table.discountBps,
      upgradeSiliconCostWei: table.sil,
      upgradeFuelCostWei: table.fuel,
      maintenanceSiliconPer24hWei: table.mSil,
      maintenanceFuelPer24hWei: table.mFuel,
    };
  },
  async readShipBuildQuote(planetId, shipClass) {
    const discountBps = shipyardLevel === 1 ? 800 : shipyardLevel === 2 ? 2000 : shipyardLevel === 3 ? 3500 : 0;
    return {
      planetId,
      shipClass,
      shipyardLevel,
      appliedDiscountBps: discountBps,
      siliconCostWei: 80n * WAD,
      fuelCostWei: 40n * WAD,
      crystalCostWei: 10n * WAD,
    };
  },
  async readDismantleQuote(fleetId, planetId) {
    return {
      fleetId,
      planetId,
      atProShipyard: shipyardLevel > 0,
      siliconNetRecoveryWei: 42n * WAD,
      fuelNetRecoveryWei: 18n * WAD,
      mineralBurnTaxWei: 5n * WAD,
      ownerFuelTaxWei: 2n * WAD,
      totalRecoveryRatioBps: 6150, // 61.50% < 65%
    };
  },
  async readMaintenanceAndMothball() {
    const mult = activeFleets <= 3 ? 10000 : activeFleets <= 7 ? 15000 : 25000;
    return {
      activeFleetCount: activeFleets,
      mothballedFleetCount: mothballedFleets,
      progressiveMultiplierBps: mult,
      totalMaintenanceFuelPer24hWei: 30n * WAD,
      totalMaintenanceSiliconPer24hWei: 15n * WAD,
      mothballUnlockAtSec: unlockAtSec,
    };
  },
  async buildOrUpgradeShipyard(_planetId, targetLevel) {
    shipyardLevel = targetLevel;
    return { txHash: "0x1111111111111111111111111111111111111111111111111111111111111111" };
  },
  async buildShipAtShipyard() {
    activeFleets += 1;
    return { txHash: "0x2222222222222222222222222222222222222222222222222222222222222222", fleetId: 99n };
  },
  async dismantleShip() {
    activeFleets -= 1;
    return { txHash: "0x3333333333333333333333333333333333333333333333333333333333333333" };
  },
  async mothballFleet() {
    activeFleets -= 1;
    mothballedFleets += 1;
    unlockAtSec = 1000 + 86400;
    return { txHash: "0x4444444444444444444444444444444444444444444444444444444444444444", unlockAtSec };
  },
  async unmothballFleet() {
    activeFleets += 1;
    mothballedFleets -= 1;
    unlockAtSec = 0;
    return { txHash: "0x5555555555555555555555555555555555555555555555555555555555555555" };
  },
};

const ctrl = new IndustrialFacilitiesController(mockChain);

// Build Lv.1
const q1 = await ctrl.getShipyardTierPanel(7n, 1);
assert.equal(q1.quote.upgradeSiliconCostWei, 123n * WAD);
assert.equal(q1.quote.discountBps, 800);
await ctrl.executeIndustrialAction(() => mockChain.buildOrUpgradeShipyard(7n, 1));

// Upgrade Lv.2
const q2 = await ctrl.getShipyardTierPanel(7n, 2);
assert.equal(q2.quote.upgradeSiliconCostWei, 377n * WAD);
assert.equal(q2.quote.discountBps, 2000);
await ctrl.executeIndustrialAction(() => mockChain.buildOrUpgradeShipyard(7n, 2));

// Build Ship
const shipQ = await ctrl.getShipBuildQuote(7n, 2);
assert.equal(shipQ.appliedDiscountBps, 2000);
const built = await ctrl.executeIndustrialAction(() => mockChain.buildShipAtShipyard(7n, 2));
assert.equal(built.fleetId, 99n);

// Dismantle (<65%)
const dis = await ctrl.getDismantlePanel(99n, 7n);
assert.equal(dis.withinAntiArbitrageCap, true);
assert.equal(dis.recoveryRatioPct, "61.50%");
await ctrl.executeIndustrialAction(() => mockChain.dismantleShip(99n, 7n));

// Mothball: active drops 4 -> 3 => progressive multiplier drops 1.5x -> 1.0x, locked for 24h
await ctrl.executeIndustrialAction(() => mockChain.mothballFleet(1n, 7n));
const mbLocked = await ctrl.getMothballPanel("0x0000000000000000000000000000000000000001", 1n, 1000 + 3600);
assert.equal(mbLocked.view.progressiveMultiplierBps, 10000);
assert.equal(mbLocked.canUnmothball, false);
assert.equal(mbLocked.lockRemainingHours, 23);
assert.ok(mbLocked.disabledReason?.includes("24 小時"));

const mbUnlocked = await ctrl.getMothballPanel("0x0000000000000000000000000000000000000001", 1n, 1000 + 86400);
assert.equal(mbUnlocked.canUnmothball, true);

console.log("U-05 PASS: visibility modal, zero-self-calc 3-tier shipyard quotes, <65% dismantle, and progressive maintenance + 24h mothball verified.");
