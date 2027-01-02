#!/usr/bin/env node
/**
 * Lastmoor v2.3.9 — Hardened Drand Quicknet (BLS12-381) Relayer for Base Sepolia (84532) & Local Anvil
 *
 * Pure Node 18+ ESM (zero external dependencies):
 *  - Fetches authentic Quicknet pulses from drand HTTP API (multi-endpoint failover)
 *  - Decompresses 48-byte compressed BLS12-381 G1 signature -> 128-byte EIP-2537 uncompressed G1 point
 *  - Idempotent: skips rounds already fulfilled on-chain via getRandomness(round)
 *  - Hardened v2.3.9: parses `cast send --json` receipt status === "0x1" AND re-reads on-chain
 *    `getRandomness(round)` after broadcast; throws on revert (never false-reports RELAYED)
 *  - Supports Foundry encrypted keystore (`--account <name>`) or `RELAYER_PK`
 *
 * Usage:
 *   node scripts/drand-quicknet-relayer.mjs --self-test
 *   node scripts/drand-quicknet-relayer.mjs --round latest --dry-run
 *   RPC_URL=$BASE_SEPOLIA_RPC_URL node scripts/drand-quicknet-relayer.mjs --chain 84532 --account lastmoor-relayer --round latest
 *   RPC_URL=$BASE_SEPOLIA_RPC_URL RELAYER_PK=$RELAYER_PK node scripts/drand-quicknet-relayer.mjs --chain 84532 --watch --interval 15000
 */
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const EXE = process.platform === "win32" ? ".exe" : "";
const CAST = process.env.CAST_BIN || path.join(os.homedir(), `.foundry/bin/cast${EXE}`);

export const QUICKNET_CHAIN_HASH = "52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971";
export const DRAND_ENDPOINTS = [
  "https://api.drand.sh",
  "https://api2.drand.sh",
  "https://api3.drand.sh",
  "https://drand.cloudflare.com",
];

const BLS_P =
  0x1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaabn;
const BLS_HALF_P = (BLS_P - 1n) / 2n;
const BLS_SQRT_EXP = (BLS_P + 1n) / 4n;

function modPow(base, exp, mod) {
  let result = 1n;
  let b = ((base % mod) + mod) % mod;
  let e = exp;
  while (e > 0n) {
    if (e & 1n) result = (result * b) % mod;
    b = (b * b) % mod;
    e >>= 1n;
  }
  return result;
}

export function decompressQuicknetG1(compressedHex) {
  const clean = String(compressedHex || "").trim().replace(/^0x/i, "").toLowerCase();
  if (!/^[0-9a-f]{96}$/.test(clean)) {
    throw new Error(`INVALID_COMPRESSED_G1_LEN:expected=96_hex:got=${clean.length}`);
  }
  const bytes = Buffer.from(clean, "hex");
  const flags = bytes[0];
  if ((flags & 0x80) === 0) throw new Error("G1_COMPRESSION_FLAG_NOT_SET");
  if ((flags & 0x40) !== 0) throw new Error("G1_INFINITY_POINT_FORBIDDEN");
  const yLarger = (flags & 0x20) !== 0;

  const xBytes = Buffer.from(bytes);
  xBytes[0] &= 0x1f;
  const x = BigInt("0x" + xBytes.toString("hex"));
  if (x >= BLS_P) throw new Error("G1_X_OUT_OF_FIELD");

  const rhs = (modPow(x, 3n, BLS_P) + 4n) % BLS_P;
  let y = modPow(rhs, BLS_SQRT_EXP, BLS_P);
  if ((y * y) % BLS_P !== rhs) throw new Error("G1_POINT_NOT_ON_CURVE");
  if ((y > BLS_HALF_P) !== yLarger) y = BLS_P - y;

  return "0x" + x.toString(16).padStart(128, "0") + y.toString(16).padStart(128, "0");
}

export function compressQuicknetG1(uncompressedHex) {
  const clean = String(uncompressedHex || "").trim().replace(/^0x/i, "").toLowerCase();
  if (!/^[0-9a-f]{256}$/.test(clean)) {
    throw new Error(`INVALID_UNCOMPRESSED_G1_LEN:expected=256_hex:got=${clean.length}`);
  }
  const xHex = clean.slice(32, 128);
  const y = BigInt("0x" + clean.slice(128, 256));
  const out = Buffer.from(xHex, "hex");
  out[0] |= y > BLS_HALF_P ? 0xa0 : 0x80;
  return "0x" + out.toString("hex");
}

export async function fetchQuicknetPulse(round = "latest") {
  const suffix = round === "latest" ? "latest" : String(Number(round));
  let lastErr = null;
  for (const base of DRAND_ENDPOINTS) {
    const url = `${base}/${QUICKNET_CHAIN_HASH}/public/${suffix}`;
    try {
      const res = await fetch(url, {
        headers: {
          "user-agent": "Mozilla/5.0 (compatible; Google-Agent; +https://developers.google.com/crawling/docs/crawlers-fetchers/google-agent)",
          accept: "application/json",
        },
        signal: AbortSignal.timeout(8000),
      });
      if (!res.ok) throw new Error(`HTTP_${res.status}`);
      const data = await res.json();
      if (!data?.round || !data?.signature) throw new Error("MALFORMED_DRAND_PULSE");
      const uncompressedG1 = decompressQuicknetG1(data.signature);
      const roundTrip = compressQuicknetG1(uncompressedG1).replace(/^0x/, "");
      if (roundTrip !== data.signature.toLowerCase()) throw new Error("G1_ROUNDTRIP_MISMATCH");
      return {
        endpoint: base,
        round: Number(data.round),
        signatureCompressed: "0x" + data.signature.toLowerCase(),
        proofUncompressed128: uncompressedG1,
      };
    } catch (err) {
      lastErr = err;
    }
  }
  throw new Error(`DRAND_FETCH_ALL_FAILED:${lastErr?.message || "unknown"}`);
}

function resolveBeaconAddress(args) {
  const idx = args.indexOf("--beacon");
  if (idx >= 0 && args[idx + 1]) return args[idx + 1];
  const chainIdx = args.indexOf("--chain");
  const chainId = chainIdx >= 0 ? args[chainIdx + 1] : "84532";
  const manifestPath = path.join(ROOT, `deployments/${chainId}.json`);
  if (!fs.existsSync(manifestPath)) {
    throw new Error(`MANIFEST_NOT_FOUND:${manifestPath} (or pass --beacon 0x...)`);
  }
  const m = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  const addr = m.modules?.DRAND_BEACON || m.drandBeacon || m.randomnessBeacon;
  if (!addr) throw new Error("DRAND_BEACON_ADDR_MISSING_IN_MANIFEST");
  return addr;
}

export function isRoundFulfilled(rpcUrl, beaconAddr, round) {
  const out = execFileSync(
    CAST,
    ["call", beaconAddr, "getRandomness(uint64)(bytes32,bool)", String(round), "--rpc-url", rpcUrl],
    { encoding: "utf8" }
  ).trim();
  const lines = out.split(/\r?\n/).map((l) => l.trim());
  return lines[1] === "true";
}

/**
 * Parses `cast send --json` receipt and enforces status === "0x1" (fail-closed on revert).
 */
export function assertReceiptSucceeded(castJsonOut) {
  let receipt;
  try {
    receipt = JSON.parse(castJsonOut);
  } catch {
    throw new Error(`INVALID_CAST_RECEIPT_JSON:${String(castJsonOut).slice(0, 160)}`);
  }
  const st = receipt?.status;
  const ok = st === "0x1" || st === 1 || st === "1" || st === true;
  if (!ok) {
    throw new Error(`RELAY_TX_REVERTED:status=${st}:tx=${receipt?.transactionHash || "unknown"}`);
  }
  return receipt;
}

function submitPulseOnChain({ rpcUrl, beaconAddr, relayerPk, relayerAccount, round, proofUncompressed128 }) {
  const authArgs = relayerAccount ? ["--account", relayerAccount] : ["--private-key", relayerPk];
  const raw = execFileSync(
    CAST,
    [
      "send",
      "--json",
      beaconAddr,
      "fulfillOrGet(uint64,bytes)",
      String(round),
      proofUncompressed128,
      "--rpc-url",
      rpcUrl,
      ...authArgs,
    ],
    { encoding: "utf8" }
  ).trim();
  return assertReceiptSucceeded(raw);
}

async function relayOnce({ rpcUrl, beaconAddr, relayerPk, relayerAccount, roundArg, dryRun }) {
  const pulse = await fetchQuicknetPulse(roundArg);
  if (dryRun) {
    console.log(
      `[DRY-RUN] round=${pulse.round} endpoint=${pulse.endpoint} compressed=${pulse.signatureCompressed.slice(0, 18)}… uncompressed128=${pulse.proofUncompressed128.slice(0, 26)}… (len=128B, roundtrip=OK)`
    );
    return pulse;
  }
  if (isRoundFulfilled(rpcUrl, beaconAddr, pulse.round)) {
    console.log(`[SKIP] round=${pulse.round} already fulfilled on ${beaconAddr}`);
    return pulse;
  }
  const receipt = submitPulseOnChain({
    rpcUrl,
    beaconAddr,
    relayerPk,
    relayerAccount,
    round: pulse.round,
    proofUncompressed128: pulse.proofUncompressed128,
  });
  // Double-check on-chain state after receipt confirmation
  if (!isRoundFulfilled(rpcUrl, beaconAddr, pulse.round)) {
    throw new Error(`POST_TX_NOT_FULFILLED:round=${pulse.round}:tx=${receipt.transactionHash}`);
  }
  console.log(`[RELAYED] round=${pulse.round} beacon=${beaconAddr} status=0x1 tx=${receipt.transactionHash}`);
  return { ...pulse, txHash: receipt.transactionHash };
}

function runSelfTest() {
  const g1Compressed =
    "0x97f1d3a73197d7942695638c4fa9ac0fc3688c4f9774b905a14e3a3f171bac586c55e83ff97a1aeffb3af00adb22c6bb";
  const g1ExpectedUncompressed =
    "0x0000000000000000000000000000000017f1d3a73197d7942695638c4fa9ac0fc3688c4f9774b905a14e3a3f171bac586c55e83ff97a1aeffb3af00adb22c6bb" +
    "0000000000000000000000000000000008b3f481e3aaa0f1a09e30ed741d8ae4fcf5e095d5d00af600db18cb2c04b3edd03cc744a2888ae40caa232946c5e7e1";

  const decompressed = decompressQuicknetG1(g1Compressed);
  if (decompressed !== g1ExpectedUncompressed) throw new Error("SELF_TEST_DECOMPRESS_MISMATCH");
  if (compressQuicknetG1(decompressed) !== g1Compressed) throw new Error("SELF_TEST_RECOMPRESS_MISMATCH");

  const negCompressed = "0xb7" + g1Compressed.slice(4);
  if (compressQuicknetG1(decompressQuicknetG1(negCompressed)) !== negCompressed) {
    throw new Error("SELF_TEST_NEG_RECOMPRESS_MISMATCH");
  }

  // Verify receipt status guard rejects status=0x0 reverts
  assertReceiptSucceeded(JSON.stringify({ status: "0x1", transactionHash: "0x" + "aa".repeat(32) }));
  let threw = false;
  try {
    assertReceiptSucceeded(JSON.stringify({ status: "0x0", transactionHash: "0x" + "bb".repeat(32) }));
  } catch (err) {
    threw = /RELAY_TX_REVERTED/.test(err.message);
  }
  if (!threw) throw new Error("SELF_TEST_REVERT_GUARD_FAILED");

  console.log("[PASS] drand-quicknet-relayer self-test: BLS12-381 G1 48B <-> 128B EIP-2537 + receipt status=0x0 revert guard OK");
}

async function main() {
  const args = process.argv.slice(2);
  if (args.includes("--self-test")) {
    runSelfTest();
    return;
  }
  const dryRun = args.includes("--dry-run");
  const watch = args.includes("--watch");
  const roundIdx = args.indexOf("--round");
  const roundArg = roundIdx >= 0 && args[roundIdx + 1] ? args[roundIdx + 1] : "latest";
  const intervalIdx = args.indexOf("--interval");
  const intervalMs = intervalIdx >= 0 && args[intervalIdx + 1] ? Number(args[intervalIdx + 1]) : 15_000;
  const acctIdx = args.indexOf("--account");
  const relayerAccount = acctIdx >= 0 && args[acctIdx + 1] ? args[acctIdx + 1] : null;

  const rpcUrl = process.env.RPC_URL || process.env.BASE_SEPOLIA_RPC_URL;
  const relayerPk = process.env.RELAYER_PK || process.env.RELAYER_PRIVATE_KEY;
  const beaconAddr = dryRun ? null : resolveBeaconAddress(args);

  if (!dryRun && (!rpcUrl || (!relayerAccount && !relayerPk))) {
    throw new Error("MISSING_ENV: set RPC_URL and either --account <keystore> or RELAYER_PK (or pass --dry-run)");
  }

  if (!watch) {
    await relayOnce({ rpcUrl, beaconAddr, relayerPk, relayerAccount, roundArg, dryRun });
    return;
  }

  console.log(`[WATCH] Drand Quicknet Relayer started | beacon=${beaconAddr} | interval=${intervalMs}ms`);
  while (true) {
    try {
      await relayOnce({ rpcUrl, beaconAddr, relayerPk, relayerAccount, roundArg: "latest", dryRun });
    } catch (err) {
      console.error(`[WATCH-WARN] ${err.message}`);
    }
    await new Promise((r) => setTimeout(r, intervalMs));
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch((err) => {
    console.error(`[RELAYER FAIL] ${err.message}`);
    process.exit(1);
  });
}
