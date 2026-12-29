/**
 * Lastmoor v2.3.14 — Full 3-Circuit WASM ZK Prover Client (bb.js 6.1.0 + noir_js 1.0.0)
 * Supports all 3 Lastmoor circuits: spawn, move_abs, radar_evade.
 * Provides exact ABI input builders + fail-closed worker lifecycle with strict timeout.
 */

let workerInstance = null;
let reqSeq = 1;
const pending = new Map();

function ensureWorker() {
  if (typeof Worker === "undefined") {
    throw new Error("ZK_WASM_WORKER_UNAVAILABLE: current environment has no Web Worker support");
  }
  if (!workerInstance) {
    workerInstance = new Worker(new URL("./zk-wasm-worker.mjs", import.meta.url), { type: "module" });
    workerInstance.onmessage = (ev) => {
      const { id, ok, error, result } = ev.data || {};
      const entry = pending.get(id);
      if (!entry) return;
      pending.delete(id);
      clearTimeout(entry.timer);
      if (ok) entry.resolve(result);
      else entry.reject(new Error(error || "ZK_WORKER_PROVE_FAILED"));
    };
    workerInstance.onerror = (err) => {
      const msg = err?.message || "ZK_WORKER_CRASHED";
      for (const [, entry] of pending) {
        clearTimeout(entry.timer);
        entry.reject(new Error(msg));
      }
      pending.clear();
      workerInstance = null;
    };
  }
  return workerInstance;
}

export function resetZkWorker() {
  if (workerInstance) {
    try { workerInstance.terminate(); } catch {}
    workerInstance = null;
  }
  for (const [, entry] of pending) {
    clearTimeout(entry.timer);
    entry.reject(new Error("ZK_WORKER_RESET"));
  }
  pending.clear();
}

/**
 * Builds exact 8-parameter ABI input map for circuits/spawn/target/spawn.json.
 * Enforces Silentport 8^3 sector bounds: x,y,z in [32768, 32775], salt != 0.
 */
export const MAIN_SECTOR_ID = (4096n << 32n) | (4096n << 16n) | 4096n;

export function buildSpawnCircuitInputs({ coordHash, mainSectorId = MAIN_SECTOR_ID, player, chainId, coord, salt }) {
  if (!/^0x[0-9a-fA-F]{64}$/.test(String(coordHash || ""))) throw new Error("INVALID_SPAWN_COORD_HASH");
  if (!/^0x[0-9a-fA-F]{40}$/.test(String(player || ""))) throw new Error("INVALID_SPAWN_PLAYER");
  if (!/^0x[0-9a-fA-F]{64}$/.test(String(salt || "")) || BigInt(salt) === 0n) throw new Error("INVALID_SPAWN_SALT");
  if (!Array.isArray(coord) || coord.length !== 3) throw new Error("INVALID_SPAWN_COORD");
  for (const c of coord) {
    const n = Number(c);
    if (!Number.isInteger(n) || n < 32768 || n > 32775) {
      throw new Error(`SPAWN_COORD_OUTSIDE_SILENTPORT:${coord.join(",")}:must be in [32768,32775]`);
    }
  }
  return {
    coord_hash: coordHash,
    main_sector_id: String(BigInt(mainSectorId)),
    player: "0x" + BigInt(player).toString(16).padStart(64, "0"),
    chain_id: String(BigInt(chainId)),
    x: Number(coord[0]),
    y: Number(coord[1]),
    z: Number(coord[2]),
    salt,
  };
}

/**
 * Builds exact 16-parameter ABI input map for circuits/move_abs/target/move_abs.json.
 */
export function buildMoveAbsCircuitInputs({
  oldCoordHash,
  newCoordHash,
  newSectorId,
  absDelta,
  fleetId,
  moveNonce,
  fromCoord,
  oldSalt,
  toCoord,
  newSalt,
}) {
  if (!Array.isArray(fromCoord) || fromCoord.length !== 3) throw new Error("INVALID_FROM_COORD");
  if (!Array.isArray(toCoord) || toCoord.length !== 3) throw new Error("INVALID_TO_COORD");
  if (!Array.isArray(absDelta) || absDelta.length !== 3) throw new Error("INVALID_ABS_DELTA");
  if (!/^0x[0-9a-fA-F]{64}$/.test(String(oldCoordHash || ""))) throw new Error("INVALID_OLD_COORD_HASH");
  if (!/^0x[0-9a-fA-F]{64}$/.test(String(newCoordHash || ""))) throw new Error("INVALID_NEW_COORD_HASH");
  if (!/^0x[0-9a-fA-F]{64}$/.test(String(oldSalt || ""))) throw new Error("INVALID_OLD_SALT");
  if (!/^0x[0-9a-fA-F]{64}$/.test(String(newSalt || ""))) throw new Error("INVALID_NEW_SALT");

  return {
    old_coord_hash: oldCoordHash,
    new_coord_hash: newCoordHash,
    new_sector_id: String(BigInt(newSectorId)),
    abs_dx: Number(absDelta[0]),
    abs_dy: Number(absDelta[1]),
    abs_dz: Number(absDelta[2]),
    fleet_id: String(BigInt(fleetId)),
    move_nonce: Number(moveNonce),
    x1: Number(fromCoord[0]),
    y1: Number(fromCoord[1]),
    z1: Number(fromCoord[2]),
    salt1: oldSalt,
    x2: Number(toCoord[0]),
    y2: Number(toCoord[1]),
    z2: Number(toCoord[2]),
    salt2: newSalt,
  };
}

/**
 * Builds exact 10-parameter ABI input map for circuits/radar_evade/target/radar_evade.json.
 * Pre-checks strict Euclidean distance > radiusSq before invoking WASM prover!
 */
export function buildRadarEvadeCircuitInputs({ coordHash, scanCenter, radiusSq, challengeId, coord, salt }) {
  if (!/^0x[0-9a-fA-F]{64}$/.test(String(coordHash || ""))) throw new Error("INVALID_EVADE_COORD_HASH");
  if (!/^0x[0-9a-fA-F]{64}$/.test(String(salt || ""))) throw new Error("INVALID_EVADE_SALT");
  if (!Array.isArray(scanCenter) || scanCenter.length !== 3) throw new Error("INVALID_SCAN_CENTER");
  if (!Array.isArray(coord) || coord.length !== 3) throw new Error("INVALID_FLEET_COORD");
  const cid = BigInt(challengeId);
  if (cid <= 0n) throw new Error("INVALID_CHALLENGE_ID");
  const rSq = BigInt(radiusSq);
  const dx = BigInt(Math.abs(Number(coord[0]) - Number(scanCenter[0])));
  const dy = BigInt(Math.abs(Number(coord[1]) - Number(scanCenter[1])));
  const dz = BigInt(Math.abs(Number(coord[2]) - Number(scanCenter[2])));
  const distSq = dx * dx + dy * dy + dz * dz;
  if (distSq <= rSq) {
    throw new Error(`FLEET_INSIDE_SCAN_RADIUS:distSq=${distSq}<=radiusSq=${rSq}:無法規避，請改用逃脫或備戰`);
  }
  return {
    coord_hash: coordHash,
    cx: Number(scanCenter[0]),
    cy: Number(scanCenter[1]),
    cz: Number(scanCenter[2]),
    radius_sq: String(rSq),
    challenge_id: String(cid),
    x: Number(coord[0]),
    y: Number(coord[1]),
    z: Number(coord[2]),
    salt,
  };
}

/**
 * Generates a verified UltraHonk (evm) proof in a background Web Worker.
 * Fail-closed: terminates hung worker on timeout so UI never deadlocks.
 */
export async function proveCircuitWasm({ circuitName, inputs, timeoutMs = 120_000 }) {
  const w = ensureWorker();
  const id = reqSeq++;
  const baseUrl = typeof window !== "undefined" && window.location?.origin && window.location.origin !== "null"
    ? window.location.origin
    : "";

  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      resetZkWorker();
      reject(new Error(`PROVE_TIMEOUT:${circuitName}:${timeoutMs}ms`));
    }, timeoutMs);

    pending.set(id, { resolve, reject, timer });
    w.postMessage({ id, type: "PROVE", payload: { circuitName, inputs, baseUrl } });
  });
}
