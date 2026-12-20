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

export const FleetCoordSnapshotSchema = z.object({
  fleetId: z.union([z.string(), z.number()]).optional(),
  x: z.union([z.string(), z.number()]).transform(String),
  y: z.union([z.string(), z.number()]).transform(String),
  z: z.union([z.string(), z.number()]).transform(String),
  salt: z.union([z.string(), z.number()]).transform(String).refine((s) => s.trim().length > 0, "salt required"),
  account: z.string().regex(/^0x[a-fA-F0-9]{40}$/).optional(),
});

export const CliDaemonExportSchema = z.object({
  schema: z.literal("aether-cli-daemon-v1"),
  exportedAtIso: z.string().min(1),
  chainId: z.number().int().positive(),
  rpcUrls: z.array(z.string().url()).min(1),
  account: z.string().regex(/^0x[a-fA-F0-9]{40}$/).optional(),
  playerAddress: z.string().regex(/^0x[a-fA-F0-9]{40}$/),
  watchedFleetIds: z.array(z.string().min(1)),
  encryptedCoordSnapshotB64: z.string().min(1),
  securityNote: z.string().optional(),
});

export const CliMultiFleetStateSchema = z.object({
  fleets: z.record(z.string(), FleetCoordSnapshotSchema).optional(),
  entries: z.record(z.string(), FleetCoordSnapshotSchema).optional(),
}).refine((v) => Boolean(v.fleets || v.entries), "Expected fleets or entries map");

export const CliStateFileSchema = z.union([
  CliDaemonExportSchema,
  FleetCoordSnapshotSchema,
  CliMultiFleetStateSchema,
]);
