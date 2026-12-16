/**
 * T-402 / T-003 | Open-source Node.js/TS CLI Auto-Response Daemon
 * Watches `RadarPingInitiated` events via Viem, validates payloads with Zod,
 * and submits real `GravityWaveRadar.respondToPing` transactions.
 */
import { createPublicClient, createWalletClient, http, parseAbi, keccak256, encodePacked } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { RadarPingEventSchema } from "./schemas.ts";

const RPC_URL = process.env.RPC_URL ?? "http://127.0.0.1:8545";
const RADAR_ADDRESS = process.env.RADAR_ADDRESS as `0x${string}` | undefined;
const RESPONDER_PRIV_KEY = process.env.RESPONDER_PRIV_KEY as `0x${string}` | undefined;
const MY_FLEET_ID = BigInt(process.env.MY_FLEET_ID ?? "1");

if (!RADAR_ADDRESS || !RESPONDER_PRIV_KEY) {
  console.error("Missing required env vars: RADAR_ADDRESS and RESPONDER_PRIV_KEY");
  process.exit(1);
}

const radarAbi = parseAbi([
  "event RadarPingInitiated(uint256 indexed pingId, uint32 indexed sectorId, uint256 indexed targetFleetId, uint64 deadline)",
  "function respondToPing(uint256 pingId, bytes calldata zkProof, bytes32 newCoordHash) external"
]);

async function main() {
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

        const newCoordHash = keccak256(encodePacked(["uint256", "uint256"], [parsed.data.pingId, MY_FLEET_ID]));
        // Replace with Noir WASM prover output once Barretenberg verifier is deployed
        const zkProof = ("0x" + "11".repeat(64)) as `0x${string}`;

        const txHash = await walletClient.writeContract({
          address: RADAR_ADDRESS!,
          abi: radarAbi,
          functionName: "respondToPing",
          args: [parsed.data.pingId, zkProof, newCoordHash],
          chain: null,
        });
        const receipt = await publicClient.waitForTransactionReceipt({ hash: txHash });
        console.log(`[respondToPing Confirmed] pingId=${parsed.data.pingId} tx=${txHash} status=${receipt.status}`);
      }
    },
  });
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
