import assert from "node:assert/strict";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  formatCopilotNotice,
  formatDerelictStatus,
  formatPlaintextExposureNotice,
  formatRollingWindowNotice,
  formatTutorialStep4,
  getStrings,
  t,
} from "../src/s16/strings.js";
import {
  CONTRACT_ERROR_DICT_ZH,
  getErrorSelectorMap,
  translateContractError,
} from "../src/u01/error-translator.js";
import {
  lintTextForForbiddenTerms,
  runNarrativeCiCheck,
} from "./check-narrative-ci.js";

// 1. Verify zh-TW.json has verbatim 4-step tutorial copy and S-16 finalized terms
const strings = getStrings();
assert.equal(
  strings["tutorial.step1.system"],
  "[系統] 偵測未撤離的宇航員，已配發一次性離境補給：100 FUEL（不可轉售），請盡速搭乘開拓者號，並依指示完成撤離。"
);
assert.equal(
  strings["tutorial.step1.monologue"],
  "哪來的開拓者號──看來這裡有一艘舊式的空船，只需要整備一下就能啟動。這種型號跑不快又耗燃料，空間還很小，優點只有耐操。"
);
assert.equal(strings["tutorial.step2.system"], "[系統] 開拓者號已完成整備。");
assert.equal(
  strings["tutorial.step2.taxNotice"],
  "[系統] 請注意，為維持寂靜港撤離任務，聯盟要求港口所在星區全域徵收高額稅收。"
);
assert.equal(
  t("tutorial.step3.system", { hours: 336 }),
  "[系統] 你在寂靜港的停泊保護只剩 336 hrs。"
);

const step4 = formatTutorialStep4();
assert.equal(step4.system, "[系統] 脫離寂靜港通訊範圍。");
assert.ok(step4.copilot.startsWith("[輔助駕駛] "), "step4 copilot must use [輔助駕駛] prefix");
assert.ok(step4.copilot.includes("停泊公開星球"), "step4 copilot must list plaintext exposure actions");

// 2. Verify all 6 S-16 finalized terms exist verbatim
assert.equal(strings["s16.term.blacklist"], "封鎖名單");
assert.equal(strings["s16.term.emergencyDockTax"], "緊急停泊稅");
assert.equal(strings["s16.term.zombiePrune"], "廢棄單退回");
assert.equal(strings["s16.term.dockingExpiry"], "停泊期限");
assert.equal(t("s16.term.derelictRemaining", { percent: 42 }), "廢棄飛船（尚餘 42%）");
assert.equal(strings["s16.term.triSplitSettlement"], "分潤結算");

// 3. Verify [輔助駕駛] routing for A-G plaintext exposures & operation outcomes
for (const actionKey of ["A", "B", "C", "D", "E", "F", "G", "H"] as const) {
  const notice = formatPlaintextExposureNotice(actionKey);
  assert.ok(notice.startsWith("[輔助駕駛] "), `exposure ${actionKey} must start with [輔助駕駛]`);
  assert.ok(notice.includes("靜默模式"), `exposure ${actionKey} must mention 靜默模式`);
}
const derelictMsg = formatDerelictStatus(55.8);
assert.ok(derelictMsg.startsWith("[輔助駕駛] "));
assert.ok(derelictMsg.includes("廢棄飛船（尚餘 55%）"));

const rollingMsg = formatRollingWindowNotice("2026-12-19 00:00 UTC");
assert.equal(rollingMsg, "[輔助駕駛] 寂靜港已記錄本艦識別碼，下次重算時間為 2026-12-19 00:00 UTC。");
const pruneMsg = formatCopilotNotice("copilot.zombiePruned", { listingId: 7, txHash: "0xabc" });
assert.ok(pruneMsg.startsWith("[輔助駕駛] "));
assert.ok(pruneMsg.includes("廢棄單退回"));

// 4. Verify fakeTrade error removed & all 8 S-16 Custom Errors translated + selector-indexed
assert.equal(
  CONTRACT_ERROR_DICT_ZH["BoundAssetForbiddenForFakeTrade"],
  undefined,
  "BoundAssetForbiddenForFakeTrade must be removed"
);
const selectorValues = new Set(Object.values(getErrorSelectorMap()));
const s16Errors = [
  "MainPlanetBlacklistForbidden",
  "CannotBlacklistSelf",
  "ListingVisibilityEpochStale",
  "OrderNotExpiredYet",
  "SellerFleetNotAtListingPlanet",
  "ShipListingStillValid",
  "CannotAttackSelf",
  "DefenderImmune",
  "NoPendingTaxChange",
  "TaxTimelockNotElapsed",
];
for (const errName of s16Errors) {
  const translated = translateContractError({ errorName: errName });
  assert.equal(translated.code, errName);
  assert.ok(translated.titleZh.length > 0, `${errName} must have titleZh`);
  assert.ok(translated.reasonZh.length > 0, `${errName} must have reasonZh`);
  assert.ok(selectorValues.has(errName), `${errName} must have selector mapping`);
}

// 5. Verify CI forbidden-word linter catches injected banned words & passes current repo
const badSample =
  "歡迎來到 Project Aether 的主星母港 Anchor-01，請攜帶地契與配給（綁定）100 wei 光能前往公開商港，STORY_PLACEHOLDER TODO_TERM 封存船庫 結構疲勞 委託結算單";
const injectedViolations = lintTextForForbiddenTerms(badSample, "injected.txt", {
  checkDeedEnglish: true,
});
assert.ok(injectedViolations.length >= 10, `expected >=10 violations, got ${injectedViolations.length}`);
assert.ok(injectedViolations.some((v) => v.ruleId === "placeholder-story"));
assert.ok(injectedViolations.some((v) => v.ruleId === "placeholder-todo"));
assert.ok(injectedViolations.some((v) => v.ruleId === "unit-wei"));
assert.ok(injectedViolations.some((v) => v.ruleId === "alias-project-aether"));
assert.ok(injectedViolations.some((v) => v.ruleId === "alias-deed-zh1"));

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const clientRoot = path.resolve(scriptDir, "..");
const repoViolations = runNarrativeCiCheck(clientRoot);
assert.equal(
  repoViolations.length,
  0,
  `repo narrative CI check failed with ${repoViolations.length} violations: ${JSON.stringify(repoViolations, null, 2)}`
);

console.log("[test-s16] ALL PASS (tutorial copy, 6 S-16 terms, [輔助駕駛] routing, 8 S-16 errors, CI linter)");
