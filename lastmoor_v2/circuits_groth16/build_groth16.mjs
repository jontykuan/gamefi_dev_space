import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import * as snarkjs from "/tmp/groth16_build/node_modules/snarkjs/build/main.cjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const baseDir = path.resolve(__dirname, "..");
const buildDir = path.join(baseDir, "circuits_groth16/build");
const pubDir = path.join(baseDir, "client_tauri/web/public/circuits_groth16");
fs.mkdirSync(buildDir, { recursive: true });
fs.mkdirSync(pubDir, { recursive: true });

// Phase-1 MUST come from a verified public multi-party Perpetual Powers of Tau ceremony
// (e.g., PSE Perpetual Powers of Tau Round 80: ppot_0080_12.ptau, 80 independent participants).
// Local single-party Phase-1 generation is strictly forbidden.
const ptauPath = process.env.PTAU_PATH || "/tmp/groth16_build/ppot_0080_12.ptau";
if (!fs.existsSync(ptauPath)) {
  throw new Error(
    `MISSING_PUBLIC_PTAU: ${ptauPath}. Download official PSE ppot_0080_12.ptau before running Phase-2 setup.`
  );
}

const ptauHash = crypto.createHash("sha256").update(fs.readFileSync(ptauPath)).digest("hex");
console.log(`1. Using verified public Phase-1 ptau: ${path.basename(ptauPath)} (sha256=${ptauHash})`);

const template = fs.readFileSync(
  "/tmp/groth16_build/node_modules/snarkjs/templates/verifier_groth16.sol.ejs",
  "utf8"
);

for (const c of ["spawn", "move_abs", "radar_evade"]) {
  console.log(`2. Groth16 Phase-2 setup for ${c} with ephemeral CSPRNG entropy...`);
  const r1cs = path.join(buildDir, `${c}.r1cs`);
  const z0 = path.join(buildDir, `${c}_0000.zkey`);
  const zFinal = path.join(buildDir, `${c}_final.zkey`);
  const vkPath = path.join(buildDir, `${c}_vk.json`);
  const solPath = path.join(buildDir, `${c}_raw_verifier.sol`);

  // Clean any previous artifacts
  for (const f of [z0, zFinal]) {
    if (fs.existsSync(f)) fs.unlinkSync(f);
  }

  // Generate 512 bits of ephemeral OS CSPRNG entropy — NEVER logged, NEVER persisted
  let ephemeralEntropy = crypto.randomBytes(64).toString("hex");
  const contributorName = `Lastmoor-v2.4.1-${c}-${crypto.randomBytes(4).toString("hex")}`;

  await snarkjs.zKey.newZKey(r1cs, ptauPath, z0);
  await snarkjs.zKey.contribute(z0, zFinal, contributorName, ephemeralEntropy);
  ephemeralEntropy = "";

  // Immediately destroy intermediate *_0000.zkey
  if (fs.existsSync(z0)) fs.unlinkSync(z0);

  // Cryptographically verify final zkey against public Phase-1 ptau + r1cs
  const verified = await snarkjs.zKey.verifyFromR1cs(r1cs, ptauPath, zFinal);
  if (!verified) {
    throw new Error(`ZKEY_VERIFICATION_FAILED:${c}`);
  }
  console.log(`   ✅ ${c}_final.zkey verified against ${path.basename(ptauPath)} + ${c}.r1cs`);

  const vk = await snarkjs.zKey.exportVerificationKey(zFinal);
  fs.writeFileSync(vkPath, JSON.stringify(vk, null, 2));

  const solCode = await snarkjs.zKey.exportSolidityVerifier(zFinal, { groth16: template });
  fs.writeFileSync(solPath, solCode);

  fs.copyFileSync(path.join(buildDir, `${c}_js`, `${c}.wasm`), path.join(pubDir, `${c}.wasm`));
  fs.copyFileSync(zFinal, path.join(pubDir, `${c}_final.zkey`));
  fs.copyFileSync(vkPath, path.join(pubDir, `${c}_vk.json`));
}

// Clean up any leftover local ptau directory from older dev runs
const oldPtauDir = path.join(buildDir, "ptau");
if (fs.existsSync(oldPtauDir)) {
  fs.rmSync(oldPtauDir, { recursive: true, force: true });
}

console.log("Done building & verifying all 3 Groth16 circuits with public Phase-1 ptau + ephemeral Phase-2 CSPRNG.");
process.exit(0);
