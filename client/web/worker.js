import { initProver, generateMoveProof } from "../src/move-prover.ts";

let proverHandle = null;
let initPromise = null;

self.onmessage = async (e) => {
  const msg = e.data || {};
  try {
    if (msg.type === "init") {
      if (!initPromise) {
        initPromise = (async () => {
          const res = await fetch(msg.circuitUrl || "../artifacts/move_circuit.json");
          if (!res.ok) {
            throw new Error(`Failed to fetch circuit artifact: HTTP ${res.status}`);
          }
          const circuitJson = await res.json();
          const threads = self.crossOriginIsolated ? undefined : 1;
          proverHandle = await initProver(circuitJson, { threads });
          return proverHandle;
        })().catch((err) => {
          initPromise = null;
          proverHandle = null;
          throw err;
        });
      }
      const handle = await initPromise;
      self.postMessage({ type: "ready", initMs: handle.initMs });
      return;
    }

    if (msg.type === "prove") {
      if (!proverHandle) {
        throw new Error("SRS / prover not initialized yet; connect wallet first.");
      }
      const p = msg.payload;
      const result = await generateMoveProof(proverHandle, {
        expectedOldCoordHash: p.expectedOldCoordHash,
        ...(p.sectorId !== undefined && p.sectorId !== "" ? { sectorId: BigInt(p.sectorId) } : {}),
        oldNonce: BigInt(p.oldNonce),
        oldX: BigInt(p.oldX),
        oldY: BigInt(p.oldY),
        oldZ: BigInt(p.oldZ),
        oldSalt: BigInt(p.oldSalt),
        newX: BigInt(p.newX),
        newY: BigInt(p.newY),
        newZ: BigInt(p.newZ),
        newSalt: BigInt(p.newSalt),
      });
      self.postMessage({
        type: "proof",
        reqId: msg.reqId,
        requestId: msg.requestId ?? msg.reqId,
        proofHex: result.proofHex,
        newCoordHash: result.newCoordHash,
        targetSectorId: result.targetSectorId.toString(),
        dx: result.dx.toString(),
        dy: result.dy.toString(),
        dz: result.dz.toString(),
        distSq: result.distSq.toString(),
        publicInputs: result.publicInputs,
        witnessMs: result.witnessMs,
        proveMs: result.proveMs,
        totalMs: result.totalMs,
      });
      return;
    }

    throw new Error(`Unknown worker message type: ${String(msg.type)}`);
  } catch (err) {
    self.postMessage({
      type: "error",
      reqId: msg.reqId,
      requestId: msg.requestId ?? msg.reqId,
      stage: msg.type || "unknown",
      message: err instanceof Error ? err.message : String(err),
    });
  }
};
