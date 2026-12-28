use aes_gcm::{aead::Aead, Aes256Gcm, KeyInit, Nonce};
use k256::ecdsa::SigningKey;
use sha3::{Digest, Keccak256};
use rand::RngCore;
use rusqlite::{params, Connection};
use scrypt::{scrypt, Params as ScryptParams};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Manager, State};
use tauri_plugin_shell::ShellExt;
use tempfile::tempdir;
use tokio::time::timeout;

const PROVE_TIMEOUT_MS: u64 = 2000;

/// In-memory unlocked vault key custody (never returned to WebView JS).
pub struct VaultState {
    pub unlocked_key: Mutex<Option<[u8; 32]>>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ProofOutput {
    pub proof_hex: String,
    pub public_inputs_hex: String,
    pub elapsed_ms: u128,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct CombatSaltRecord {
    pub chain_id: u64,
    pub combat_engine: String,
    pub challenge_id: u64,
    pub side_owner: String,
    pub payload_json: String,
    pub status: String,
}

fn app_db_path(app: &AppHandle) -> Result<PathBuf, String> {
    let dir = app.path().app_data_dir().map_err(|e| format!("APP_DATA_DIR_ERR: {}", e))?;
    std::fs::create_dir_all(&dir).map_err(|e| format!("MKDIR_ERR: {}", e))?;
    Ok(dir.join("lastmoor_v2_2.sqlite"))
}

pub fn init_vault_db(app: &AppHandle) -> Result<Connection, String> {
    let conn = Connection::open(app_db_path(app)?).map_err(|e| format!("SQLITE_OPEN_ERR: {}", e))?;
    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA synchronous = FULL;
         CREATE TABLE IF NOT EXISTS vault_meta (
             id INTEGER PRIMARY KEY CHECK (id = 1),
             kdf_salt_hex TEXT NOT NULL,
             verifier_ct_hex TEXT NOT NULL,
             verifier_nonce_hex TEXT NOT NULL
         );
         CREATE TABLE IF NOT EXISTS encrypted_vault (
             scope_key TEXT PRIMARY KEY,
             nonce_hex TEXT NOT NULL,
             ciphertext_hex TEXT NOT NULL,
             backup_verified INTEGER NOT NULL DEFAULT 0,
             updated_at INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS radar_delegates (
             scope_key TEXT PRIMARY KEY,
             delegate_address TEXT NOT NULL,
             nonce_hex TEXT NOT NULL,
             encrypted_privkey_hex TEXT NOT NULL
         );
         CREATE TABLE IF NOT EXISTS pending_moves (
             scope_key TEXT PRIMARY KEY,
             nonce_hex TEXT NOT NULL,
             ciphertext_hex TEXT NOT NULL,
             state TEXT NOT NULL,
             updated_at INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS combat_salts (
             salt_key TEXT PRIMARY KEY,
             chain_id INTEGER NOT NULL,
             combat_engine TEXT NOT NULL,
             challenge_id INTEGER NOT NULL,
             side_owner TEXT NOT NULL,
             nonce_hex TEXT NOT NULL,
             ciphertext_hex TEXT NOT NULL,
             status TEXT NOT NULL,
             updated_at INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS sync_cursor (
             chain_id INTEGER PRIMARY KEY,
             last_block INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS block_hashes (
             chain_id INTEGER NOT NULL,
             block_number INTEGER NOT NULL,
             block_hash TEXT NOT NULL,
             PRIMARY KEY (chain_id, block_number)
         );
         CREATE TABLE IF NOT EXISTS event_logs (
             chain_id INTEGER NOT NULL,
             block_number INTEGER NOT NULL,
             log_index INTEGER NOT NULL,
             contract_addr TEXT NOT NULL,
             event_name TEXT NOT NULL,
             payload_json TEXT NOT NULL,
             PRIMARY KEY (chain_id, block_number, log_index)
         );",
    )
    .map_err(|e| format!("SQLITE_SCHEMA_ERR: {}", e))?;
    Ok(conn)
}

fn derive_key(passphrase: &str, salt: &[u8]) -> Result<[u8; 32], String> {
    if passphrase.len() < 8 {
        return Err("PASSPHRASE_TOO_SHORT".into());
    }
    let params = ScryptParams::recommended();
    let mut out = [0u8; 32];
    scrypt(passphrase.as_bytes(), salt, &params, &mut out).map_err(|e| format!("KDF_ERR: {}", e))?;
    Ok(out)
}

fn get_unlocked_key(state: &State<'_, VaultState>) -> Result<[u8; 32], String> {
    let guard = state.unlocked_key.lock().map_err(|_| "VAULT_LOCK_POISONED".to_string())?;
    guard.ok_or_else(|| "VAULT_LOCKED".to_string())
}

fn encrypt_bytes(key: &[u8; 32], plaintext: &[u8]) -> Result<(String, String), String> {
    let cipher = Aes256Gcm::new_from_slice(key).map_err(|e| format!("CIPHER_ERR: {}", e))?;
    let mut nonce_bytes = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut nonce_bytes);
    let ct = cipher
        .encrypt(Nonce::from_slice(&nonce_bytes), plaintext)
        .map_err(|_| "ENCRYPT_FAILED".to_string())?;
    Ok((hex::encode(nonce_bytes), hex::encode(ct)))
}

fn decrypt_bytes(key: &[u8; 32], nonce_hex: &str, ct_hex: &str) -> Result<Vec<u8>, String> {
    let nonce_vec = hex::decode(nonce_hex).map_err(|_| "BAD_NONCE_HEX".to_string())?;
    let ct_vec = hex::decode(ct_hex).map_err(|_| "BAD_CT_HEX".to_string())?;
    let cipher = Aes256Gcm::new_from_slice(key).map_err(|e| format!("CIPHER_ERR: {}", e))?;
    cipher
        .decrypt(Nonce::from_slice(&nonce_vec), ct_vec.as_slice())
        .map_err(|_| "DECRYPT_FAILED".to_string())
}

fn validate_hex32(val: &str, allow_zero: bool) -> Result<[u8; 32], String> {
    let clean = val.trim().trim_start_matches("0x");
    if clean.len() != 64 {
        return Err("INVALID_BYTES32_LENGTH".into());
    }
    let decoded = hex::decode(clean).map_err(|_| "INVALID_BYTES32_HEX".to_string())?;
    let mut out = [0u8; 32];
    out.copy_from_slice(&decoded);
    if !allow_zero && out.iter().all(|&b| b == 0) {
        return Err("ZERO_BYTES32_FORBIDDEN".into());
    }
    Ok(out)
}

mod commands {
    use super::*;
#[tauri::command]
pub async fn vault_unlock(
    app: AppHandle,
    state: State<'_, VaultState>,
    passphrase: String,
) -> Result<bool, String> {
    let conn = init_vault_db(&app)?;
    let existing: Result<(String, String, String), _> = conn.query_row(
        "SELECT kdf_salt_hex, verifier_nonce_hex, verifier_ct_hex FROM vault_meta WHERE id = 1",
        [],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    );
    let key = match existing {
        Ok((salt_hex, nonce_hex, ct_hex)) => {
            let salt = hex::decode(salt_hex).map_err(|_| "CORRUPT_KDF_SALT".to_string())?;
            let k = derive_key(&passphrase, &salt)?;
            let plain = decrypt_bytes(&k, &nonce_hex, &ct_hex)?;
            if plain != b"LASTMOOR_V2_2_VAULT_OK" {
                return Err("INVALID_PASSPHRASE".into());
            }
            k
        }
        Err(_) => {
            let mut salt = [0u8; 16];
            rand::thread_rng().fill_bytes(&mut salt);
            let k = derive_key(&passphrase, &salt)?;
            let (nonce_hex, ct_hex) = encrypt_bytes(&k, b"LASTMOOR_V2_2_VAULT_OK")?;
            conn.execute(
                "INSERT INTO vault_meta (id, kdf_salt_hex, verifier_ct_hex, verifier_nonce_hex) VALUES (1, ?1, ?2, ?3)",
                params![hex::encode(salt), ct_hex, nonce_hex],
            )
            .map_err(|e| format!("VAULT_INIT_ERR: {}", e))?;
            k
        }
    };
    *state.unlocked_key.lock().map_err(|_| "LOCK_ERR".to_string())? = Some(key);
    Ok(true)
}

#[tauri::command]
pub async fn vault_save_coord(
    app: AppHandle,
    state: State<'_, VaultState>,
    scope_key: String,
    payload_json: String,
    salt_hex: String,
    coord_hash_hex: String,
) -> Result<bool, String> {
    let _ = validate_hex32(&salt_hex, false)?;
    let _ = validate_hex32(&coord_hash_hex, false)?;
    let key = get_unlocked_key(&state)?;
    let (nonce_hex, ct_hex) = encrypt_bytes(&key, payload_json.as_bytes())?;
    let conn = init_vault_db(&app)?;
    conn.execute(
        "INSERT OR REPLACE INTO encrypted_vault (scope_key, nonce_hex, ciphertext_hex, backup_verified, updated_at)
         VALUES (?1, ?2, ?3, 0, strftime('%s','now'))",
        params![scope_key, nonce_hex, ct_hex],
    )
    .map_err(|e| format!("SQLITE_WRITE_ERR: {}", e))?;
    Ok(true)
}

#[tauri::command]
pub async fn vault_reset_after_tow(
    app: AppHandle,
    state: State<'_, VaultState>,
    scope_key: String,
    payload_json: String,
    verified_public_coord_hash_hex: String,
) -> Result<bool, String> {
    let _ = validate_hex32(&verified_public_coord_hash_hex, false)?;
    let key = get_unlocked_key(&state)?;
    let (nonce_hex, ct_hex) = encrypt_bytes(&key, payload_json.as_bytes())?;
    let conn = init_vault_db(&app)?;
    conn.execute(
        "INSERT OR REPLACE INTO encrypted_vault (scope_key, nonce_hex, ciphertext_hex, backup_verified, updated_at)
         VALUES (?1, ?2, ?3, 1, strftime('%s','now'))",
        params![scope_key, nonce_hex, ct_hex],
    )
    .map_err(|e| format!("SQLITE_TOW_ERR: {}", e))?;
    Ok(true)
}

#[tauri::command]
pub async fn vault_save_combat_salt(
    app: AppHandle,
    state: State<'_, VaultState>,
    record: CombatSaltRecord,
) -> Result<bool, String> {
    let key = get_unlocked_key(&state)?;
    let salt_key = format!(
        "{}:{}:{}:{}",
        record.chain_id,
        record.combat_engine.to_lowercase(),
        record.challenge_id,
        record.side_owner.to_lowercase()
    );
    let (nonce_hex, ct_hex) = encrypt_bytes(&key, record.payload_json.as_bytes())?;
    let conn = init_vault_db(&app)?;
    conn.execute(
        "INSERT OR REPLACE INTO combat_salts (salt_key, chain_id, combat_engine, challenge_id, side_owner, nonce_hex, ciphertext_hex, status, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, strftime('%s','now'))",
        params![
            salt_key,
            record.chain_id as i64,
            record.combat_engine.to_lowercase(),
            record.challenge_id as i64,
            record.side_owner.to_lowercase(),
            nonce_hex,
            ct_hex,
            record.status
        ],
    )
    .map_err(|e| format!("SQLITE_SALT_ERR: {}", e))?;
    Ok(true)
}

fn derive_eth_address(signing_key: &SigningKey) -> String {
    let pub_uncompressed = signing_key.verifying_key().to_encoded_point(false);
    let pub_tail = &pub_uncompressed.as_bytes()[1..]; // 64-byte uncompressed secp256k1 pubkey (X || Y)
    let digest = Keccak256::digest(pub_tail);
    format!("0x{}", hex::encode(&digest[12..]))
}

#[tauri::command]
pub async fn vault_get_delegate_address(
    app: AppHandle,
    state: State<'_, VaultState>,
    scope_key: String,
) -> Result<String, String> {
    let key = get_unlocked_key(&state)?;
    let conn = init_vault_db(&app)?;
    if let Ok((stored_addr, nonce_hex, enc_priv_hex)) = conn.query_row(
        "SELECT delegate_address, nonce_hex, encrypted_privkey_hex FROM radar_delegates WHERE scope_key = ?1",
        params![scope_key],
        |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?)),
    ) {
        // v2.3.9 Migration Guard: verify persisted address matches true Keccak-256(pubkey).
        // If created by pre-v2.3.9 buggy derivation, purge and regenerate cleanly.
        if let Ok(priv_bytes) = decrypt_bytes(&key, &nonce_hex, &enc_priv_hex) {
            if let Ok(sk) = SigningKey::from_slice(&priv_bytes) {
                let expected = derive_eth_address(&sk);
                if stored_addr.eq_ignore_ascii_case(&expected) {
                    return Ok(expected);
                }
            }
        }
        let _ = conn.execute("DELETE FROM radar_delegates WHERE scope_key = ?1", params![scope_key]);
    }
    let signing_key = SigningKey::random(&mut rand::thread_rng());
    let priv_bytes = signing_key.to_bytes();
    let addr = derive_eth_address(&signing_key);
    let (nonce_hex, ct_hex) = encrypt_bytes(&key, priv_bytes.as_slice())?;
    conn.execute(
        "INSERT OR REPLACE INTO radar_delegates (scope_key, delegate_address, nonce_hex, encrypted_privkey_hex) VALUES (?1, ?2, ?3, ?4)",
        params![scope_key, addr, nonce_hex, ct_hex],
    )
    .map_err(|e| format!("SQLITE_DELEGATE_ERR: {}", e))?;
    Ok(addr)
}

/// Async non-blocking Barretenberg sidecar prover with strict BaseDirectory::Resource resolution
/// and isolated per-call temp dir + 2,000 ms hard timeout.
#[tauri::command]
pub async fn zk_prove_circuit(
    app: AppHandle,
    circuit_name: String,
    witness_bytes: Vec<u8>,
) -> Result<ProofOutput, String> {
    let allowed = matches!(circuit_name.as_str(), "spawn" | "move_abs" | "radar_evade");
    if !allowed {
        return Err("UNSUPPORTED_CIRCUIT".into());
    }
    let res_dir = app
        .path()
        .resource_dir()
        .map_err(|e| format!("RESOURCE_DIR_ERR: {}", e))?
        .join("resources/circuits");
    let bytecode_path = res_dir.join(format!("{}.json", circuit_name));
    let vk_path = res_dir.join(format!("{}.vk", circuit_name));

    let tmp = tempdir().map_err(|e| format!("TEMPDIR_ERR: {}", e))?;
    let witness_path = tmp.path().join("witness.gz");
    tokio::fs::write(&witness_path, &witness_bytes)
        .await
        .map_err(|e| format!("WITNESS_WRITE_ERR: {}", e))?;

    let start = Instant::now();
    let cmd = app
        .shell()
        .sidecar("bb")
        .map_err(|e| format!("SIDECAR_RESOLVE_ERR: {}", e))?
        .args([
            "prove",
            "-t",
            "evm",
            "-b",
            bytecode_path.to_str().ok_or("BAD_BYTECODE_PATH")?,
            "-w",
            witness_path.to_str().ok_or("BAD_WITNESS_PATH")?,
            "-k",
            vk_path.to_str().ok_or("BAD_VK_PATH")?,
            "-o",
            tmp.path().to_str().ok_or("BAD_TMP_PATH")?,
        ]);

    let output = timeout(Duration::from_millis(PROVE_TIMEOUT_MS), cmd.output())
        .await
        .map_err(|_| "BB_PROVE_TIMEOUT_2000MS".to_string())?
        .map_err(|e| format!("BB_SPAWN_ERR: {}", e))?;

    if !output.status.success() {
        return Err(format!("BB_PROVE_FAILED: {}", String::from_utf8_lossy(&output.stderr)));
    }

    let proof = tokio::fs::read(tmp.path().join("proof"))
        .await
        .map_err(|e| format!("READ_PROOF_ERR: {}", e))?;
    let pub_inputs = tokio::fs::read(tmp.path().join("public_inputs"))
        .await
        .map_err(|e| format!("READ_PUB_ERR: {}", e))?;

    Ok(ProofOutput {
        proof_hex: format!("0x{}", hex::encode(proof)),
        public_inputs_hex: format!("0x{}", hex::encode(pub_inputs)),
        elapsed_ms: start.elapsed().as_millis(),
    })
}

}

pub fn run() {
    tauri::Builder::default()
        .manage(VaultState {
            unlocked_key: Mutex::new(None),
        })
        .plugin(tauri_plugin_shell::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_fs::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_notification::init())
        .invoke_handler(tauri::generate_handler![
            commands::vault_unlock,
            commands::vault_save_coord,
            commands::vault_reset_after_tow,
            commands::vault_save_combat_salt,
            commands::vault_get_delegate_address,
            commands::zk_prove_circuit
        ])
        .run(tauri::generate_context!())
        .expect("error while running Lastmoor v2.2 Tauri application");
}
