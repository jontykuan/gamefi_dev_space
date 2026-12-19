// U-04: Main Planet Operations + Resource Economy + Dual-Layer Durability
// - Newbie Orbit progress (14d / <800 FUEL bound)
// - 45-day hard cutoff & 14-day rolling docking window (>7d progressive fee, 24h reset) warnings
// - Strict Bound vs Tradable balance separation (zero balance misjudgment)
// - Action Gate with mandatory Traditional Chinese disabledReason for every disabled button
// - REC-01..03 (1 crystal -> 100 axis) & REC-04 (Neutron Centrifuge + ceil(amount * 15 / 100) silicon)
// - Outer-planet mining tax (5-15%, 24h timelock, entry-locked rate) & vein depletion
// - Dual-layer durability bar (current + depreciated max, <=20% crippled, repair count, Pioneer exempt)
//   Strictly uses "耐久" terminology everywhere — zero "HP" strings.

const WAD = 10n ** 18n;
export const NEWBIE_ORBIT_DAYS = 14;
export const NEWBIE_ORBIT_FUEL_CAP_WEI = 800n * WAD;
export const MAIN_POOL_CUTOFF_DAYS = 45;
export const MAIN_POOL_MIN_YIELD_BPS = 1000; // 10%
export const DOCKING_ROLLING_WINDOW_HOURS = 14 * 24; // 336h
export const DOCKING_FREE_HOURS = 7 * 24; // 168h
export const DOCKING_RESET_AWAY_HOURS = 24;

export interface NewbieOrbitInput {
  accountAgeSeconds: number;
  cumulativeClaimedFuelWei: bigint;
  yieldRateBps: number; // 10000 = 100%
}

export interface NewbieOrbitView {
  inNewbieOrbit: boolean;
  daysElapsed: number;
  daysRemainingInNewbie: number;
  fuelClaimedProgressPct: number; // 0..100
  ageDaysProgressPct: number; // 0..100
  outputIsBound: boolean;
  canClaimMainPool: boolean;
  cutoffWarningLevel: "ok" | "warning" | "critical";
  cutoffMessage: string;
  warningsZh: string[];
}

export function buildNewbieOrbitView(input: NewbieOrbitInput): NewbieOrbitView {
  const daysElapsed = Math.max(0, input.accountAgeSeconds / 86400);
  const inNewbieByAge = daysElapsed < NEWBIE_ORBIT_DAYS;
  const inNewbieByQuota = input.cumulativeClaimedFuelWei < NEWBIE_ORBIT_FUEL_CAP_WEI;
  const inNewbieOrbit = inNewbieByAge || inNewbieByQuota;

  const daysRemainingInNewbie = Math.max(0, NEWBIE_ORBIT_DAYS - daysElapsed);
  const fuelClaimedProgressPct = Math.min(
    100,
    Number((input.cumulativeClaimedFuelWei * 10000n) / NEWBIE_ORBIT_FUEL_CAP_WEI) / 100
  );
  const ageDaysProgressPct = Math.min(100, Math.round((daysElapsed / NEWBIE_ORBIT_DAYS) * 10000) / 100);

  const ageExpired = daysElapsed > MAIN_POOL_CUTOFF_DAYS;
  const yieldExpired = input.yieldRateBps < MAIN_POOL_MIN_YIELD_BPS;
  const canClaimMainPool = !ageExpired && !yieldExpired;

  let cutoffWarningLevel: "ok" | "warning" | "critical" = "ok";
  let cutoffMessage = `主星主池領取正常（帳號年齡 ${daysElapsed.toFixed(1)} 天 / 產率 ${(input.yieldRateBps / 100).toFixed(1)}%）。`;

  if (!canClaimMainPool) {
    cutoffWarningLevel = "critical";
    if (ageExpired) {
      cutoffMessage = `已超過 45 天硬歸零門檻（目前 ${daysElapsed.toFixed(1)} 天），喪失主星主池領取權，請前往外星採集或工業經營。`;
    } else {
      cutoffMessage = `主池產率低於 10%（目前 ${(input.yieldRateBps / 100).toFixed(1)}%），喪失主星主池領取權。`;
    }
  } else if (daysElapsed >= 35 || input.yieldRateBps <= 1500) {
    cutoffWarningLevel = "warning";
    const leftDays = Math.max(0, MAIN_POOL_CUTOFF_DAYS - daysElapsed);
    cutoffMessage = `主池歸零預警：距離 45 天硬歸零僅剩 ${leftDays.toFixed(1)} 天（產率 ${(input.yieldRateBps / 100).toFixed(1)}%）。`;
  }

  const warningsZh: string[] = [];
  if (cutoffWarningLevel !== "ok") {
    warningsZh.push(cutoffMessage);
  }
  return {
    inNewbieOrbit,
    daysElapsed,
    daysRemainingInNewbie,
    fuelClaimedProgressPct,
    ageDaysProgressPct,
    outputIsBound: inNewbieOrbit,
    canClaimMainPool,
    cutoffWarningLevel,
    cutoffMessage,
    warningsZh,
  };
}

export interface RollingDockingInput {
  dockedHoursLast14d: number;
  continuousAwayHours: number;
  isCurrentlyDockedOnMain: boolean;
  inNewbieOrbit: boolean;
}

export interface RollingDockingView {
  isOverFreeThreshold: boolean;
  excessHours: number;
  resetHoursRemaining: number;
  warningLevel: "ok" | "warning" | "critical";
  statusLabel: string;
}

export function buildRollingDockingView(input: RollingDockingInput): RollingDockingView {
  if (input.inNewbieOrbit) {
    return {
      isOverFreeThreshold: false,
      excessHours: 0,
      resetHoursRemaining: 0,
      warningLevel: "ok",
      statusLabel: "新手軌道期間免佔主星泊位且免滾動停泊費。",
    };
  }

  const excessHours = Math.max(0, input.dockedHoursLast14d - DOCKING_FREE_HOURS);
  const isOverFreeThreshold = excessHours > 0;
  const resetHoursRemaining = input.isCurrentlyDockedOnMain
    ? DOCKING_RESET_AWAY_HOURS
    : Math.max(0, DOCKING_RESET_AWAY_HOURS - input.continuousAwayHours);

  if (isOverFreeThreshold) {
    return {
      isOverFreeThreshold: true,
      excessHours,
      resetHoursRemaining,
      warningLevel: "critical",
      statusLabel: `過去 14 天已停泊 ${input.dockedHoursLast14d.toFixed(1)} 小時（超過 7 天上限 ${excessHours.toFixed(1)} 小時），已啟動累進 FUEL 停泊費；須連續離開主星滿 24 小時（尚需 ${resetHoursRemaining.toFixed(1)} 小時）方能重置計時。`,
    };
  }

  if (input.dockedHoursLast14d >= 144) {
    return {
      isOverFreeThreshold: false,
      excessHours: 0,
      resetHoursRemaining,
      warningLevel: "warning",
      statusLabel: `滾動停泊窗預警：過去 14 天已停泊 ${input.dockedHoursLast14d.toFixed(1)} / 168 小時，接近累進停泊費門檻。`,
    };
  }

  return {
    isOverFreeThreshold: false,
    excessHours: 0,
    resetHoursRemaining,
    warningLevel: "ok",
    statusLabel: `過去 14 天停泊 ${input.dockedHoursLast14d.toFixed(1)} / 168 小時（安全區間）。`,
  };
}

export interface SplitBalance {
  tradableWei: bigint;
  boundWei: bigint;
}

export type SpendPolicy = "tradable_only" | "bound_first";

export interface BalanceSpendEvaluation {
  sufficient: boolean;
  fromBoundWei: bigint;
  fromTradableWei: bigint;
  shortfallWei: bigint;
  reason?: string;
}

/**
 * Strictly separates tradable vs bound balance so the UI never misjudges spendable amounts.
 */
export function evaluateSplitBalanceSpend(
  assetName: string,
  balance: SplitBalance,
  requiredWei: bigint,
  policy: SpendPolicy
): BalanceSpendEvaluation {
  if (requiredWei <= 0n) {
    return { sufficient: true, fromBoundWei: 0n, fromTradableWei: 0n, shortfallWei: 0n };
  }

  if (policy === "tradable_only") {
    if (balance.tradableWei >= requiredWei) {
      return {
        sufficient: true,
        fromBoundWei: 0n,
        fromTradableWei: requiredWei,
        shortfallWei: 0n,
      };
    }
    const shortfallWei = requiredWei - balance.tradableWei;
    const total = balance.tradableWei + balance.boundWei;
    const boundHint =
      total >= requiredWei
        ? `（您的帳號綁定${assetName}僅限燃料、修船、造船與契據，不可用於交易或轉帳）`
        : "";
    return {
      sufficient: false,
      fromBoundWei: 0n,
      fromTradableWei: balance.tradableWei,
      shortfallWei,
      reason: `可交易${assetName}不足${boundHint}`,
    };
  }

  // bound_first
  const total = balance.boundWei + balance.tradableWei;
  if (total < requiredWei) {
    return {
      sufficient: false,
      fromBoundWei: balance.boundWei,
      fromTradableWei: balance.tradableWei,
      shortfallWei: requiredWei - total,
      reason: `${assetName}總餘額不足（含綁定與可交易分區）`,
    };
  }

  const fromBoundWei = balance.boundWei >= requiredWei ? requiredWei : balance.boundWei;
  const fromTradableWei = requiredWei - fromBoundWei;
  return {
    sufficient: true,
    fromBoundWei,
    fromTradableWei,
    shortfallWei: 0n,
  };
}

export interface Rec04Quote {
  recipe: "REC-04";
  outputAmountWei: bigint;
  siliconTaxWei: bigint; // ceil(amount * 15 / 100)
  allowedOnPlanet: boolean;
  disabledReason?: string;
}

export function quoteRec04Refining(params: {
  amountWei: bigint;
  hasNeutronCentrifuge: boolean;
  siliconBalance: SplitBalance;
}): Rec04Quote {
  // ceil(amount * 15 / 100)
  const siliconTaxWei = params.amountWei === 0n ? 0n : (params.amountWei * 15n + 99n) / 100n;
  if (!params.hasNeutronCentrifuge) {
    return {
      recipe: "REC-04",
      outputAmountWei: params.amountWei,
      siliconTaxWei,
      allowedOnPlanet: false,
      disabledReason: "REC-04 僅限配備中子離心廠的星球執行",
    };
  }

  const siliconCheck = evaluateSplitBalanceSpend("矽鐵", params.siliconBalance, siliconTaxWei, "bound_first");
  if (!siliconCheck.sufficient) {
    return {
      recipe: "REC-04",
      outputAmountWei: params.amountWei,
      siliconTaxWei,
      allowedOnPlanet: false,
      disabledReason: siliconCheck.reason ?? "矽鐵餘額不足以支付 REC-04 15% 精煉扣料",
    };
  }

  return {
    recipe: "REC-04",
    outputAmountWei: params.amountWei,
    siliconTaxWei,
    allowedOnPlanet: true,
  };
}

export interface OuterMiningTaxInput {
  currentTaxBps: number; // 500..1500
  pendingTaxBps?: number;
  pendingEffectiveAtSec?: number;
  lockedFleetTaxBps?: number;
  nowSec: number;
  cumulativeMinedWei: bigint;
  maxVeinReserveWei: bigint;
  currentRegenRateBps: number;
}

export interface OuterMiningTaxView {
  currentTaxPct: string;
  lockedTaxPct: string | null;
  hasPendingTaxChange: boolean;
  pendingTaxLabel: string | null;
  depletionPct: number;
  isDepleted: boolean;
  regenRatePct: string;
}

export function buildOuterMiningTaxView(input: OuterMiningTaxInput): OuterMiningTaxView {
  const currentTaxPct = `${(input.currentTaxBps / 100).toFixed(1)}%`;
  const lockedTaxPct =
    input.lockedFleetTaxBps !== undefined ? `${(input.lockedFleetTaxBps / 100).toFixed(1)}%（進場鎖定）` : null;

  let hasPendingTaxChange = false;
  let pendingTaxLabel: string | null = null;
  if (
    input.pendingTaxBps !== undefined &&
    input.pendingEffectiveAtSec !== undefined &&
    input.pendingTaxBps !== input.currentTaxBps
  ) {
    hasPendingTaxChange = true;
    const remSec = Math.max(0, input.pendingEffectiveAtSec - input.nowSec);
    const remHours = (remSec / 3600).toFixed(1);
    pendingTaxLabel = `排程變更至 ${(input.pendingTaxBps / 100).toFixed(1)}%（Timelock 剩餘 ${remHours} 小時）`;
  }

  const depletionPct =
    input.maxVeinReserveWei > 0n
      ? Math.min(100, Number((input.cumulativeMinedWei * 10000n) / input.maxVeinReserveWei) / 100)
      : 100;
  const isDepleted = input.cumulativeMinedWei >= input.maxVeinReserveWei || input.currentRegenRateBps === 0;

  return {
    currentTaxPct,
    lockedTaxPct,
    hasPendingTaxChange,
    pendingTaxLabel,
    depletionPct,
    isDepleted,
    regenRatePct: `${(input.currentRegenRateBps / 100).toFixed(1)}%`,
  };
}

export interface DualLayerDurabilityInput {
  currentDurability: number;
  currentMaxDurability: number;
  initialMaxDurability: number;
  repairCount: number;
  maxRepairCount: number;
  isPioneer: boolean;
}

export interface DualLayerDurabilityView {
  currentPctOfInitial: number;
  maxPctOfInitial: number;
  depreciatedPct: number;
  currentPctOfCurrentMax: number;
  isCrippled: boolean; // <= 20%
  isForcedScrap: boolean;
  repairStatusLabel: string;
  summaryText: string;
}

export function buildDualLayerDurabilityView(input: DualLayerDurabilityInput): DualLayerDurabilityView {
  const initMax = Math.max(1, input.initialMaxDurability);
  const curMax = input.isPioneer ? initMax : Math.max(1, Math.min(initMax, input.currentMaxDurability));
  const cur = Math.max(0, Math.min(curMax, input.currentDurability));

  const currentPctOfInitial = Math.round((cur / initMax) * 10000) / 100;
  const maxPctOfInitial = Math.round((curMax / initMax) * 10000) / 100;
  const depreciatedPct = Math.max(0, Math.round(((initMax - curMax) / initMax) * 10000) / 100);
  const currentPctOfCurrentMax = Math.round((cur / curMax) * 10000) / 100;

  const isCrippled = !input.isPioneer && currentPctOfCurrentMax <= 20;
  const isForcedScrap = !input.isPioneer && input.repairCount >= input.maxRepairCount;

  const repairStatusLabel = input.isPioneer
    ? "開拓者豁免（免最大耐久折舊與強制報廢）"
    : isForcedScrap
      ? `修補次數已滿（${input.repairCount}/${input.maxRepairCount}），須強制報廢拆解`
      : `已修補 ${input.repairCount}/${input.maxRepairCount} 次`;

  const summaryText = `目前耐久 ${cur} / 上限 ${curMax}（原始上限 ${initMax}）${isCrippled ? "｜已癱瘓（≤20%）" : ""}`;

  return {
    currentPctOfInitial,
    maxPctOfInitial,
    depreciatedPct,
    currentPctOfCurrentMax,
    isCrippled,
    isForcedScrap,
    repairStatusLabel,
    summaryText,
  };
}

export interface ActionGateResult {
  enabled: boolean;
  disabledReason: string | null;
}

/**
 * Unified UI button gate: guarantees every disabled (gray) button has a non-empty zh-Hant reason.
 */
export function evaluateActionGate(checks: Array<{ ok: boolean; reason: string }>): ActionGateResult {
  for (const c of checks) {
    if (!c.ok) {
      return {
        enabled: false,
        disabledReason: c.reason.trim() || "條件未滿足，目前無法執行此操作",
      };
    }
  }
  return { enabled: true, disabledReason: null };
}
