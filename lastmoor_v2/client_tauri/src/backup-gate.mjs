// Lastmoor v2.0 — Ticket 3.3: Encrypted Private State & Mandatory Pre-Departure Backup Gate
import crypto from "node:crypto";

export const COORD_OFFSET = 32768;
export const MAIN_SECTOR_ID = (4096n << 32n) | (4096n << 16n) | 4096n;

export function packSector(x, y, z) {
  const sx = BigInt(x >> 3);
  const sy = BigInt(y >> 3);
  const sz = BigInt(z >> 3);
  if (sx < 0n || sx >= 65536n || sy < 0n || sy >= 65536n || sz < 0n || sz >= 65536n) {
    throw new Error("Coordinate outside valid 16-bit sector axis range");
  }
  return (sx << 32n) | (sy << 16n) | sz;
}

export class EncryptedVaultGate {
  constructor(walletDerivedKeyHex) {
    this.key = Buffer.from(walletDerivedKeyHex.replace(/^0x/, ""), "hex");
    if (this.key.length !== 32) {
      throw new Error("Wallet-derived AES-256 key must be 32 bytes");
    }
    this.records = new Map();
    this.backupVerified = false;
  }

  saveFleetSecret(fleetId, { x, y, z, salt }) {
    this.records.set(String(fleetId), { fleetId: String(fleetId), x, y, z, salt });
  }

  exportEncryptedBackup() {
    const iv = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv("aes-256-gcm", this.key, iv);
    const plaintext = JSON.stringify(Array.from(this.records.values()));
    const encrypted = Buffer.concat([cipher.update(plaintext, "utf8"), cipher.final()]);
    const authTag = cipher.getAuthTag();
    return JSON.stringify({
      version: "lastmoor-vault-v2",
      iv: iv.toString("hex"),
      tag: authTag.toString("hex"),
      ciphertext: encrypted.toString("hex"),
    });
  }

  verifyRestoreBackup(backupJson) {
    const parsed = JSON.parse(backupJson);
    const decipher = crypto.createDecipheriv("aes-256-gcm", this.key, Buffer.from(parsed.iv, "hex"));
    decipher.setAuthTag(Buffer.from(parsed.tag, "hex"));
    const decrypted = Buffer.concat([
      decipher.update(Buffer.from(parsed.ciphertext, "hex")),
      decipher.final(),
    ]).toString("utf8");
    const restored = JSON.parse(decrypted);
    if (restored.length !== this.records.size) {
      throw new Error("Backup record count mismatch");
    }
    for (const item of restored) {
      const orig = this.records.get(String(item.fleetId));
      if (!orig || orig.x !== item.x || orig.y !== item.y || orig.z !== item.z || orig.salt !== item.salt) {
        throw new Error(`Backup verification mismatch for fleet ${item.fleetId}`);
      }
    }
    this.backupVerified = true;
    return true;
  }

  assertCanInitiateFirstMove() {
    if (!this.backupVerified) {
      throw new Error("BLOCKED: Must complete encrypted backup export & restore verification before first initiateMove");
    }
    return true;
  }
}
