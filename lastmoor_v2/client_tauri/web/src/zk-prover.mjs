/**
 * Lastmoor v2.3.12 — WASM ZK Prover Client (move_abs wired; spawn/radar_evade worker-ready)
 * Provides fail-closed circuit input builders + worker lifecycle with strict timeout.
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
      const { id, ok, error, ...rest } = ev.data || {};
      const entry = pending.get(id);
      if (!entry) return;
      pending.delete(id);
      clearTimeout(entry.timer);
      if (ok) entry.resolve(rest);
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
 * Generates a verified UltraHonk (keccak) proof in a background Web Worker.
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
    w.postMessage({ id, circuitName, inputs, baseUrl });
  });
}
