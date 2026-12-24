/**
 * F04 — Pause-Aware WorldCore gameTime() Clock & Safety-Exit Policy.
 * Anchors timers strictly to block timestamp + (paused, pausedAt, totalPausedTime).
 * Keeps pause-exempt safety exits enabled even when WorldCore.paused() == true.
 */
export const PAUSE_EXEMPT_ACTIONS = new Set([
  "NavigationEngine.selfFinalize",
  "NavigationEngine.cancelStaleEscrow",
  "MarketExchange.cancelSectorOrder",
  "MarketExchange.cancelDeepSpaceOrder",
]);

export class PauseAwareGameClock {
  constructor() {
    this.paused = false;
    this.pausedAt = 0;
    this.totalPausedTime = 0;
    this.lastBlockTimestamp = 0;
    this.lastSyncedLocalMs = Date.now();
  }

  syncFromChain({ paused, pausedAt, totalPausedTime, blockTimestamp, gameTime }) {
    this.paused = Boolean(paused);
    this.pausedAt = Number(pausedAt);
    this.totalPausedTime = Number(totalPausedTime);
    this.lastBlockTimestamp =
      blockTimestamp != null
        ? Number(blockTimestamp)
        : Number(gameTime) + Number(totalPausedTime);
    this.lastSyncedLocalMs = Date.now();
  }

  nowGameTime(nowLocalMs = Date.now()) {
    if (this.paused) {
      return Math.max(0, this.pausedAt - this.totalPausedTime);
    }
    const elapsedSec = Math.max(0, Math.floor((nowLocalMs - this.lastSyncedLocalMs) / 1000));
    const estBlockTs = this.lastBlockTimestamp + elapsedSec;
    return Math.max(0, estBlockTs - this.totalPausedTime);
  }

  remainingSeconds(deadlineGameTime, nowLocalMs = Date.now()) {
    const gt = this.nowGameTime(nowLocalMs);
    return Math.max(0, Number(deadlineGameTime) - gt);
  }

  isActionAllowedWhilePaused(actionName) {
    if (!this.paused) return true;
    return PAUSE_EXEMPT_ACTIONS.has(actionName);
  }
}
