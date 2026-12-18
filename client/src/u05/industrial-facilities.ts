// U-05: Industrial Facilities Module
// - Public / Private Planet Coordinate Visibility Modal (explicitly warns: port permissions only, cannot hide on-chain plaintext anchor)
// - 3-Tier Pro Shipyard parameterized quotes strictly from on-chain contract views (ZERO frontend self-calculation)
// - Dismantle panel (<65% anti-arbitrage recovery ceiling, mineral 10% burn, FUEL tax to planet owner)
// - Progressive fleet maintenance (1-3: 1x, 4-7: 1.5x, 8-10: 2.5x) & Mothball Hangar (24h lock)

import type { Hex } from "viem";
import { translateContractError } from "../u01/error-translator.ts";

export interface CoordVisibilityModalView {
  planetId: bigint;
  currentlyPublic: boolean;
  targetPublic: boolean;
  canToggle: boolean;
  disabledReason: string | null;
  title: string;
  plaintextAnchorWarning: string;
  effects: string[];
}

export function buildCoordVisibilityModal(params: {
  planetId: bigint;
  isOwner: boolean;
  currentlyPublic: boolean;
  isListedOnPlanetMarket: boolean;
}): CoordVisibilityModalView {
  const targetPublic = !params.currentlyPublic;
  let canToggle = true;
  let disabledReason: string | null = null;

  if (!params.isOwner) {
    canToggle = false;
    disabledReason = "僅星球擁有者可切換座標公開狀態";
  } else if (params.currentlyPublic && params.isListedOnPlanetMarket) {
    canToggle = false;
    disabledReason = "星球目前於 PlanetMarket 掛單中，須先撤單始得切回隱密基地";
  }

  return {
    planetId: params.planetId,
    currentlyPublic: params.currentlyPublic,
    targetPublic,
    canToggle,
    disabledReason,
    title: targetPublic ? "切換為公開商港" : "切換為隱密基地",
    plaintextAnchorWarning:
      "注意：此開關僅控制商港權限（是否列入 GameLens、開放停泊與區域 Orderbook），無法隱藏鏈上已公開的明文錨點。",
    effects: targetPublic
      ? [
          "列入 GameLens 公開星球清單，允許他方搜尋與停泊。",
          "開放本星區域 Orderbook 交易（避開主星高稅）。",
          "開放於 PlanetMarket 非託管二級市場掛單出售。",
        ]
      : [
          "自 GameLens 公開商港清單移除，停止開放外部停泊與區域 Orderbook。",
          "既有工業設施與封存船庫保留，僅限星主自用。",
        ],
  };
}

/**
 * On-chain quote structs returned directly by ProShipyard / GameLens contracts.
 * Frontend MUST NEVER re-calculate tier discounts, upgrade deltas, or dismantle payouts locally.
 */
export interface OnChainShipyardTierQuote {
  planetId: bigint;
  currentLevel: 0 | 1 | 2 | 3;
  targetLevel: 1 | 2 | 3;
  discountBps: number; // e.g., 800 (8%), 2000 (20%), 3500 (35%) — replaces base discount, never stacks
  upgradeSiliconCostWei: bigint;
  upgradeFuelCostWei: bigint;
  maintenanceSiliconPer24hWei: bigint;
  maintenanceFuelPer24hWei: bigint;
}

export interface OnChainShipBuildQuote {
  planetId: bigint;
  shipClass: number;
  shipyardLevel: 0 | 1 | 2 | 3;
  appliedDiscountBps: number;
  siliconCostWei: bigint;
  fuelCostWei: bigint;
  crystalCostWei: bigint;
}

export interface OnChainDismantleQuote {
  fleetId: bigint;
  planetId: bigint;
  atProShipyard: boolean;
  siliconNetRecoveryWei: bigint;
  fuelNetRecoveryWei: bigint;
  mineralBurnTaxWei: bigint; // 10% mineral tax burned
  ownerFuelTaxWei: bigint; // FUEL dismantle tax paid to planet owner
  totalRecoveryRatioBps: number; // strictly < 6500 (<65% anti-arbitrage line)
}

export interface OnChainMaintenanceAndMothballView {
  activeFleetCount: number;
  mothballedFleetCount: number;
  progressiveMultiplierBps: number; // 10000 = 1.0x, 15000 = 1.5x, 25000 = 2.5x
  totalMaintenanceFuelPer24hWei: bigint;
  totalMaintenanceSiliconPer24hWei: bigint;
  mothballUnlockAtSec: number; // 0 if unlocked / not mothballed
}

export interface IndustrialChainAdapter {
  readShipyardTierQuote(planetId: bigint, targetLevel: 1 | 2 | 3): Promise<OnChainShipyardTierQuote>;
  readShipBuildQuote(planetId: bigint, shipClass: number): Promise<OnChainShipBuildQuote>;
  readDismantleQuote(fleetId: bigint, planetId: bigint): Promise<OnChainDismantleQuote>;
  readMaintenanceAndMothball(owner: Hex, fleetId: bigint): Promise<OnChainMaintenanceAndMothballView>;
  buildOrUpgradeShipyard(planetId: bigint, targetLevel: 1 | 2 | 3): Promise<{ txHash: Hex }>;
  buildShipAtShipyard(planetId: bigint, shipClass: number): Promise<{ txHash: Hex; fleetId: bigint }>;
  dismantleShip(fleetId: bigint, planetId: bigint): Promise<{ txHash: Hex }>;
  mothballFleet(fleetId: bigint, planetId: bigint): Promise<{ txHash: Hex; unlockAtSec: number }>;
  unmothballFleet(fleetId: bigint): Promise<{ txHash: Hex }>;
}

export interface ShipyardTierPanelView {
  quote: OnChainShipyardTierQuote;
  discountLabel: string;
  nonStackingNotice: string;
}

export interface DismantlePanelView {
  quote: OnChainDismantleQuote;
  recoveryRatioPct: string;
  withinAntiArbitrageCap: boolean;
  warningText: string;
}

export interface MothballPanelView {
  view: OnChainMaintenanceAndMothballView;
  multiplierLabel: string;
  canUnmothball: boolean;
  lockRemainingHours: number;
  disabledReason: string | null;
}

export class IndustrialFacilitiesController {
  private readonly chain: IndustrialChainAdapter;

  constructor(chain: IndustrialChainAdapter) {
    this.chain = chain;
  }

  /**
   * Fetches parameterized tier upgrade quote directly from contract (zero local math).
   */
  async getShipyardTierPanel(planetId: bigint, targetLevel: 1 | 2 | 3): Promise<ShipyardTierPanelView> {
    const quote = await this.chain.readShipyardTierQuote(planetId, targetLevel);
    return {
      quote,
      discountLabel: `Lv.${quote.targetLevel} 造船折扣 ${(quote.discountBps / 100).toFixed(1)}%`,
      nonStackingNotice: "各等級折扣為明文取代關係，絕不疊加，確保拆船回收嚴格低於原價 65%。",
    };
  }

  /**
   * Fetches ship build quote directly from contract (zero local math).
   */
  async getShipBuildQuote(planetId: bigint, shipClass: number): Promise<OnChainShipBuildQuote> {
    return this.chain.readShipBuildQuote(planetId, shipClass);
  }

  /**
   * Fetches dismantle payout quote directly from contract and verifies <65% ceiling.
   */
  async getDismantlePanel(fleetId: bigint, planetId: bigint): Promise<DismantlePanelView> {
    const quote = await this.chain.readDismantleQuote(fleetId, planetId);
    const withinAntiArbitrageCap = quote.totalRecoveryRatioBps < 6500;
    return {
      quote,
      recoveryRatioPct: `${(quote.totalRecoveryRatioBps / 100).toFixed(2)}%`,
      withinAntiArbitrageCap,
      warningText: quote.atProShipyard
        ? "專業船廠拆船：礦物 10% 稅燃燒銷毀，FUEL 拆船稅撥付星主，總回收嚴格低於原價 65%。"
        : "一般／深空拆船回收率極低，建議停泊至專業船廠星球執行拆解。",
    };
  }

  /**
   * Formats progressive maintenance multiplier and 24h mothball hangar lock directly from contract view.
   */
  async getMothballPanel(owner: Hex, fleetId: bigint, nowSec: number): Promise<MothballPanelView> {
    const view = await this.chain.readMaintenanceAndMothball(owner, fleetId);
    const lockRemainingSec = Math.max(0, view.mothballUnlockAtSec - nowSec);
    const lockRemainingHours = Math.round((lockRemainingSec / 3600) * 10) / 10;
    const canUnmothball = lockRemainingSec === 0;
    return {
      view,
      multiplierLabel: `${(view.progressiveMultiplierBps / 10000).toFixed(1)}x（活躍艦隊 ${view.activeFleetCount} 艘，封存 ${view.mothballedFleetCount} 艘）`,
      canUnmothball,
      lockRemainingHours,
      disabledReason: canUnmothball
        ? null
        : `封存船庫 24 小時鎖定期尚未屆滿（剩餘 ${lockRemainingHours} 小時），目前無法解封。`,
    };
  }

  /**
   * Full industrial lifecycle helper with unified zh-Hant error translation.
   */
  async executeIndustrialAction<T>(fn: () => Promise<T>): Promise<T> {
    try {
      return await fn();
    } catch (err) {
      const translated = translateContractError(err);
      throw new Error(translated.reasonZh);
    }
  }
}
