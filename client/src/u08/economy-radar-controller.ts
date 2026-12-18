// U-08b: Economy Main Loop + Radar Quick-Flight Controller.
// Connects: Claim Starter -> Mint Pioneer -> Dock Main Planet -> Main Pool Claim ->
//           One-Click Unload -> REC Refine -> Radar Select -> Quick-Flight Estimate -> EIP-712 + WAL + ZK Launch -> Explore.

import type { Hex } from "viem";
import { calculateThreeAxisMove } from "../axis-calculator.ts";
import { formatFuel } from "./fuel-units.ts";
import { UnifiedEip712SaltSession } from "./deployments-config.ts";
import { PendingCoordWal } from "../u01/pending-wal.ts";
import type { Eip712TypedDataSigner } from "../u01/eip712-vault.ts";
import { buildNewbieOrbitView, quoteRec04Refining } from "../u04/economy-durability.ts";

export interface EconomyLoopSnapshot {
  fleetId: bigint;
  dockedPlanetId: bigint;
  boundFuelWei: bigint;
  tradableFuelWei: bigint;
  accountAgeDays: number;
  cumulativeClaimedFuelWei: bigint;
  currentYieldRateBps: number;
  fleetCargo: Array<{ resourceId: number; amount: bigint }>;
  hasCentrifugeOnPlanet: boolean;
  siliconBalance: bigint;
  rawFluidBalance: bigint;
}

export interface QuickFlightEstimate {
  from: { x: number; y: number; z: number };
  to: { x: number; y: number; z: number };
  distance: number;
  etaSeconds: number;
  fuelWei: bigint;
  fuelDisplay: string;
  xAxisBurn: string;
  yAxisBurn: string;
  zAxisBurn: string;
  canAffordFuel: boolean;
  disabledReasonZh: string;
}

export function estimateQuickFlight(params: {
  from: { x: number; y: number; z: number };
  to: { x: number; y: number; z: number };
  availableFuelWei: bigint;
  isSrsReady: boolean;
  isLocked?: boolean;
  lockReasonZh?: string;
}): QuickFlightEstimate {
  const calc = calculateThreeAxisMove(params.from, params.to);
  const fuelWei = BigInt(calc.fuelCostWei);
  const canAffordFuel = params.availableFuelWei >= fuelWei;
  let disabledReasonZh = "";
  if (params.isLocked) {
    disabledReasonZh = params.lockReasonZh || "艦隊處於鎖定狀態（交戰／封存／扣押），無法出航。";
  } else if (!params.isSrsReady) {
    disabledReasonZh = "ZK SRS 尚未預載完成，暫時無法執行 ZK 出航。";
  } else if (Number(calc.distance) === 0) {
    disabledReasonZh = "目標座標與目前座標相同，請在雷達上點選其他座標。";
  } else if (!canAffordFuel) {
    disabledReasonZh = `燃料不足：需 ${formatFuel(fuelWei)}，目前可用 ${formatFuel(params.availableFuelWei)}。`;
  }
  return {
    from: params.from,
    to: params.to,
    distance: Number(calc.distance),
    etaSeconds: Number(calc.travelTimeSec),
    fuelWei,
    fuelDisplay: formatFuel(fuelWei),
    xAxisBurn: calc.xAxisTokenHuman,
    yAxisBurn: calc.yAxisTokenHuman,
    zAxisBurn: calc.zAxisTokenHuman,
    canAffordFuel,
    disabledReasonZh,
  };
}

export interface EconomyLoopAdapters {
  claimStarterPack: () => Promise<Hex>;
  mintPioneerShip: (sectorId: number, coordHash: Hex) => Promise<{ txHash: Hex; fleetId: bigint }>;
  dockAtMainPlanet: (fleetId: bigint) => Promise<Hex>;
  startMainPool: (fleetId: bigint) => Promise<Hex>;
  claimMainPool: () => Promise<{ txHash: Hex; fuelWei: bigint; silicon: bigint; carbon: bigint }>;
  unloadCargo: (fleetId: bigint, planetId: bigint, resourceId: number, amount: bigint) => Promise<Hex>;
  executeRefine: (recipeId: number, batchCount: bigint) => Promise<Hex>;
  proveAndLaunchMove: (input: {
    fleetId: bigint;
    from: { x: number; y: number; z: number };
    to: { x: number; y: number; z: number };
    newSaltHex: Hex;
    newCoordHash: Hex;
  }) => Promise<Hex>;
  exploreChunk: (fleetId: bigint, x: number, y: number, z: number, saltHex: Hex) => Promise<{ txHash: Hex; chunkId: Hex }>;
  computeCoordHash: (x: number, y: number, z: number, saltHex: Hex) => Promise<Hex>;
}

/**
 * End-to-end verifiable U-08b journey runner:
 * Claim Starter -> Mint Pioneer (EIP-712 + WAL) -> Dock Main Planet -> Main Pool Claim ->
 * One-Click Unload -> REC Refine -> Radar Quick-Flight (EIP-712 + WAL + ZK) -> Explore.
 */
export async function runFullNewAccountEconomyAndRadarJourney(params: {
  signer: Eip712TypedDataSigner;
  chainId: number;
  wal: PendingCoordWal;
  saltSession: UnifiedEip712SaltSession;
  adapters: EconomyLoopAdapters;
  startCoord: { sectorId: number; x: number; y: number; z: number };
  radarTarget: { x: number; y: number; z: number };
}) {
  // 1. Claim Starter Pack (100 $FUEL bound)
  const claimTx = await params.adapters.claimStarterPack();

  // 2. Mint Pioneer with EIP-712 deterministic salt + WAL
  const mintSalt = await params.saltSession.deriveAndRecordWal({
    signer: params.signer,
    chainId: params.chainId,
    wal: params.wal,
    fleetId: 0n,
    nonce: 0n,
    action: "stealth_register",
    from: { x: 0, y: 0, z: 0 },
    to: params.startCoord,
    computeCoordHash: params.adapters.computeCoordHash,
  });
  const mintRes = await params.adapters.mintPioneerShip(
    params.startCoord.sectorId,
    mintSalt.coordHash as Hex
  );
  params.wal.markSubmitted(mintSalt.walEntry.id, mintRes.txHash);
  params.wal.markConfirmed(mintSalt.walEntry.id);

  // 3. Dock Main Planet + Start & Claim Main Pool + Check Newbie Orbit View
  const dockTx = await params.adapters.dockAtMainPlanet(mintRes.fleetId);
  const startPoolTx = await params.adapters.startMainPool(mintRes.fleetId);
  const claimPoolRes = await params.adapters.claimMainPool();
  const newbieView = buildNewbieOrbitView({
    accountAgeDays: 1,
    cumulativeClaimedFuelWei: claimPoolRes.fuelWei,
    currentYieldRateBps: 10_000,
    isDockedAtMainPlanet: true,
  });

  // 4. One-Click Unload Cargo (Silicon ID=1)
  const unloadTx = await params.adapters.unloadCargo(mintRes.fleetId, 1n, 1, claimPoolRes.silicon);

  // 5. REC-01 Refining (or REC-04 quote verification)
  const rec04Quote = quoteRec04Refining({
    amountWei: 10n,
    hasNeutronCentrifuge: true,
    siliconBalance: { boundWei: claimPoolRes.silicon, tradableWei: 0n },
  });
  const refineTx = await params.adapters.executeRefine(1, 1n);

  // 6. Radar Select Point -> Quick-Flight Estimate -> EIP-712 + WAL + ZK Launch
  const flightEst = estimateQuickFlight({
    from: params.startCoord,
    to: params.radarTarget,
    availableFuelWei: 80n * 10n ** 18n + claimPoolRes.fuelWei,
    isSrsReady: true,
  });
  if (flightEst.disabledReasonZh) {
    throw new Error(`Quick flight blocked: ${flightEst.disabledReasonZh}`);
  }
  const moveSalt = await params.saltSession.deriveAndRecordWal({
    signer: params.signer,
    chainId: params.chainId,
    wal: params.wal,
    fleetId: mintRes.fleetId,
    nonce: 1n,
    action: "move",
    from: params.startCoord,
    to: params.radarTarget,
    computeCoordHash: params.adapters.computeCoordHash,
  });
  const moveTx = await params.adapters.proveAndLaunchMove({
    fleetId: mintRes.fleetId,
    from: params.startCoord,
    to: params.radarTarget,
    newSaltHex: moveSalt.saltHex,
    newCoordHash: moveSalt.coordHash as Hex,
  });
  params.wal.markSubmitted(moveSalt.walEntry.id, moveTx);
  params.wal.markConfirmed(moveSalt.walEntry.id);

  // 7. Explore at new coordinates with matching coordHash salt
  const exploreRes = await params.adapters.exploreChunk(
    mintRes.fleetId,
    params.radarTarget.x,
    params.radarTarget.y,
    params.radarTarget.z,
    moveSalt.saltHex
  );

  return {
    claimTx,
    fleetId: mintRes.fleetId,
    dockTx,
    startPoolTx,
    claimPoolRes,
    newbieView,
    unloadTx,
    rec04Quote,
    refineTx,
    flightEst,
    moveTx,
    exploreRes,
    walConfirmedCount: params.wal.getAll().filter((e) => e.status === "confirmed").length,
  };
}
