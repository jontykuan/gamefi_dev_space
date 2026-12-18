import assert from "node:assert/strict";
import {
  buildNewbieOrbitView,
  buildRollingDockingView,
  evaluateSplitBalanceSpend,
  quoteRec04Refining,
  buildOuterMiningTaxView,
  buildDualLayerDurabilityView,
  evaluateActionGate,
} from "../src/u04/economy-durability.ts";

const WAD = 10n ** 18n;

// 1. Newbie orbit & 45-day hard cutoff
const newbie = buildNewbieOrbitView({
  accountAgeSeconds: 5 * 86400,
  cumulativeClaimedFuelWei: 250n * WAD,
  yieldRateBps: 9000,
});
assert.equal(newbie.inNewbieOrbit, true);
assert.equal(newbie.outputIsBound, true);
assert.equal(newbie.canClaimMainPool, true);

const expired = buildNewbieOrbitView({
  accountAgeSeconds: 46 * 86400,
  cumulativeClaimedFuelWei: 2000n * WAD,
  yieldRateBps: 2500,
});
assert.equal(expired.inNewbieOrbit, false);
assert.equal(expired.canClaimMainPool, false);
assert.equal(expired.cutoffWarningLevel, "critical");

// 2. Rolling docking window (>7d fee, 24h away reset)
const overDocked = buildRollingDockingView({
  dockedHoursLast14d: 180,
  continuousAwayHours: 2,
  isCurrentlyDockedOnMain: false,
  inNewbieOrbit: false,
});
assert.equal(overDocked.isOverFreeThreshold, true);
assert.equal(overDocked.excessHours, 12);
assert.equal(overDocked.resetHoursRemaining, 22);
assert.equal(overDocked.warningLevel, "critical");

// 3. Strict Bound vs Tradable balance separation (zero misjudgment)
const bal = { tradableWei: 30n * WAD, boundWei: 100n * WAD };
const tradeAttempt = evaluateSplitBalanceSpend("FUEL", bal, 80n * WAD, "tradable_only");
assert.equal(tradeAttempt.sufficient, false, "bound balance must NOT be counted as tradable");
assert.ok(tradeAttempt.reason && tradeAttempt.reason.includes("帳號綁定"));

const repairAttempt = evaluateSplitBalanceSpend("FUEL", bal, 120n * WAD, "bound_first");
assert.equal(repairAttempt.sufficient, true, "repair consumes bound first then tradable");
assert.equal(repairAttempt.fromBoundWei, 100n * WAD);
assert.equal(repairAttempt.fromTradableWei, 20n * WAD);

// 4. REC-04 centrifuge + ceil(amount*15/100) silicon
const recNoCentrifuge = quoteRec04Refining({
  amountWei: 101n,
  hasNeutronCentrifuge: false,
  siliconBalance: { tradableWei: 100n, boundWei: 0n },
});
assert.equal(recNoCentrifuge.allowedOnPlanet, false);
assert.equal(recNoCentrifuge.siliconTaxWei, 16n); // ceil(101 * 15 / 100) = 16
assert.ok(recNoCentrifuge.disabledReason?.includes("中子離心廠"));

const recOk = quoteRec04Refining({
  amountWei: 101n,
  hasNeutronCentrifuge: true,
  siliconBalance: { tradableWei: 10n, boundWei: 6n },
});
assert.equal(recOk.allowedOnPlanet, true);

// 5. Outer mining tax timelock & depletion
const mining = buildOuterMiningTaxView({
  currentTaxBps: 800,
  pendingTaxBps: 1400,
  pendingEffectiveAtSec: 10000 + 18 * 3600,
  lockedFleetTaxBps: 800,
  nowSec: 10000,
  cumulativeMinedWei: 900n * WAD,
  maxVeinReserveWei: 1000n * WAD,
  currentRegenRateBps: 150,
});
assert.equal(mining.hasPendingTaxChange, true);
assert.equal(mining.depletionPct, 90);
assert.ok(mining.lockedTaxPct?.includes("進場鎖定"));

// 6. Dual-layer durability bar (strictly "耐久", zero "HP")
const crippled = buildDualLayerDurabilityView({
  currentDurability: 14,
  currentMaxDurability: 70,
  initialMaxDurability: 100,
  repairCount: 5,
  maxRepairCount: 5,
  isPioneer: false,
});
assert.equal(crippled.isCrippled, true);
assert.equal(crippled.isForcedScrap, true);
assert.equal(crippled.depreciatedPct, 30);
assert.ok(!crippled.summaryText.includes("HP"), "must not contain HP");
assert.ok(!crippled.repairStatusLabel.includes("HP"), "must not contain HP");

const pioneer = buildDualLayerDurabilityView({
  currentDurability: 10,
  currentMaxDurability: 50,
  initialMaxDurability: 100,
  repairCount: 10,
  maxRepairCount: 5,
  isPioneer: true,
});
assert.equal(pioneer.isCrippled, false);
assert.equal(pioneer.isForcedScrap, false);
assert.ok(pioneer.repairStatusLabel.includes("開拓者豁免"));

// 7. Action gate guarantees every disabled button has explicit zh-Hant reason
const gate = evaluateActionGate([
  { ok: tradeAttempt.sufficient, reason: tradeAttempt.reason ?? "" },
  { ok: !crippled.isCrippled, reason: "艦隊耐久 ≤20% 已癱瘓，請先維修" },
]);
assert.equal(gate.enabled, false);
assert.ok(gate.disabledReason && gate.disabledReason.length > 0);

console.log("U-04 PASS: newbie orbit, 45d/rolling-docking warnings, bound-vs-tradable zero-misjudgment, REC-04, mining tax timelock, and dual-layer durability verified.");
