/**
 * Lastmoor v2.4.2 — Encrypted Fleet Secret (coord, salt) Store (WebCrypto AES-256-GCM + PBKDF2-SHA256)
 * Dual-slot architecture:
 *   - Active slot: currently confirmed on-chain (coord, salt, coordHash)
 *   - Pending slot: in-transit destination (coord, salt, newCoordHash) written on initiateMove,
 *     automatically promoted to Active once completeMove/selfFinalize updates on-chain coordHash.
 * Zero plaintext coord/salt ever written to localStorage or exported JSON backups.
 */
import { BN254_FR } from "./v234-client.mjs";

const ACTIVE_STORAGE_PREFIX = "lastmoor.fleet_secret.v2.enc";
const PENDING_STORAGE_PREFIX = "lastmoor.fleet_pending_secret.v2.enc";
const PBKDF2_ITERATIONS = 210_000;

function getCrypto() {
  const c = globalThis.crypto;
  if (!c || !c.subtle || typeof c.getRandomValues !== "function") {
    throw new Error("WEBCRYPTO_UNAVAILABLE");
  }
  return c;
}

function getStorage() {
  try {
    if (typeof globalThis.localStorage !== "undefined") return globalThis.localStorage;
  } catch {}
  return null;
}

function toBase64(u8) {
  let bin = "";
  for (let i = 0; i < u8.length; i++) bin += String.fromCharCode(u8[i]);
  return typeof btoa === "function" ? btoa(bin) : Buffer.from(u8).toString("base64");
}

function fromBase64(b64) {
  if (typeof atob === "function") {
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  return new Uint8Array(Buffer.from(b64, "base64"));
}

function makeKey(chainId, account, fleetId, prefix = ACTIVE_STORAGE_PREFIX) {
  const cid = Number(chainId);
  const acc = String(account || "").toLowerCase();
  const fid = Number(fleetId);
  if (!Number.isInteger(cid) || cid <= 0) throw new Error("INVALID_SECRET_CHAIN_ID");
  if (!/^0x[0-9a-f]{40}$/.test(acc)) throw new Error("INVALID_SECRET_ACCOUNT");
  if (!Number.isInteger(fid) || fid <= 0) throw new Error("INVALID_SECRET_FLEET_ID");
  return `${prefix}:${cid}:${acc}:${fid}`;
}

function assertValidPassphrase(passphrase) {
  if (typeof passphrase !== "string" || passphrase.length < 4) {
    throw new Error("INVALID_VAULT_PASSPHRASE: 密碼長度至少需 4 個字元");
  }
}

function validateRecord({ chainId, account, fleetId, coord, salt, coordHash = "" }) {
  makeKey(chainId, account, fleetId);
  if (!Array.isArray(coord) || coord.length !== 3) throw new Error("INVALID_SECRET_COORD");
  const normCoord = coord.map((v) => {
    const n = Number(v);
    if (!Number.isInteger(n) || n < 0 || n > 65535) throw new Error("OUT_OF_RANGE_SECRET_COORD");
    return n;
  });
  const normSalt = String(salt || "").trim().toLowerCase();
  if (!/^0x[0-9a-f]{64}$/.test(normSalt)) throw new Error("INVALID_SECRET_SALT");
  const sBig = BigInt(normSalt);
  if (sBig === 0n || sBig >= BN254_FR) throw new Error("OUT_OF_FIELD_SECRET_SALT");
  return {
    v: 2,
    chainId: Number(chainId),
    account: String(account).toLowerCase(),
    fleetId: Number(fleetId),
    coord: normCoord,
    salt: normSalt,
    coordHash: String(coordHash || "").toLowerCase(),
    savedAt: Date.now(),
  };
}

async function deriveAesKey(passphrase, kdfSaltBytes, iterations = PBKDF2_ITERATIONS) {
  const c = getCrypto();
  const enc = new TextEncoder();
  const baseKey = await c.subtle.importKey("raw", enc.encode(passphrase), "PBKDF2", false, ["deriveKey"]);
  return c.subtle.deriveKey(
    { name: "PBKDF2", salt: kdfSaltBytes, iterations, hash: "SHA-256" },
    baseKey,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"]
  );
}

export async function encryptFleetSecretEnvelope(record, passphrase) {
  assertValidPassphrase(passphrase);
  const valid = validateRecord(record);
  const c = getCrypto();
  const kdfSalt = c.getRandomValues(new Uint8Array(16));
  const iv = c.getRandomValues(new Uint8Array(12));
  const key = await deriveAesKey(passphrase, kdfSalt, PBKDF2_ITERATIONS);
  const plaintext = new TextEncoder().encode(JSON.stringify(valid));
  const ctBuf = await c.subtle.encrypt({ name: "AES-GCM", iv }, key, plaintext);
  return {
    v: 2,
    alg: "AES-256-GCM",
    kdf: "PBKDF2-SHA256",
    iter: PBKDF2_ITERATIONS,
    kdfSalt: toBase64(kdfSalt),
    iv: toBase64(iv),
    ct: toBase64(new Uint8Array(ctBuf)),
    meta: {
      chainId: valid.chainId,
      account: valid.account,
      fleetId: valid.fleetId,
    },
  };
}

export async function decryptFleetSecretEnvelope(envelope, passphrase) {
  assertValidPassphrase(passphrase);
  if (!envelope || envelope.v !== 2 || envelope.alg !== "AES-256-GCM" || envelope.kdf !== "PBKDF2-SHA256") {
    throw new Error("UNSUPPORTED_OR_PLAINTEXT_ENVELOPE: 僅接受 AES-256-GCM v2 加密封裝");
  }
  const c = getCrypto();
  const kdfSalt = fromBase64(String(envelope.kdfSalt || ""));
  const iv = fromBase64(String(envelope.iv || ""));
  const ct = fromBase64(String(envelope.ct || ""));
  const iter = Number(envelope.iter || PBKDF2_ITERATIONS);
  if (kdfSalt.length !== 16 || iv.length !== 12 || ct.length < 16 || iter < 100_000) {
    throw new Error("CORRUPT_ENCRYPTED_ENVELOPE");
  }
  const key = await deriveAesKey(passphrase, kdfSalt, iter);
  let ptBuf;
  try {
    ptBuf = await c.subtle.decrypt({ name: "AES-GCM", iv }, key, ct);
  } catch {
    throw new Error("DECRYPT_FAILED_OR_WRONG_PASSPHRASE");
  }
  const parsed = JSON.parse(new TextDecoder().decode(ptBuf));
  return validateRecord(parsed);
}

// ─── ACTIVE SECRET SLOT ──────────────────────────────────────────────────────
export function hasEncryptedFleetSecret({ chainId, account, fleetId }) {
  const storage = getStorage();
  if (!storage) return false;
  try {
    return Boolean(storage.getItem(makeKey(chainId, account, fleetId, ACTIVE_STORAGE_PREFIX)));
  } catch {
    return false;
  }
}

export async function saveFleetSecretEncrypted({ chainId, account, fleetId, coord, salt, coordHash = "", passphrase }) {
  const key = makeKey(chainId, account, fleetId, ACTIVE_STORAGE_PREFIX);
  const envelope = await encryptFleetSecretEnvelope({ chainId, account, fleetId, coord, salt, coordHash }, passphrase);
  const storage = getStorage();
  if (storage) {
    storage.setItem(key, JSON.stringify(envelope));
  }
  return envelope;
}

export async function loadFleetSecretEncrypted({ chainId, account, fleetId, passphrase }) {
  const storage = getStorage();
  if (!storage) return null;
  const raw = storage.getItem(makeKey(chainId, account, fleetId, ACTIVE_STORAGE_PREFIX));
  if (!raw) return null;
  return decryptFleetSecretEnvelope(JSON.parse(raw), passphrase);
}

// ─── PENDING (IN-TRANSIT) SECRET SLOT ────────────────────────────────────────
export function hasPendingFleetSecret({ chainId, account, fleetId }) {
  const storage = getStorage();
  if (!storage) return false;
  try {
    return Boolean(storage.getItem(makeKey(chainId, account, fleetId, PENDING_STORAGE_PREFIX)));
  } catch {
    return false;
  }
}

export async function savePendingFleetSecretEncrypted({ chainId, account, fleetId, coord, salt, coordHash = "", passphrase }) {
  const key = makeKey(chainId, account, fleetId, PENDING_STORAGE_PREFIX);
  const envelope = await encryptFleetSecretEnvelope({ chainId, account, fleetId, coord, salt, coordHash }, passphrase);
  const storage = getStorage();
  if (storage) {
    storage.setItem(key, JSON.stringify(envelope));
  }
  return envelope;
}

export async function loadPendingFleetSecretEncrypted({ chainId, account, fleetId, passphrase }) {
  const storage = getStorage();
  if (!storage) return null;
  const raw = storage.getItem(makeKey(chainId, account, fleetId, PENDING_STORAGE_PREFIX));
  if (!raw) return null;
  return decryptFleetSecretEnvelope(JSON.parse(raw), passphrase);
}

export function clearPendingFleetSecret({ chainId, account, fleetId }) {
  const storage = getStorage();
  if (!storage) return;
  try {
    storage.removeItem(makeKey(chainId, account, fleetId, PENDING_STORAGE_PREFIX));
  } catch {}
}

export async function promotePendingFleetSecret({ chainId, account, fleetId, passphrase }) {
  const storage = getStorage();
  if (!storage) return null;
  const pendingKey = makeKey(chainId, account, fleetId, PENDING_STORAGE_PREFIX);
  const raw = storage.getItem(pendingKey);
  if (!raw) return null;
  const envelope = JSON.parse(raw);
  const rec = await decryptFleetSecretEnvelope(envelope, passphrase);
  const activeKey = makeKey(chainId, account, fleetId, ACTIVE_STORAGE_PREFIX);
  storage.setItem(activeKey, JSON.stringify(envelope));
  storage.removeItem(pendingKey);
  return rec;
}

// ─── ENCRYPTED BACKUP EXPORT / IMPORT ────────────────────────────────────────
export function exportFleetSecretBackup({ chainId, account, fleetId }) {
  const storage = getStorage();
  if (!storage) throw new Error("STORAGE_UNAVAILABLE");
  const key = makeKey(chainId, account, fleetId, ACTIVE_STORAGE_PREFIX);
  const raw = storage.getItem(key);
  if (!raw) throw new Error("NO_ENCRYPTED_SECRET_FOUND");
  const envelope = JSON.parse(raw);
  if (envelope.v !== 2 || envelope.alg !== "AES-256-GCM") {
    throw new Error("REFUSE_PLAINTEXT_EXPORT");
  }
  return JSON.stringify(envelope, null, 2);
}

export async function importFleetSecretBackup(jsonString, passphrase) {
  let envelope;
  try {
    envelope = JSON.parse(String(jsonString || ""));
  } catch {
    throw new Error("INVALID_BACKUP_JSON");
  }
  const rec = await decryptFleetSecretEnvelope(envelope, passphrase);
  const storage = getStorage();
  if (storage) {
    const key = makeKey(rec.chainId, rec.account, rec.fleetId, ACTIVE_STORAGE_PREFIX);
    storage.setItem(key, JSON.stringify(envelope));
  }
  return rec;
}
