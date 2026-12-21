/**
 * T-402 / T-003 / G-03a | Open-source Node.js/TS CLI Auto-Response Daemon
 * Watches `RadarPingInitiated` events via Viem, reads live `FleetInfo` from
 * `FleetStateMachine`, generates real UltraHonk EVM proofs (11 public inputs:
 * 3-axis displacements dx/dy/dz + dist_sq) via `@noir-lang/noir_js` +
 * `@aztec-foundation/bb.js`, and submits `GravityWaveRadar.respondToPing`.
 */
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { createPublicClient, createWalletClient, http, parseAbi } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { RadarPingEventSchema, CliStateFileSchema, FleetCoordSnapshotSchema } from "./schemas.ts";
import { importEncryptedCoordSnapshotB64 } from "./u01/eip712-vault.ts";
import { generateMoveProof, initProver } from "./move-prover.ts";

import { resolveLocalRpcUrl } from "./rpc-config.js";
const RPC_URL = resolveLocalRpcUrl();
const RADAR_ADDRESS = process.env.RADAR_ADDRESS as `0x${string}` | undefined;
const FSM_ADDRESS = process.env.FSM_ADDRESS as `0x${string}` | undefined;
const RESPONDER_PRIV_KEY = process.env.RESPONDER_PRIV_KEY as `0x${string}` | undefined;
const MY_FLEET_ID = BigInt(process.env.MY_FLEET_ID ?? "1");
const STATE_FILE = path.resolve(process.env.STATE_FILE ?? ".aether-fleet-state.json");
const CIRCUIT_PATH = path.resolve(process.env.CIRCUIT_PATH ?? "web/artifacts/move_circuit.json");

const isMainEntry = typeof process !== "undefined" && process.argv[1] && process.argv[1].endsWith("cli-daemon.ts");

const radarAbi = parseAbi([
  "event RadarPingInitiated(uint256 indexed pingId, uint32 indexed sectorId, uint256 indexed targetFleetId, uint64 deadline)",
  "function respondToPing(uint256 pingId, bytes calldata zkProof, bytes32 newCoordHash, uint64 dx, uint64 dy, uint64 dz) external",
]);

const fsmAbi = parseAbi([
  "function getFleetInfo(uint256 fleetId) external view returns ((address owner, uint8 state, uint64 lastActionAt, uint64 moveNonce, uint32 sectorId, bytes32 coordHash, uint256 dockedPlanetId, uint64 immuneUntil))",
]);

interface FleetCoordState {
  x: string;
  y: string;
  z: string;
  salt: string;
}

export async function loadFleetCoordStateFromFile(
  stateFilePath: string,
  fleetId: bigint,
  expectedAccount?: string,
  passphrase?: string,
  expectedChainId?: number
): Promise<FleetCoordState> {
  if (!fs.existsSync(stateFilePath)) {
    throw new Error(
      `Missing local fleet coordinate/salt state file at ${stateFilePath}. ` +
      "Cannot reconstruct oldCoordHash without private (x, y, z, salt)."
    );
  }
  const raw = JSON.parse(fs.readFileSync(stateFilePath, "utf8")) as unknown;
  const parsed = CliStateFileSchema.safeParse(raw);
  if (!parsed.success) {
    throw new Error(`Invalid fleet state snapshot format in ${stateFilePath}: ${parsed.error.message}`);
  }
  const data = parsed.data;
  const fleetKey = fleetId.toString();
  const normExpected = expectedAccount ? expectedAccount.toLowerCase() : "";
  const resolvedExpectedChainId =
    typeof expectedChainId === "number" && expectedChainId > 0
      ? expectedChainId
      : Number(process.env.CHAIN_ID || 0);

  if ("schema" in data && data.schema === "aether-cli-daemon-v1") {
    const snapAcc = String((data as { account?: string; playerAddress?: string }).account || data.playerAddress || "").toLowerCase();
    if (normExpected && (!snapAcc || snapAcc !== normExpected)) {
      throw new Error(
        `CLI snapshot account mismatch: snapshot belongs to ${snapAcc || "<missing>"}, but daemon is configured for ${normExpected}. Refusing import.`
      );
    }
    const snapChainId = Number((data as { chainId?: number }).chainId || 0);
    if (resolvedExpectedChainId > 0 && snapChainId !== resolvedExpectedChainId) {
      throw new Error(
        `CLI snapshot chainId mismatch: snapshot is for chain ${snapChainId || "<missing>"}, but daemon is configured for chain ${resolvedExpectedChainId}. Refusing import.`
      );
    }
    const pass = passphrase ?? process.env.STATE_PASSPHRASE ?? "";
    if (!pass) {
      throw new Error("Encrypted CLI snapshot (aether-cli-daemon-v1) requires STATE_PASSPHRASE env var.");
    }
    const decrypted = await importEncryptedCoordSnapshotB64(
      data.encryptedCoordSnapshotB64,
      pass,
      data.playerAddress
    );
    // U-21a: Strictly filter decrypted entries to matching account AND chainId
    const filteredEntries = Object.entries(decrypted).filter(([, rec]) => {
      const recObj = rec as { account?: string; chainId?: number } | null;
      const recAcc = typeof recObj?.account === "string" ? recObj.account.toLowerCase() : "";
      if (normExpected && recAcc !== normExpected) return false;
      const recChain = Number(recObj?.chainId || 0);
      if (resolvedExpectedChainId > 0 && recChain > 0 && recChain !== resolvedExpectedChainId) return false;
      return true;
    });
    if (filteredEntries.length === 0) {
      throw new Error(`No coordinate entries in CLI snapshot match configured account ${normExpected || "<any>"} on chain ${resolvedExpectedChainId || "<any>"}.`);
    }
    // U-21a: Strictly require exact fleetId match — NEVER fall back to filteredEntries[0]
    const matchedEntry = filteredEntries.find(([k]) => k === fleetKey || k.endsWith(`:${fleetKey}`));
    if (!matchedEntry) {
      throw new Error(
        `Requested fleetId #${fleetKey} not found in CLI snapshot for account ${normExpected || snapAcc} (refusing fallback to another fleet).`
      );
    }
    const validated = FleetCoordSnapshotSchema.parse(matchedEntry[1]);
    return { x: validated.x, y: validated.y, z: validated.z, salt: validated.salt };
  }
  if ("x" in data) {
    return { x: data.x, y: data.y, z: data.z, salt: data.salt };
  }
  const mapObj = data.fleets || data.entries || {};
  const matched =
    mapObj[fleetKey] ||
    Object.entries(mapObj).find(([k]) => k.endsWith(`:${fleetKey}`))?.[1];
  if (!matched) {
    throw new Error(`Requested fleetId #${fleetKey} not found in fleet state file ${stateFilePath} (refusing fallback).`);
  }
  const validated = FleetCoordSnapshotSchema.parse(matched);
  return { x: validated.x, y: validated.y, z: validated.z, salt: validated.salt };
}

async function loadFleetCoordState(expectedAccount?: string): Promise<FleetCoordState> {
  return loadFleetCoordStateFromFile(STATE_FILE, MY_FLEET_ID, expectedAccount);
}

function saveFleetCoordState(nextState: FleetCoordState) {
  fs.writeFileSync(STATE_FILE, JSON.stringify(nextState, null, 2) + "\n", "utf8");
}

function randomSalt(): string {
  return BigInt("0x" + crypto.randomBytes(16).toString("hex")).toString();
}

async function main() {
  const circuitJson = JSON.parse(fs.readFileSync(CIRCUIT_PATH, "utf8"));
  console.log("[Aether CLI Daemon] Initializing Noir/Barretenberg WASM & preloading SRS...");
  const prover = await initProver(circuitJson);
  console.log(`[Aether CLI Daemon] Prover & SRS ready in ${prover.initMs} ms`);

  const account = privateKeyToAccount(RESPONDER_PRIV_KEY!);
  const publicClient = createPublicClient({ transport: http(RPC_URL) });
  const walletClient = createWalletClient({ account, transport: http(RPC_URL) });

  console.log(`[Aether CLI Daemon] Watching RadarPingInitiated for Fleet #${MY_FLEET_ID} on ${RPC_URL}`);

  publicClient.watchContractEvent({
    address: RADAR_ADDRESS!,
    abi: radarAbi,
    eventName: "RadarPingInitiated",
    onLogs: async (logs) => {
      for (const log of logs) {
        const parsed = RadarPingEventSchema.safeParse(log.args);
        if (!parsed.success) {
          console.error("Invalid event payload:", parsed.error.flatten());
          continue;
        }
        if (parsed.data.targetFleetId !== MY_FLEET_ID) continue;

        const curState = await loadFleetCoordState(account.address);
        const fleetInfo = await publicClient.readContract({
          address: FSM_ADDRESS!,
          abi: fsmAbi,
          functionName: "getFleetInfo",
          args: [MY_FLEET_ID],
        });

        const nextX = BigInt(curState.x) + 1n;
        const nextY = BigInt(curState.y);
        const nextZ = BigInt(curState.z);
        const nextSalt = randomSalt();

        const proofRes = await generateMoveProof(prover, {
          expectedOldCoordHash: fleetInfo.coordHash,
          sectorId: BigInt(fleetInfo.sectorId),
          oldNonce: BigInt(fleetInfo.moveNonce),
          oldX: BigInt(curState.x),
          oldY: BigInt(curState.y),
          oldZ: BigInt(curState.z),
          oldSalt: curState.salt,
          newX: nextX,
          newY: nextY,
          newZ: nextZ,
          newSalt: nextSalt,
        });

        const txHash = await walletClient.writeContract({
          address: RADAR_ADDRESS!,
          abi: radarAbi,
          functionName: "respondToPing",
          args: [
            parsed.data.pingId,
            proofRes.proofHex,
            proofRes.newCoordHash,
            proofRes.dx,
            proofRes.dy,
            proofRes.dz,
          ],
          gas: 1_500_000n,
          chain: null,
        });
        const receipt = await publicClient.waitForTransactionReceipt({ hash: txHash });

        if (receipt.status === "success") {
          saveFleetCoordState({
            x: nextX.toString(),
            y: nextY.toString(),
            z: nextZ.toString(),
            salt: nextSalt,
          });
        }
        console.log(
          `[respondToPing] pingId=${parsed.data.pingId} tx=${txHash} status=${receipt.status} gas=${receipt.gasUsed} distSq=${proofRes.distSq}`
        );
      }
    },
  });
}

if (isMainEntry) {
  if (!RADAR_ADDRESS || !FSM_ADDRESS || !RESPONDER_PRIV_KEY) {
    console.error("Missing required env vars: RADAR_ADDRESS, FSM_ADDRESS, and RESPONDER_PRIV_KEY");
    process.exit(1);
  }
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
