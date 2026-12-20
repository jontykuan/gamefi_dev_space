import { BackendType, Barretenberg, UltraHonkBackend } from "@aztec-foundation/bb.js";
import { Noir } from "@noir-lang/noir_js";

export const OFFSET_2_31 = 2147483648n;
export const SECTOR_WIDTH = 20000n;
export const SECTOR_PRIME_X = 73856093n;
export const SECTOR_PRIME_Y = 19349663n;
export const SECTOR_PRIME_Z = 83492791n;
export const SECTOR_ID_MOD = 999999999n;
export const SECTOR_HALF_SPAN = 10000n;
export const SECTOR_MIN = OFFSET_2_31 - SECTOR_HALF_SPAN; // 2147473648n
export const SECTOR_MAX = OFFSET_2_31 + SECTOR_HALF_SPAN; // 2147493648n

/**
 * S-29a canonical sectorId formula matching FleetStateMachine.computeSectorId and Noir move_circuit.
 * Silent Harbor (0, 0, 0) -> 829804551n.
 */
export function computeSectorId(x: number | bigint, y: number | bigint, z: number | bigint): bigint {
  const sx = (BigInt(x) + OFFSET_2_31) / SECTOR_WIDTH;
  const sy = (BigInt(y) + OFFSET_2_31) / SECTOR_WIDTH;
  const sz = (BigInt(z) + OFFSET_2_31) / SECTOR_WIDTH;
  return 1n + ((sx * SECTOR_PRIME_X + sy * SECTOR_PRIME_Y + sz * SECTOR_PRIME_Z) % SECTOR_ID_MOD);
}

export interface ProverHandle {
  api: Barretenberg;
  noir: Noir;
  backend: UltraHonkBackend;
  initMs: number;
}

export interface MoveProofInput {
  expectedOldCoordHash: `0x${string}`;
  sectorId?: bigint;
  oldNonce: bigint;
  oldX: number | bigint;
  oldY: number | bigint;
  oldZ: number | bigint;
  oldSalt: string | bigint;
  newX: number | bigint;
  newY: number | bigint;
  newZ: number | bigint;
  newSalt: string | bigint;
}

export interface MoveProofResult {
  proofHex: `0x${string}`;
  newCoordHash: `0x${string}`;
  targetSectorId: bigint;
  dx: bigint;
  dy: bigint;
  dz: bigint;
  distSq: bigint;
  publicInputs: string[];
  witnessMs: number;
  proveMs: number;
  totalMs: number;
}

function absDiff(a: bigint, b: bigint): bigint {
  return a >= b ? a - b : b - a;
}

export function toBe32(value: bigint | number | string): Uint8Array {
  const bytes = new Uint8Array(32);
  let v = BigInt(value);
  if (v < 0n) {
    throw new Error(`Negative field element not allowed: ${value}`);
  }
  for (let i = 31; i >= 0; i--) {
    bytes[i] = Number(v & 0xffn);
    v >>= 8n;
  }
  return bytes;
}

export function bytesToHex(bytes: Uint8Array): `0x${string}` {
  let hex = "0x";
  for (let i = 0; i < bytes.length; i++) {
    hex += bytes[i].toString(16).padStart(2, "0");
  }
  return hex as `0x${string}`;
}

export async function computeCoordHash(
  api: Barretenberg,
  x: number | bigint,
  y: number | bigint,
  z: number | bigint,
  salt: string | bigint
): Promise<`0x${string}`> {
  const ox = BigInt(x) + OFFSET_2_31;
  const oy = BigInt(y) + OFFSET_2_31;
  const oz = BigInt(z) + OFFSET_2_31;
  const res = await api.poseidon2Permutation({
    inputs: [toBe32(ox), toBe32(oy), toBe32(oz), toBe32(salt)],
  });
  return bytesToHex(res.outputs[0]);
}

export async function initProver(
  circuitJson: Record<string, unknown>,
  options: { threads?: number } = {}
): Promise<ProverHandle> {
  const t0 = performance.now();
  const bbOpts: Record<string, unknown> = { backend: BackendType.Wasm };
  if (typeof options.threads === "number") {
    bbOpts.threads = options.threads;
  }
  const api = await Barretenberg.new(bbOpts as never);
  const noir = new Noir(circuitJson as never);
  const backend = new UltraHonkBackend((circuitJson as { bytecode: string }).bytecode, api);
  // Preload SRS / verification key during initialization so proving is warm.
  await backend.getVerificationKey({ verifierTarget: "evm" });
  const initMs = Number((performance.now() - t0).toFixed(1));
  return { api, noir, backend, initMs };
}

export async function generateMoveProof(
  handle: ProverHandle,
  input: MoveProofInput
): Promise<MoveProofResult> {
  const tStart = performance.now();
  const oldCoordHash = await computeCoordHash(
    handle.api,
    input.oldX,
    input.oldY,
    input.oldZ,
    input.oldSalt
  );
  if (oldCoordHash.toLowerCase() !== input.expectedOldCoordHash.toLowerCase()) {
    throw new Error(
      `Local old coordinates/salt Poseidon2 (${oldCoordHash}) do not match on-chain FleetInfo.coordHash (${input.expectedOldCoordHash}).`
    );
  }

  const newCoordHash = await computeCoordHash(
    handle.api,
    input.newX,
    input.newY,
    input.newZ,
    input.newSalt
  );

  const oldXOff = BigInt(input.oldX) + OFFSET_2_31;
  const oldYOff = BigInt(input.oldY) + OFFSET_2_31;
  const oldZOff = BigInt(input.oldZ) + OFFSET_2_31;
  const newXOff = BigInt(input.newX) + OFFSET_2_31;
  const newYOff = BigInt(input.newY) + OFFSET_2_31;
  const newZOff = BigInt(input.newZ) + OFFSET_2_31;

  const dx = absDiff(newXOff, oldXOff);
  const dy = absDiff(newYOff, oldYOff);
  const dz = absDiff(newZOff, oldZOff);
  const distSq = dx * dx + dy * dy + dz * dz;

  const derivedSectorId = computeSectorId(input.newX, input.newY, input.newZ);
  if (input.sectorId !== undefined && BigInt(input.sectorId) !== derivedSectorId) {
    throw new Error(
      `Target sectorId (${input.sectorId.toString()}) does not match S-29a derived sectorId (${derivedSectorId.toString()}) for (${input.newX}, ${input.newY}, ${input.newZ}).`
    );
  }
  const newNonce = input.oldNonce + 1n;
  const tWit0 = performance.now();
  const { witness } = await handle.noir.execute({
    old_coord_hash: oldCoordHash,
    new_coord_hash: newCoordHash,
    target_sector_id: derivedSectorId.toString(),
    sector_min: SECTOR_MIN.toString(),
    sector_max: SECTOR_MAX.toString(),
    dx: dx.toString(),
    dy: dy.toString(),
    dz: dz.toString(),
    dist_sq: distSq.toString(),
    old_nonce: input.oldNonce.toString(),
    new_nonce: newNonce.toString(),
    old_x: oldXOff.toString(),
    old_y: oldYOff.toString(),
    old_z: oldZOff.toString(),
    old_salt: BigInt(input.oldSalt).toString(),
    new_x: newXOff.toString(),
    new_y: newYOff.toString(),
    new_z: newZOff.toString(),
    new_salt: BigInt(input.newSalt).toString(),
  });
  const witnessMs = Number((performance.now() - tWit0).toFixed(1));

  const tProve0 = performance.now();
  const { proof, publicInputs } = await handle.backend.generateProof(witness, {
    verifierTarget: "evm",
  });
  const proveMs = Number((performance.now() - tProve0).toFixed(1));
  const totalMs = Number((performance.now() - tStart).toFixed(1));

  return {
    proofHex: bytesToHex(proof),
    newCoordHash,
    targetSectorId: derivedSectorId,
    dx,
    dy,
    dz,
    distSq,
    publicInputs,
    witnessMs,
    proveMs,
    totalMs,
  };
}
