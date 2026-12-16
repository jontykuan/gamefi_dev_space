/**
 * T-402 / T-003 | Open-source Node.js/TS CLI Auto-Response Daemon
 * Watches `RadarPingInitiated` events via Viem, validates payloads with Zod,
 * and submits Session Key auto-responses on PoA / Anvil RPC.
 */
import { createPublicClient, createWalletClient, http, parseAbi, keccak256, encodePacked } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { RadarPingEventSchema, SessionAutoResponseTxSchema } from "./schemas.ts";

const RPC_URL = process.env.RPC_URL ?? "http://127.0.0.1:8545";
const RADAR_ADDRESS = (process.env.RADAR_ADDRESS ?? "0x0000000000000000000000000000000000000000") as `0x${string}`;
const SESSION_ACCOUNT = (process.env.SESSION_ACCOUNT ?? "0x0000000000000000000000000000000000000000") as `0x${string}`;
const SESSION_PRIV_KEY = process.env.SESSION_PRIV_KEY as `0x${string}` | undefined;
if (!SESSION_PRIV_KEY) {
  throw new Error("SESSION_PRIV_KEY environment variable is required");
}
const MY_FLEET_ID = BigInt(process.env.MY_FLEET_ID ?? "1");

const radarAbi = parseAbi([
  "event RadarPingInitiated(uint256 indexed pingId, uint32 indexed sectorId, uint256 indexed targetFleetId, uint64 deadline)"
]);

const sessionAbi = parseAbi([
  "function executeRadarAutoResponse(address sessionKey, uint256 fleetId, uint256 fuelUsed, bytes32 nonce, bytes signature) external"
]);

async function main() {
  const account = privateKeyToAccount(SESSION_PRIV_KEY);
  const publicClient = createPublicClient({ transport: http(RPC_URL) });
  const walletClient = createWalletClient({ account, transport: http(RPC_URL) });

  console.log(`[Aether CLI Daemon] Watching RadarPingInitiated for Fleet #${MY_FLEET_ID} on ${RPC_URL}`);

  publicClient.watchContractEvent({
    address: RADAR_ADDRESS,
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

        const fuelUsed = 10n * 10n ** 18n;
        const nonce = keccak256(encodePacked(["string", "uint256"], ["ping", parsed.data.pingId]));
        const txParams = SessionAutoResponseTxSchema.parse({
          sessionKey: account.address,
          fleetId: parsed.data.targetFleetId,
          fuelUsed,
          nonce,
        });

        const chainId = BigInt(await publicClient.getChainId());
        const msgHash = keccak256(
          encodePacked(
            ["address", "uint256", "uint256", "uint256", "bytes32"],
            [SESSION_ACCOUNT, chainId, txParams.fleetId, txParams.fuelUsed, txParams.nonce as `0x${string}`]
          )
        );
        const signature = await account.signMessage({ message: { raw: msgHash } });

        const txHash = await walletClient.writeContract({
          address: SESSION_ACCOUNT,
          abi: sessionAbi,
          functionName: "executeRadarAutoResponse",
          args: [account.address, txParams.fleetId, txParams.fuelUsed, txParams.nonce as `0x${string}`, signature],
          chain: null,
        });
        console.log(`[Auto-Response Sent] pingId=${parsed.data.pingId} tx=${txHash}`);
      }
    },
  });
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
