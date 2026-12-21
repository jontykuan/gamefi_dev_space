import assert from "node:assert/strict";
import fs from "node:fs";
import { computeTutorialStepStates } from "../src/s09-lens.ts";

// 1. Single active tutorial badge (Step 3 & Step 4 never active simultaneously)
const st2 = computeTutorialStepStates({
  starterClaimed: true,
  pioneerFleetId: 1n,
  firstExploreDone: false,
  stealthOrResponded: false,
});
assert.equal(st2.steps.step3, "active");
assert.equal(st2.steps.step4, "locked");

const st3 = computeTutorialStepStates({
  starterClaimed: true,
  pioneerFleetId: 1n,
  firstExploreDone: true,
  stealthOrResponded: false,
});
assert.equal(st3.steps.step3, "done");
assert.equal(st3.steps.step4, "active");

// 2. Verify index.html & app.js U-20b wiring invariants
const html = fs.readFileSync(fs.existsSync("client/web/index.html") ? "client/web/index.html" : "web/index.html", "utf8");
const app = fs.readFileSync(fs.existsSync("client/web/app.js") ? "client/web/app.js" : "web/app.js", "utf8");
assert.ok(html.includes('id="btnTutReturnHarbor"'), "missing btnTutReturnHarbor");
assert.ok(html.includes('id="btnReturnSilentHarbor"'), "missing btnReturnSilentHarbor");
assert.ok(html.includes('id="dockCostPreview"'), "missing dockCostPreview");
assert.ok(html.includes('id="btnClaimExpiredExploreRefund"'), "missing btnClaimExpiredExploreRefund");
assert.ok(html.includes('min="-10000" max="10000"'), "missing [-10000, 10000] bounds on inputs");
assert.ok(app.includes("validateWorldCoordBounds"), "missing world bounds validation");
assert.ok(app.includes("isReturningToSilentHarbor") && app.includes('newSalt = "0"'), "missing return-to-Silent-Harbor salt=0 lock");
assert.ok(!app.includes("fleetMoveNonce >= 1n || wasStep4Sticky"), "Step 4 must not auto-complete on moveNonce");
assert.ok(app.includes("claimExpiredExploreRefund"), "missing claimExpiredExploreRefund wiring");
assert.ok(app.includes("rollingBaseFeePerHour") && app.includes("isInNewbieOrbit"), "missing dock pre-flight fee & newbie orbit check");
assert.ok(app.includes('sendTx(shipyardAddr, data, "auto")'), "buyListedShip must use dynamic gas estimation");
console.log("[PASS] ALL U-20b unit & wiring invariants passed!");
process.exit(0);
