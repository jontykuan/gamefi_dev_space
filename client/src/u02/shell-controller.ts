// U-02: Desktop Bridge 3-column Dual-Mode Shell + Mobile Companion Lite (100dvh) Controller.
// Supports 6 keep-alive tabs (DOM/state preserved across switches) and priority alert jump bar.

export type BridgeTabId = "radar" | "economy" | "industry" | "markets" | "combat" | "vault";
export type DesktopCenterMode = "tactical" | "terminal";
export type AlertSeverity = "critical" | "warn" | "info";

export interface BridgeTabMeta {
  id: BridgeTabId;
  labelZh: string;
  shortZh: string;
  shortcut: string;
}

export const BRIDGE_TABS: readonly BridgeTabMeta[] = [
  { id: "radar", labelZh: "星圖雷達與出航", shortZh: "雷達", shortcut: "1" },
  { id: "economy", labelZh: "主星與資源經濟", shortZh: "經濟", shortcut: "2" },
  { id: "industry", labelZh: "工業與三級船廠", shortZh: "工業", shortcut: "3" },
  { id: "markets", labelZh: "四大市場與託管", shortZh: "市場", shortcut: "4" },
  { id: "combat", labelZh: "戰鬥打撈與拖曳", shortZh: "戰鬥", shortcut: "5" },
  { id: "vault", labelZh: "金庫備份與設定", shortZh: "金庫", shortcut: "6" },
] as const;

export interface AlertItem {
  id: string;
  severity: AlertSeverity;
  messageZh: string;
  targetTab: BridgeTabId;
  targetAnchor?: string;
}

export interface AlertInputs {
  unresolvedWalCount: number;
  hasLowDurabilityShip: boolean;
  daysUntilAgeCutoff?: number;
  rollingDockHoursLast14d?: number;
  saltBackedUp: boolean;
  isFleetInDeepSpace: boolean;
}

export function buildPriorityAlerts(inputs: AlertInputs): AlertItem[] {
  const alerts: AlertItem[] = [];

  if (inputs.unresolvedWalCount > 0) {
    alerts.push({
      id: "wal_pending",
      severity: "critical",
      messageZh: `尚有 ${inputs.unresolvedWalCount} 筆 Pending WAL 深空移動待確認，切勿清除瀏覽器快取`,
      targetTab: "radar",
      targetAnchor: "wal-panel",
    });
  }
  if (inputs.hasLowDurabilityShip) {
    alerts.push({
      id: "durability_crippled",
      severity: "critical",
      messageZh: "有戰艦耐久 ≤ 20% 已癱瘓無法作戰，請立即前往維修塢或深空應急維修",
      targetTab: "economy",
      targetAnchor: "durability-panel",
    });
  }
  if (inputs.isFleetInDeepSpace && !inputs.saltBackedUp) {
    alerts.push({
      id: "deep_space_backup",
      severity: "warn",
      messageZh: "艦隊位於深空：EIP-712 僅救 salt 不救深空座標，換裝置前請停泊公開星球或匯出 Base64 快照",
      targetTab: "vault",
      targetAnchor: "snapshot-escape-hatch",
    });
  }
  if (typeof inputs.daysUntilAgeCutoff === "number" && inputs.daysUntilAgeCutoff <= 7) {
    alerts.push({
      id: "age_cutoff_warn",
      severity: inputs.daysUntilAgeCutoff <= 0 ? "critical" : "warn",
      messageZh:
        inputs.daysUntilAgeCutoff <= 0
          ? "主星礦池已達 45 天硬歸零，請將艦隊外派至外星採集"
          : `主星礦池距 45 天硬歸零僅剩 ${inputs.daysUntilAgeCutoff} 天`,
      targetTab: "economy",
      targetAnchor: "main-pool-panel",
    });
  }
  if (typeof inputs.rollingDockHoursLast14d === "number" && inputs.rollingDockHoursLast14d >= 168) {
    alerts.push({
      id: "rolling_dock_warn",
      severity: "warn",
      messageZh: `過去 14 天主星停泊已達 ${inputs.rollingDockHoursLast14d} 小時（>7 天觸發累進停泊費，離開滿 24h 重置）`,
      targetTab: "economy",
      targetAnchor: "docking-window-panel",
    });
  }
  return alerts;
}

export class BridgeShellController {
  private activeTab: BridgeTabId = "radar";
  private centerMode: DesktopCenterMode = "tactical";
  private readonly mountedTabs = new Set<BridgeTabId>(["radar"]);
  private readonly tabStateCache = new Map<BridgeTabId, Record<string, unknown>>();
  private listeners: Array<() => void> = [];

  getActiveTab(): BridgeTabId {
    return this.activeTab;
  }

  getCenterMode(): DesktopCenterMode {
    return this.centerMode;
  }

  isTabMounted(tab: BridgeTabId): boolean {
    return this.mountedTabs.has(tab);
  }

  selectTab(tab: BridgeTabId): void {
    this.activeTab = tab;
    this.mountedTabs.add(tab); // keep-alive: once mounted, never unmounted
    this.notify();
  }

  setCenterMode(mode: DesktopCenterMode): void {
    this.centerMode = mode;
    this.notify();
  }

  toggleCenterMode(): DesktopCenterMode {
    this.centerMode = this.centerMode === "tactical" ? "terminal" : "tactical";
    this.notify();
    return this.centerMode;
  }

  jumpToAlert(alert: AlertItem): { tab: BridgeTabId; anchor?: string } {
    this.selectTab(alert.targetTab);
    return { tab: alert.targetTab, anchor: alert.targetAnchor };
  }

  saveTabLocalState(tab: BridgeTabId, patch: Record<string, unknown>): void {
    const prev = this.tabStateCache.get(tab) ?? {};
    this.tabStateCache.set(tab, { ...prev, ...patch });
  }

  getTabLocalState(tab: BridgeTabId): Record<string, unknown> {
    return { ...(this.tabStateCache.get(tab) ?? {}) };
  }

  subscribe(fn: () => void): () => void {
    this.listeners.push(fn);
    return () => {
      this.listeners = this.listeners.filter((l) => l !== fn);
    };
  }

  private notify(): void {
    for (const fn of this.listeners) fn();
  }
}
