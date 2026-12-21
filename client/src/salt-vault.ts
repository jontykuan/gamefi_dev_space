// Encrypted salt & private coordinate backup vault using Web Crypto API (PBKDF2-SHA256 + AES-256-GCM).
// Works identically in browser (window.crypto.subtle) and Node.js 18+ (globalThis.crypto.subtle).

export interface FleetSecretRecord {
  x: string;
  y: string;
  z: string;
  salt: string;
  account?: string;
}

export interface EncryptedSaltBackupV1 {
  version: 1;
  kdf: "PBKDF2-SHA256";
  iterations: number;
  cipher: "AES-256-GCM";
  account?: string;
  saltB64: string;
  ivB64: string;
  ciphertextB64: string;
}

export interface KeyValueStorageLike {
  readonly length: number;
  key(index: number): string | null;
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

const AETHER_FLEET_KEY_PREFIX = "aether:fleet:";
const PBKDF2_ITERATIONS = 100_000;
const ETH_ADDR_RE = /^0x[0-9a-fA-F]{40}$/;

function bytesToBase64(bytes: Uint8Array): string {
  if (typeof Buffer !== "undefined") {
    return Buffer.from(bytes).toString("base64");
  }
  let binary = "";
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary);
}

function base64ToBytes(b64: string): Uint8Array {
  if (typeof Buffer !== "undefined") {
    return new Uint8Array(Buffer.from(b64, "base64"));
  }
  const binary = atob(b64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

export function extractAccountFromFleetKey(key: string): string | null {
  if (!key || !key.startsWith(AETHER_FLEET_KEY_PREFIX)) return null;
  const parts = key.split(":");
  // Expected format: aether:fleet:<account>:<chainId>:<fsmAddr>:<fleetId>
  if (parts.length >= 6 && ETH_ADDR_RE.test(parts[2])) {
    return parts[2].toLowerCase();
  }
  return null;
}

async function deriveAesKey(passphrase: string, salt: Uint8Array, iterations: number): Promise<CryptoKey> {
  if (!passphrase || passphrase.length < 4) {
    throw new Error("Passphrase must be at least 4 characters.");
  }
  const enc = new TextEncoder();
  const baseKey = await globalThis.crypto.subtle.importKey(
    "raw",
    enc.encode(passphrase),
    { name: "PBKDF2" },
    false,
    ["deriveKey"]
  );
  return globalThis.crypto.subtle.deriveKey(
    {
      name: "PBKDF2",
      salt: salt as BufferSource,
      iterations,
      hash: "SHA-256",
    },
    baseKey,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"]
  );
}

export async function exportEncryptedSaltVault(
  entries: Record<string, FleetSecretRecord>,
  passphrase: string,
  account: string
): Promise<string> {
  // U-24b / U-24c: Fail-closed by default — anonymous, disconnected, or zero-address export is strictly forbidden
  const trimmedAccount = account ? String(account).trim() : "";
  if (
    !trimmedAccount ||
    !ETH_ADDR_RE.test(trimmedAccount) ||
    trimmedAccount.toLowerCase() === "0x0000000000000000000000000000000000000000"
  ) {
    throw new Error("未連線有效錢包帳號（禁止零地址或無效位址），禁止匯出任何艦隊金鑰或座標備份。");
  }
  const salt = new Uint8Array(16);
  const iv = new Uint8Array(12);
  globalThis.crypto.getRandomValues(salt);
  globalThis.crypto.getRandomValues(iv);

  const normalizedAccount = account ? account.trim().toLowerCase() : undefined;
  const stampedEntries: Record<string, FleetSecretRecord> = {};
  for (const [k, rec] of Object.entries(entries)) {
    if (normalizedAccount) {
      const keyAcc = extractAccountFromFleetKey(k);
      if (keyAcc && keyAcc !== normalizedAccount) {
        throw new Error(`匯出資料含跨帳號艦隊金鑰（${k}），已拒絕匯出。`);
      }
      if (rec?.account && ETH_ADDR_RE.test(String(rec.account).trim()) && rec.account.trim().toLowerCase() !== normalizedAccount) {
        throw new Error(`匯出資料內層帳號與目前連線帳號不符（${k}），已拒絕匯出。`);
      }
    }
    stampedEntries[k] = normalizedAccount ? { ...rec, account: normalizedAccount } : { ...rec };
  }
  const key = await deriveAesKey(passphrase, salt, PBKDF2_ITERATIONS);
  const plaintext = new TextEncoder().encode(JSON.stringify(stampedEntries));
  const cipherBuf = await globalThis.crypto.subtle.encrypt(
    { name: "AES-GCM", iv },
    key,
    plaintext
  );

  const payload: EncryptedSaltBackupV1 = {
    version: 1,
    kdf: "PBKDF2-SHA256",
    iterations: PBKDF2_ITERATIONS,
    cipher: "AES-256-GCM",
    ...(normalizedAccount ? { account: normalizedAccount } : {}),
    saltB64: bytesToBase64(salt),
    ivB64: bytesToBase64(iv),
    ciphertextB64: bytesToBase64(new Uint8Array(cipherBuf)),
  };
  return JSON.stringify(payload, null, 2);
}

export async function importEncryptedSaltVault(
  payloadJson: string,
  passphrase: string,
  expectedAccount?: string
): Promise<Record<string, FleetSecretRecord>> {
  let parsed: EncryptedSaltBackupV1;
  try {
    parsed = JSON.parse(payloadJson) as EncryptedSaltBackupV1;
  } catch {
    throw new Error("Invalid backup JSON format.");
  }
  if (
    parsed.version !== 1 ||
    parsed.kdf !== "PBKDF2-SHA256" ||
    parsed.cipher !== "AES-256-GCM" ||
    !parsed.saltB64 ||
    !parsed.ivB64 ||
    !parsed.ciphertextB64
  ) {
    throw new Error("Unsupported or corrupted Aether salt backup payload.");
  }

  if (expectedAccount !== undefined && !ETH_ADDR_RE.test(String(expectedAccount).trim())) {
    throw new Error("目前連線錢包帳號格式無效，無法還原備份。");
  }
  const normExpected = expectedAccount ? expectedAccount.trim().toLowerCase() : null;
  if (parsed.account !== undefined && !ETH_ADDR_RE.test(String(parsed.account).trim())) {
    throw new Error("備份檔所屬帳號格式無效（非有效 EVM 位址），已拒絕還原。");
  }
  if (normExpected) {
    if (!parsed.account || parsed.account.trim().toLowerCase() !== normExpected) {
      throw new Error("備份檔缺少有效帳號標記或與目前連線錢包帳號不符，已拒絕還原。");
    }
  }

  const salt = base64ToBytes(parsed.saltB64);
  const iv = base64ToBytes(parsed.ivB64);
  const ciphertext = base64ToBytes(parsed.ciphertextB64);
  if (parsed.iterations !== PBKDF2_ITERATIONS) {
    throw new Error(`Unsupported PBKDF2 iterations: expected ${PBKDF2_ITERATIONS}.`);
  }
  const key = await deriveAesKey(passphrase, salt, PBKDF2_ITERATIONS);

  let plainBuf: ArrayBuffer;
  try {
    plainBuf = await globalThis.crypto.subtle.decrypt(
      { name: "AES-GCM", iv: iv as BufferSource },
      key,
      ciphertext as BufferSource
    );
  } catch {
    throw new Error("Decryption failed: wrong passphrase or tampered backup.");
  }

  const decoded = JSON.parse(new TextDecoder().decode(plainBuf)) as Record<string, FleetSecretRecord>;
  if (!decoded || typeof decoded !== "object") {
    throw new Error("Decrypted vault content is invalid.");
  }

  for (const [k, rec] of Object.entries(decoded)) {
    const innerRecAccount = rec && typeof rec.account === "string" ? rec.account.trim() : undefined;
    if (innerRecAccount !== undefined && !ETH_ADDR_RE.test(innerRecAccount)) {
      throw new Error("備份檔內含無效帳號格式（非有效 EVM 位址），已拒絕還原。");
    }
    const keyAccount = extractAccountFromFleetKey(k);
    const enforceAccountBinding = Boolean(normExpected || parsed.account);
    if (enforceAccountBinding && (!keyAccount || !ETH_ADDR_RE.test(keyAccount))) {
      throw new Error(`備份檔內含非有效位址之艦隊金鑰鍵名（${k}），已拒絕還原。`);
    }
    const normOuter = parsed.account ? parsed.account.trim().toLowerCase() : null;
    if (normOuter) {
      if (!innerRecAccount || innerRecAccount.toLowerCase() !== normOuter) {
        throw new Error("備份檔外層帳號與內層帳號不一致或缺失，已拒絕還原。");
      }
      if (!keyAccount || keyAccount !== normOuter) {
        throw new Error("備份檔外層帳號與鍵名位址不一致，已拒絕還原。");
      }
    }
    if (keyAccount && innerRecAccount && innerRecAccount.toLowerCase() !== keyAccount) {
      throw new Error("備份檔內層帳號與鍵名位址不一致，已拒絕還原。");
    }
    if (normExpected) {
      if (!normOuter || normOuter !== normExpected) {
        throw new Error("備份檔外層帳號缺失或與目前連線帳號不符，已拒絕還原。");
      }
      if (!innerRecAccount || !ETH_ADDR_RE.test(innerRecAccount) || innerRecAccount.toLowerCase() !== normExpected) {
        throw new Error("備份檔內含缺失、無效或跨帳號之艦隊金鑰，與目前連線帳號不符，已拒絕還原。");
      }
      if (!keyAccount || keyAccount !== normExpected) {
        throw new Error("備份檔鍵名所屬帳號與目前連線帳號不符，已拒絕還原。");
      }
    }
  }

  return decoded;
}

export function collectAetherSecretsFromStorage(storage: KeyValueStorageLike): Record<string, FleetSecretRecord> {
  const out: Record<string, FleetSecretRecord> = {};
  for (let i = 0; i < storage.length; i++) {
    const k = storage.key(i);
    if (!k || !k.startsWith(AETHER_FLEET_KEY_PREFIX)) continue;
    const raw = storage.getItem(k);
    if (!raw) continue;
    try {
      const rec = JSON.parse(raw) as FleetSecretRecord;
      if (rec && rec.salt !== undefined) {
        out[k] = {
          x: String(rec.x),
          y: String(rec.y),
          z: String(rec.z),
          salt: String(rec.salt),
        };
      }
    } catch {
      // ignore malformed entries
    }
  }
  return out;
}

export function clearAetherSecretsFromStorage(storage: KeyValueStorageLike): number {
  const keys: string[] = [];
  for (let i = 0; i < storage.length; i++) {
    const k = storage.key(i);
    if (k && k.startsWith(AETHER_FLEET_KEY_PREFIX)) {
      keys.push(k);
    }
  }
  for (const k of keys) {
    storage.removeItem(k);
  }
  return keys.length;
}

export function restoreAetherSecretsToStorage(
  storage: KeyValueStorageLike,
  entries: Record<string, FleetSecretRecord>,
  expectedAccount?: string,
  outerAccount?: string
): number {
  if (expectedAccount !== undefined && !ETH_ADDR_RE.test(String(expectedAccount).trim())) {
    throw new Error("目前連線錢包帳號格式無效，已中止還原寫入。");
  }
  if (outerAccount !== undefined && !ETH_ADDR_RE.test(String(outerAccount).trim())) {
    throw new Error("備份檔外層帳號格式無效，已中止還原寫入。");
  }
  const normExpected =
    expectedAccount && ETH_ADDR_RE.test(expectedAccount.trim())
      ? expectedAccount.trim().toLowerCase()
      : null;
  const normOuter =
    outerAccount && ETH_ADDR_RE.test(outerAccount.trim())
      ? outerAccount.trim().toLowerCase()
      : null;
  if (normExpected && normOuter && normOuter !== normExpected) {
    throw new Error("備份檔外層帳號與目前連線錢包帳號不符，已中止還原寫入。");
  }
  // Pre-validate ALL entries atomically before writing anything
  const validated: Array<[string, FleetSecretRecord, string | null]> = [];
  for (const [k, rec] of Object.entries(entries)) {
    const keyAccount = extractAccountFromFleetKey(k);
    const innerAccount =
      rec && typeof rec.account === "string" && ETH_ADDR_RE.test(rec.account.trim())
        ? rec.account.trim().toLowerCase()
        : null;
    if (normExpected) {
      if (!keyAccount || !ETH_ADDR_RE.test(keyAccount) || keyAccount !== normExpected) {
        throw new Error(`還原金鑰含非有效位址或跨帳號鍵名（${k}），已中止寫入。`);
      }
      if (!innerAccount || innerAccount !== normExpected) {
        throw new Error(`還原金鑰內層帳號缺失或與目前連線帳號不符（${k}），已中止寫入。`);
      }
    }
    if (normOuter) {
      if (!innerAccount || innerAccount !== normOuter) {
        throw new Error(`還原金鑰內層帳號與外層帳號不符（${k}），已中止寫入。`);
      }
    }
    validated.push([k, rec, innerAccount]);
  }
  let count = 0;
  for (const [k, rec, innerAccount] of validated) {
    storage.setItem(
      k,
      JSON.stringify({
        x: String(rec.x),
        y: String(rec.y),
        z: String(rec.z),
        salt: String(rec.salt),
        ...(innerAccount ? { account: innerAccount } : {}),
      })
    );
    count++;
  }
  return count;
}
