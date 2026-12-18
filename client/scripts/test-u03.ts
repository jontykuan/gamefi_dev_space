import assert from "node:assert/strict";
import type { Hex } from "viem";
import type { KeyValueStorageLike } from "../src/salt-vault.ts";
import { PendingCoordWal } from "../src/u01/pending-wal.ts";
import {
  createDefaultRadarViewport,
  filterRadarPoints,
  computeLocalCoordCommitment,
  RadarZkFlightLoop,
  type RadarPoint3D,
} from "../src/u03/radar-zk-loop.ts";

class MemoryStorage implements KeyValueStorageLike {
  private map = new Map<string, string>();
  get length() { return this.map.size; }
  key(i: number) { return [...this.map.keys()][i] ?? null; }
  getItem(k: string) { return this.map.get(k) ?? null; }
  setItem(k: string, v: string) { this.map.set(k, v); }
  removeItem(k: string) { this.map.delete(k); }
}

async function main() {
  // 1. 5-layer XY + Z-slider filtering
  const vp = createDefaultRadarViewport();
  vp.zSlider = 100;
  vp.zSliceHalfBand = 25; // [75, 125]
  const points: RadarPoint3D[] = [
    { id: "grid_0", label: "主星扇區", x: 0, y: 0, z: 100, layer: "sector_grid" },
    { id: "p_2", label: "商港 #2", x: 50, y: 20, z: 110, layer: "public_planets" },
    { id: "f_1", label: "開拓者 #1", x: 12, y: -8, z: 95, layer: "own_fleets" },
    { id: "sig_9", label: "雷達訊號", x: 80, y: 40, z: 120, layer: "radar_signals" },
    { id: "rt_1", label: "目標航點", x: 90, y: 50, z: 100, layer: "route_preview" },
    { id: "far_z", label: "高空外層星", x: 10, y: 10, z: 400, layer: "public_planets" },
  ];
  assert.equal(filterRadarPoints(points, vp).length, 5, "Z-slider must exclude z=400");
  vp.enabledLayers.radar_signals = false;
  assert.equal(filterRadarPoints(points, vp).length, 4, "disabling radar_signals layer filters it out");

  // 2. Closed-loop quick flight: Select -> WAL -> ZK Worker -> Broadcast -> Confirm
  const storage = new MemoryStorage();
  const wal = new PendingCoordWal(storage);
  const oldSalt = ("0x00" + "11".repeat(31)) as Hex;
  const newSalt = ("0x00" + "22".repeat(31)) as Hex;
  const expectedHash = computeLocalCoordCommitment(120n, -40n, 100n, newSalt);

  const loop = new RadarZkFlightLoop(
    wal,
    {
      async proveMove(inp) {
        // Verify WAL was already persisted BEFORE ZK proving started!
        assert.equal(wal.getUnresolved().length, 1, "WAL must exist before ZK worker runs");
        return {
          proof: "0xdeadbeef" as Hex,
          publicInputs: [expectedHash],
          targetCoordHash: computeLocalCoordCommitment(inp.newX, inp.newY, inp.newZ, inp.newSalt),
        };
      },
    },
    {
      async submitMoveProof({ targetCoordHash }) {
        assert.equal(targetCoordHash, expectedHash);
        return {
          txHash: ("0x" + "aa".repeat(32)) as Hex,
          async waitReceipt() {
            return { status: "success" };
          },
        };
      },
      async exploreChunk({ x, y, z, salt }) {
        const lockedCoordHash = computeLocalCoordCommitment(BigInt(x), BigInt(y), BigInt(z), salt);
        return {
          chunkId: ("0x" + "bb".repeat(32)) as Hex,
          txHash: ("0x" + "cc".repeat(32)) as Hex,
          lockedCoordHash,
        };
      },
      async finalizeExplore() {
        return {
          spawned: true,
          planetId: 7n,
          planetCoordHash: expectedHash,
        };
      },
    }
  );

  const res = await loop.executeQuickFlight({
    fleetId: 1n,
    from: { x: 0n, y: 0n, z: 0n, salt: oldSalt },
    to: { x: 120n, y: -40n, z: 100n, salt: newSalt },
  });
  assert.deepEqual(res.stages, ["selected", "wal_written", "zk_proved", "broadcasted", "confirmed"]);
  assert.equal(res.walEntry.status, "confirmed");
  assert.equal(wal.getUnresolved().length, 0);

  // 3. S-13b coordHash-locked exploration verification
  const exp = await loop.executeLockedExplore({
    fleetId: 1n,
    x: 120,
    y: -40,
    z: 100,
    salt: newSalt,
    beaconProof: "0x1234" as Hex,
  });
  assert.equal(exp.spawned, true);
  assert.equal(exp.planetId, 7n);
  assert.equal(exp.lockedCoordHash, expectedHash);

  console.log("U-03 PASS: 5-layer XY+Z radar, Select->WAL->ZK->Broadcast->Confirm closed loop, and coordHash-locked exploration verified.");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
