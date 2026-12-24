/**
 * Lastmoor v2.3.7 — Tauri Desktop IPC Bridge (Vault + Barretenberg `bb` ZK Sidecar)
 * - Detects native Tauri v2 runtime (`window.__TAURI_INTERNALS__.invoke`)
 * - Exposes typed wrappers for `vault_unlock`, `vault_save_coord`, `vault_save_combat_salt`,
 *   `vault_get_delegate_address`, and `zk_prove_circuit`
 * - Fails closed with `REQUIRES_TAURI_DESKTOP_RUNTIME` when invoked in a plain browser
 */

export function isTauriRuntime() {
  return Boolean(
    typeof globalThis !== "undefined" &&
      globalThis.__TAURI_INTERNALS__ &&
      typeof globalThis.__TAURI_INTERNALS__.invoke === "function"
  );
}

async function invokeTauri(cmd, args = {}) {
  if (!isTauriRuntime()) {
    throw new Error(`REQUIRES_TAURI_DESKTOP_RUNTIME:${cmd}`);
  }
  return globalThis.__TAURI_INTERNALS__.invoke(cmd, args);
}

export async function tauriVaultUnlock(passphrase) {
  if (typeof passphrase !== "string" || passphrase.length < 8) {
    throw new Error("INVALID_PASSPHRASE_MIN_8_CHARS");
  }
  return invokeTauri("vault_unlock", { passphrase });
}

export async function tauriVaultSaveCoord({ scopeKey, payloadJson, saltHex, coordHashHex }) {
  return invokeTauri("vault_save_coord", {
    scope_key: scopeKey,
    payload_json: payloadJson,
    salt_hex: saltHex,
    coord_hash_hex: coordHashHex,
  });
}

export async function tauriVaultSaveCombatSalt({ chainId, combatEngine, challengeId, sideOwner, payloadJson, status = "STAGED" }) {
  return invokeTauri("vault_save_combat_salt", {
    record: {
      chain_id: Number(chainId),
      combat_engine: String(combatEngine).toLowerCase(),
      challenge_id: Number(challengeId),
      side_owner: String(sideOwner).toLowerCase(),
      payload_json: payloadJson,
      status,
    },
  });
}

export async function tauriGetDelegateAddress(scopeKey) {
  return invokeTauri("vault_get_delegate_address", { scope_key: scopeKey });
}

export async function tauriZkProveCircuit(circuitName, witnessBytes) {
  if (!["spawn", "move_abs", "radar_evade"].includes(circuitName)) {
    throw new Error(`UNSUPPORTED_CIRCUIT:${circuitName}`);
  }
  const arr = witnessBytes instanceof Uint8Array ? Array.from(witnessBytes) : witnessBytes;
  if (!Array.isArray(arr) || arr.length === 0) {
    throw new Error("EMPTY_WITNESS_BYTES");
  }
  return invokeTauri("zk_prove_circuit", {
    circuit_name: circuitName,
    witness_bytes: arr,
  });
}
