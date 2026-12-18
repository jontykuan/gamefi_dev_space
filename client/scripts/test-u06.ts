import assert from "node:assert/strict";
import {
  buildOrderbookTaxWarning,
  evaluateShipMarketListing,
  partitionPlanetListings,
  PlanetMarketFlow,
  buildDeedQuote,
  buildPaymentEscrowView,
  previewCombatLoot,
  buildTowModalView,
  type RawPlanetListing,
  type PlanetMarketAdapter,
} from "../src/u06/markets-combat.ts";

const WAD = 10n ** 18n;
const SELLER = "0x00000000000000000000000000000000000000A1" as const;
const OTHER = "0x00000000000000000000000000000000000000B2" as const;

// 1. Orderbook high-tax warning
const mainOb = buildOrderbookTaxWarning({
  isMainPlanet: true,
  mainPlanetHighTaxEnabled: true,
  inMainPlanetSector: true,
});
assert.equal(mainOb.burnTaxBps, 7000);
assert.equal(mainOb.baseTaxBps, 200);
assert.equal(mainOb.severity, "critical");
assert.ok(mainOb.bannerText.includes("70%"));

const outerOb = buildOrderbookTaxWarning({
  isMainPlanet: false,
  mainPlanetHighTaxEnabled: true,
  inMainPlanetSector: false,
});
assert.equal(outerOb.burnTaxBps, 0);
assert.equal(outerOb.severity, "info");

// 2. Ship market low tax & first-purchase bound
const firstShip = evaluateShipMarketListing({
  isFirstPurchaseShip: true,
  shipMarketTaxBps: 300,
  isMothballed: false,
});
assert.equal(firstShip.canListOrTransfer, false);
assert.ok(firstShip.disabledReason?.includes("首購船"));

const normalShip = evaluateShipMarketListing({
  isFirstPurchaseShip: false,
  shipMarketTaxBps: 350,
  isMothballed: false,
});
assert.equal(normalShip.canListOrTransfer, true);
assert.equal(normalShip.taxBps, 350);

// 3. PlanetMarket non-custodial full flow + zombie filter + anti-frontrun guards
const listings: RawPlanetListing[] = [
  {
    listingId: 1n,
    planetId: 10n,
    seller: SELLER,
    currentOwner: SELLER,
    isApprovedForMarket: true,
    isPlanetCoordsPublic: true,
    isMainPlanet: false,
    priceFuelWei: 500n * WAD,
    shipyardLevel: 2,
    activeFacilitiesCount: 3,
  },
  {
    listingId: 2n,
    planetId: 11n,
    seller: SELLER,
    currentOwner: OTHER, // zombie: owner changed
    isApprovedForMarket: true,
    isPlanetCoordsPublic: true,
    isMainPlanet: false,
    priceFuelWei: 300n * WAD,
    shipyardLevel: 1,
    activeFacilitiesCount: 1,
  },
];
const { active, zombies } = partitionPlanetListings(listings);
assert.equal(active.length, 1);
assert.equal(zombies.length, 1);
assert.equal(zombies[0].listingId, 2n);

let lastBuyGuards: { minShipyardLevel: number; minActiveFacilities: number } | null = null;
const mockAdapter: PlanetMarketAdapter = {
  async approvePlanet() {
    return { txHash: "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" };
  },
  async listPlanet() {
    return { txHash: "0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", listingId: 1n };
  },
  async buyPlanet(params) {
    lastBuyGuards = {
      minShipyardLevel: params.minShipyardLevel,
      minActiveFacilities: params.minActiveFacilities,
    };
    return { txHash: "0xcccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc" };
  },
  async cancelPlanetListing() {
    return { txHash: "0xdddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd" };
  },
  async pruneListing() {
    return { txHash: "0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" };
  },
};

const pmFlow = new PlanetMarketFlow(mockAdapter);
await assert.rejects(
  () =>
    pmFlow.approveAndList({
      planetId: 1n,
      priceFuelWei: 100n * WAD,
      isMainPlanet: true,
      isPlanetCoordsPublic: true,
      isOwner: true,
    }),
  /主星禁止/
);

const listed = await pmFlow.approveAndList({
  planetId: 10n,
  priceFuelWei: 500n * WAD,
  isMainPlanet: false,
  isPlanetCoordsPublic: true,
  isOwner: true,
});
assert.equal(listed.listingId, 1n);

const bought = await pmFlow.buyWithGuards(active[0]);
assert.equal(bought.burnTaxWei, 10n * WAD); // 2% of 500
assert.deepEqual(lastBuyGuards, { minShipyardLevel: 2, minActiveFacilities: 3 });
await pmFlow.pruneZombie(zombies[0].listingId);

// 4. Deed & PaymentEscrow
const deedQ = buildDeedQuote(1000n * WAD);
assert.equal(deedQ.burnTaxWei, 20n * WAD);
assert.equal(deedQ.sellerNetWei, 980n * WAD);

const escBefore = buildPaymentEscrowView({
  escrowId: 5n,
  payer: SELLER,
  payee: OTHER,
  targetPlanetId: 10n,
  amountFuelWei: 50n * WAD,
  deadlineSec: 2000,
  nowSec: 1500,
  isPayeeDockedAtTarget: true,
  settled: false,
});
assert.equal(escBefore.canRelease, true);
assert.equal(escBefore.canRefund, false);

const escAfter = buildPaymentEscrowView({
  escrowId: 5n,
  payer: SELLER,
  payee: OTHER,
  targetPlanetId: 10n,
  amountFuelWei: 50n * WAD,
  deadlineSec: 2000,
  nowSec: 2500,
  isPayeeDockedAtTarget: false,
  settled: false,
});
assert.equal(escAfter.canRelease, false);
assert.equal(escAfter.canRefund, true);

// 5. Combat Loot & Tow Modal
const loot = previewCombatLoot({
  winnerRemaining: 8,
  winnerSent: 10,
  loserRemaining: 1,
  loserSent: 10,
  minOneTruncationEnabled: true,
});
assert.equal(loot.lootRatioBps, 5000); // clamped to 50%

const tow = buildTowModalView({
  fleetId: 3n,
  durabilityPct: 18,
  fuelWei: 10n * WAD,
  isDocked: false,
  nearestPortLabel: "主星港 (0,0,0)",
});
assert.equal(tow.needsTow, true);
assert.ok(tow.reason.includes("耐久"));
assert.ok(!tow.reason.includes("HP"));

console.log("U-06 PASS: Orderbook high-tax, ship market low-tax/first-purchase bound, PlanetMarket non-custodial flow + guards, Deed, PaymentEscrow, and Combat/Tow verified.");
