#!/usr/bin/env node
/**
 * S-19 / U-20a Playtest Release Packager:
 * Guarantees web/dist/app.js, web/dist/worker.js, Noir WASM assets,
 * deployments.json (with hard 22/22 non-zero gate on default chain 84532),
 * and strings/zh-TW.json are compiled and verified into client/dist/playtest-web/.
 */
import { execFileSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const clientDir = path.resolve(scriptDir, "..");
const webDir = path.join(clientDir, "web");
const outDir = path.join(clientDir, "dist", "playtest-web");

const REQUIRED_CONTRACT_KEYS = [
  "radar",
  "fsm",
  "pioneer",
  "hasher",
  "exploration",
  "fuel",
  "infra",
  "market",
  "planets",
  "lens",
  "deedMarket",
  "deedNft",
  "escrow",
  "docking",
  "mainPool",
  "ledger",
  "recipeEngine",
  "shipyard",
  "facilityRegistry",
  "shipRepair",
  "planetMarket",
  "combat",
];

function isValidNonZeroAddress(addr) {
  return (
    typeof addr === "string" &&
    /^0x[0-9a-fA-F]{40}$/.test(addr) &&
    addr.toLowerCase() !== "0x0000000000000000000000000000000000000000"
  );
}

function verifyDeploymentsGate(deploymentsPath) {
  if (!fs.existsSync(deploymentsPath)) {
    throw new Error(`Missing deployments.json at ${deploymentsPath}`);
  }
  const manifest = JSON.parse(fs.readFileSync(deploymentsPath, "utf8"));
  const allowLocalDefault = process.env.ALLOW_LOCAL_DEFAULT_CHAIN === "1";
  const defaultChainId = Number(manifest?.defaultChainId || 0);
  if (!allowLocalDefault && defaultChainId !== 84532) {
    throw new Error(
      `Playtest gate failed: defaultChainId must be 84532 (got ${defaultChainId}). Set ALLOW_LOCAL_DEFAULT_CHAIN=1 only for local Anvil packaging.`
    );
  }
  const targetChainId = allowLocalDefault ? defaultChainId : 84532;
  const net = manifest?.networks?.[String(targetChainId)];
  if (!net || typeof net !== "object") {
    throw new Error(`Playtest gate failed: missing network entry for chainId ${targetChainId} in deployments.json`);
  }
  const contracts = net.contracts || {};
  const missingOrInvalid = [];
  for (const key of REQUIRED_CONTRACT_KEYS) {
    if (!isValidNonZeroAddress(contracts[key])) {
      missingOrInvalid.push(`${key}=${String(contracts[key] ?? "<missing>")}`);
    }
  }
  if (missingOrInvalid.length > 0) {
    throw new Error(
      `Playtest gate failed: chain ${targetChainId} requires 22/22 valid non-zero contract addresses (${REQUIRED_CONTRACT_KEYS.length - missingOrInvalid.length}/22 valid). Invalid: ${missingOrInvalid.join(", ")}`
    );
  }
  return { targetChainId, validCount: REQUIRED_CONTRACT_KEYS.length };
}

// U-20a: Run hard deployment gate BEFORE building/packaging
try {
  const gateRes = verifyDeploymentsGate(path.join(webDir, "deployments.json"));
  console.log(`[package:playtest] Deployments gate passed: chain ${gateRes.targetChainId} (${gateRes.validCount}/22 valid non-zero keys)`);
} catch (err) {
  console.error(`[package:playtest] BLOCKED: ${err instanceof Error ? err.message : String(err)}`);
  process.exit(1);
}

execFileSync(process.execPath, [path.join(scriptDir, "build-web.mjs")], {
  cwd: clientDir,
  stdio: "inherit",
});

const requiredRelativePaths = [
  "index.html",
  "deployments.json",
  "dist/app.js",
  "dist/worker.js",
  "dist/build-manifest.json",
  "dist/acvm_js_bg.wasm",
  "dist/noirc_abi_wasm_bg.wasm",
  "strings/zh-TW.json",
  "styles/aether-shell.css",
];

for (const rel of requiredRelativePaths) {
  const full = path.join(webDir, rel);
  if (!fs.existsSync(full) || fs.statSync(full).size === 0) {
    throw new Error(`Playtest package verification failed: missing or empty ${rel}`);
  }
}

fs.rmSync(outDir, { recursive: true, force: true });
fs.cpSync(webDir, outDir, { recursive: true });

// Final sanity check on packaged output
for (const rel of requiredRelativePaths) {
  const full = path.join(outDir, rel);
  if (!fs.existsSync(full) || fs.statSync(full).size === 0) {
    throw new Error(`Packaged output missing ${rel}`);
  }
}

const manifest = JSON.parse(fs.readFileSync(path.join(outDir, "dist/build-manifest.json"), "utf8"));
const sha256 = (fp) => crypto.createHash("sha256").update(fs.readFileSync(fp)).digest("hex");
const appHash = sha256(path.join(outDir, "dist/app.js"));
const workerHash = sha256(path.join(outDir, "dist/worker.js"));
if (appHash !== manifest.appSha256 || workerHash !== manifest.workerSha256) {
  throw new Error(`Playtest SHA-256 mismatch: app=${appHash} vs ${manifest.appSha256}`);
}
console.log(
  `[package:playtest] Ready at ${path.relative(clientDir, outDir)} (${requiredRelativePaths.length} verified assets, dist/app.js=${fs.statSync(path.join(outDir, "dist/app.js")).size} B, sha256=${appHash.slice(0, 12)}...)`
);
