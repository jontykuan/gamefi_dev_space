import { z } from "zod";

export const OFFSET_2_31 = 2147483648n;

export const RadarPingEventSchema = z.object({
  pingId: z.bigint().positive(),
  sectorId: z.number().int().nonnegative(),
  targetFleetId: z.bigint().positive(),
  deadline: z.bigint().positive(),
});

export const SessionAutoResponseTxSchema = z.object({
  sessionKey: z.string().regex(/^0x[a-fA-F0-9]{40}$/),
  fleetId: z.bigint().positive(),
  fuelUsed: z.bigint().positive(),
  nonce: z.string().regex(/^0x[a-fA-F0-9]{64}$/),
});

export const MoveInputSchema = z.object({
  oldX: z.number().int(),
  oldY: z.number().int(),
  oldZ: z.number().int(),
  newX: z.number().int(),
  newY: z.number().int(),
  newZ: z.number().int(),
  oldNonce: z.bigint().nonnegative(),
});

export function toOffsetCoord(signedCoord: number): bigint {
  return BigInt(signedCoord) + OFFSET_2_31;
}
