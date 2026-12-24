// Lastmoor v2.0 — Ticket 3.4: Background Radar Daemon (Single-Responsibility radarDelegate)
import crypto from "node:crypto";

/**
 * Generates an isolated secp256k1 hot key strictly scoped to `CombatRadar.respondRadarPing`.
 */
export function generateRadarDelegateKey() {
  const privKey = crypto.randomBytes(32).toString("hex");
  const pseudoAddress = "0x" + crypto.createHash("sha256").update(privKey).digest("hex").slice(0, 40);
  return {
    privateKeyHex: `0x${privKey}`,
    delegateAddress: pseudoAddress,
    scope: "respondRadarPing-only",
  };
}

/**
 * Handles a `RadarChallengeCreated` event by checking distance locally, invoking the native `bb`
 * prover sidecar when outside `radiusSq`, and submitting `respondRadarPing`.
 */
export async function handleRadarChallengeEvent({ event, fleetSecret, proveRadarEvade, submitRespondRadarPing }) {
  const dx = BigInt(Math.abs(fleetSecret.x - event.scanCenter[0]));
  const dy = BigInt(Math.abs(fleetSecret.y - event.scanCenter[1]));
  const dz = BigInt(Math.abs(fleetSecret.z - event.scanCenter[2]));
  const distSq = dx * dx + dy * dy + dz * dz;

  if (distSq <= BigInt(event.radiusSq)) {
    return { status: "IN_RANGE_CANNOT_EVADE", distSq: distSq.toString() };
  }

  const proofResult = await proveRadarEvade({
    coord_hash: fleetSecret.coordHash,
    cx: event.scanCenter[0],
    cy: event.scanCenter[1],
    cz: event.scanCenter[2],
    radius_sq: event.radiusSq,
    x: fleetSecret.x,
    y: fleetSecret.y,
    z: fleetSecret.z,
    salt: fleetSecret.salt,
  });

  const txHash = await submitRespondRadarPing(event.challengeId, proofResult.proofHex);
  return { status: "EVADED", txHash, elapsedMs: proofResult.elapsedMs };
}
