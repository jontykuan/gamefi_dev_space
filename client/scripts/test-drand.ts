import assert from "node:assert/strict";
import http from "node:http";
import {
  DRAND_QUICKNET_CHAIN_HASH,
  decompressG1ToEip2537,
  fetchDrandRound,
} from "../src/drand.ts";

// Official drand Quicknet Round 1000 compressed 48-byte G1 signature
const ROUND_1000_COMPRESSED =
  "b44679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39";

const ROUND_1000_JSON = JSON.stringify({
  round: 1000,
  randomness: "fe290beca10872ef2fb164d2aa4442de4566183ec51c56ff3cd603d930e54fdd",
  signature: ROUND_1000_COMPRESSED,
});

// Authentic EIP-2537 128-byte uncompressed G1 signature from contracts/test/DrandQuicknetBeacon.t.sol
const EXPECTED_ROUND_1000_EIP2537 =
  "0x" +
  "00000000000000000000000000000000144679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39" +
  "0000000000000000000000000000000011f92e4521ef54f047b64b85fa98db2d46f0f44add1f60b93f8a0dbddd63b34f238657c2d93aed18b90bddd60a01b6d2";

const decompressed = decompressG1ToEip2537(ROUND_1000_COMPRESSED);
assert.equal(decompressed.toLowerCase(), EXPECTED_ROUND_1000_EIP2537.toLowerCase());
assert.equal(decompressed.length, 2 + 256);
console.log("[PASS] Offline vector: Round 1000 48B compressed -> 128B EIP-2537 matches DrandQuicknetBeacon.t.sol byte-for-byte");

// G-07a Test 1: Primary returns 500 -> fails over to fallback within < 3000ms
async function runFailoverTests() {
  let primaryMode: "500" | "hang" = "500";
  const primaryServer = http.createServer((_req, res) => {
    if (primaryMode === "500") {
      res.writeHead(500);
      res.end("Internal Server Error");
      return;
    }
    // hang mode: intentionally delay past requestTimeoutMs
    setTimeout(() => {
      if (!res.writableEnded) {
        res.writeHead(200);
        res.end(ROUND_1000_JSON);
      }
    }, 5000);
  });

  const fallbackServer = http.createServer((_req, res) => {
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(ROUND_1000_JSON);
  });

  await Promise.all([
    new Promise<void>((r) => primaryServer.listen(0, "127.0.0.1", r)),
    new Promise<void>((r) => fallbackServer.listen(0, "127.0.0.1", r)),
  ]);

  const pAddr = primaryServer.address() as { port: number };
  const fAddr = fallbackServer.address() as { port: number };
  const primaryUrl = `http://127.0.0.1:${pAddr.port}`;
  const fallbackUrl = `http://127.0.0.1:${fAddr.port}`;

  try {
    // Case A: HTTP 500 failover
    const t0 = performance.now();
    const res500 = await fetchDrandRound(1000, [primaryUrl, fallbackUrl], {
      requestTimeoutMs: 600,
      maxSweeps: 2,
    });
    const ms500 = performance.now() - t0;
    assert.equal(res500.endpointUsed, fallbackUrl);
    assert.equal(res500.signature, ROUND_1000_COMPRESSED);
    assert.ok(ms500 < 3000, `500 failover took ${ms500}ms >= 3000ms`);
    console.log(`[PASS] G-07a 500 failover to ${fallbackUrl} in ${ms500.toFixed(1)} ms (< 3000 ms)`);

    // Case B: Timeout failover
    primaryMode = "hang";
    const t1 = performance.now();
    const resTimeout = await fetchDrandRound(1000, [primaryUrl, fallbackUrl], {
      requestTimeoutMs: 500,
      maxSweeps: 2,
    });
    const msTimeout = performance.now() - t1;
    assert.equal(resTimeout.endpointUsed, fallbackUrl);
    assert.equal(resTimeout.signature, ROUND_1000_COMPRESSED);
    assert.ok(msTimeout < 3000, `Timeout failover took ${msTimeout}ms >= 3000ms`);
    console.log(`[PASS] G-07a timeout failover to ${fallbackUrl} in ${msTimeout.toFixed(1)} ms (< 3000 ms)`);
  } finally {
    primaryServer.closeAllConnections?.();
    fallbackServer.closeAllConnections?.();
    primaryServer.close();
    fallbackServer.close();
  }
}

await runFailoverTests();

const live = await fetchDrandRound(1000);
assert.equal(live.signature, ROUND_1000_COMPRESSED);
const liveDecompressed = decompressG1ToEip2537(live.signature);
assert.equal(liveDecompressed.toLowerCase(), EXPECTED_ROUND_1000_EIP2537.toLowerCase());
console.log(`[PASS] Live drand API (${DRAND_QUICKNET_CHAIN_HASH}) via ${live.endpointUsed} round 1000 matches EIP-2537 vector`);
