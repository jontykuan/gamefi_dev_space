/**
 * Lastmoor v2.3.13 — WASM ZK Prover Web Worker (bb.js 6.1.0 + noir_js 1.0.0)
 * Verified end-to-end against MoveAbsVerifier.sol via Foundry (verifierTarget: "evm").
 * Currently wired to NavigationEngine.initiateMove (move_abs); worker also supports spawn & radar_evade JSONs.
 */

const circuitCache = new Map();
const backendCache = new Map();
let bbApiPromise = null;

async function getBarretenbergApi() {
  if (!bbApiPromise) {
    bbApiPromise = (async () => {
      const { Barretenberg } = await import("@aztec-foundation/bb.js");
      const threads =
        typeof SharedArrayBuffer !== "undefined" && self.crossOriginIsolated
          ? Math.min(4, navigator.hardwareConcurrency || 2)
          : 1;
      return Barretenberg.new({ threads });
    })();
  }
  return bbApiPromise;
}

async function loadCircuitJson(circuitName, baseUrl) {
  if (circuitCache.has(circuitName)) return circuitCache.get(circuitName);
  const candidates = [
    `${baseUrl}/circuits/${circuitName}.json`,
    `/circuits/${circuitName}.json`,
    `./circuits/${circuitName}.json`,
  ];
  let lastErr = null;
  for (const url of candidates) {
    try {
      const res = await fetch(url);
      if (res.ok) {
        const json = await res.json();
        if (!json?.bytecode || !json?.abi) {
          throw new Error(`INVALID_CIRCUIT_ARTIFACT:${circuitName}`);
        }
        circuitCache.set(circuitName, json);
        return json;
      }
    } catch (e) {
      lastErr = e;
    }
  }
  throw new Error(`CIRCUIT_JSON_NOT_FOUND:${circuitName}:${lastErr?.message || "404"}`);
}

function bytesToHex(u8) {
  let out = "0x";
  for (let i = 0; i < u8.length; i++) {
    out += u8[i].toString(16).padStart(2, "0");
  }
  return out;
}

self.onmessage = async (ev) => {
  const { id, circuitName, inputs, baseUrl = "" } = ev.data || {};
  try {
    if (!circuitName || !inputs) {
      throw new Error("ZK_WORKER_INVALID_REQUEST: missing circuitName or inputs");
    }
    const [circuit, { Noir }, { UltraHonkBackend }, api] = await Promise.all([
      loadCircuitJson(circuitName, baseUrl),
      import("@noir-lang/noir_js"),
      import("@aztec-foundation/bb.js"),
      getBarretenbergApi(),
    ]);

    const noir = new Noir(circuit);
    const { witness } = await noir.execute(inputs);

    let backend = backendCache.get(circuitName);
    if (!backend) {
      backend = new UltraHonkBackend(circuit.bytecode, api);
      backendCache.set(circuitName, backend);
    }

    // Verified against deployed BaseZKHonkVerifier (MoveAbsVerifier.sol): verifierTarget: "evm"
    const proofData = await backend.generateProof(witness, { verifierTarget: "evm" });
    const localOk = await backend.verifyProof(proofData, { verifierTarget: "evm" });
    if (!localOk) {
      throw new Error(`ZK_LOCAL_SELF_VERIFY_FAILED:${circuitName}`);
    }

    const proofHex = bytesToHex(proofData.proof);
    self.postMessage({
      id,
      ok: true,
      proofHex,
      publicInputs: proofData.publicInputs || [],
      circuitName,
      backend: "bbjs_6.1.0_ultrahonk_evm",
    });
  } catch (err) {
    self.postMessage({
      id,
      ok: false,
      error: err?.message || String(err),
    });
  }
};
