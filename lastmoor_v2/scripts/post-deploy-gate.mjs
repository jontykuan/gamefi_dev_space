#!/usr/bin/env node
/**
 * Lastmoor v2.3.7 — Automated Post-Deploy Release Gate (Fail-Closed)
 * Usage:
 *   node scripts/post-deploy-gate.mjs <chainId> <rpcUrl> [--skip-export] [--allow-paused]
 *
 * Verifies:
 *  1. Deployment manifest exists (or runs export-manifest.mjs <chainId>) with schema 2.3.4 & 18/18 modules
 *  2. Live WorldCore.modules(...) matches all 18 expected addresses with non-empty bytecode
 *  3. Live Poseidon2Hasher.hashCoord([32771,32769,32775], 987654321) == Noir H1 expected vector
 *     (prevents v2.3.4 bricking of challengeTarget & createDeepSpaceOrder)
 *  4. Generated ABI bundle passes all 17/17 v2.3.4 named function signature checks
 *  5. WorldCore.paused() == false (unless --allow-paused is explicitly passed)
 *  6. Writes deployments/<chainId>.gate-report.json and exits non-zero on any failure
 */
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";

import { verifyStartupConnectivity, ALL_18_MODULE_KEYS, NOIR_H1_VECTOR } from "../client_tauri/src/startup-verify.mjs";
import { verifyV234AbiSignatures } from "../client_tauri/web/src/v234-client.mjs";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

async function main() {
  const args = process.argv.slice(2);
  const chainId = Number(args[0]);
  const rpcUrl = args[1];
  const skipExport = args.includes("--skip-export");
  const allowPaused = args.includes("--allow-paused");

  if (!Number.isInteger(chainId) || chainId <= 0 || !rpcUrl) {
    console.error("Usage: node scripts/post-deploy-gate.mjs <chainId> <rpcUrl> [--skip-export] [--allow-paused]");
    process.exit(1);
  }

  if (!skipExport) {
    execFileSync("node", ["scripts/export-manifest.mjs", String(chainId)], { cwd: ROOT, stdio: "inherit" });
  }

  const manifestPath = path.join(ROOT, `deployments/${chainId}.json`);
  if (!fs.existsSync(manifestPath)) {
    throw new Error(`MANIFEST_MISSING:${manifestPath}`);
  }
  const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));

  const modCount = Object.keys(manifest.modules || {}).length;
  if (modCount !== ALL_18_MODULE_KEYS.length) {
    throw new Error(`MODULE_COUNT_MISMATCH:expected=${ALL_18_MODULE_KEYS.length}:got=${modCount}`);
  }

  const startup = await verifyStartupConnectivity({
    rpcUrl,
    expectedChainId: chainId,
    worldCoreAddress: manifest.worldCore,
    expectedModules: manifest.modules,
    requireAll18Modules: true,
    verifyPoseidon2Vector: true,
  });

  if (!startup.poseidon2Verified) {
    throw new Error("POSEIDON2_HASHER_NOIR_H1_GATE_FAILED");
  }
  if (startup.clock.paused && !allowPaused) {
    throw new Error("WORLD_CORE_IS_PAUSED: unpause WorldCore or pass --allow-paused");
  }

  const abiCheck = verifyV234AbiSignatures();

  const report = {
    schemaVersion: "2.3.7-gate",
    checkedAt: new Date().toISOString(),
    chainId: startup.chainId,
    worldCore: startup.worldCore,
    verifiedModulesCount: Object.keys(startup.verifiedModules).length,
    poseidon2Hasher: startup.verifiedModules.POSEIDON2_HASHER,
    poseidon2NoirH1Vector: NOIR_H1_VECTOR.expectedHash,
    poseidon2Verified: startup.poseidon2Verified,
    abiManifestHash: abiCheck.abiManifestHash,
    abiSignaturesVerified: abiCheck.verifiedCount,
    worldPaused: startup.clock.paused,
    gameTime: startup.clock.gameTime,
    status: "PASS",
  };

  const reportPath = path.join(ROOT, `deployments/${chainId}.gate-report.json`);
  fs.writeFileSync(reportPath, JSON.stringify(report, null, 2));
  console.log(`[GATE PASS] Chain #${chainId} | 18/18 modules | Poseidon2 Noir H1 OK | ${abiCheck.verifiedCount}/17 ABI sigs | paused=${startup.clock.paused}`);
  console.log(`[GATE REPORT] ${reportPath}`);
}

main().catch((err) => {
  console.error(`[GATE FAIL] ${err.message}`);
  process.exit(1);
});
