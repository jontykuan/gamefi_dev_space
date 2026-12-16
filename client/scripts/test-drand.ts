import assert from "node:assert/strict";
import {
  DRAND_QUICKNET_CHAIN_HASH,
  decompressG1ToEip2537,
  fetchDrandRound,
} from "../src/drand.ts";

// Official drand Quicknet Round 1000 compressed 48-byte G1 signature
const ROUND_1000_COMPRESSED =
  "b44679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39";

// Authentic EIP-2537 128-byte uncompressed G1 signature from contracts/test/DrandQuicknetBeacon.t.sol
const EXPECTED_ROUND_1000_EIP2537 =
  "0x" +
  "00000000000000000000000000000000144679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39" +
  "0000000000000000000000000000000011f92e4521ef54f047b64b85fa98db2d46f0f44add1f60b93f8a0dbddd63b34f238657c2d93aed18b90bddd60a01b6d2";

const decompressed = decompressG1ToEip2537(ROUND_1000_COMPRESSED);
assert.equal(decompressed.toLowerCase(), EXPECTED_ROUND_1000_EIP2537.toLowerCase());
assert.equal(decompressed.length, 2 + 256);

console.log("[PASS] Offline vector: Round 1000 48B compressed -> 128B EIP-2537 matches DrandQuicknetBeacon.t.sol byte-for-byte");

const live = await fetchDrandRound(1000);
assert.equal(live.signature, ROUND_1000_COMPRESSED);
const liveDecompressed = decompressG1ToEip2537(live.signature);
assert.equal(liveDecompressed.toLowerCase(), EXPECTED_ROUND_1000_EIP2537.toLowerCase());
console.log(`[PASS] Live drand API (${DRAND_QUICKNET_CHAIN_HASH}) round 1000 matches EIP-2537 vector`);
