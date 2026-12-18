import { webcrypto } from "node:crypto";
if (!globalThis.crypto) {
  (globalThis as unknown as { crypto: Crypto }).crypto = webcrypto as unknown as Crypto;
}
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { privateKeyToAccount } from "viem/accounts";
import { keccak256, toBytes } from "viem";
import type { KeyValueStorageLike } from "../src/salt-vault.ts";
import {
  buildEip712SaltTypedData,
  deriveSaltWithWallet,
  exportEncryptedCoordSnapshotB64,
  importEncryptedCoordSnapshotB64,
  EIP712_PHISHING_WARNING_ZH,
  EIP712_SALT_BOUNDARY_NOTICE_ZH,
} from "../src/u01/eip712-vault.ts";
import { PendingCoordWal } from "../src/u01/pending-wal.ts";
import { MultiRpcLogReader, type RpcLogSourceLike } from "../src/u01/rpc-reader.ts";
import { translateContractError, getErrorSelectorMap } from "../src/u01/error-translator.ts";

class MemoryStorage implements KeyValueStorageLike {
  private map = new Map<string, string>();
  get length() { return this.map.size; }
  key(i: number) { return [...this.map.keys()][i] ?? null; }
  getItem(k: string) { return this.map.get(k) ?? null; }
  setItem(k: string, v: string) { this.map.set(k, v); }
  removeItem(k: string) { this.map.delete(k); }
}

function collectAllSolidityErrorNames(dir: string): string[] {
  const names = new Set<string>();
  const walk = (d: string) => {
    for (const entry of fs.readdirSync(d, { withFileTypes: true })) {
      const full = path.join(d, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.name.endsWith(".sol")) {
        const txt = fs.readFileSync(full, "utf8");
        for (const m of txt.matchAll(/^\s*error\s+([A-Za-z0-9_]+)\(/gm)) {
          names.add(m[1]);
        }
      }
    }
  };
  walk(dir);
  return [...names].sort();
}

async function main() {
  // 1. Cross-browser deterministic EIP-712 salt recovery + phishing warning + boundary notice
  const account = privateKeyToAccount("0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d");
  const typedData = buildEip712SaltTypedData(84532);
  assert.equal(typedData.domain.name, "Project Aether Salt Derivation");
  assert.equal(typedData.message.warning, EIP712_PHISHING_WARNING_ZH);
  assert.ok(EIP712_SALT_BOUNDARY_NOTICE_ZH.includes("無法救回深空私密座標"));

  const browserA = await deriveSaltWithWallet(account, 84532, 7n, 0n);
  const browserB = await deriveSaltWithWallet(account, 84532, 7n, 0n);
  assert.equal(browserA.salt, browserB.salt, "different browser must recover identical salt");
  assert.ok(browserA.salt.startsWith("0x00") && browserA.salt.length === 66, "salt must be BN254-safe 31-byte");

  // 2. Encrypted coordinate snapshot Base64 copy/paste escape hatch
  const b64 = await exportEncryptedCoordSnapshotB64(
    { "7": { x: "1234", y: "-567", z: "890", salt: browserA.salt } },
    "strong-passphrase-123"
  );
  assert.ok(!b64.includes("\n") && b64.length > 40, "Base64 snapshot should be single-line copy-pasteable");
  const restored = await importEncryptedCoordSnapshotB64(b64, "strong-passphrase-123");
  assert.equal(restored["7"].x, "1234");
  assert.equal(restored["7"].salt, browserA.salt);

  // 3. Pending WAL survives page refresh without losing coordinates
  const storage = new MemoryStorage();
  const wal1 = new PendingCoordWal(storage);
  const pending = wal1.appendPending({
    fleetId: "7",
    action: "move",
    fromX: "0", fromY: "0", fromZ: "0",
    toX: "1234", toY: "-567", toZ: "890",
    salt: browserA.salt,
    targetCoordHash: "0x1234",
  });
  wal1.markSubmitted(pending.id, "0xdeadbeef");

  // Simulate full browser refresh: brand-new PendingCoordWal instance reading same storage
  const walAfterRefresh = new PendingCoordWal(storage);
  const unresolved = walAfterRefresh.getUnresolved();
  assert.equal(unresolved.length, 1);
  assert.equal(unresolved[0].toX, "1234");
  assert.equal(unresolved[0].txHash, "0xdeadbeef");
  walAfterRefresh.markConfirmed(pending.id);
  assert.equal(walAfterRefresh.getUnresolved().length, 0);

  // 4. Multi-RPC failover + incremental getLogs cursor cache
  const failingRpc: RpcLogSourceLike = {
    async getBlockNumber() { throw new Error("RPC #1 timeout"); },
    async getLogs() { throw new Error("RPC #1 timeout"); },
  };
  let logCalls = 0;
  const planetTopic = keccak256(toBytes("PlanetMintedWithDeed(uint256,uint256,address,uint32,int32,int32,int32)")).toLowerCase();
  const healthyRpc: RpcLogSourceLike = {
    async getBlockNumber() { return 500n; },
    async getLogs({ fromBlock, toBlock }) {
      logCalls++;
      if (fromBlock <= 100n && toBlock >= 100n) {
        return [{ topics: [planetTopic, "0x0000000000000000000000000000000000000000000000000000000000000002"], address: "0x01", blockNumber: 100n }];
      }
      return [];
    },
  };
  const reader = new MultiRpcLogReader(storage, 84532, [failingRpc, healthyRpc]);
  const topicMap = {
    planetMintedTopics: [planetTopic],
    orderPlacedTopics: [],
    planetListedTopics: [],
    fleetExposedTopics: [],
  };
  const sync1 = await reader.syncIncremental({ topicMap, maxChunkBlocks: 500n });
  assert.equal(sync1.rpcIndex, 1, "should failover to healthy RPC #2");
  assert.deepEqual(sync1.state.planetIds, ["2"]);
  assert.equal(sync1.state.lastScannedBlock, "500");

  // Second sync at same head scans 0 blocks (cursor cached!)
  const callsBefore = logCalls;
  const sync2 = await reader.syncIncremental({ topicMap, maxChunkBlocks: 500n });
  assert.equal(sync2.scannedBlocks, 0n);
  assert.equal(logCalls, callsBefore);

  // 5. 100% Solidity Custom Error Traditional Chinese translation check (all 270 errors!)
  const allErrors = collectAllSolidityErrorNames(path.resolve("../contracts/src"));
  assert.ok(allErrors.length >= 270, `expected >= 270 Solidity errors, got ${allErrors.length}`);
  for (const errName of allErrors) {
    const tr = translateContractError(new Error(`execution reverted: ${errName}()`));
    assert.equal(tr.code, errName, `missing translation for ${errName}`);
    assert.ok(tr.titleZh.length > 0 && tr.reasonZh.length > 0 && tr.actionZh.length > 0);
  }
  // Also verify 4-byte selector lookup works directly
  const selMap = getErrorSelectorMap();
  const sampleSel = Object.keys(selMap)[0];
  const bySel = translateContractError({ data: `${sampleSel}00000000` });
  assert.equal(bySel.code, selMap[sampleSel]);

  console.log(`U-01 PASS: EIP-712 salt, Base64 snapshot, WAL refresh recovery, multi-RPC cursor, and ${allErrors.length}/${allErrors.length} Custom Errors translated to zh-Hant.`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
