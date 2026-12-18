// U-06: 4 Markets (Orderbook, Ship Market, PlanetMarket, Deed Market + PaymentEscrow) + Combat / Salvage / Tow Modals

import type { Hex } from "viem";
import { translateContractError } from "../u01/error-translator.ts";

// 1. Orderbook High-Tax Warning (Main Planet 70% burn + 2% base tax vs Outer Planet Regional Orderbook)
export interface OrderbookTaxWarningView {
  isMainPlanet: boolean;
  highTaxActive: boolean;
  burnTaxBps: number; // 7000 on main high-tax, 0 on outer
  baseTaxBps: number; // 200 (2%)
  requiresBothDocked: boolean;
  deepSpaceTransferForbidden: boolean;
  severity: "info" | "critical";
  bannerText: string;
}

export function buildOrderbookTaxWarning(params: {
  isMainPlanet: boolean;
  mainPlanetHighTaxEnabled: boolean;
  inMainPlanetSector: boolean;
}): OrderbookTaxWarningView {
  const highTaxActive = params.isMainPlanet && params.mainPlanetHighTaxEnabled;
  if (highTaxActive) {
    return {
      isMainPlanet: true,
      highTaxActive: true,
      burnTaxBps: 7000,
      baseTaxBps: 200,
      requiresBothDocked: true,
      deepSpaceTransferForbidden: params.inMainPlanetSector,
      severity: "critical",
      bannerText:
        "主星高稅警示：主星 Orderbook 目前啟用單邊燒貨 70% + 2% 基底稅燃燒，且買賣雙方皆須實體停泊主星；建議前往外星公開商港進行低稅區域交易。",
    };
  }
  return {
    isMainPlanet: params.isMainPlanet,
    highTaxActive: false,
    burnTaxBps: 0,
    baseTaxBps: 200,
    requiresBothDocked: params.isMainPlanet,
    deepSpaceTransferForbidden: params.inMainPlanetSector,
    severity: "info",
    bannerText: params.isMainPlanet
      ? "主星 Orderbook 基底稅 2%（燃燒），買賣雙方須實體停泊主星。"
      : "外星公開商港區域 Orderbook：避開主星 70% 高稅，僅收基底稅 2%（燃燒）。",
  };
}

// 2. Ship Market (2-5% low tax everywhere, Main Planet exempt from 70%, First-Purchase Ship bound)
export interface ShipMarketListingGate {
  canListOrTransfer: boolean;
  taxBps: number; // 200..500 (2%-5%)
  taxLabel: string;
  disabledReason: string | null;
}

export function evaluateShipMarketListing(params: {
  isFirstPurchaseShip: boolean;
  shipMarketTaxBps: number;
  isMothballed: boolean;
}): ShipMarketListingGate {
  const clampedTax = Math.max(200, Math.min(500, params.shipMarketTaxBps));
  const taxLabel = `船艦市場全體低稅 ${(clampedTax / 100).toFixed(1)}%（主星不課 70%）`;

  if (params.isFirstPurchaseShip) {
    return {
      canListOrTransfer: false,
      taxBps: clampedTax,
      taxLabel,
      disabledReason: "首購船為帳號綁定資產，不可掛單出售或轉移至他方。",
    };
  }
  if (params.isMothballed) {
    return {
      canListOrTransfer: false,
      taxBps: clampedTax,
      taxLabel,
      disabledReason: "艦隊目前封存於船庫中，請先解封後再掛單。",
    };
  }
  return {
    canListOrTransfer: true,
    taxBps: clampedTax,
    taxLabel,
    disabledReason: null,
  };
}

// 3. PlanetMarket Non-Custodial Full Flow (S-13a)
export interface RawPlanetListing {
  listingId: bigint;
  planetId: bigint;
  seller: Hex;
  currentOwner: Hex;
  isApprovedForMarket: boolean;
  isPlanetCoordsPublic: boolean;
  isMainPlanet: boolean;
  priceFuelWei: bigint;
  shipyardLevel: number;
  activeFacilitiesCount: number;
}

export interface PlanetMarketAdapter {
  approvePlanet(planetId: bigint): Promise<{ txHash: Hex }>;
  listPlanet(planetId: bigint, priceFuelWei: bigint): Promise<{ txHash: Hex; listingId: bigint }>;
  buyPlanet(params: {
    listingId: bigint;
    minShipyardLevel: number;
    minActiveFacilities: number;
  }): Promise<{ txHash: Hex }>;
  cancelPlanetListing(listingId: bigint): Promise<{ txHash: Hex }>;
  pruneListing(listingId: bigint): Promise<{ txHash: Hex }>;
}

export function partitionPlanetListings(raw: RawPlanetListing[]): {
  active: RawPlanetListing[];
  zombies: RawPlanetListing[];
} {
  const active: RawPlanetListing[] = [];
  const zombies: RawPlanetListing[] = [];
  for (const item of raw) {
    const valid =
      !item.isMainPlanet &&
      item.isPlanetCoordsPublic &&
      item.isApprovedForMarket &&
      item.seller.toLowerCase() === item.currentOwner.toLowerCase();
    if (valid) active.push(item);
    else zombies.push(item);
  }
  return { active, zombies };
}

export function evaluatePlanetListPrecheck(params: {
  isMainPlanet: boolean;
  isPlanetCoordsPublic: boolean;
  isOwner: boolean;
}): { canList: boolean; disabledReason: string | null } {
  if (!params.isOwner) return { canList: false, disabledReason: "僅星球擁有者可掛單出售" };
  if (params.isMainPlanet) return { canList: false, disabledReason: "主星禁止於 PlanetMarket 掛單" };
  if (!params.isPlanetCoordsPublic) {
    return { canList: false, disabledReason: "僅公開商港星球可掛單，請先開啟座標公開開關" };
  }
  return { canList: true, disabledReason: null };
}

export class PlanetMarketFlow {
  private readonly adapter: PlanetMarketAdapter;

  constructor(adapter: PlanetMarketAdapter) {
    this.adapter = adapter;
  }

  /**
   * Non-custodial approve -> listPlanet flow (ownerOf stays with seller).
   */
  async approveAndList(params: {
    planetId: bigint;
    priceFuelWei: bigint;
    isMainPlanet: boolean;
    isPlanetCoordsPublic: boolean;
    isOwner: boolean;
  }): Promise<{ approveTx: Hex; listTx: Hex; listingId: bigint }> {
    const pre = evaluatePlanetListPrecheck(params);
    if (!pre.canList) throw new Error(pre.disabledReason ?? "無法掛單");
    try {
      const { txHash: approveTx } = await this.adapter.approvePlanet(params.planetId);
      const { txHash: listTx, listingId } = await this.adapter.listPlanet(params.planetId, params.priceFuelWei);
      return { approveTx, listTx, listingId };
    } catch (err) {
      throw new Error(translateContractError(err).reasonZh);
    }
  }

  /**
   * Anti-frontrun buyPlanet with minShipyardLevel & minActiveFacilities guards.
   */
  async buyWithGuards(listing: RawPlanetListing): Promise<{ txHash: Hex; burnTaxWei: bigint }> {
    const burnTaxWei = (listing.priceFuelWei * 200n) / 10000n; // 2% burn
    try {
      const { txHash } = await this.adapter.buyPlanet({
        listingId: listing.listingId,
        minShipyardLevel: listing.shipyardLevel,
        minActiveFacilities: listing.activeFacilitiesCount,
      });
      return { txHash, burnTaxWei };
    } catch (err) {
      throw new Error(translateContractError(err).reasonZh);
    }
  }

  async cancel(listingId: bigint): Promise<{ txHash: Hex }> {
    try {
      return await this.adapter.cancelPlanetListing(listingId);
    } catch (err) {
      throw new Error(translateContractError(err).reasonZh);
    }
  }

  async pruneZombie(listingId: bigint): Promise<{ txHash: Hex }> {
    try {
      return await this.adapter.pruneListing(listingId);
    } catch (err) {
      throw new Error(translateContractError(err).reasonZh);
    }
  }
}

// 4. Deed Secondary Market & PaymentEscrow
export interface DeedQuoteView {
  priceFuelWei: bigint;
  burnTaxWei: bigint; // 2% burn
  sellerNetWei: bigint;
  notice: string;
}

export function buildDeedQuote(priceFuelWei: bigint): DeedQuoteView {
  const burnTaxWei = (priceFuelWei * 200n) / 10000n;
  return {
    priceFuelWei,
    burnTaxWei,
    sellerNetWei: priceFuelWei - burnTaxWei,
    notice: "契據（Deed）二級市場收取 2% 交易稅燃燒，成交時原子過戶星球契據。",
  };
}

export interface PaymentEscrowView {
  escrowId: bigint;
  payer: Hex;
  payee: Hex;
  targetPlanetId: bigint;
  amountFuelWei: bigint;
  deadlineSec: number;
  canRelease: boolean;
  canRefund: boolean;
  releaseDisabledReason: string | null;
  refundDisabledReason: string | null;
  disclaimer: string;
}

export function buildPaymentEscrowView(params: {
  escrowId: bigint;
  payer: Hex;
  payee: Hex;
  targetPlanetId: bigint;
  amountFuelWei: bigint;
  deadlineSec: number;
  nowSec: number;
  isPayeeDockedAtTarget: boolean;
  settled: boolean;
}): PaymentEscrowView {
  const isExpired = params.nowSec > params.deadlineSec;
  const canRelease = !params.settled && !isExpired && params.isPayeeDockedAtTarget;
  const canRefund = !params.settled && isExpired;

  let releaseDisabledReason: string | null = null;
  if (params.settled) releaseDisabledReason = "結算單已結案";
  else if (isExpired) releaseDisabledReason = "結算單已逾截止時間，僅可由付款方申請退款";
  else if (!params.isPayeeDockedAtTarget) releaseDisabledReason = "須先停泊於指定目標星球方能釋放託管 FUEL";

  let refundDisabledReason: string | null = null;
  if (params.settled) refundDisabledReason = "結算單已結案";
  else if (!isExpired) refundDisabledReason = "尚未逾截止時間（deadline），付款方暫不可退款";

  return {
    escrowId: params.escrowId,
    payer: params.payer,
    payee: params.payee,
    targetPlanetId: params.targetPlanetId,
    amountFuelWei: params.amountFuelWei,
    deadlineSec: params.deadlineSec,
    canRelease,
    canRefund,
    releaseDisabledReason,
    refundDisabledReason,
    disclaimer: "獨立結算單僅驗證停泊目標星球，不驗證鏈下履約內容。",
  };
}

// 5. Combat Loot / Salvage / Tow Modal Helpers (uses "耐久", zero "HP")
export interface CombatLootPreview {
  lootRatioBps: number; // clamp(winnerRem/winnerSent - loserRem/loserSent, 10%, 50%)
  lootRatioPct: string;
  minOneTruncationEnabled: boolean;
  summary: string;
}

export function previewCombatLoot(params: {
  winnerRemaining: number;
  winnerSent: number;
  loserRemaining: number;
  loserSent: number;
  minOneTruncationEnabled: boolean;
}): CombatLootPreview {
  const wRatio = params.winnerSent > 0 ? params.winnerRemaining / params.winnerSent : 0;
  const lRatio = params.loserSent > 0 ? params.loserRemaining / params.loserSent : 0;
  const raw = wRatio - lRatio;
  const clamped = Math.max(0.1, Math.min(0.5, raw));
  const lootRatioBps = Math.round(clamped * 10000);
  return {
    lootRatioBps,
    lootRatioPct: `${(lootRatioBps / 100).toFixed(1)}%`,
    minOneTruncationEnabled: params.minOneTruncationEnabled,
    summary: `預估全貨種掠奪比例 ${(lootRatioBps / 100).toFixed(1)}%（區間 10%–50%${params.minOneTruncationEnabled ? "，啟用 min(1) 截斷" : ""}）。`,
  };
}

export interface TowModalView {
  fleetId: bigint;
  needsTow: boolean;
  reason: string;
  destinationLabel: string;
  canDispatchTow: boolean;
}

export function buildTowModalView(params: {
  fleetId: bigint;
  durabilityPct: number;
  fuelWei: bigint;
  isDocked: boolean;
  nearestPortLabel: string;
}): TowModalView {
  const isCrippled = params.durabilityPct <= 20;
  const outOfFuel = params.fuelWei === 0n;
  const needsTow = !params.isDocked && (isCrippled || outOfFuel);
  const reason = params.isDocked
    ? "艦隊已停泊於星港，無須拖曳。"
    : isCrippled
      ? "艦隊耐久 ≤20% 已癱瘓，須拖曳回港維修。"
      : outOfFuel
        ? "艦隊深空斷油（FUEL 歸零），須拖曳回港補給。"
        : "艦隊耐久與燃料正常，可自行航行。";

  return {
    fleetId: params.fleetId,
    needsTow,
    reason,
    destinationLabel: params.nearestPortLabel,
    canDispatchTow: needsTow,
  };
}
