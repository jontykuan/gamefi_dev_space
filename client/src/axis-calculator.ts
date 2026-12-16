// Pure 3-axis movement calculator matching FleetStateMachine.estimateMove (G-03b / G-07b).
// Formula (2026-12-17 finalized defaults):
// - distance = isqrt(dx^2 + dy^2 + dz^2)
// - travelTimeSeconds = distance * timeFactor (default 6s => 100 units = 600s = 10 min)
// - fuelCost = distance * 0.05 FUEL (5 FUEL per 100 units)
// - axisCost{X,Y,Z} = d{x,y,z} * 0.01 axis token (1 token per 100 units)

export const DEFAULT_TIME_FACTOR_SEC = 6n;
export const FUEL_COST_PER_UNIT_WEI = 50_000_000_000_000_000n; // 0.05e18
export const AXIS_COST_PER_UNIT_WEI = 10_000_000_000_000_000n; // 0.01e18

export interface Coord3D {
  x: number | bigint;
  y: number | bigint;
  z: number | bigint;
}

export interface ThreeAxisMoveEstimate {
  dx: bigint;
  dy: bigint;
  dz: bigint;
  distSq: bigint;
  distance: bigint;
  timeFactorSec: bigint;
  travelTimeSeconds: bigint;
  fuelCostWei: bigint;
  axisCostXWei: bigint;
  axisCostYWei: bigint;
  axisCostZWei: bigint;
  fuelCostFormatted: string;
  axisCostXFormatted: string;
  axisCostYFormatted: string;
  axisCostZFormatted: string;
}

export function isqrt(n: bigint): bigint {
  if (n < 0n) throw new Error("isqrt: negative input");
  if (n < 2n) return n;
  let x = n;
  let y = (x + 1n) >> 1n;
  while (y < x) {
    x = y;
    y = (x + n / x) >> 1n;
  }
  return x;
}

export function formatWadFixed2(wei: bigint): string {
  const scaled = wei / 10_000_000_000_000_000n; // 1e16 => 2 decimals
  const whole = scaled / 100n;
  const frac = (scaled % 100n).toString().padStart(2, "0");
  return `${whole}.${frac}`;
}

export function calculateThreeAxisMove(
  from: Coord3D,
  to: Coord3D,
  timeFactorSec: bigint = DEFAULT_TIME_FACTOR_SEC
): ThreeAxisMoveEstimate {
  const fx = BigInt(from.x);
  const fy = BigInt(from.y);
  const fz = BigInt(from.z);
  const tx = BigInt(to.x);
  const ty = BigInt(to.y);
  const tz = BigInt(to.z);

  const dx = tx >= fx ? tx - fx : fx - tx;
  const dy = ty >= fy ? ty - fy : fy - ty;
  const dz = tz >= fz ? tz - fz : fz - tz;

  const distSq = dx * dx + dy * dy + dz * dz;
  const distance = isqrt(distSq);
  const travelTimeSeconds = distance * timeFactorSec;

  const fuelCostWei = distance * FUEL_COST_PER_UNIT_WEI;
  const axisCostXWei = dx * AXIS_COST_PER_UNIT_WEI;
  const axisCostYWei = dy * AXIS_COST_PER_UNIT_WEI;
  const axisCostZWei = dz * AXIS_COST_PER_UNIT_WEI;

  return {
    dx,
    dy,
    dz,
    distSq,
    distance,
    timeFactorSec,
    travelTimeSeconds,
    fuelCostWei,
    axisCostXWei,
    axisCostYWei,
    axisCostZWei,
    fuelCostFormatted: formatWadFixed2(fuelCostWei),
    axisCostXFormatted: formatWadFixed2(axisCostXWei),
    axisCostYFormatted: formatWadFixed2(axisCostYWei),
    axisCostZFormatted: formatWadFixed2(axisCostZWei),
  };
}
