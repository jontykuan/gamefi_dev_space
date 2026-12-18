import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import {
  BRIDGE_TABS,
  BridgeShellController,
  buildPriorityAlerts,
} from "../src/u02/shell-controller.ts";

function main() {
  // 1. Verify 6 keep-alive tabs
  assert.equal(BRIDGE_TABS.length, 6);
  const ctrl = new BridgeShellController();
  assert.equal(ctrl.getActiveTab(), "radar");
  assert.equal(ctrl.getCenterMode(), "tactical");

  // Save draft state on tab 1, switch across all 6 tabs, return -> state preserved & all stay mounted
  ctrl.saveTabLocalState("radar", { targetX: "150", targetZ: "20" });
  for (const t of BRIDGE_TABS) {
    ctrl.selectTab(t.id);
    assert.ok(ctrl.isTabMounted(t.id), `tab ${t.id} must mount`);
  }
  for (const t of BRIDGE_TABS) {
    assert.ok(ctrl.isTabMounted(t.id), `tab ${t.id} must remain keep-alive mounted`);
  }
  assert.deepEqual(ctrl.getTabLocalState("radar"), { targetX: "150", targetZ: "20" });

  // 2. Desktop dual-mode toggle
  assert.equal(ctrl.toggleCenterMode(), "terminal");
  assert.equal(ctrl.toggleCenterMode(), "tactical");

  // 3. Priority alert jump bar
  const alerts = buildPriorityAlerts({
    unresolvedWalCount: 1,
    hasLowDurabilityShip: true,
    daysUntilAgeCutoff: 3,
    rollingDockHoursLast14d: 180,
    saltBackedUp: false,
    isFleetInDeepSpace: true,
  });
  assert.equal(alerts.length, 5);
  assert.equal(alerts[0].id, "wal_pending");
  const jump = ctrl.jumpToAlert(alerts[2]);
  assert.equal(jump.tab, "vault");
  assert.equal(ctrl.getActiveTab(), "vault");

  // 4. Verify CSS invariants: pixel shell + modern body, 100dvh, input >= 16px, mobile single-hand nav
  const css = fs.readFileSync(path.resolve("web/styles/aether-shell.css"), "utf8");
  assert.ok(css.includes("--font-pixel:") && css.includes("--font-body:"), "dual font tokens required");
  assert.ok(css.includes("height: 100dvh;"), "100dvh viewport height required");
  assert.ok(css.includes("font-size: max(16px, 1rem);"), "input >= 16px required for mobile anti-zoom");
  assert.ok(css.includes(".mobile-bottom-nav"), "mobile single-hand bottom nav required");

  console.log("U-02 PASS: 6 keep-alive tabs, dual-mode bridge, priority alert jump bar, 100dvh mobile shell, and input>=16px verified.");
}

main();
