use aes_gcm::{
    aead::{Aead, KeyInit},
    Aes256Gcm, Nonce,
};
use rand::RngCore;
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::process::Command;
use std::time::Instant;

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct SecretCoordRecord {
    pub fleet_id: u64,
    pub x: u32,
    pub y: u32,
    pub z: u32,
    pub salt_hex: String,
    pub coord_hash_hex: String,
    pub backup_verified: bool,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ProofResult {
    pub circuit: String,
    pub proof_hex: String,
    pub public_inputs_hex: String,
    pub elapsed_ms: u128,
}

/// Initializes the local SQLite database for encrypted private state & star map.
pub fn init_vault_db(db_path: &PathBuf) -> Result<Connection, String> {
    let conn = Connection::open(db_path).map_err(|e| e.to_string())?;
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS encrypted_vault (
            fleet_id INTEGER PRIMARY KEY,
            nonce_hex TEXT NOT NULL,
            ciphertext_hex TEXT NOT NULL,
            coord_hash_hex TEXT NOT NULL,
            backup_verified INTEGER NOT NULL DEFAULT 0,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS radar_delegates (
            fleet_id INTEGER PRIMARY KEY,
            delegate_address TEXT NOT NULL,
            encrypted_key_hex TEXT NOT NULL
        );",
    )
    .map_err(|e| e.to_string())?;
    Ok(conn)
}

/// Encrypts a JSON-serialized secret payload with a 32-byte wallet-derived key (AES-256-GCM).
pub fn encrypt_payload(key_32: &[u8; 32], plaintext: &[u8]) -> Result<(String, String), String> {
    if plaintext.is_empty() {
        return Err("Refusing to encrypt empty backup payload".to_string());
    }
    let cipher = Aes256Gcm::new_from_slice(key_32).map_err(|e| e.to_string())?;
    let mut nonce_bytes = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut nonce_bytes);
    let ct = cipher
        .encrypt(Nonce::from_slice(&nonce_bytes), plaintext)
        .map_err(|e| e.to_string())?;
    Ok((hex::encode(nonce_bytes), hex::encode(ct)))
}

/// Decrypts an AES-256-GCM backup blob and verifies round-trip integrity.
pub fn decrypt_payload(key_32: &[u8; 32], nonce_hex: &str, ct_hex: &str) -> Result<Vec<u8>, String> {
    let cipher = Aes256Gcm::new_from_slice(key_32).map_err(|e| e.to_string())?;
    let nonce_bytes = hex::decode(nonce_hex).map_err(|e| e.to_string())?;
    let ct = hex::decode(ct_hex).map_err(|e| e.to_string())?;
    cipher
        .decrypt(Nonce::from_slice(&nonce_bytes), ct.as_ref())
        .map_err(|e| format!("Backup restore verification failed: {e}"))
}

/// Invokes the bundled native `bb` sidecar to generate an UltraHonk EVM proof.
#[tauri::command]
pub fn prove_with_bb_sidecar(
    bb_bin_path: String,
    circuit: String,
    bytecode_path: String,
    witness_path: String,
    vk_path: String,
    out_dir: String,
) -> Result<ProofResult, String> {
    let started = Instant::now();
    let status = Command::new(&bb_bin_path)
        .args([
            "prove",
            "-t",
            "evm",
            "-b",
            &bytecode_path,
            "-w",
            &witness_path,
            "-k",
            &vk_path,
            "-o",
            &out_dir,
        ])
        .status()
        .map_err(|e| format!("Failed to spawn bb sidecar: {e}"))?;

    if !status.success() {
        return Err(format!("bb prove exited with status {status}"));
    }

    let elapsed_ms = started.elapsed().as_millis();
    let proof_bytes = std::fs::read(format!("{out_dir}/proof")).map_err(|e| e.to_string())?;
    let pub_bytes = std::fs::read(format!("{out_dir}/public_inputs")).map_err(|e| e.to_string())?;

    Ok(ProofResult {
        circuit,
        proof_hex: format!("0x{}", hex::encode(proof_bytes)),
        public_inputs_hex: format!("0x{}", hex::encode(pub_bytes)),
        elapsed_ms,
    })
}

/// Verifies decrypted backup against non-zero salt & Poseidon2 coord_hash before unlocking first departure.
#[tauri::command]
pub fn mark_backup_verified(
    db_path: String,
    fleet_id: u64,
    key_hex: String,
    nonce_hex: String,
    ciphertext_hex: String,
    expected_salt_hex: String,
    expected_coord_hash_hex: String,
) -> Result<bool, String> {
    if expected_salt_hex.trim_start_matches("0x").chars().all(|c| c == '0') {
        return Err("Private fleet salt cannot be zero".to_string());
    }
    let key_vec = hex::decode(key_hex).map_err(|e| e.to_string())?;
    let key_32: [u8; 32] = key_vec
        .try_into()
        .map_err(|_| "Key must be 32 bytes".to_string())?;
    let decrypted = decrypt_payload(&key_32, &nonce_hex, &ciphertext_hex)?;
    let rec: SecretCoordRecord = serde_json::from_slice(&decrypted).map_err(|e| e.to_string())?;
    if rec.fleet_id != fleet_id
        || rec.salt_hex.to_lowercase() != expected_salt_hex.to_lowercase()
        || rec.coord_hash_hex.to_lowercase() != expected_coord_hash_hex.to_lowercase()
    {
        return Err("Restored backup does not match active fleet secret or coordHash".to_string());
    }
    let conn = init_vault_db(&PathBuf::from(db_path))?;
    let updated = conn
        .execute(
            "UPDATE encrypted_vault SET backup_verified = 1 WHERE fleet_id = ?1 AND lower(coord_hash_hex) = lower(?2)",
            params![fleet_id, expected_coord_hash_hex],
        )
        .map_err(|e| e.to_string())?;
    if updated == 0 {
        return Err("No matching fleet record found in encrypted_vault (empty vault bypass blocked)".to_string());
    }
    Ok(true)
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_shell::init())
        .invoke_handler(tauri::generate_handler![
            prove_with_bb_sidecar,
            mark_backup_verified
        ])
        .run(tauri::generate_context!())
        .expect("error while running Lastmoor Tauri application");
}
