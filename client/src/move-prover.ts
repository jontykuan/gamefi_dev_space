import { BackendType, Barretenberg, UltraHonkBackend } from "@aztec-foundation/bb.js";
import { Noir } from "@noir-lang/noir_js";

export const OFFSET_2_31 = 2147483648n;
export const SECTOR_HALF_SPAN = 10000n;
export const SECTOR_MIN = OFFSET_2_31 - SECTOR_HALF_SPAN; // 2147473648n
export const SECTOR_MAX = OFFSET_2_31 + SECTOR_HALF_SPAN; // 2147493648n
export const DEFAULT_MAX_MANHATTAN = 100n;
export const DEFAULT_FLEET_SPEED = 5n;

export interface ProverHandle {
  api: Barretenberg;
  noir: Noir;
  backend: UltraHonkBackend;
  initMs: number;
}

export interface MoveProofInput {
  expectedOldCoordHash: `0x${string}`;
  sectorId: bigint;
  oldNonce: bigint;
  elapsedSec: bigint;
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
  publicInputs: string[];
  witnessMs: number;
  proveMs: number;
  totalMs: number;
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

  const newNonce = input.oldNonce + 1n;
  const tWit0 = performance.now();
  const { witness } = await handle.noir.execute({
    old_coord_hash: oldCoordHash,
    new_coord_hash: newCoordHash,
    target_sector_id: input.sectorId.toString(),
    sector_min: SECTOR_MIN.toString(),
    sector_max: SECTOR_MAX.toString(),
    max_manhattan: DEFAULT_MAX_MANHATTAN.toString(),
    speed: DEFAULT_FLEET_SPEED.toString(),
    elapsed_sec: input.elapsedSec.toString(),
    old_nonce: input.oldNonce.toString(),
    new_nonce: newNonce.toString(),
    old_x: (BigInt(input.oldX) + OFFSET_2_31).toString(),
    old_y: (BigInt(input.oldY) + OFFSET_2_31).toString(),
    old_z: (BigInt(input.oldZ) + OFFSET_2_31).toString(),
    old_salt: BigInt(input.oldSalt).toString(),
    new_x: (BigInt(input.newX) + OFFSET_2_31).toString(),
    new_y: (BigInt(input.newY) + OFFSET_2_31).toString(),
    new_z: (BigInt(input.newZ) + OFFSET_2_31).toString(),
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
    publicInputs,
    witnessMs,
    proveMs,
    totalMs,
  };
}
