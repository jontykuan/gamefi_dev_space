#!/usr/bin/env node
/**
 * S-19 Playtest Release Packager:
 * Guarantees web/dist/app.js, web/dist/worker.js, Noir WASM assets,
 * deployments.json, and strings/zh-TW.json are compiled and verified
 * into client/dist/playtest-web/ so fresh clones / deploys never 404.
 */
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const clientDir = path.resolve(scriptDir, "..");
const webDir = path.join(clientDir, "web");
const outDir = path.join(clientDir, "dist", "playtest-web");

execFileSync(process.execPath, [path.join(scriptDir, "build-web.mjs")], {
  cwd: clientDir,
  stdio: "inherit",
});

const requiredRelativePaths = [
  "index.html",
  "deployments.json",
  "dist/app.js",
  "dist/worker.js",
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

console.log(
  `[package:playtest] Ready at ${path.relative(clientDir, outDir)} (${requiredRelativePaths.length} verified assets, dist/app.js=${fs.statSync(path.join(outDir, "dist/app.js")).size} B)`
);
