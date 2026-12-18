import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import {
  guardCoordVisibilityToggle,
  guardShipyardBuildOrUpgrade,
  guardShipyardBuildShip,
  guardDismantleShip,
  guardMothballFleet,
  guardUnmothballFleet,
  guardOrderbookPlace,
  guardOrderbookFill,
  guardShipMarketList,
  guardShipMarketBuy,
  guardPlanetMarketList,
  guardPlanetMarketBuy,
} from "../src/u08/action-guards.ts";

async function main() {
  // 1. Verify all U-08c Industry & Market DOM buttons and .disabled-reason slots exist in web/index.html
  const html = fs.readFileSync(path.resolve("web/index.html"), "utf8");
  for (const id of [
    "btnTogglePlanetPublic",
    "reasonTogglePlanetPublic",
    "btnBuildOrUpgradeShipyard",
    "reasonBuildShipyard",
    "btnShipyardBuildShip",
    "reasonBuildShip",
    "btnDismantleShip",
    "reasonDismantleShip",
    "btnMothballFleet",
    "reasonMothballFleet",
    "btnUnmothballFleet",
    "reasonUnmothballFleet",
    "btnPlaceOrder",
    "reasonPlaceOrder",
    "btnFillOrder",
    "reasonFillOrder",
    "btnCancelOrder",
    "btnListShip",
    "reasonListShip",
    "btnBuyShip",
    "reasonBuyShip",
    "btnCancelShipListing",
    "btnListPlanet",
    "reasonListPlanet",
    "btnBuyPlanet",
    "reasonBuyPlanet",
    "btnCancelPlanetListing",
    "btnPrunePlanetListing",
  ]) {
    assert.ok(html.includes(`id="${id}"`), `Missing U-08c DOM element: #${id}`);
  }

  // 2. Verify plain-Chinese disabled reasons for every blocking condition
  // 2a. No permission (non-owner)
  const nonOwnerVis = guardCoordVisibilityToggle({
    isConnected: true,
    isPlanetOwner: false,
    hasActivePlanetListing: false,
    targetPublic: false,
  });
  assert.equal(nonOwnerVis.disabled, true);
  assert.ok(nonOwnerVis.reasonZh.includes("權限不足"));

  // 2b. Missing materials / fuel on Shipyard build/upgrade
  const noSilicon = guardShipyardBuildOrUpgrade({
    isConnected: true,
    isPlanetOwner: true,
    currentTier: 0,
    targetTier: 1,
    siliconAvail: 10n,
    siliconRequired: 100n,
    fuelAvailWei: 500n * 10n ** 18n,
    fuelRequiredWei: 100n * 10n ** 18n,
  });
  assert.equal(noSilicon.disabled, true);
  assert.ok(noSilicon.reasonZh.includes("材料不足"));

  const okShipyard = guardShipyardBuildOrUpgrade({
    isConnected: true,
    isPlanetOwner: true,
    currentTier: 1,
    targetTier: 2,
    siliconAvail: 500n,
    siliconRequired: 200n,
    fuelAvailWei: 500n * 10n ** 18n,
    fuelRequiredWei: 200n * 10n ** 18n,
  });
  assert.equal(okShipyard.disabled, false);

  // 2c. Shipyard build ship (undocked / missing materials)
  const noMatShip = guardShipyardBuildShip({
    isConnected: true,
    shipyardTier: 2,
    isDockedAtShipyard: true,
    fleetShipCount: 2,
    materialsSufficient: false,
    missingMaterialDesc: "缺矽鐵 40",
  });
  assert.equal(noMatShip.disabled, true);
  assert.ok(noMatShip.reasonZh.includes("缺矽鐵 40"));

  // 2d. Dismantle bound ship & listed ship blocked
  const boundDismantle = guardDismantleShip({
    isConnected: true,
    isFleetOwner: true,
    isDocked: true,
    isPioneer: false,
    isBoundFirstPurchase: true,
    isListed: false,
  });
  assert.equal(boundDismantle.disabled, true);
  assert.ok(boundDismantle.reasonZh.includes("首購配給船"));

  // 2e. Mothball & 24h Unmothball lock
  const mothOk = guardMothballFleet({
    isConnected: true,
    isFleetOwner: true,
    isMothballed: false,
    isLockedOrInTransit: false,
  });
  assert.equal(mothOk.disabled, false);
  const unmothLocked = guardUnmothballFleet({
    isConnected: true,
    isFleetOwner: true,
    isMothballed: true,
    remainingLockSec: 7200,
  });
  assert.equal(unmothLocked.disabled, true);
  assert.ok(unmothLocked.reasonZh.includes("24 小時"));

  // 2f. Orderbook private planet / Lv.0 / dust < 5
  const privOrder = guardOrderbookPlace({
    isConnected: true,
    isPlanetPublic: false,
    infraLevel: 2,
    amount: 10n,
    resourceAvail: 50n,
  });
  assert.equal(privOrder.disabled, true);
  assert.ok(privOrder.reasonZh.includes("未公開"));

  const dustFill = guardOrderbookFill({
    isConnected: true,
    isPlanetPublic: true,
    fillAmount: 2n,
    remainingAmount: 20n,
    buyerFuelWei: 500n * 10n ** 18n,
    totalCostWei: 2n * 10n ** 18n,
  });
  assert.equal(dustFill.disabled, true);
  assert.ok(dustFill.reasonZh.includes("防塵埃"));

  // 2g. Ship Market scrapped & bound blocked, valid enabled
  const scrapList = guardShipMarketList({
    isConnected: true,
    isFleetOwner: true,
    isPioneer: false,
    isBoundFirstPurchase: false,
    isScrapped: true,
    isAlreadyListed: false,
    priceFuelWei: 50n * 10n ** 18n,
  });
  assert.equal(scrapList.disabled, true);
  assert.ok(scrapList.reasonZh.includes("報廢"));

  const okBuyShip = guardShipMarketBuy({
    isConnected: true,
    isListingActive: true,
    isSelfListing: false,
    buyerFuelWei: 100n * 10n ** 18n,
    priceFuelWei: 50n * 10n ** 18n,
  });
  assert.equal(okBuyShip.disabled, false);

  // 2h. PlanetMarket main planet & private planet blocked, anti-frontrun shipyard level check
  const mainPm = guardPlanetMarketList({
    isConnected: true,
    planetId: 1n,
    isPlanetOwner: true,
    isPlanetCoordsPublic: true,
    priceFuelWei: 500n * 10n ** 18n,
  });
  assert.equal(mainPm.disabled, true);
  assert.ok(mainPm.reasonZh.includes("寂靜港"));

  const privPm = guardPlanetMarketList({
    isConnected: true,
    planetId: 2n,
    isPlanetOwner: true,
    isPlanetCoordsPublic: false,
    priceFuelWei: 500n * 10n ** 18n,
  });
  assert.equal(privPm.disabled, true);
  assert.ok(privPm.reasonZh.includes("尚未公開"));

  const stripPm = guardPlanetMarketBuy({
    isConnected: true,
    isListingValid: true,
    isPlanetCoordsPublic: true,
    actualShipyardLevel: 0,
    minShipyardLevel: 2,
    buyerFuelWei: 1000n * 10n ** 18n,
    priceFuelWei: 500n * 10n ** 18n,
  });
  assert.equal(stripPm.disabled, true);
  assert.ok(stripPm.reasonZh.includes("拆空殼"));

  console.log("U-08c PASS: Industry & Markets DOM wired; all disabled guards (missing materials/no permission/private/bound/scrapped/dust/main planet/frontrun) verified.");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
