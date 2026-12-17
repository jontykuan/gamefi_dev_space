import { parseAbi, formatEther } from "viem";
import { collectAetherSecretsFromStorage, type KeyValueStorageLike } from "./salt-vault.ts";

// --- Frozen S-09 Contract ABIs ---

export const GAME_LENS_S09_ABI = parseAbi([
  "function getDeedValuation() external view returns ((uint256 totalSalesCount, uint256 lastSalePrice, uint256 averageSalePrice, uint256 tradeTaxBps))",
  "function getPendingYieldEstimates(uint256[] calldata fleetIds) external view returns ((uint256 fleetId, uint256 pendingOuterHarvest, uint16 outerResourceId, uint256 pendingMainFuel, uint256 pendingMainSilicon, uint256 pendingMainCrystal, uint256 pendingHoverFuel)[])",
  "function getFacilityMaintenanceViews(uint256[] calldata instanceIds) external view returns ((uint256 instanceId, uint256 planetId, uint16 resourceId, bool active, bool delinquent, uint64 paidUntil, uint256 pendingOutput, uint256 claimSiliconFee, uint256 claimFuelFee)[])",
  "function getFleetDurabilityOverviews(uint256[] calldata fleetIds) external view returns ((uint256 fleetId, uint256 totalDurability, uint256 totalMaxDurability, uint256 crippledCount, (uint16 hullModelId, uint256 durability, uint256 maxDurability, bool crippled, bool pioneerExempt)[] ships)[])",
]);

export const DEED_MARKET_ABI = parseAbi([
  "function listDeed(uint256 deedTokenId, uint256 priceFuel) external returns (uint256 listingId)",
  "function buyDeed(uint256 listingId) external",
  "function cancelListing(uint256 listingId) external",
  "function getListing(uint256 listingId) external view returns ((uint256 listingId, uint256 deedTokenId, address seller, uint256 priceFuel, uint64 listedAt, bool active))",
  "function getDeedValuationStats() external view returns (uint256 lastPrice, uint256 avgPrice, uint256 salesCount, uint256 activeTaxBps)",
  "function tradeTaxBps() external view returns (uint256)",
]);

export const DEED_NFT_ABI = parseAbi([
  "function approve(address to, uint256 tokenId) external",
  "function getApproved(uint256 tokenId) external view returns (address)",
  "function ownerOf(uint256 tokenId) external view returns (address)",
]);

export const PAYMENT_ESCROW_ABI = parseAbi([
  "function createEscrow(address payee, uint256 targetPlanetId, uint256 amountFuel, uint64 deadline) external returns (uint256 escrowId)",
  "function releaseEscrow(uint256 escrowId, uint256 payeeFleetId) external",
  "function refundEscrow(uint256 escrowId) external",
  "function getEscrow(uint256 escrowId) external view returns ((uint256 escrowId, address payer, address payee, uint256 targetPlanetId, uint256 amountFuel, uint64 deadline, uint8 status))",
]);

export const FSM_HOVER_ABI = parseAbi([
  "function pendingHoverFuel(uint256 fleetId) external view returns (uint256)",
  "function settleHoverFuel(uint256 fleetId) external returns (uint256 burned)",
  "function hoverFuelPerHour() external view returns (uint256)",
  "function moveFuelPerUnit() external view returns (uint256)",
]);

// --- Typed View Models ---

export interface DeedValuationView {
  totalSalesCount: bigint;
  lastSalePrice: bigint;
  averageSalePrice: bigint;
  tradeTaxBps: bigint;
}

export interface PendingYieldEstimate {
  fleetId: bigint;
  pendingOuterHarvest: bigint;
  outerResourceId: number;
  pendingMainFuel: bigint;
  pendingMainSilicon: bigint;
  pendingMainCrystal: bigint;
  pendingHoverFuel: bigint;
}

export interface FacilityMaintenanceView {
  instanceId: bigint;
  planetId: bigint;
  resourceId: number;
  active: boolean;
  delinquent: boolean;
  paidUntil: bigint;
  pendingOutput: bigint;
  claimSiliconFee: bigint;
  claimFuelFee: bigint;
}

export interface ShipDurabilityStatus {
  hullModelId: number;
  durability: bigint;
  maxDurability: bigint;
  crippled: boolean;
  pioneerExempt: boolean;
}

export interface FleetDurabilityOverview {
  fleetId: bigint;
  totalDurability: bigint;
  totalMaxDurability: bigint;
  crippledCount: bigint;
  ships: readonly ShipDurabilityStatus[];
}

export interface TutorialProgressInput {
  starterClaimed: boolean;
  pioneerFleetId: bigint;
  firstExploreDone: boolean;
  stealthOrResponded: boolean;
}

export interface TutorialStepSummary {
  completedCount: number;
  totalSteps: 4;
  percent: number;
  activeStep: 1 | 2 | 3 | 4 | 0;
  steps: {
    step1: "done" | "active" | "locked";
    step2: "done" | "active" | "locked";
    step3: "done" | "active" | "locked";
    step4: "done" | "active" | "locked";
  };
}

// --- Pure Parsers & Formatters ---

export function parseIdList(input: string): bigint[] {
  const tokens = String(input || "")
    .split(/[\s,]+/)
    .map((s) => s.trim())
    .filter(Boolean);
  const ids: bigint[] = [];
  for (const t of tokens) {
    const v = BigInt(t);
    if (v >= 0n) ids.push(v);
  }
  return ids;
}

export function formatFuelWei(wei: bigint, decimals = 4): string {
  const num = Number(formatEther(wei));
  if (!Number.isFinite(num)) return `${formatEther(wei)} FUEL`;
  return `${num.toFixed(decimals)} FUEL`;
}

export function formatDeedValuation(dv: DeedValuationView): string {
  const taxPct = (Number(dv.tradeTaxBps) / 100).toFixed(2);
  return [
    `成交筆數：${dv.totalSalesCount.toString()} 筆`,
    `最新成交價：${formatFuelWei(dv.lastSalePrice)}`,
    `歷史均價：${formatFuelWei(dv.averageSalePrice)}`,
    `二級市場燃燒稅率：${taxPct}% (${dv.tradeTaxBps.toString()} bps)`,
  ].join("\n");
}

export function formatPendingYieldEstimates(items: readonly PendingYieldEstimate[]): string {
  if (items.length === 0) return "尚未查詢任何艦隊待領與懸停油耗。";
  return items
    .map((it) => {
      const hoverWarn = it.pendingHoverFuel > 0n ? " [懸停燃燒中]" : " [停泊/航行免耗油]";
      return [
        `艦隊 #${it.fleetId.toString()}`,
        `  外星質押待領：${it.pendingOuterHarvest.toString()} (資源 ID=${it.outerResourceId})`,
        `  主星主池待領：${formatFuelWei(it.pendingMainFuel)} | 矽鐵 ${it.pendingMainSilicon.toString()} | 振晶 ${it.pendingMainCrystal.toString()}`,
        `  懸停待結算油耗：${formatFuelWei(it.pendingHoverFuel)}${hoverWarn}`,
      ].join("\n");
    })
    .join("\n\n");
}

export function formatFacilityMaintenanceViews(items: readonly FacilityMaintenanceView[]): string {
  if (items.length === 0) return "尚未查詢任何採掘設施維護狀態。";
  return items
    .map((it) => {
      const statusLabel = !it.active
        ? "已拆除 / 未啟用"
        : it.delinquent
          ? "欠費停產（不拆除，繳費即恢復）"
          : "正常運轉中";
      return [
        `設施 #${it.instanceId.toString()}（星球 #${it.planetId.toString()}，資源 ID=${it.resourceId}）`,
        `  狀態：${statusLabel}`,
        `  維護到期時間戳：${it.paidUntil.toString()}`,
        `  待領產出：${it.pendingOutput.toString()}`,
        `  預估領取維護費：${it.claimSiliconFee.toString()} 矽鐵 + ${formatFuelWei(it.claimFuelFee)}`,
      ].join("\n");
    })
    .join("\n\n");
}

export function formatFleetDurabilityOverviews(items: readonly FleetDurabilityOverview[]): string {
  if (items.length === 0) return "尚未查詢任何艦隊耐久狀態。";
  return items
    .map((it) => {
      const pct =
        it.totalMaxDurability > 0n
          ? ((Number(it.totalDurability) / Number(it.totalMaxDurability)) * 100).toFixed(1)
          : "0.0";
      const header = `艦隊 #${it.fleetId.toString()}｜總耐久：${it.totalDurability.toString()} / ${it.totalMaxDurability.toString()} (${pct}%)｜癱瘓艦數：${it.crippledCount.toString()}`;
      if (it.ships.length === 0) {
        return `${header}\n  （尚無編隊艦船紀錄）`;
      }
      const shipLines = it.ships.map((s, idx) => {
        const sPct = s.maxDurability > 0n ? ((Number(s.durability) / Number(s.maxDurability)) * 100).toFixed(1) : "0.0";
        const tags: string[] = [];
        if (s.pioneerExempt) tags.push("開拓者豁免");
        if (s.crippled) tags.push("癱瘓 <=20%");
        const tagText = tags.length > 0 ? ` [${tags.join(" / ")}]` : " [正常]";
        return `  #${idx} 艦體 ${s.hullModelId}｜耐久 ${s.durability.toString()}/${s.maxDurability.toString()} (${sPct}%)${tagText}`;
      });
      return [header, ...shipLines].join("\n");
    })
    .join("\n\n");
}

export function formatEscrowStatus(statusCode: number): string {
  if (statusCode === 0) return "待履約（Pending）";
  if (statusCode === 1) return "已釋放（Released）";
  if (statusCode === 2) return "已逾期退款（Refunded）";
  return `未知狀態 (${statusCode})`;
}

export function computeTutorialStepStates(p: TutorialProgressInput): TutorialStepSummary {
  const s1 = p.starterClaimed;
  const s2 = p.pioneerFleetId > 0n;
  const s3 = p.firstExploreDone;
  const s4 = p.stealthOrResponded;
  const completedCount = Number(s1) + Number(s2) + Number(s3) + Number(s4);
  const activeStep: 1 | 2 | 3 | 4 | 0 = !s1 ? 1 : !s2 ? 2 : !s3 ? 3 : !s4 ? 4 : 0;

  return {
    completedCount,
    totalSteps: 4,
    percent: Math.round((completedCount / 4) * 100),
    activeStep,
    steps: {
      step1: s1 ? "done" : "active",
      step2: s2 ? "done" : s1 ? "active" : "locked",
      step3: s3 ? "done" : s2 ? "active" : "locked",
      step4: s4 ? "done" : s2 ? "active" : "locked",
    },
  };
}

const SALT_BACKUP_META_KEY = "aether:salt:lastBackupCount";

export function getSaltBackupStatus(storage: KeyValueStorageLike): {
  secretCount: number;
  lastBackedUpCount: number;
  needsBackup: boolean;
} {
  const entries = collectAetherSecretsFromStorage(storage);
  const secretCount = Object.keys(entries).length;
  const lastBackedUpCount = Number(storage.getItem(SALT_BACKUP_META_KEY) || "0");
  return {
    secretCount,
    lastBackedUpCount,
    needsBackup: secretCount > 0 && secretCount > lastBackedUpCount,
  };
}

export function markSaltBackupCompleted(storage: KeyValueStorageLike, backedUpCount: number): void {
  storage.setItem(SALT_BACKUP_META_KEY, String(backedUpCount));
}

export function buildSaltBackupFilename(chainId: number | null): string {
  const cid = chainId ?? "local";
  return `aether-salt-backup-chain${cid}.json`;
}
