// U-01: Multi-RPC failover client + viem getLogs cursor cache + GameLens batch reader (zero off-chain indexer).

import {
  createPublicClient,
  fallback,
  http,
  parseAbi,
  type Address,
  type Chain,
  type PublicClient,
} from "viem";
import type { KeyValueStorageLike } from "../salt-vault.ts";
import { GAME_LENS_S09_ABI } from "../s09-lens.ts";

export const GAME_LENS_U01_ABI = [
  ...GAME_LENS_S09_ABI,
  ...parseAbi([
    "function getTotalPlanetSupply() external view returns (uint256)",
    "function getPlanetListings(uint256[] listingIds) external view returns ((uint256 listingId, uint256 planetId, address seller, uint256 priceFuel, uint64 listedAt, uint8 shipyardLevel, uint256 activeFacilityCount)[])",
  ]),
] as const;

export interface LogCursorState {
  lastScannedBlock: string; // bigint serialized as string
  planetIds: string[];
  orderIds: string[];
  listingIds: string[];
  exposedFleetIds: string[];
}

export interface RpcLogSourceLike {
  getBlockNumber(): Promise<bigint>;
  getLogs(params: {
    address?: Address | Address[];
    fromBlock: bigint;
    toBlock: bigint;
  }): Promise<Array<{ topics: readonly string[]; address: string; blockNumber: bigint }>>;
}

const CURSOR_STORAGE_PREFIX = "aether:u01:log_cursor:";

export function createMultiRpcPublicClient(rpcUrls: string[], chain?: Chain): PublicClient {
  if (!rpcUrls.length) {
    throw new Error("至少需要一個 RPC 節點 URL");
  }
  const transports = rpcUrls.map((url) =>
    http(url, {
      retryCount: 1,
      timeout: 8_000,
    })
  );
  return createPublicClient({
    chain,
    transport: transports.length === 1 ? transports[0] : fallback(transports, { rank: false }),
  });
}

export class MultiRpcLogReader {
  private readonly storage: KeyValueStorageLike;
  private readonly storageKey: string;
  private readonly rpcSources: RpcLogSourceLike[];
  private activeRpcIndex = 0;

  constructor(storage: KeyValueStorageLike, chainId: number, rpcSources: RpcLogSourceLike[]) {
    if (!rpcSources.length) throw new Error("rpcSources cannot be empty");
    this.storage = storage;
    this.storageKey = `${CURSOR_STORAGE_PREFIX}${chainId}`;
    this.rpcSources = rpcSources;
  }

  getActiveRpcIndex(): number {
    return this.activeRpcIndex;
  }

  loadCursor(): LogCursorState {
    const raw = this.storage.getItem(this.storageKey);
    if (!raw) {
      return {
        lastScannedBlock: "0",
        planetIds: [],
        orderIds: [],
        listingIds: [],
        exposedFleetIds: [],
      };
    }
    try {
      return JSON.parse(raw) as LogCursorState;
    } catch {
      return {
        lastScannedBlock: "0",
        planetIds: [],
        orderIds: [],
        listingIds: [],
        exposedFleetIds: [],
      };
    }
  }

  private saveCursor(state: LogCursorState): void {
    this.storage.setItem(this.storageKey, JSON.stringify(state));
  }

  private async withFailover<T>(fn: (source: RpcLogSourceLike) => Promise<T>): Promise<T> {
    let lastErr: unknown;
    for (let offset = 0; offset < this.rpcSources.length; offset++) {
      const idx = (this.activeRpcIndex + offset) % this.rpcSources.length;
      try {
        const result = await fn(this.rpcSources[idx]);
        this.activeRpcIndex = idx;
        return result;
      } catch (err) {
        lastErr = err;
      }
    }
    throw lastErr instanceof Error ? lastErr : new Error("所有 RPC 節點均無法回應");
  }

  /**
   * Incrementally scans logs from `lastScannedBlock + 1` to `latestBlock` in bounded chunks,
   * updating deduplicated ID caches and persisting the cursor.
   */
  async syncIncremental(params: {
    addresses?: Address[];
    topicMap: {
      planetMintedTopics: string[];
      orderPlacedTopics: string[];
      planetListedTopics: string[];
      fleetExposedTopics: string[];
    };
    maxChunkBlocks?: bigint;
  }): Promise<{ state: LogCursorState; scannedBlocks: bigint; rpcIndex: number }> {
    const state = this.loadCursor();
    const latest = await this.withFailover((s) => s.getBlockNumber());
    const lastScanned = BigInt(state.lastScannedBlock);
    if (latest <= lastScanned) {
      return { state, scannedBlocks: 0n, rpcIndex: this.activeRpcIndex };
    }

    const chunk = params.maxChunkBlocks ?? 2_000n;
    const planetSet = new Set(state.planetIds);
    const orderSet = new Set(state.orderIds);
    const listingSet = new Set(state.listingIds);
    const fleetSet = new Set(state.exposedFleetIds);

    let from = lastScanned === 0n ? 0n : lastScanned + 1n;
    let scanned = 0n;

    while (from <= latest) {
      const to = from + chunk - 1n > latest ? latest : from + chunk - 1n;
      const logs = await this.withFailover((s) =>
        s.getLogs({
          address: params.addresses,
          fromBlock: from,
          toBlock: to,
        })
      );
      for (const log of logs) {
        const t0 = log.topics[0]?.toLowerCase();
        const idHex = log.topics[1];
        if (!t0 || !idHex) continue;
        const idStr = BigInt(idHex).toString();
        if (params.topicMap.planetMintedTopics.includes(t0)) planetSet.add(idStr);
        if (params.topicMap.orderPlacedTopics.includes(t0)) orderSet.add(idStr);
        if (params.topicMap.planetListedTopics.includes(t0)) listingSet.add(idStr);
        if (params.topicMap.fleetExposedTopics.includes(t0)) fleetSet.add(idStr);
      }
      scanned += to - from + 1n;
      from = to + 1n;
    }

    const nextState: LogCursorState = {
      lastScannedBlock: latest.toString(),
      planetIds: [...planetSet],
      orderIds: [...orderSet],
      listingIds: [...listingSet],
      exposedFleetIds: [...fleetSet],
    };
    this.saveCursor(nextState);
    return { state: nextState, scannedBlocks: scanned, rpcIndex: this.activeRpcIndex };
  }
}
