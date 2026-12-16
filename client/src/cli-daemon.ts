/**
 * T-402 / T-003 | Open-source Node.js/TS CLI Auto-Response Daemon
 * Watches `RadarPingInitiated` events via Viem, reads live `FleetInfo` from
 * `FleetStateMachine`, generates real UltraHonk EVM proofs via `@noir-lang/noir_js`
 * + `@aztec-foundation/bb.js`, aligns `elapsed_sec` to `cur_ts + 1`, and submits
 * `GravityWaveRadar.respondToPing`.
 */
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { createPublicClient, createWalletClient, http, parseAbi } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { RadarPingEventSchema } from "./schemas.ts";
import { generateMoveProof, initProver } from "./move-prover.ts";

const RPC_URL = process.env.RPC_URL ?? "http://127.0.0.1:8545";
const RADAR_ADDRESS = process.env.RADAR_ADDRESS as `0x${string}` | undefined;
const FSM_ADDRESS = process.env.FSM_ADDRESS as `0x${string}` | undefined;
const RESPONDER_PRIV_KEY = process.env.RESPONDER_PRIV_KEY as `0x${string}` | undefined;
const MY_FLEET_ID = BigInt(process.env.MY_FLEET_ID ?? "1");
const STATE_FILE = path.resolve(process.env.STATE_FILE ?? ".aether-fleet-state.json");
const CIRCUIT_PATH = path.resolve(process.env.CIRCUIT_PATH ?? "web/artifacts/move_circuit.json");

if (!RADAR_ADDRESS || !FSM_ADDRESS || !RESPONDER_PRIV_KEY) {
  console.error("Missing required env vars: RADAR_ADDRESS, FSM_ADDRESS, and RESPONDER_PRIV_KEY");
  process.exit(1);
}

const radarAbi = parseAbi([
  "event RadarPingInitiated(uint256 indexed pingId, uint32 indexed sectorId, uint256 indexed targetFleetId, uint64 deadline)",
  "function respondToPing(uint256 pingId, bytes calldata zkProof, bytes32 newCoordHash) external",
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

function loadFleetCoordState(): FleetCoordState {
  if (!fs.existsSync(STATE_FILE)) {
    throw new Error(
      `Missing local fleet coordinate/salt state file at ${STATE_FILE}. ` +
      "Cannot reconstruct oldCoordHash without private (x, y, z, salt)."
    );
  }
  return JSON.parse(fs.readFileSync(STATE_FILE, "utf8")) as FleetCoordState;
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

        const curState = loadFleetCoordState();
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

        const attemptSubmit = async (attempt: number) => {
          const blk = await publicClient.getBlock({ blockTag: "latest" });
          let targetTs = blk.timestamp + 1n;
          let elapsedSec = targetTs - BigInt(fleetInfo.lastActionAt);
          if (elapsedSec <= 0n) elapsedSec = 1n;

          let proofRes = await generateMoveProof(prover, {
            expectedOldCoordHash: fleetInfo.coordHash,
            sectorId: BigInt(fleetInfo.sectorId),
            oldNonce: BigInt(fleetInfo.moveNonce),
            elapsedSec,
            oldX: BigInt(curState.x),
            oldY: BigInt(curState.y),
            oldZ: BigInt(curState.z),
            oldSalt: curState.salt,
            newX: nextX,
            newY: nextY,
            newZ: nextZ,
            newSalt: nextSalt,
          });

          const checkBlk = await publicClient.getBlock({ blockTag: "latest" });
          if (checkBlk.timestamp > targetTs) {
            targetTs = checkBlk.timestamp + 1n;
            elapsedSec = targetTs - BigInt(fleetInfo.lastActionAt);
            proofRes = await generateMoveProof(prover, {
              expectedOldCoordHash: fleetInfo.coordHash,
              sectorId: BigInt(fleetInfo.sectorId),
              oldNonce: BigInt(fleetInfo.moveNonce),
              elapsedSec,
              oldX: BigInt(curState.x),
              oldY: BigInt(curState.y),
              oldZ: BigInt(curState.z),
              oldSalt: curState.salt,
              newX: nextX,
              newY: nextY,
              newZ: nextZ,
              newSalt: nextSalt,
            });
          }

          const txHash = await walletClient.writeContract({
            address: RADAR_ADDRESS!,
            abi: radarAbi,
            functionName: "respondToPing",
            args: [parsed.data.pingId, proofRes.proofHex, proofRes.newCoordHash],
            gas: 1_500_000n,
            chain: null,
          });
          const receipt = await publicClient.waitForTransactionReceipt({ hash: txHash });
          const txBlk = await publicClient.getBlock({ blockNumber: receipt.blockNumber });
          return { receipt, txHash, actualTs: txBlk.timestamp, targetTs, attempt };
        };

        let res = await attemptSubmit(1);
        if (res.receipt.status === "reverted" && res.actualTs !== res.targetTs) {
          res = await attemptSubmit(2);
        }

        if (res.receipt.status === "success") {
          saveFleetCoordState({
            x: nextX.toString(),
            y: nextY.toString(),
            z: nextZ.toString(),
            salt: nextSalt,
          });
        }
        console.log(
          `[respondToPing] pingId=${parsed.data.pingId} tx=${res.txHash} status=${res.receipt.status} gas=${res.receipt.gasUsed}`
        );
      }
    },
  });
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
