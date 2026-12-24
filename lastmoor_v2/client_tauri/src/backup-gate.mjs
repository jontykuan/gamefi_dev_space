import crypto from "node:crypto";

/**
 * Mandatory Backup Gate (Lastmoor v2.1)
 *
 * Security invariants:
 * - Refuses to export an empty vault (prevents empty-backup bypass).
 * - Refuses to unlock first departure until an encrypted backup containing the target
 *   fleet's non-zero salt & matching coordHash has been decrypted and verified round-trip.
 */
export class MandatoryBackupGate {
  constructor() {
    this.records = new Map();
    this.verifiedFleets = new Set();
  }

  saveFleetSecret(fleetId, { x, y, z, salt, coordHash }) {
    const id = String(fleetId);
    if (!salt || BigInt(salt) === 0n) {
      throw new Error("ZERO_SALT_FORBIDDEN: Private fleet salt must be non-zero.");
    }
    if (!coordHash || !/^0x[0-9a-fA-F]{64}$/.test(coordHash)) {
      throw new Error("INVALID_COORD_HASH: Expected 32-byte hex Poseidon2 coordHash.");
    }
    this.records.set(id, {
      fleetId: id,
      x: Number(x),
      y: Number(y),
      z: Number(z),
      salt: String(salt),
      coordHash: coordHash.toLowerCase(),
    });
    // Saving or rotating a fleet secret invalidates prior backup verification until re-verified
    this.verifiedFleets.delete(id);
  }

  exportEncryptedBackup(walletKey32) {
    if (!Buffer.isBuffer(walletKey32) || walletKey32.length !== 32) {
      throw new Error("INVALID_WALLET_KEY: Expected 32-byte Buffer.");
    }
    if (this.records.size === 0) {
      throw new Error("EMPTY_VAULT_NOT_ALLOWED: Cannot export backup from an empty vault.");
    }
    const nonce = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv("aes-256-gcm", walletKey32, nonce);
    const payload = JSON.stringify({
      version: "lastmoor-vault-v2.1",
      records: Array.from(this.records.values()),
    });
    const encrypted = Buffer.concat([cipher.update(payload, "utf8"), cipher.final()]);
    const tag = cipher.getAuthTag();
    return {
      version: "lastmoor-vault-v2.1",
      nonceHex: nonce.toString("hex"),
      tagHex: tag.toString("hex"),
      ciphertextHex: encrypted.toString("hex"),
    };
  }

  verifyBackupRestore(walletKey32, backupBlob, targetFleetId) {
    if (!backupBlob || !backupBlob.nonceHex || !backupBlob.tagHex || !backupBlob.ciphertextHex) {
      throw new Error("MALFORMED_BACKUP_BLOB");
    }
    const decipher = crypto.createDecipheriv(
      "aes-256-gcm",
      walletKey32,
      Buffer.from(backupBlob.nonceHex, "hex")
    );
    decipher.setAuthTag(Buffer.from(backupBlob.tagHex, "hex"));
    const plaintext = Buffer.concat([
      decipher.update(Buffer.from(backupBlob.ciphertextHex, "hex")),
      decipher.final(),
    ]).toString("utf8");

    const parsed = JSON.parse(plaintext);
    if (!parsed || !Array.isArray(parsed.records) || parsed.records.length === 0) {
      throw new Error("EMPTY_BACKUP_REJECTED: Backup contains zero fleet records.");
    }

    const id = String(targetFleetId);
    const expected = this.records.get(id);
    if (!expected) {
      throw new Error(`FLEET_RECORD_MISSING: Fleet ${id} is not present in local vault.`);
    }

    const restored = parsed.records.find((r) => String(r.fleetId) === id);
    if (!restored) {
      throw new Error(`FLEET_MISSING_IN_BACKUP: Fleet ${id} not found in restored backup.`);
    }
    if (
      restored.x !== expected.x ||
      restored.y !== expected.y ||
      restored.z !== expected.z ||
      String(restored.salt) !== expected.salt ||
      String(restored.coordHash).toLowerCase() !== expected.coordHash
    ) {
      throw new Error("BACKUP_MISMATCH: Restored secret does not match local fleet record.");
    }

    this.verifiedFleets.add(id);
    return true;
  }

  assertCanInitiateFirstMove(fleetId) {
    const id = String(fleetId);
    if (!this.records.has(id)) {
      throw new Error(`FLEET_RECORD_MISSING: No local secret for fleet ${id}.`);
    }
    if (!this.verifiedFleets.has(id)) {
      throw new Error(
        `BACKUP_GATE_LOCKED: Fleet ${id} must complete encrypted backup & restore verification before first departure.`
      );
    }
    return true;
  }
}
