// U-08c: Unified Button Disabled Conditions & Plain-Chinese Blocking Reasons
// Covers Shipyard (Lv.1-3, Build, Dismantle, Mothball), Coord Visibility,
// Orderbook (Place/Fill), Ship Market (List/Buy), and PlanetMarket (List/Buy).

import { formatFuel } from "./fuel-units.ts";

export interface ActionGuardResult {
  disabled: boolean;
  reasonZh: string;
}

const OK: ActionGuardResult = { disabled: false, reasonZh: "" };
function block(reasonZh: string): ActionGuardResult {
  return { disabled: true, reasonZh };
}

export function guardCoordVisibilityToggle(ctx: {
  isConnected: boolean;
  isPlanetOwner: boolean;
  hasActivePlanetListing: boolean;
  targetPublic: boolean;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isPlanetOwner) return block("權限不足：只有星球 NFT 擁有者可切換公開星球／隱藏星球。");
  if (!ctx.targetPublic && ctx.hasActivePlanetListing) {
    return block("星球掛單期間禁止切回隱藏星球，請先撤銷 PlanetMarket 掛單。");
  }
  return OK;
}

export function guardShipyardBuildOrUpgrade(ctx: {
  isConnected: boolean;
  isPlanetOwner: boolean;
  currentTier: number;
  targetTier: number;
  siliconAvail: bigint;
  siliconRequired: bigint;
  fuelAvailWei: bigint;
  fuelRequiredWei: bigint;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isPlanetOwner) return block("權限不足：專業船廠僅限於自有星球建造或升級。");
  if (ctx.targetTier < 1 || ctx.targetTier > 3) return block("船廠等級須介於 Lv.1 至 Lv.3。");
  if (ctx.targetTier <= ctx.currentTier) {
    return block(`目前船廠已達 Lv.${ctx.currentTier}，請選擇更高等級進行差額升級。`);
  }
  if (ctx.siliconAvail < ctx.siliconRequired) {
    return block(`材料不足：需 ${ctx.siliconRequired} 矽鐵，目前僅有 ${ctx.siliconAvail}。`);
  }
  if (ctx.fuelAvailWei < ctx.fuelRequiredWei) {
    return block(`燃料不足：需 ${formatFuel(ctx.fuelRequiredWei)}，目前僅有 ${formatFuel(ctx.fuelAvailWei)}。`);
  }
  return OK;
}

export function guardShipyardBuildShip(ctx: {
  isConnected: boolean;
  shipyardTier: number;
  isDockedAtShipyard: boolean;
  fleetShipCount: number;
  materialsSufficient: boolean;
  missingMaterialDesc?: string;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (ctx.shipyardTier <= 0) return block("該星球尚未建造專業船廠，無法量產造船。");
  if (!ctx.isDockedAtShipyard) return block("艦隊尚未停泊於船廠星球，無法造船入編。");
  if (ctx.fleetShipCount >= 10) return block("艦隊已達 10 艘編制上限，請先拆編或新建艦隊。");
  if (!ctx.materialsSufficient) {
    return block(`造船材料不足：${ctx.missingMaterialDesc || "請補足矽鐵／合金／$FUEL"}。`);
  }
  return OK;
}

export function guardDismantleShip(ctx: {
  isConnected: boolean;
  isFleetOwner: boolean;
  isDocked: boolean;
  isPioneer: boolean;
  isBoundFirstPurchase: boolean;
  isListed: boolean;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isFleetOwner) return block("權限不足：僅艦隊擁有者可執行拆船。");
  if (!ctx.isDocked) return block("艦隊須停泊於星球或船廠方可拆解船隻。");
  if (ctx.isPioneer) return block("開拓者號為靈魂綁定新手艦，禁止拆解。");
  if (ctx.isBoundFirstPurchase) return block("首購綁定船（Bound）禁止拆解防套利。");
  if (ctx.isListed) return block("該艦隻（unitId）正於市場掛單鎖定中，請先撤單再拆解。");
  return OK;
}

export function guardMothballFleet(ctx: {
  isConnected: boolean;
  isFleetOwner: boolean;
  isMothballed: boolean;
  isLockedOrInTransit: boolean;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isFleetOwner) return block("權限不足：僅艦隊擁有者可封存艦隊。");
  if (ctx.isMothballed) return block("該艦隊已處於停機封存中，免計累進維護費。");
  if (ctx.isLockedOrInTransit) return block("航行中或交戰／扣押鎖定艦隊無法封存。");
  return OK;
}

export function guardUnmothballFleet(ctx: {
  isConnected: boolean;
  isFleetOwner: boolean;
  isMothballed: boolean;
  remainingLockSec: number;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isFleetOwner) return block("權限不足：僅艦隊擁有者可解封艦隊。");
  if (!ctx.isMothballed) return block("該艦隊尚未封存。");
  if (ctx.remainingLockSec > 0) {
    const hrs = Math.ceil(ctx.remainingLockSec / 3600);
    return block(`封存鎖定期未滿 24 小時（尚餘約 ${hrs} 小時），暫時無法解封。`);
  }
  return OK;
}

export function guardOrderbookPlace(ctx: {
  isConnected: boolean;
  isPlanetPublic: boolean;
  infraLevel: number;
  amount: bigint;
  resourceAvail: bigint;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isPlanetPublic) return block("此星球為隱藏星球（未公開），不開放區域 Orderbook 掛單。");
  if (ctx.infraLevel < 1) return block("星球基建等級為 Lv.0（每日配額 0），請先升級至 Lv.1 以上。");
  if (ctx.amount < 5n) return block("掛單數量低於防塵埃最小成交門檻（5 單位）。");
  if (ctx.resourceAvail < ctx.amount) {
    return block(`資源餘額不足：欲掛單 ${ctx.amount}，目前錢包僅有 ${ctx.resourceAvail}。`);
  }
  return OK;
}

export function guardOrderbookFill(ctx: {
  isConnected: boolean;
  isPlanetPublic: boolean;
  fillAmount: bigint;
  remainingAmount: bigint;
  buyerFuelWei: bigint;
  totalCostWei: bigint;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isPlanetPublic) return block("此星球為隱藏星球（未公開），無法於區域 Orderbook 吃單。");
  if (ctx.fillAmount < 5n) return block("吃單數量低於防塵埃下限（須 >= 5 單位）。");
  if (ctx.fillAmount > ctx.remainingAmount) {
    return block(`吃單數量超過掛單剩餘量（剩餘 ${ctx.remainingAmount}）。`);
  }
  if (ctx.buyerFuelWei < ctx.totalCostWei) {
    return block(`$FUEL 餘額不足：含稅總價 ${formatFuel(ctx.totalCostWei)}，目前僅有 ${formatFuel(ctx.buyerFuelWei)}。`);
  }
  return OK;
}

export function guardShipMarketList(ctx: {
  isConnected: boolean;
  isFleetOwner: boolean;
  isPioneer: boolean;
  isBoundFirstPurchase: boolean;
  isScrapped: boolean;
  isAlreadyListed: boolean;
  priceFuelWei: bigint;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isFleetOwner) return block("權限不足：僅艦隊擁有者可掛單出售船艦。");
  if (ctx.isPioneer) return block("開拓者號為靈魂綁定新手艦，不可交易。");
  if (ctx.isBoundFirstPurchase) return block("首購綁定船不可掛單轉移。");
  if (ctx.isScrapped) return block("此船已達維修上限強制報廢，禁止掛單（請改走拆船回收）。");
  if (ctx.isAlreadyListed) return block("此船隻 unitId 已處於掛單鎖定中，禁止重複掛單。");
  if (ctx.priceFuelWei <= 0n) return block("請輸入大於 0 的 $FUEL 售價。");
  return OK;
}

export function guardShipMarketBuy(ctx: {
  isConnected: boolean;
  isListingActive: boolean;
  isSelfListing: boolean;
  buyerFuelWei: bigint;
  priceFuelWei: bigint;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isListingActive) return block("該船艦掛單已成交或已撤銷。");
  if (ctx.isSelfListing) return block("不可購買自己掛出的船艦掛單。");
  if (ctx.buyerFuelWei < ctx.priceFuelWei) {
    return block(`$FUEL 餘額不足：需 ${formatFuel(ctx.priceFuelWei)}，目前僅有 ${formatFuel(ctx.buyerFuelWei)}。`);
  }
  return OK;
}

export function guardPlanetMarketList(ctx: {
  isConnected: boolean;
  planetId: bigint;
  isPlanetOwner: boolean;
  isPlanetCoordsPublic: boolean;
  priceFuelWei: bigint;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (ctx.planetId === 1n) return block("主星（Planet #1）為公共星域，永久禁止掛單出售。");
  if (!ctx.isPlanetOwner) return block("權限不足：只有星球 NFT 擁有者可掛單出售。");
  if (!ctx.isPlanetCoordsPublic) {
    return block("星球尚未公開（隱藏星球禁掛）：請先於「工業船廠」切換為公開星球再掛單。");
  }
  if (ctx.priceFuelWei <= 0n) return block("請輸入大於 0 的 $FUEL 售價。");
  return OK;
}

export function guardPlanetMarketBuy(ctx: {
  isConnected: boolean;
  isListingValid: boolean;
  isPlanetCoordsPublic: boolean;
  actualShipyardLevel: number;
  minShipyardLevel: number;
  buyerFuelWei: bigint;
  priceFuelWei: bigint;
}): ActionGuardResult {
  if (!ctx.isConnected) return block("請先連線錢包。");
  if (!ctx.isListingValid) return block("掛單已失效（賣家已易主或撤銷授權），可點選清理殭屍單。");
  if (!ctx.isPlanetCoordsPublic) return block("星球目前非公開狀態，無法成交。");
  if (ctx.actualShipyardLevel < ctx.minShipyardLevel) {
    return block(`船廠等級不足（目前 Lv.${ctx.actualShipyardLevel} < 要求 Lv.${ctx.minShipyardLevel}），防搶跑拆空殼保護已阻擋。`);
  }
  if (ctx.buyerFuelWei < ctx.priceFuelWei) {
    return block(`$FUEL 餘額不足：需 ${formatFuel(ctx.priceFuelWei)}，目前僅有 ${formatFuel(ctx.buyerFuelWei)}。`);
  }
  return OK;
}
