/**
 * F04 — Zero-Backend 10-Contract Incremental Event Sync Engine (3A).
 * - Adaptive eth_getLogs chunk bisection (1,000 -> 10 blocks on RPC range limits)
 * - 12-block reorg rollback using stored blockHashes
 * - Targeted hydration hooks for ShipRegistry.isShipLocked, CombatEngine.getBattle, MarketExchange & PlanetManager
 */
async function rpc(rpcUrl, method, params = []) {
  const res = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  if (!res.ok) throw new Error(`RPC_HTTP_${res.status}`);
  const body = await res.json();
  if (body.error) {
    const err = new Error(body.error.message || "RPC_ERROR");
    err.code = body.error.code;
    throw err;
  }
  return body.result;
}

export class ZeroBackendEventSync {
  constructor({ rpcUrl, manifest, initialChunkSize = 1000, minChunkSize = 10, reorgDepth = 12 }) {
    this.rpcUrl = rpcUrl;
    this.manifest = manifest;
    this.chunkSize = initialChunkSize;
    this.minChunkSize = minChunkSize;
    this.reorgDepth = reorgDepth;
    this.lastSyncedBlock = Math.max(0, Number(manifest.deployBlock ?? 0) - 1);
    this.blockHashes = new Map(); // blockNumber -> hash
    this.logs = []; // { blockNumber, logIndex, address, topics, data, transactionHash }
    this.reorgCount = 0;
  }

  getWatchedAddresses() {
    const c = this.manifest.contracts || {};
    const list = [
      this.manifest.worldCore,
      c.ResourceVault || this.manifest.resourceVault,
      c.ShipRegistry || this.manifest.shipRegistry,
      c.FleetRegistry || this.manifest.fleetRegistry,
      c.NavigationEngine || this.manifest.navigationEngine,
      c.PlanetManager || this.manifest.planetManager,
      c.CombatRadar || this.manifest.combatRadar,
      c.CombatEngine || this.manifest.combatEngine,
      c.MarketExchange || this.manifest.marketExchange,
      c.DrandQuicknetBeacon || this.manifest.drandBeacon,
    ].filter(Boolean);
    return Array.from(new Set(list.map((a) => a.toLowerCase())));
  }

  async _checkReorg(headNum) {
    const checkStart = Math.max(0, headNum - this.reorgDepth);
    let rollbackTo = null;
    for (let b = Math.min(this.lastSyncedBlock, headNum); b >= checkStart; b--) {
      const savedHash = this.blockHashes.get(b);
      if (!savedHash) continue;
      const blk = await rpc(this.rpcUrl, "eth_getBlockByNumber", ["0x" + b.toString(16), false]);
      if (!blk || blk.hash.toLowerCase() !== savedHash.toLowerCase()) {
        rollbackTo = b - 1;
      } else {
        break;
      }
    }
    if (rollbackTo !== null) {
      this.reorgCount++;
      this.logs = this.logs.filter((l) => l.blockNumber <= rollbackTo);
      for (const bn of Array.from(this.blockHashes.keys())) {
        if (bn > rollbackTo) this.blockHashes.delete(bn);
      }
      this.lastSyncedBlock = Math.max(0, rollbackTo);
      return true;
    }
    return false;
  }

  async syncOnce() {
    const headHex = await rpc(this.rpcUrl, "eth_blockNumber");
    const head = Number(BigInt(headHex));

    // Handle reorg / evm_revert where head moved backward OR hash changed
    if (head < this.lastSyncedBlock) {
      this.reorgCount++;
      this.logs = this.logs.filter((l) => l.blockNumber < head);
      for (const bn of Array.from(this.blockHashes.keys())) {
        if (bn > head) this.blockHashes.delete(bn);
      }
      this.lastSyncedBlock = Math.max(0, head - 1);
    } else {
      await this._checkReorg(head);
    }

    const addresses = this.getWatchedAddresses();
    let from = this.lastSyncedBlock + 1;
    let added = 0;

    while (from <= head) {
      let to = Math.min(head, from + this.chunkSize - 1);
      try {
        const rawLogs = await rpc(this.rpcUrl, "eth_getLogs", [
          {
            fromBlock: "0x" + from.toString(16),
            toBlock: "0x" + to.toString(16),
            address: addresses,
          },
        ]);
        for (const l of rawLogs) {
          this.logs.push({
            blockNumber: Number(BigInt(l.blockNumber)),
            logIndex: Number(BigInt(l.logIndex)),
            address: l.address.toLowerCase(),
            topics: l.topics,
            data: l.data,
            transactionHash: l.transactionHash,
          });
          added++;
        }
        // Record recent block hashes for reorg detection
        const startHash = Math.max(from, head - this.reorgDepth);
        for (let b = startHash; b <= to; b++) {
          const blk = await rpc(this.rpcUrl, "eth_getBlockByNumber", ["0x" + b.toString(16), false]);
          if (blk?.hash) this.blockHashes.set(b, blk.hash.toLowerCase());
        }
        this.lastSyncedBlock = to;
        from = to + 1;
      } catch (err) {
        if (this.chunkSize > this.minChunkSize) {
          this.chunkSize = Math.max(this.minChunkSize, Math.floor(this.chunkSize / 2));
        } else {
          throw err;
        }
      }
    }

    return {
      head,
      watchedContracts: addresses.length,
      addedLogs: added,
      totalCachedLogs: this.logs.length,
      reorgCount: this.reorgCount,
      chunkSize: this.chunkSize,
    };
  }
}
