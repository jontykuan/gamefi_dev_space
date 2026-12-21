#!/usr/bin/env node
/**
 * S-19 / U-20a / U-21a Playtest Release Packager:
 * Guarantees web/dist/app.js, web/dist/worker.js, Noir WASM assets,
 * deployments.json (with hard 22/22 + live on-chain identity gate on chain 84532),
 * and strings/zh-TW.json are compiled and verified into client/dist/playtest-web/.
 */
import { execFileSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { verifyReleaseGate } from "./release-gate.mjs";

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const clientDir = path.resolve(scriptDir, "..");
const webDir = path.join(clientDir, "web");
const outDir = path.join(clientDir, "dist", "playtest-web");

// U-21a: Run shared hard deployment & on-chain identity gate BEFORE building/packaging
let gateRes;
try {
  gateRes = await verifyReleaseGate({
    deploymentsPath: path.join(webDir, "deployments.json"),
    stage: "package:playtest",
  });
  console.log(
    `[package:playtest] Release gate passed: mode=${gateRes.releaseMode}, chain=${gateRes.targetChainId} (${gateRes.validCount}/22, onChainVerified=${gateRes.onChainVerified})`
  );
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
  `[package:playtest] Ready at ${path.relative(clientDir, outDir)} (mode=${manifest.releaseMode}, ${requiredRelativePaths.length} verified assets, dist/app.js=${fs.statSync(path.join(outDir, "dist/app.js")).size} B, sha256=${appHash.slice(0, 12)}...)`
);
