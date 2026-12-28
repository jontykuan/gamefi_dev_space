#!/usr/bin/env node
/**
 * Lastmoor v2.3.12 — Reproducible Tauri Build Pre-flight & Asset Sync
 * Runs automatically via tauri.conf.json beforeBuildCommand / web prebuild:
 *  1. Copies compiled Noir circuit JSONs into web/public/circuits/ (for WASM Worker)
 *     and src-tauri/resources/circuits/ (fail-fast if any circuit artifact is missing).
 *  2. Ensures web/public/deployments/84532.json exists (copies from repo deployments/ if present).
 *  3. Verifies src-tauri/icons/icon.ico exists so Windows MSI bundling never fails silently.
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const clientDir = path.resolve(__dirname, "..");
const repoRoot = path.resolve(clientDir, "..");

const CIRCUITS = ["move_abs", "spawn", "radar_evade"];
const webCircuitsDir = path.join(clientDir, "web", "public", "circuits");
const tauriCircuitsDir = path.join(clientDir, "src-tauri", "resources", "circuits");
const webDeployDir = path.join(clientDir, "web", "public", "deployments");
const iconIcoPath = path.join(clientDir, "src-tauri", "icons", "icon.ico");

function ensureDir(dir) {
  fs.mkdirSync(dir, { recursive: true });
}

function syncCircuits() {
  ensureDir(webCircuitsDir);
  ensureDir(tauriCircuitsDir);
  let synced = 0;
  for (const name of CIRCUITS) {
    const src = path.join(repoRoot, "circuits", name, "target", `${name}.json`);
    if (!fs.existsSync(src)) {
      throw new Error(
        `MISSING_CIRCUIT_ARTIFACT: ${src}\n` +
        `Please compile circuits first (nargo compile) before running Tauri build.`
      );
    }
    const dstWeb = path.join(webCircuitsDir, `${name}.json`);
    const dstTauri = path.join(tauriCircuitsDir, `${name}.json`);
    fs.copyFileSync(src, dstWeb);
    fs.copyFileSync(src, dstTauri);
    synced++;
  }
  console.log(`[prepare-tauri-build] Synced ${synced}/${CIRCUITS.length} Noir circuit JSONs -> web/public/circuits & src-tauri/resources/circuits`);
}

function syncDeploymentManifests() {
  ensureDir(webDeployDir);
  const srcDir = path.join(repoRoot, "deployments");
  if (fs.existsSync(srcDir)) {
    for (const fn of fs.readdirSync(srcDir)) {
      if (!fn.endsWith(".json")) continue;
      fs.copyFileSync(path.join(srcDir, fn), path.join(webDeployDir, fn));
    }
  }
  const baseSepolia = path.join(webDeployDir, "84532.json");
  if (!fs.existsSync(baseSepolia)) {
    console.warn(`[prepare-tauri-build] WARN: ${baseSepolia} not found (Base Sepolia LIVE mode requires web/public/deployments/84532.json)`);
  } else {
    console.log(`[prepare-tauri-build] Verified deployment manifest: web/public/deployments/84532.json`);
  }
}

function checkWindowsIcon() {
  const strict = process.argv.includes("--strict-icon");
  if (!fs.existsSync(iconIcoPath)) {
    const msg =
      `[prepare-tauri-build] ${strict ? "ERROR" : "WARN"}: Missing ${iconIcoPath}.\n` +
      `  Run once from client_tauri/: cargo tauri icon web/public/assets/production/emblems/emblem_01_orbital.png`;
    if (strict) throw new Error(msg);
    console.warn(msg);
  } else {
    console.log(`[prepare-tauri-build] Verified Windows MSI icon: src-tauri/icons/icon.ico`);
  }
}

syncCircuits();
syncDeploymentManifests();
checkWindowsIcon();
console.log("[prepare-tauri-build] PREFLIGHT OK");
