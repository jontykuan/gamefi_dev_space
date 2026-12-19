import {
  createPublicClient,
  createWalletClient,
  http,
  parseAbi,
  type Address,
  type Hex,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { DRAND_QUICKNET_ENDPOINTS, waitForDrandProof } from "../src/drand.ts";

const EXPLORATION_ABI = parseAbi([
  "event ChunkExploreStarted(bytes32 indexed chunkId, uint32 indexed zoneId, address indexed explorer, uint256 fleetId, uint64 targetRound)",
  "event ChunkExploreFinalized(bytes32 indexed chunkId, address indexed explorer, bool spawned, uint256 planetId)",
  "function commits(bytes32 chunkId) view returns (address explorer, uint256 fleetId, uint32 zoneId, uint32 sectorId, uint64 targetRound, bytes32 coordHash, bool finalized)",
  "function finalizeExplore(bytes32 chunkId, bytes beaconProof) returns (bool spawned, uint256 planetId)",
  "function RELAY_REWARD() view returns (uint256)",
]);

const RPC_URL = process.env.RPC_URL || "https://sepolia.base.org";
const EXPLORATION_ADDRESS = (process.env.EXPLORATION_ADDRESS ||
  "0x8F8058cFae2FA14b16620e3d130445390C1CF1c1") as Address;
const PRIVATE_KEY = (process.env.KEEPER_PRIVATE_KEY || process.env.PRIVATE_KEY || "") as Hex;
const DRAND_ENDPOINTS = process.env.DRAND_API_BASE
  ? [process.env.DRAND_API_BASE, ...DRAND_QUICKNET_ENDPOINTS.filter((ep) => ep !== process.env.DRAND_API_BASE)]
  : DRAND_QUICKNET_ENDPOINTS;
const KEEPER_DRAND_TIMEOUT_MS = Number(process.env.DRAND_TIMEOUT_MS || "120000");
const LOOKBACK_BLOCKS = BigInt(process.env.LOOKBACK_BLOCKS || "2000");
const POLL_MS = Number(process.env.POLL_MS || "3000");
const ONCE = process.argv.includes("--once");

if (!PRIVATE_KEY || !PRIVATE_KEY.startsWith("0x")) {
  console.error("Missing KEEPER_PRIVATE_KEY or PRIVATE_KEY environment variable (0x-prefixed hex).");
  process.exit(1);
}

const account = privateKeyToAccount(PRIVATE_KEY);
const publicClient = createPublicClient({ transport: http(RPC_URL) });
const walletClient = createWalletClient({ account, transport: http(RPC_URL) });

let lastScannedBlock = process.env.FROM_BLOCK ? BigInt(process.env.FROM_BLOCK) : 0n;
const processed = new Set<string>();

async function scanAndFinalizeOnce() {
  const latestBlock = await publicClient.getBlockNumber();
  const fromBlock =
    lastScannedBlock > 0n
      ? lastScannedBlock
      : latestBlock > LOOKBACK_BLOCKS
        ? latestBlock - LOOKBACK_BLOCKS
        : 0n;

  const logs = await publicClient.getLogs({
    address: EXPLORATION_ADDRESS,
    event: EXPLORATION_ABI[0],
    fromBlock,
    toBlock: latestBlock,
  });

  if (logs.length > 0) {
    console.log(`[keeper] Found ${logs.length} ChunkExploreStarted event(s) in blocks ${fromBlock}..${latestBlock}`);
  }

  for (const log of logs) {
    const chunkId = log.args.chunkId as Hex;
    const targetRound = log.args.targetRound as bigint;
    if (!chunkId || processed.has(chunkId)) continue;

    const commit = await publicClient.readContract({
      address: EXPLORATION_ADDRESS,
      abi: EXPLORATION_ABI,
      functionName: "commits",
      args: [chunkId],
    });
    const finalized = commit[6];
    if (finalized) {
      processed.add(chunkId);
      continue;
    }

    console.log(`[keeper] Pending chunk=${chunkId} targetRound=${targetRound}, waiting for drand...`);
    try {
      const { beaconProof } = await waitForDrandProof(targetRound, {
        endpoints: DRAND_ENDPOINTS,
        pollIntervalMs: 1000,
        timeoutMs: KEEPER_DRAND_TIMEOUT_MS,
      });

      const hash = await walletClient.writeContract({
        address: EXPLORATION_ADDRESS,
        abi: EXPLORATION_ABI,
        functionName: "finalizeExplore",
        args: [chunkId, beaconProof],
        chain: null,
      });
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      console.log(
        `[keeper] Finalized chunk=${chunkId} tx=${hash} status=${receipt.status} gasUsed=${receipt.gasUsed}`
      );
      processed.add(chunkId);
    } catch (err) {
      console.error(`[keeper] Failed chunk=${chunkId}:`, err instanceof Error ? err.message : err);
    }
  }

  lastScannedBlock = latestBlock + 1n;
}

console.log(
  `[keeper] Started for Exploration=${EXPLORATION_ADDRESS} keeper=${account.address} rpc=${RPC_URL} timeoutMs=${KEEPER_DRAND_TIMEOUT_MS}`
);
if (ONCE) {
  await scanAndFinalizeOnce();
} else {
  while (true) {
    try {
      await scanAndFinalizeOnce();
    } catch (err) {
      console.error("[keeper] Loop error:", err instanceof Error ? err.message : err);
    }
    await new Promise((r) => setTimeout(r, POLL_MS));
  }
}
