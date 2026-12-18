// U-03: 5-Layer XY + Z-Slider Tactical Radar Model + Quick Flight Closed Loop
//       (Select Point -> Pending WAL -> UltraHonk WASM Worker ZK -> Broadcast -> Confirm)
//       + S-13b coordHash-Locked Exploration Workflow.

import { keccak256, encodePacked, type Hex } from "viem";
import { calculateThreeAxisMove, type ThreeAxisMoveEstimate } from "../axis-calculator.ts";
import { PendingCoordWal, type WalEntry } from "../u01/pending-wal.ts";
import { translateContractError } from "../u01/error-translator.ts";

export type RadarLayerId =
  | "sector_grid"
  | "public_planets"
  | "own_fleets"
  | "radar_signals"
  | "route_preview";

export interface RadarPoint3D {
  id: string;
  label: string;
  x: number;
  y: number;
  z: number;
  layer: RadarLayerId;
  meta?: Record<string, unknown>;
}

export interface RadarViewportState {
  centerX: number;
  centerY: number;
  zSlider: number;
  zSliceHalfBand: number;
  zoom: number;
  enabledLayers: Record<RadarLayerId, boolean>;
}

export function createDefaultRadarViewport(): RadarViewportState {
  return {
    centerX: 0,
    centerY: 0,
    zSlider: 0,
    zSliceHalfBand: 50,
    zoom: 1,
    enabledLayers: {
      sector_grid: true,
      public_planets: true,
      own_fleets: true,
      radar_signals: true,
      route_preview: true,
    },
  };
}

/**
 * Filters 3D radar entities by enabled 5 layers and Z-axis slider band `[zSlider - halfBand, zSlider + halfBand]`.
 */
export function filterRadarPoints(points: RadarPoint3D[], vp: RadarViewportState): RadarPoint3D[] {
  const zMin = vp.zSlider - vp.zSliceHalfBand;
  const zMax = vp.zSlider + vp.zSliceHalfBand;
  return points.filter((p) => {
    if (!vp.enabledLayers[p.layer]) return false;
    return p.z >= zMin && p.z <= zMax;
  });
}

export interface ZkWorkerProverLike {
  proveMove(input: {
    oldX: bigint;
    oldY: bigint;
    oldZ: bigint;
    oldSalt: Hex;
    newX: bigint;
    newY: bigint;
    newZ: bigint;
    newSalt: Hex;
  }): Promise<{ proof: Hex; publicInputs: Hex[]; targetCoordHash: Hex }>;
}

export interface ChainFlightBroadcasterLike {
  submitMoveProof(params: {
    fleetId: bigint;
    proof: Hex;
    publicInputs: Hex[];
    targetCoordHash: Hex;
  }): Promise<{ txHash: Hex; waitReceipt: () => Promise<{ status: "success" | "reverted" }> }>;
  exploreChunk?(params: {
    fleetId: bigint;
    x: number;
    y: number;
    z: number;
    salt: Hex;
  }): Promise<{ chunkId: Hex; txHash: Hex; lockedCoordHash: Hex }>;
  finalizeExplore?(params: {
    chunkId: Hex;
    beaconProof: Hex;
  }): Promise<{ spawned: boolean; planetId: bigint; planetCoordHash: Hex }>;
}

export type FlightStage = "selected" | "wal_written" | "zk_proved" | "broadcasted" | "confirmed" | "failed";

export interface QuickFlightResult {
  stages: FlightStage[];
  axisBurn: ThreeAxisMoveEstimate;
  walEntry: WalEntry;
  txHash: Hex;
  targetCoordHash: Hex;
}

export function computeLocalCoordCommitment(x: bigint, y: bigint, z: bigint, salt: Hex): Hex {
  return keccak256(encodePacked(["int32", "int32", "int32", "bytes32"], [Number(x), Number(y), Number(z), salt]));
}

export class RadarZkFlightLoop {
  private readonly wal: PendingCoordWal;
  private readonly prover: ZkWorkerProverLike;
  private readonly broadcaster: ChainFlightBroadcasterLike;

  constructor(wal: PendingCoordWal, prover: ZkWorkerProverLike, broadcaster: ChainFlightBroadcasterLike) {
    this.wal = wal;
    this.prover = prover;
    this.broadcaster = broadcaster;
  }

  /**
   * Closed-loop quick flight: Select Point -> WAL -> UltraHonk WASM Worker ZK -> Broadcast -> Confirm.
   */
  async executeQuickFlight(params: {
    fleetId: bigint;
    from: { x: bigint; y: bigint; z: bigint; salt: Hex };
    to: { x: bigint; y: bigint; z: bigint; salt: Hex };
    onStage?: (stage: FlightStage) => void;
  }): Promise<QuickFlightResult> {
    const stages: FlightStage[] = [];
    const emit = (s: FlightStage) => {
      stages.push(s);
      params.onStage?.(s);
    };

    // 1. Select point & preview axis burn
    const axisBurn = calculateThreeAxisMove(
      { x: params.from.x, y: params.from.y, z: params.from.z },
      { x: params.to.x, y: params.to.y, z: params.to.z }
    );
    const previewHash = computeLocalCoordCommitment(params.to.x, params.to.y, params.to.z, params.to.salt);
    emit("selected");

    // 2. Write-Ahead Log BEFORE ZK/broadcast
    const walEntry = this.wal.appendPending({
      fleetId: params.fleetId.toString(),
      action: "move",
      fromX: params.from.x.toString(),
      fromY: params.from.y.toString(),
      fromZ: params.from.z.toString(),
      toX: params.to.x.toString(),
      toY: params.to.y.toString(),
      toZ: params.to.z.toString(),
      salt: params.to.salt,
      targetCoordHash: previewHash,
    });
    emit("wal_written");

    try {
      // 3. UltraHonk WASM Worker ZK proof generation
      const zk = await this.prover.proveMove({
        oldX: params.from.x,
        oldY: params.from.y,
        oldZ: params.from.z,
        oldSalt: params.from.salt,
        newX: params.to.x,
        newY: params.to.y,
        newZ: params.to.z,
        newSalt: params.to.salt,
      });
      emit("zk_proved");

      // 4. Broadcast tx & mark WAL submitted
      const sent = await this.broadcaster.submitMoveProof({
        fleetId: params.fleetId,
        proof: zk.proof,
        publicInputs: zk.publicInputs,
        targetCoordHash: zk.targetCoordHash,
      });
      this.wal.markSubmitted(walEntry.id, sent.txHash);
      emit("broadcasted");

      // 5. Wait for on-chain confirmation & commit WAL
      const receipt = await sent.waitReceipt();
      if (receipt.status !== "success") {
        throw new Error("InvalidMoveProof");
      }
      const confirmedEntry = this.wal.markConfirmed(walEntry.id);
      emit("confirmed");

      return {
        stages,
        axisBurn,
        walEntry: confirmedEntry,
        txHash: sent.txHash,
        targetCoordHash: zk.targetCoordHash,
      };
    } catch (err) {
      const tr = translateContractError(err);
      this.wal.markReverted(walEntry.id, `${tr.titleZh}：${tr.reasonZh}`);
      emit("failed");
      throw err;
    }
  }

  /**
   * S-13b coordHash-locked exploration: commits chunk at current private coordHash and verifies
   * minted planet locks that exact coordHash without revealing plaintext coordinates.
   */
  async executeLockedExplore(params: {
    fleetId: bigint;
    x: number;
    y: number;
    z: number;
    salt: Hex;
    beaconProof: Hex;
  }): Promise<{ chunkId: Hex; spawned: boolean; planetId: bigint; lockedCoordHash: Hex }> {
    if (!this.broadcaster.exploreChunk || !this.broadcaster.finalizeExplore) {
      throw new Error("Exploration broadcaster methods not configured");
    }
    const committed = await this.broadcaster.exploreChunk({
      fleetId: params.fleetId,
      x: params.x,
      y: params.y,
      z: params.z,
      salt: params.salt,
    });
    const finalized = await this.broadcaster.finalizeExplore({
      chunkId: committed.chunkId,
      beaconProof: params.beaconProof,
    });
    if (finalized.spawned && finalized.planetCoordHash !== committed.lockedCoordHash) {
      throw new Error("CoordHashMismatch");
    }
    return {
      chunkId: committed.chunkId,
      spawned: finalized.spawned,
      planetId: finalized.planetId,
      lockedCoordHash: committed.lockedCoordHash,
    };
  }
}
