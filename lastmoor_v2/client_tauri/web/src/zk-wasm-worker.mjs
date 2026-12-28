/**
 * Lastmoor v2.4.0 — Universal Groth16 WASM ZK Web Worker (snarkjs 0.7.5 + BN254 Poseidon2)
 * Replaces UltraHonk (3.4M gas / 7.6 KB) with Groth16 (~222K–250K gas / 256 bytes, ~14x cheaper).
 * Works identically on Windows Tauri WebView2, macOS/Linux Tauri, and standard browsers.
 */
import * as snarkjs from "snarkjs";

const CIRCUIT_ARTIFACTS = {
  spawn: {
    wasm: "/circuits_groth16/spawn.wasm",
    zkey: "/circuits_groth16/spawn_final.zkey",
    vk: "/circuits_groth16/spawn_vk.json",
  },
  move_abs: {
    wasm: "/circuits_groth16/move_abs.wasm",
    zkey: "/circuits_groth16/move_abs_final.zkey",
    vk: "/circuits_groth16/move_abs_vk.json",
  },
  radar_evade: {
    wasm: "/circuits_groth16/radar_evade.wasm",
    zkey: "/circuits_groth16/radar_evade_final.zkey",
    vk: "/circuits_groth16/radar_evade_vk.json",
  },
};

const vkCache = new Map();

function pad32(decOrHex) {
  return BigInt(decOrHex).toString(16).padStart(64, "0");
}

function encodeGroth16Proof256(proof) {
  // Solidity bn128 pairing expects Fq2 ordering: [pi_b[0][1], pi_b[0][0]], [pi_b[1][1], pi_b[1][0]]
  return (
    "0x" +
    pad32(proof.pi_a[0]) +
    pad32(proof.pi_a[1]) +
    pad32(proof.pi_b[0][1]) +
    pad32(proof.pi_b[0][0]) +
    pad32(proof.pi_b[1][1]) +
    pad32(proof.pi_b[1][0]) +
    pad32(proof.pi_c[0]) +
    pad32(proof.pi_c[1])
  );
}

function normalizeInputsForSnarkjs(inputs) {
  const out = {};
  for (const [k, v] of Object.entries(inputs || {})) {
    if (typeof v === "string" && /^0x[0-9a-fA-F]+$/.test(v.trim())) {
      out[k] = BigInt(v.trim()).toString(10);
    } else {
      out[k] = String(v);
    }
  }
  return out;
}

async function loadVk(circuitName, vkUrl) {
  if (vkCache.has(circuitName)) return vkCache.get(circuitName);
  const res = await fetch(vkUrl);
  if (!res.ok) throw new Error(`CIRCUIT_VK_FETCH_FAILED:${circuitName}:HTTP_${res.status}`);
  const vk = await res.json();
  vkCache.set(circuitName, vk);
  return vk;
}

async function handleProve({ circuitName, inputs }) {
  const art = CIRCUIT_ARTIFACTS[circuitName];
  if (!art) throw new Error(`UNKNOWN_ZK_CIRCUIT:${circuitName}`);

  const t0 = Date.now();
  const normInputs = normalizeInputsForSnarkjs(inputs);
  const [{ proof, publicSignals }, vk] = await Promise.all([
    snarkjs.groth16.fullProve(normInputs, art.wasm, art.zkey),
    loadVk(circuitName, art.vk),
  ]);

  // Fail-closed local self-verification before returning proof to caller
  const ok = await snarkjs.groth16.verify(vk, publicSignals, proof);
  if (!ok) {
    throw new Error(`GROTH16_SELF_VERIFY_FAILED:${circuitName}`);
  }

  const proofHex = encodeGroth16Proof256(proof);
  if (proofHex.length !== 2 + 512) {
    throw new Error(`INVALID_GROTH16_PROOF_BYTES:${(proofHex.length - 2) / 2}`);
  }

  return {
    proofHex,
    publicInputs: publicSignals.map((s) => "0x" + pad32(s)),
    elapsedMs: Date.now() - t0,
    proofBytes: 256,
  };
}

self.onmessage = async (event) => {
  const { id, type, payload } = event.data || {};
  if (type !== "PROVE") return;
  try {
    const result = await handleProve(payload);
    self.postMessage({ id, ok: true, result });
  } catch (err) {
    self.postMessage({
      id,
      ok: false,
      error: err?.message || String(err),
    });
  }
};
