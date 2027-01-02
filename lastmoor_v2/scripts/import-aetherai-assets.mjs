#!/usr/bin/env node
/**
 * Local Asset Ingestion Helper for AetherAI (aetherforgeai.com) PNG packs.
 * Drop your approved Nano Banana 3 -> AetherAI processed PNGs into:
 *   client_tauri/web/public/assets/aetherai/
 * Expected filenames:
 *   ship_0.png, ship_101.png, ship_201.png, ship_301.png,
 *   res_0.png, res_1.png, res_2.png, res_3.png, res_10.png,
 *   planet_public.png, planet_private.png, planet_silentport.png
 */
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const ASSET_DIR = path.join(ROOT, "client_tauri/web/public/assets/aetherai");
const OUT_JSON = path.join(ROOT, "client_tauri/web/src/assets/aetherai-slots.json");

const REQUIRED_SLOTS = [
  "ship_0",
  "ship_101",
  "ship_201",
  "ship_301",
  "res_0",
  "res_1",
  "res_2",
  "res_3",
  "res_10",
  "planet_public",
  "planet_private",
  "planet_silentport",
];

fs.mkdirSync(ASSET_DIR, { recursive: true });
fs.mkdirSync(path.dirname(OUT_JSON), { recursive: true });

const present = {};
const missing = [];

for (const slot of REQUIRED_SLOTS) {
  const pngPath = path.join(ASSET_DIR, `${slot}.png`);
  if (fs.existsSync(pngPath)) {
    const buf = fs.readFileSync(pngPath);
    // Verify PNG magic header (89 50 4E 47 0D 0A 1A 0A)
    const isPng = buf.length >= 24 && buf.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]));
    if (!isPng) {
      console.error(`[FAIL] ${slot}.png is not a valid PNG file`);
      process.exit(1);
    }
    const width = buf.readUInt32BE(16);
    const height = buf.readUInt32BE(20);
    present[slot] = { src: `/assets/aetherai/${slot}.png`, width, height };
  } else {
    missing.push(slot);
  }
}

fs.writeFileSync(OUT_JSON, JSON.stringify({ theme: "aetherai", present, missing }, null, 2) + "\n");
console.log(`[OK] AetherAI asset scan complete: ${Object.keys(present).length}/${REQUIRED_SLOTS.length} PNGs mapped (${missing.length} fallback to sci-fi SVG).`);
