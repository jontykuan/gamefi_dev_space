import crypto from "node:crypto";

export const BN254_FR = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001n;

export const SILENTPORT_SALT_ZERO_HASH =
  "0x189f9f84612415eb7dc1b583c9925a5dc639d6db034601089022430bf09688b4";

function assertBytes32Hex(val, label, allowZero = false) {
  if (typeof val !== "string") throw new Error(`INVALID_${label}`);
  const clean = val.trim().toLowerCase().replace(/^0x/, "");
  if (!/^[0-9a-f]{64}$/.test(clean)) throw new Error(`INVALID_${label}_LENGTH`);
  if (!allowZero && /^0{64}$/.test(clean)) throw new Error(`ZERO_${label}_FORBIDDEN`);
  return "0x" + clean;
}

function normalizeScope(chainId, worldCore, fleetId) {
  return `${Number(chainId)}:${String(worldCore || "0x0").toLowerCase()}:${String(fleetId)}`;
}

/**
 * F03 — Hardened MandatoryBackupGate + Crash-Safe PendingMove Journal + Write-Ahead Combat Salt Store.
 * Supports both legacy (fleetId-only) and scoped (chainId, worldCore, fleetId) keys.
 * Uses scrypt passphrase KDF (compatible with hardware & ERC-1271 smart wallets) OR raw 32-byte key.
 */
export class MandatoryBackupGate {
  constructor(storageAdapter = null) {
    this.storage = storageAdapter;
    this.records = new Map();
    this.verifiedFleets = new Set();
    this.pendingMoves = new Map();
    this.combatSalts = new Map();
    this.usedSalts = new Map(); // scopeKey -> Set<normalizedSalt>
    this.exposedCoords = new Map(); // scopeKey -> { reason, exposedAt, salt }
  }

  _key(fleetId, scope = null) {
    if (scope && scope.chainId != null) {
      return normalizeScope(scope.chainId, scope.worldCore, fleetId);
    }
    return String(fleetId);
  }

  deriveKeyFromPassphrase(passphrase, saltBuf = null) {
    if (typeof passphrase !== "string" || passphrase.length < 8) {
      throw new Error("PASSPHRASE_TOO_SHORT");
    }
    const kdfSalt = saltBuf || crypto.randomBytes(16);
    const key32 = crypto.scryptSync(passphrase, kdfSalt, 32, { N: 16384, r: 8, p: 1 });
    return { key32, kdfSaltHex: kdfSalt.toString("hex") };
  }

  saveFleetSecret(fleetId, { x, y, z, salt, coordHash, moveNonce = 0 }, scope = null) {
    if (salt === undefined || salt === null || String(salt).trim() === "") {
      throw new Error("ZERO_SALT_FORBIDDEN");
    }
    if (BigInt(salt) === 0n) {
      throw new Error("ZERO_SALT_FORBIDDEN");
    }
    const saltBn = BigInt(salt);
    if (saltBn >= BN254_FR) throw new Error("SALT_EXCEEDS_BN254_FR");
    const normSalt = "0x" + saltBn.toString(16).padStart(64, "0");
    const cleanHash = assertBytes32Hex(coordHash, "COORD_HASH", false);
    const k = this._key(fleetId, scope);
    const prev = this.records.get(k);
    const used = this.usedSalts.get(k) || new Set();
    if (prev && prev.coordHash !== cleanHash && used.has(normSalt)) {
      throw new Error("SALT_REUSE_FORBIDDEN");
    }
    used.add(normSalt);
    this.usedSalts.set(k, used);
    if (prev && prev.coordHash !== cleanHash) {
      this.exposedCoords.delete(k);
    }
    this.records.set(k, {
      fleetId: String(fleetId),
      chainId: scope?.chainId ?? 31337,
      worldCore: scope?.worldCore?.toLowerCase() ?? "0x0",
      x: Number(x),
      y: Number(y),
      z: Number(z),
      salt: String(salt),
      coordHash: cleanHash,
      moveNonce: Number(moveNonce),
    });
    this.verifiedFleets.delete(k);
    this._persist();
  }

  /**
   * Dedicated Tow Beacon recovery reset: permits salt = "0" ONLY when matched against
   * a verified public planet coordHash (e.g. SILENTPORT_SALT_ZERO_HASH).
   */
  resetFleetAfterTow(fleetId, { x, y, z, coordHash, isPublicPlanet = true }, scope = null) {
    if (!isPublicPlanet) throw new Error("TOW_TARGET_MUST_BE_PUBLIC_PLANET");
    const cleanHash = assertBytes32Hex(coordHash, "COORD_HASH", false);
    const k = this._key(fleetId, scope);
    const prev = this.records.get(k);
    this.records.set(k, {
      fleetId: String(fleetId),
      chainId: scope?.chainId ?? prev?.chainId ?? 31337,
      worldCore: scope?.worldCore?.toLowerCase() ?? prev?.worldCore ?? "0x0",
      x: Number(x),
      y: Number(y),
      z: Number(z),
      salt: "0",
      coordHash: cleanHash,
      moveNonce: prev ? prev.moveNonce + 1 : 0,
      isPublicReset: true,
    });
    this.verifiedFleets.add(k);
    this._persist();
  }

  /**
   * Crash-safe PendingMove write-ahead journal (persisted BEFORE prompting external wallet).
   */
  stagePendingMove(fleetId, journal, scope = null) {
    const k = this._key(fleetId, scope);
    const existing = this.pendingMoves.get(k);
    if (existing && !["CONFIRMED_COMPLETE", "FAILED"].includes(existing.state)) {
      throw new Error("UNRESOLVED_PENDING_MOVE_EXISTS");
    }
    if (journal?.newSalt !== undefined && journal?.newSalt !== null) {
      const saltStr = String(journal.newSalt);
      const used = this.usedSalts.get(k);
      const prev = this.records.get(k);
      if ((used && used.has(saltStr)) || (prev && String(prev.salt) === saltStr)) {
        throw new Error("SALT_REUSE_FORBIDDEN: v2.3.4 requires a fresh random salt on every move");
      }
    }
    const entry = {
      ...journal,
      state: "PREPARED",
      txHash: null,
      updatedAt: Date.now(),
    };
    this.pendingMoves.set(k, entry);
    this._persist();
    return entry;
  }

  updatePendingMove(fleetId, patch, scope = null) {
    const k = this._key(fleetId, scope);
    const cur = this.pendingMoves.get(k);
    if (!cur) throw new Error("NO_PENDING_MOVE");
    const next = { ...cur, ...patch, updatedAt: Date.now() };
    this.pendingMoves.set(k, next);
    this._persist();
    return next;
  }

  /**
   * Reconciles a pendingMove journal against live on-chain Fleet state (status, coordHash, moveNonce).
   */
  reconcilePendingMove(fleetId, onChainFleet, scope = null) {
    const k = this._key(fleetId, scope);
    const pm = this.pendingMoves.get(k);
    if (!pm) return { action: "NONE" };
    const chainHash = String(onChainFleet.coordHash || "").toLowerCase();
    const chainNonce = Number(onChainFleet.moveNonce ?? 0);
    const chainStatus = Number(onChainFleet.status ?? 0);

    if (chainNonce > Number(pm.expectedOldMoveNonce) && chainHash === pm.newCoordHash.toLowerCase()) {
      this.saveFleetSecret(
        fleetId,
        { ...pm.newCoord, salt: pm.newSalt, coordHash: pm.newCoordHash, moveNonce: chainNonce },
        scope
      );
      this.verifiedFleets.add(k);
      this.pendingMoves.set(k, { ...pm, state: "CONFIRMED_COMPLETE" });
      this._persist();
      return { action: "PROMOTED_NEW_COORD" };
    }
    if (chainStatus === 1) {
      // STATUS_MOVING: initiateMove succeeded on-chain, waiting for completeMove
      this.pendingMoves.set(k, { ...pm, state: "CONFIRMED_INIT" });
      this._persist();
      return { action: "IN_FLIGHT_MOVING" };
    }
    return { action: "NEEDS_USER_RECOVERY", state: pm.state, txHash: pm.txHash };
  }

  /**
   * Write-Ahead Combat Order Salt Store with full tx lifecycle.
   */
  stageCombatSalt({ chainId, combatEngine, challengeId, sideOwner, bundle }) {
    const sk = `${Number(chainId)}:${combatEngine.toLowerCase()}:${String(challengeId)}:${sideOwner.toLowerCase()}`;
    const entry = {
      ...bundle,
      chainId: Number(chainId),
      combatEngine: combatEngine.toLowerCase(),
      challengeId: String(challengeId),
      sideOwner: sideOwner.toLowerCase(),
      state: "STAGED",
      txHash: null,
      updatedAt: Date.now(),
    };
    this.combatSalts.set(sk, entry);
    this._persist();
    return entry;
  }

  markCombatSaltState({ chainId, combatEngine, challengeId, sideOwner, state, txHash = null }) {
    const sk = `${Number(chainId)}:${combatEngine.toLowerCase()}:${String(challengeId)}:${sideOwner.toLowerCase()}`;
    const cur = this.combatSalts.get(sk);
    if (!cur) throw new Error("COMBAT_SALT_NOT_FOUND");
    const next = { ...cur, state, txHash: txHash ?? cur.txHash, updatedAt: Date.now() };
    this.combatSalts.set(sk, next);
    this._persist();
    return next;
  }

  getCombatSalt({ chainId, combatEngine, challengeId, sideOwner }) {
    const sk = `${Number(chainId)}:${combatEngine.toLowerCase()}:${String(challengeId)}:${sideOwner.toLowerCase()}`;
    return this.combatSalts.get(sk) || null;
  }

  exportEncryptedBackup(keyOrPassphrase) {
    if (this.records.size === 0) throw new Error("EMPTY_VAULT_NOT_ALLOWED");
    let key32;
    let kdfSaltHex = null;
    if (typeof keyOrPassphrase === "string") {
      const derived = this.deriveKeyFromPassphrase(keyOrPassphrase);
      key32 = derived.key32;
      kdfSaltHex = derived.kdfSaltHex;
    } else if (Buffer.isBuffer(keyOrPassphrase) && keyOrPassphrase.length === 32) {
      key32 = keyOrPassphrase;
    } else {
      throw new Error("INVALID_WALLET_KEY_32");
    }

    const iv = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv("aes-256-gcm", key32, iv);
    const payload = JSON.stringify({
      version: 2,
      exportedAt: Date.now(),
      fleets: Array.from(this.records.values()),
      combatSalts: Array.from(this.combatSalts.values()).filter((s) =>
        ["STAGED", "TX_SUBMITTED", "COMMITTED"].includes(s.state)
      ),
    });
    const ct = Buffer.concat([cipher.update(payload, "utf8"), cipher.final()]);
    const tag = cipher.getAuthTag();
    const obj = {
      version: 2,
      kdf: kdfSaltHex ? { algo: "scrypt", saltHex: kdfSaltHex } : { algo: "raw32" },
      iv: iv.toString("hex"),
      tag: tag.toString("hex"),
      ciphertextHex: ct.toString("hex"),
      ciphertext: ct.toString("hex"),
    };
    return Buffer.isBuffer(keyOrPassphrase) ? obj : JSON.stringify(obj);
  }

  verifyBackupRestore(arg1, arg2, fleetId, scope = null) {
    // Support both (backupJson, passphrase, fleetId, scope) and legacy (key32Buffer, blobObj, fleetId)
    let backupInput = arg1;
    let keyOrPassphrase = arg2;
    if (Buffer.isBuffer(arg1)) {
      keyOrPassphrase = arg1;
      backupInput = arg2;
    }
    const k = this._key(fleetId, scope);
    const expected = this.records.get(k);
    if (!expected) throw new Error("FLEET_RECORD_MISSING");

    const env = typeof backupInput === "string" ? JSON.parse(backupInput) : backupInput;
    if (!env.version || (env.version !== 1 && env.version !== 2)) {
      throw new Error("UNSUPPORTED_BACKUP_VERSION");
    }
    let key32;
    if (env.kdf?.algo === "scrypt") {
      if (typeof keyOrPassphrase !== "string") throw new Error("PASSPHRASE_REQUIRED");
      key32 = this.deriveKeyFromPassphrase(keyOrPassphrase, Buffer.from(env.kdf.saltHex, "hex")).key32;
    } else {
      key32 = keyOrPassphrase;
    }

    const decipher = crypto.createDecipheriv("aes-256-gcm", key32, Buffer.from(env.iv, "hex"));
    decipher.setAuthTag(Buffer.from(env.tag, "hex"));
    const plaintext = Buffer.concat([
      decipher.update(Buffer.from(env.ciphertextHex || env.ciphertext, "hex")),
      decipher.final(),
    ]).toString("utf8");

    const parsed = JSON.parse(plaintext);
    if (!parsed.version || (parsed.version !== 1 && parsed.version !== 2)) {
      throw new Error("INVALID_PAYLOAD_VERSION");
    }
    if (!Array.isArray(parsed.fleets) || parsed.fleets.length === 0) {
      throw new Error("EMPTY_BACKUP_PAYLOAD");
    }
    const found = parsed.fleets.find(
      (f) =>
        String(f.fleetId) === String(fleetId) &&
        f.coordHash === expected.coordHash &&
        String(f.salt) === String(expected.salt) &&
        (expected.isPublicReset || BigInt(f.salt) !== 0n)
    );
    if (!found) throw new Error("BACKUP_RESTORE_MISMATCH");
    this.verifiedFleets.add(k);
    this._persist();
    return true;
  }

  assertCanTransact(fleetId, scope = null) {
    const k = this._key(fleetId, scope);
    if (!this.records.has(k)) throw new Error("FLEET_RECORD_MISSING");
    if (!this.verifiedFleets.has(k)) throw new Error("BACKUP_GATE_LOCKED");
    return true;
  }

  assertCanInitiateFirstMove(fleetId, scope = null) {
    return this.assertCanTransact(fleetId, scope);
  }


  /**
   * v2.3.4 Mandatory One-Time Salt Rotation: generates a fresh 31-byte CSPRNG salt (< BN254_FR),
   * guaranteed non-zero and never previously used for this fleet.
   */
  generateFreshSalt(fleetId, scope = null) {
    const k = this._key(fleetId, scope);
    const used = this.usedSalts.get(k) || new Set();
    for (let i = 0; i < 16; i++) {
      const buf = crypto.randomBytes(31);
      const val = BigInt("0x" + buf.toString("hex"));
      if (val === 0n || val >= BN254_FR) continue;
      const hex = "0x" + val.toString(16).padStart(64, "0");
      if (!used.has(hex)) return hex;
    }
    throw new Error("CSPRNG_SALT_EXHAUSTED");
  }

  /**
   * v2.3.4: Records that a fleet's plaintext (coord, salt) was published on-chain
   * via challengeTarget or createDeepSpaceOrder. UI must warn until moved with a fresh salt.
   */
  markCoordSaltExposed(fleetId, reason = "CHALLENGE_TARGET", scope = null) {
    const k = this._key(fleetId, scope);
    const rec = this.records.get(k);
    this.exposedCoords.set(k, {
      reason,
      salt: rec?.salt ?? null,
      exposedAt: Date.now(),
    });
    this._persist();
  }

  getExposureStatus(fleetId, scope = null) {
    return this.exposedCoords.get(this._key(fleetId, scope)) || null;
  }

  _persist() {
    if (!this.storage) return;
    this.storage.setItem(
      "lastmoor:v2_2:vault_state",
      JSON.stringify({
        records: Array.from(this.records.entries()),
        verifiedFleets: Array.from(this.verifiedFleets.values()),
        pendingMoves: Array.from(this.pendingMoves.entries()),
        combatSalts: Array.from(this.combatSalts.entries()),
      })
    );
  }
}
