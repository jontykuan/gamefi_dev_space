import crypto from "node:crypto";
import { execFileSync } from "node:child_process";

// Minimal zero-dependency Keccak-256 (Ethereum / FIPS-202 pre-standard padding 0x01)
const KECCAK_ROUNDS = 24;
const RC = [
  0x0000000000000001n, 0x0000000000008082n, 0x800000000000808an, 0x8000000080008000n,
  0x000000000000808bn, 0x0000000080000001n, 0x8000000080008081n, 0x8000000000008009n,
  0x000000000000008an, 0x0000000000000088n, 0x0000000080008009n, 0x000000008000000an,
  0x000000008000808bn, 0x800000000000008bn, 0x8000000000008089n, 0x8000000000008003n,
  0x8000000000008002n, 0x8000000000000080n, 0x000000000000800an, 0x800000008000000an,
  0x8000000080008081n, 0x8000000000008080n, 0x0000000080000001n, 0x8000000080008008n,
];
const ROTC = [
  1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14,
  27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44,
];
const PILN = [
  10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4,
  15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1,
];
const MASK64 = (1n << 64n) - 1n;

function rotl64(x, n) {
  return ((x << BigInt(n)) | (x >> BigInt(64 - n))) & MASK64;
}

function keccakF1600(st) {
  for (let round = 0; round < KECCAK_ROUNDS; round++) {
    const bc = new Array(5);
    for (let i = 0; i < 5; i++) {
      bc[i] = st[i] ^ st[i + 5] ^ st[i + 10] ^ st[i + 15] ^ st[i + 20];
    }
    for (let i = 0; i < 5; i++) {
      const t = bc[(i + 4) % 5] ^ rotl64(bc[(i + 1) % 5], 1);
      for (let j = 0; j < 25; j += 5) st[j + i] ^= t;
    }
    let t = st[1];
    for (let i = 0; i < 24; i++) {
      const j = PILN[i];
      const tmp = st[j];
      st[j] = rotl64(t, ROTC[i]);
      t = tmp;
    }
    for (let j = 0; j < 25; j += 5) {
      const a0 = st[j], a1 = st[j + 1], a2 = st[j + 2], a3 = st[j + 3], a4 = st[j + 4];
      st[j] ^= (~a1 & a2) & MASK64;
      st[j + 1] ^= (~a2 & a3) & MASK64;
      st[j + 2] ^= (~a3 & a4) & MASK64;
      st[j + 3] ^= (~a4 & a0) & MASK64;
      st[j + 4] ^= (~a0 & a1) & MASK64;
    }
    st[0] ^= RC[round];
  }
}

export function keccak256(input) {
  const buf = Buffer.isBuffer(input) ? input : Buffer.from(input);
  const rate = 136; // (1600 - 512) / 8
  const st = new Array(25).fill(0n);
  const padLen = rate - (buf.length % rate);
  const padded = Buffer.alloc(buf.length + padLen);
  buf.copy(padded);
  padded[buf.length] = 0x01;
  padded[padded.length - 1] |= 0x80;

  for (let off = 0; off < padded.length; off += rate) {
    for (let i = 0; i < rate / 8; i++) {
      st[i] ^= padded.readBigUInt64LE(off + i * 8);
    }
    keccakF1600(st);
  }
  const out = Buffer.alloc(32);
  for (let i = 0; i < 4; i++) {
    out.writeBigUInt64LE(st[i], i * 8);
  }
  return out;
}

// Wrap a raw 32-byte secp256k1 private key into SEC1 DER for Node's native crypto.sign/verify
function wrapSecp256k1PrivateKeyDer(priv32, pub65) {
  const prefix = Buffer.from("30740201010420", "hex");
  const curveOid = Buffer.from("a00706052b8104000aa144034200", "hex");
  return Buffer.concat([prefix, priv32, curveOid, pub65]);
}

function wrapSecp256k1PublicKeyDer(pub65) {
  const spkiPrefix = Buffer.from("3056301006072a8648ce3d020106052b8104000a034200", "hex");
  return Buffer.concat([spkiPrefix, pub65]);
}

/**
 * Single-responsibility Radar Delegate Hot Key & Auto-Evade Daemon.
 * Uses real secp256k1 ECDSA keys & Keccak-256 Ethereum address derivation.
 */
export class RadarDelegateDaemon {
  constructor({ bbBinPath = "bb" } = {}) {
    this.bbBinPath = bbBinPath;
    this.delegates = new Map();
  }

  createHotKey(fleetId, optionalPrivateKeyHex = null) {
    const ecdh = crypto.createECDH("secp256k1");
    if (optionalPrivateKeyHex) {
      const clean = optionalPrivateKeyHex.replace(/^0x/, "");
      ecdh.setPrivateKey(Buffer.from(clean, "hex"));
    } else {
      ecdh.generateKeys();
    }
    const priv32 = ecdh.getPrivateKey();
    const pub65 = ecdh.getPublicKey(); // 0x04 || X(32) || Y(32)
    const pubUncompressedNoPrefix = pub65.subarray(1);
    const addrHash = keccak256(pubUncompressedNoPrefix);
    const address = "0x" + addrHash.subarray(12).toString("hex");

    const privateKeyObj = crypto.createPrivateKey({
      key: wrapSecp256k1PrivateKeyDer(priv32, pub65),
      format: "der",
      type: "sec1",
    });
    const publicKeyObj = crypto.createPublicKey({
      key: wrapSecp256k1PublicKeyDer(pub65),
      format: "der",
      type: "spki",
    });

    const record = {
      fleetId: String(fleetId),
      address,
      privateKeyHex: "0x" + priv32.toString("hex"),
      publicKeyHex: "0x" + pub65.toString("hex"),
      privateKeyObj,
      publicKeyObj,
    };
    this.delegates.set(String(fleetId), record);
    return {
      fleetId: record.fleetId,
      address: record.address,
      privateKeyHex: record.privateKeyHex,
      publicKeyHex: record.publicKeyHex,
    };
  }

  signChallengePayload(fleetId, payloadBytes) {
    const rec = this.delegates.get(String(fleetId));
    if (!rec) throw new Error(`NO_DELEGATE_FOR_FLEET_${fleetId}`);
    const sig = crypto.sign("sha256", Buffer.from(payloadBytes), rec.privateKeyObj);
    return "0x" + sig.toString("hex");
  }

  verifyChallengeSignature(fleetId, payloadBytes, signatureHex) {
    const rec = this.delegates.get(String(fleetId));
    if (!rec) throw new Error(`NO_DELEGATE_FOR_FLEET_${fleetId}`);
    return crypto.verify(
      "sha256",
      Buffer.from(payloadBytes),
      rec.publicKeyObj,
      Buffer.from(signatureHex.replace(/^0x/, ""), "hex")
    );
  }

  generateEvadeProof({ bytecodePath, witnessPath, vkPath, outDir }) {
    const t0 = Date.now();
    execFileSync(
      this.bbBinPath,
      ["prove", "-t", "evm", "-b", bytecodePath, "-w", witnessPath, "-k", vkPath, "-o", outDir],
      { stdio: "pipe" }
    );
    return { elapsedMs: Date.now() - t0 };
  }
}
