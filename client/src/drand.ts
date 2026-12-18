import type { Hex } from "viem";

// Official drand Quicknet (League of Entropy) chain parameters
// Source: https://api.drand.sh/52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971/info
export const DRAND_QUICKNET_CHAIN_HASH =
  "52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971";
export const DRAND_QUICKNET_GENESIS = 1692803367;
export const DRAND_QUICKNET_PERIOD = 3;
export const DRAND_QUICKNET_API_BASE = `https://api.drand.sh/${DRAND_QUICKNET_CHAIN_HASH}`;

export const DRAND_QUICKNET_ENDPOINTS: readonly string[] = [
  `https://api.drand.sh/${DRAND_QUICKNET_CHAIN_HASH}`,
  `https://drand.cloudflare.com/${DRAND_QUICKNET_CHAIN_HASH}`,
  `https://api2.drand.sh/${DRAND_QUICKNET_CHAIN_HASH}`,
  `https://api3.drand.sh/${DRAND_QUICKNET_CHAIN_HASH}`,
];

// BLS12-381 base field modulus p (p % 4 === 3)
const BLS_P =
  0x1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaabn;
const HALF_P = (BLS_P - 1n) >> 1n;
const SQRT_EXP = (BLS_P + 1n) >> 2n;

function modPow(base: bigint, exp: bigint, mod: bigint): bigint {
  let result = 1n;
  let b = ((base % mod) + mod) % mod;
  let e = exp;
  while (e > 0n) {
    if ((e & 1n) === 1n) result = (result * b) % mod;
    b = (b * b) % mod;
    e >>= 1n;
  }
  return result;
}

/**
 * Decompresses a 48-byte BLS12-381 compressed G1 point (drand Quicknet `signature`)
 * into the 128-byte EIP-2537 uncompressed format (64-byte x || 64-byte y, left-padded with zeros).
 */
export function decompressG1ToEip2537(compressedHex: string): Hex {
  const clean = compressedHex.startsWith("0x") ? compressedHex.slice(2) : compressedHex;
  if (clean.length !== 96) {
    throw new Error(`Invalid compressed G1 hex length: expected 96 chars (48 bytes), got ${clean.length}`);
  }

  const bytes = new Uint8Array(48);
  for (let i = 0; i < 48; i++) {
    bytes[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  }

  const b0 = bytes[0];
  const isCompressed = (b0 & 0x80) !== 0;
  const isInfinity = (b0 & 0x40) !== 0;
  const yFlag = (b0 & 0x20) !== 0;

  if (!isCompressed) {
    throw new Error("G1 point does not have compression flag set");
  }
  if (isInfinity) {
    throw new Error("G1 point is at infinity");
  }

  bytes[0] = b0 & 0x1f;
  let x = 0n;
  for (const byte of bytes) {
    x = (x << 8n) | BigInt(byte);
  }
  if (x >= BLS_P) {
    throw new Error("G1 x-coordinate >= BLS12-381 field modulus");
  }

  const rhs = (modPow(x, 3n, BLS_P) + 4n) % BLS_P;
  let y = modPow(rhs, SQRT_EXP, BLS_P);
  if ((y * y) % BLS_P !== rhs) {
    throw new Error("G1 point is not on BLS12-381 curve");
  }

  const yLarger = y > HALF_P;
  if (yLarger !== yFlag) {
    y = BLS_P - y;
  }

  const xHex = x.toString(16).padStart(128, "0");
  const yHex = y.toString(16).padStart(128, "0");
  return `0x${xHex}${yHex}` as Hex;
}

export interface DrandBeaconResponse {
  round: number;
  randomness: string;
  signature: string;
  endpointUsed?: string;
}

export interface FetchDrandOptions {
  requestTimeoutMs?: number;
  maxSweeps?: number;
  baseBackoffMs?: number;
  maxBackoffMs?: number;
}

export function roundTimestamp(round: number): number {
  return DRAND_QUICKNET_GENESIS + (round - 1) * DRAND_QUICKNET_PERIOD;
}

async function fetchSingleEndpoint(
  endpoint: string,
  round: number,
  timeoutMs: number
): Promise<DrandBeaconResponse> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const base = endpoint.replace(/\/+$/, "");
    const res = await fetch(`${base}/public/${round}`, {
      headers: { Accept: "application/json" },
      signal: controller.signal,
    });
    if (!res.ok) {
      throw new Error(`HTTP ${res.status} from ${base}`);
    }
    const data = (await res.json()) as DrandBeaconResponse;
    if (!data.signature || Number(data.round) !== round) {
      throw new Error(`Invalid drand payload from ${base} for round ${round}`);
    }
    return { ...data, endpointUsed: base };
  } finally {
    clearTimeout(timer);
  }
}

export async function fetchDrandRound(
  round: number | bigint,
  endpointsOrBase: string | readonly string[] = DRAND_QUICKNET_ENDPOINTS,
  opts?: FetchDrandOptions
): Promise<DrandBeaconResponse> {
  const r = Number(round);
  const endpoints =
    typeof endpointsOrBase === "string"
      ? [endpointsOrBase, ...DRAND_QUICKNET_ENDPOINTS.filter((e) => e !== endpointsOrBase)]
      : endpointsOrBase.length > 0
        ? endpointsOrBase
        : DRAND_QUICKNET_ENDPOINTS;

  const requestTimeoutMs = opts?.requestTimeoutMs ?? 1500;
  const maxSweeps = opts?.maxSweeps ?? 2;
  const baseBackoffMs = opts?.baseBackoffMs ?? 200;
  const maxBackoffMs = opts?.maxBackoffMs ?? 2000;

  const errors: string[] = [];
  for (let sweep = 0; sweep < maxSweeps; sweep++) {
    for (const ep of endpoints) {
      try {
        return await fetchSingleEndpoint(ep, r, requestTimeoutMs);
      } catch (err) {
        errors.push(`${ep}: ${err instanceof Error ? err.message : String(err)}`);
      }
    }
    if (sweep + 1 < maxSweeps) {
      const delay = Math.min(maxBackoffMs, baseBackoffMs * 2 ** sweep);
      await new Promise((resolve) => setTimeout(resolve, delay));
    }
  }
  throw new Error(`All drand endpoints failed for round ${r}: ${errors.join("; ")}`);
}

export async function waitForDrandProof(
  targetRound: number | bigint,
  opts?: {
    apiBase?: string;
    endpoints?: readonly string[];
    pollIntervalMs?: number;
    timeoutMs?: number;
    requestTimeoutMs?: number;
    onTick?: (info: { targetRound: number; remainingSec: number; status: string }) => void;
  }
): Promise<{ beaconProof: Hex; response: DrandBeaconResponse }> {
  const r = Number(targetRound);
  const endpoints =
    opts?.endpoints && opts.endpoints.length > 0
      ? opts.endpoints
      : opts?.apiBase
        ? [opts.apiBase, ...DRAND_QUICKNET_ENDPOINTS.filter((e) => e !== opts.apiBase)]
        : DRAND_QUICKNET_ENDPOINTS;
  const pollIntervalMs = opts?.pollIntervalMs ?? 1000;
  const timeoutMs = opts?.timeoutMs ?? 120_000;
  const requestTimeoutMs = opts?.requestTimeoutMs ?? 1500;
  const targetTs = roundTimestamp(r);
  const startedAt = Date.now();

  let attempt = 0;
  while (Date.now() - startedAt < timeoutMs) {
    const remainingSec = Math.max(0, Math.ceil(targetTs - Date.now() / 1000));
    try {
      const response = await fetchDrandRound(r, endpoints, {
        requestTimeoutMs,
        maxSweeps: 1,
      });
      const beaconProof = decompressG1ToEip2537(response.signature);
      opts?.onTick?.({ targetRound: r, remainingSec: 0, status: "ready" });
      return { beaconProof, response };
    } catch (err) {
      attempt++;
      const backoff = Math.min(3000, pollIntervalMs * Math.min(2 ** Math.min(attempt - 1, 2), 3));
      opts?.onTick?.({
        targetRound: r,
        remainingSec,
        status: err instanceof Error ? err.message : String(err),
      });
      await new Promise((resolve) => setTimeout(resolve, backoff));
    }
  }
  throw new Error(`Timed out waiting for drand Quicknet round ${r}`);
}
