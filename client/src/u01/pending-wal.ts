// U-01 / U-11: Pending Write-Ahead Log (WAL) for ZK deep-space movements & explorations.
// U-11: Adds EncryptedIndexedDbWal using WebCrypto AES-GCM derived from account EIP-712 signature
// so NO plaintext deep-space coordinates (x, y, z) or salt are stored in IndexedDB or localStorage.

import type { KeyValueStorageLike } from "../salt-vault.ts";

export type WalStatus = "pending" | "submitted" | "confirmed" | "reverted";

export interface WalEntry {
  id: string;
  fleetId: string;
  action: "move" | "explore" | "stealth_register";
  fromX: string;
  fromY: string;
  fromZ: string;
  toX: string;
  toY: string;
  toZ: string;
  salt: string;
  targetCoordHash: string;
  status: WalStatus;
  txHash?: string;
  createdAt: number;
  updatedAt: number;
  errorZh?: string;
}

export interface EncryptedWalRecord {
  id: string;
  account: string;
  chainId?: number;
  fleetId: string;
  action: "move" | "explore" | "stealth_register";
  status: WalStatus;
  txHash?: string;
  iv: string; // base64 12-byte IV
  ciphertext: string; // base64 AES-GCM ciphertext of { fromX, fromY, fromZ, toX, toY, toZ, salt, targetCoordHash }
  createdAt: number;
  updatedAt: number;
  errorZh?: string;
}

const WAL_STORAGE_KEY = "aether:u01:pending_wal:v1";
const IDB_NAME = "aether_u11_encrypted_wal";
const IDB_STORE = "wal_records";
const IDB_VERSION = 1;

function bytesToB64(bytes: Uint8Array): string {
  if (typeof Buffer !== "undefined") return Buffer.from(bytes).toString("base64");
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin);
}

function b64ToBytes(b64: string): Uint8Array {
  if (typeof Buffer !== "undefined") return new Uint8Array(Buffer.from(b64, "base64"));
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function openWalIdb(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    if (typeof indexedDB === "undefined") {
      reject(new Error("IndexedDB 不可用"));
      return;
    }
    const req = indexedDB.open(IDB_NAME, IDB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains(IDB_STORE)) {
        const store = db.createObjectStore(IDB_STORE, { keyPath: "id" });
        store.createIndex("account", "account", { unique: false });
      }
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error || new Error("IndexedDB 開啟失敗"));
  });
}

async function idbPutRecord(record: EncryptedWalRecord): Promise<void> {
  const db = await openWalIdb();
  await new Promise<void>((resolve, reject) => {
    const tx = db.transaction(IDB_STORE, "readwrite");
    tx.objectStore(IDB_STORE).put(record);
    tx.oncomplete = () => {
      db.close();
      resolve();
    };
    tx.onerror = () => {
      db.close();
      reject(tx.error || new Error("IndexedDB 寫入失敗"));
    };
  });
}

async function idbGetRecordsByAccount(account: string): Promise<EncryptedWalRecord[]> {
  const db = await openWalIdb();
  return new Promise<EncryptedWalRecord[]>((resolve, reject) => {
    const tx = db.transaction(IDB_STORE, "readonly");
    const store = tx.objectStore(IDB_STORE);
    const idx = store.index("account");
    const req = idx.getAll(account.toLowerCase());
    req.onsuccess = () => {
      db.close();
      resolve((req.result || []) as EncryptedWalRecord[]);
    };
    req.onerror = () => {
      db.close();
      reject(req.error || new Error("IndexedDB 讀取失敗"));
    };
  });
}

async function idbDeleteRecord(id: string): Promise<void> {
  const db = await openWalIdb();
  return new Promise<void>((resolve, reject) => {
    const tx = db.transaction(IDB_STORE, "readwrite");
    tx.objectStore(IDB_STORE).delete(id);
    tx.oncomplete = () => { db.close(); resolve(); };
    tx.onerror = () => { db.close(); reject(tx.error || new Error("IndexedDB 刪除失敗")); };
  });
}

async function idbClearRecordsByAccount(account: string): Promise<number> {
  const norm = account.toLowerCase();
  const db = await openWalIdb();
  return new Promise<number>((resolve, reject) => {
    const tx = db.transaction(IDB_STORE, "readwrite");
    const store = tx.objectStore(IDB_STORE);
    const idx = store.index("account");
    const req = idx.getAllKeys(norm);
    let deleted = 0;
    req.onsuccess = () => {
      const keys = req.result || [];
      for (const k of keys) {
        store.delete(k);
        deleted++;
      }
    };
    tx.oncomplete = () => { db.close(); resolve(deleted); };
    tx.onerror = () => { db.close(); reject(tx.error || new Error("IndexedDB 清空失敗")); };
  });
}

/**
 * U-11 Encrypted IndexedDB WAL:
 * Encrypts sensitive coordinate & salt fields with WebCrypto AES-GCM before writing to IndexedDB.
 * Plaintext entries are kept strictly in volatile memory for the current active account only and wiped on account switch.
 */
export class EncryptedIndexedDbWal {
  private entries: WalEntry[] = [];
  private activeAccount = "";
  private activeChainId = 0;
  private activeKey: CryptoKey | null = null;
  private deletedIds = new Set<string>();
  private idbQueue: Promise<void> = Promise.resolve();

  private enqueueIdb(op: () => Promise<void>): Promise<void> {
    this.idbQueue = this.idbQueue.then(op, op).catch(() => {});
    return this.idbQueue;
  }

  private buildAad(account: string, chainId: number): Uint8Array {
    return new TextEncoder().encode(`aether:wal:v2:${account.toLowerCase()}:${Number(chainId || 0)}`);
  }

  clearMemory(): void {
    this.entries = [];
    this.activeAccount = "";
    this.activeChainId = 0;
    this.activeKey = null;
    this.deletedIds.clear();
  }

  setSessionKey(account: string, key: CryptoKey, chainId = 0): void {
    const norm = account.toLowerCase();
    if (this.activeAccount && this.activeAccount !== norm) {
      this.entries = [];
      this.deletedIds.clear();
    }
    this.activeAccount = norm;
    this.activeChainId = Number(chainId || 0);
    this.activeKey = key;
  }

  private captureSessionSnapshot(): { account: string; chainId: number; key: CryptoKey } {
    if (!this.activeAccount || !this.activeKey) {
      throw new Error("WAL 加密金鑰尚未解鎖，請先完成錢包 EIP-712 簽章。");
    }
    return { account: this.activeAccount, chainId: this.activeChainId, key: this.activeKey };
  }

  private async encryptRecord(
    entry: WalEntry,
    sessionSnap?: { account: string; chainId: number; key: CryptoKey }
  ): Promise<EncryptedWalRecord> {
    const { account, chainId, key } = sessionSnap ?? this.captureSessionSnapshot();
    const iv = new Uint8Array(12);
    globalThis.crypto.getRandomValues(iv);
    const secretPayload = JSON.stringify({
      fromX: entry.fromX,
      fromY: entry.fromY,
      fromZ: entry.fromZ,
      toX: entry.toX,
      toY: entry.toY,
      toZ: entry.toZ,
      salt: entry.salt,
      targetCoordHash: entry.targetCoordHash,
    });
    const encoded = new TextEncoder().encode(secretPayload);
    const additionalData = this.buildAad(account, chainId);
    const cipherBuf = await globalThis.crypto.subtle.encrypt(
      { name: "AES-GCM", iv, additionalData: additionalData as BufferSource },
      key,
      encoded
    );
    return {
      id: entry.id,
      account,
      chainId,
      fleetId: entry.fleetId,
      action: entry.action,
      status: entry.status,
      txHash: entry.txHash,
      iv: bytesToB64(iv),
      ciphertext: bytesToB64(new Uint8Array(cipherBuf)),
      createdAt: entry.createdAt,
      updatedAt: entry.updatedAt,
      errorZh: entry.errorZh,
    };
  }

  async reloadFromIdb(): Promise<WalEntry[]> {
    const snap = this.captureSessionSnapshot();
    const { account, chainId, key } = snap;
    if (typeof indexedDB === "undefined") {
      return this.getAll();
    }
    // Wait for any pending serialized writes before reading
    await this.idbQueue;
    const rawRecords = await idbGetRecordsByAccount(account);
    const decrypted: WalEntry[] = [];
    for (const rec of rawRecords) {
      try {
        const iv = b64ToBytes(rec.iv);
        const cipher = b64ToBytes(rec.ciphertext);
        const recChainId = Number(rec.chainId ?? this.activeChainId ?? 0);
        if (this.activeChainId && rec.chainId != null && recChainId !== this.activeChainId) {
          continue;
        }
        const additionalData = this.buildAad(account, recChainId);
        const plainBuf = await globalThis.crypto.subtle.decrypt(
          { name: "AES-GCM", iv: iv as BufferSource, additionalData: additionalData as BufferSource },
          key,
          cipher as BufferSource
        );
        const secret = JSON.parse(new TextDecoder().decode(plainBuf));
        decrypted.push({
          id: rec.id,
          fleetId: rec.fleetId,
          action: rec.action,
          fromX: String(secret.fromX ?? ""),
          fromY: String(secret.fromY ?? ""),
          fromZ: String(secret.fromZ ?? ""),
          toX: String(secret.toX ?? ""),
          toY: String(secret.toY ?? ""),
          toZ: String(secret.toZ ?? ""),
          salt: String(secret.salt ?? ""),
          targetCoordHash: String(secret.targetCoordHash ?? ""),
          status: rec.status,
          txHash: rec.txHash,
          createdAt: rec.createdAt,
          updatedAt: rec.updatedAt,
          errorZh: rec.errorZh,
        });
      } catch {
        // Ignore records that fail AES-GCM auth tag verification
      }
    }
    decrypted.sort((a, b) => a.createdAt - b.createdAt);
    this.entries = decrypted;
    return this.getAll();
  }

  async appendPendingAsync(input: Omit<WalEntry, "id" | "status" | "createdAt" | "updatedAt">): Promise<WalEntry> {
    const sessionSnap = this.captureSessionSnapshot();
    const now = Date.now();
    const entry: WalEntry = {
      ...input,
      id: `wal_${input.fleetId}_${now}_${Math.random().toString(36).slice(2, 8)}`,
      status: "pending",
      createdAt: now,
      updatedAt: now,
    };
    this.entries.push(entry);
    const snap = { ...entry };
    if (typeof indexedDB !== "undefined") {
      await this.enqueueIdb(async () => {
        if (this.deletedIds.has(snap.id)) return;
        const encrypted = await this.encryptRecord(snap, sessionSnap);
        if (this.deletedIds.has(snap.id)) return;
        await idbPutRecord(encrypted);
      });
    }
    return { ...entry };
  }

  async markSubmittedAsync(id: string, txHash: string): Promise<WalEntry> {
    const sessionSnap = this.captureSessionSnapshot();
    const entry = this.requireEntry(id);
    entry.status = "submitted";
    entry.txHash = txHash;
    entry.updatedAt = Date.now();
    const snap = { ...entry };
    if (typeof indexedDB !== "undefined") {
      await this.enqueueIdb(async () => {
        if (this.deletedIds.has(snap.id)) return;
        const encrypted = await this.encryptRecord(snap, sessionSnap);
        if (this.deletedIds.has(snap.id)) return;
        await idbPutRecord(encrypted);
      });
    }
    return { ...entry };
  }

  async deleteEntryAsync(id: string): Promise<boolean> {
    this.deletedIds.add(id);
    const idx = this.entries.findIndex((e) => e.id === id);
    if (idx !== -1) this.entries.splice(idx, 1);
    if (typeof indexedDB !== "undefined") {
      await this.enqueueIdb(async () => {
        try { await idbDeleteRecord(id); } catch {}
      });
    }
    return idx !== -1;
  }

  async clearAllAsync(targetAccount?: string): Promise<number> {
    const acc = (targetAccount || this.activeAccount || "").toLowerCase();
    for (const e of this.entries) this.deletedIds.add(e.id);
    const count = this.entries.length;
    this.entries = [];
    if (typeof indexedDB !== "undefined" && acc) {
      await this.enqueueIdb(async () => {
        try { await idbClearRecordsByAccount(acc); } catch {}
      });
    }
    return count;
  }

  deleteEntry(id: string): boolean {
    this.deletedIds.add(id);
    const idx = this.entries.findIndex((e) => e.id === id);
    if (idx !== -1) this.entries.splice(idx, 1);
    if (typeof indexedDB !== "undefined") {
      this.enqueueIdb(async () => {
        try { await idbDeleteRecord(id); } catch {}
      });
    }
    return idx !== -1;
  }

  clearAll(targetAccount?: string): number {
    const acc = (targetAccount || this.activeAccount || "").toLowerCase();
    for (const e of this.entries) this.deletedIds.add(e.id);
    const count = this.entries.length;
    this.entries = [];
    if (typeof indexedDB !== "undefined" && acc) {
      this.enqueueIdb(async () => {
        try { await idbClearRecordsByAccount(acc); } catch {}
      });
    }
    return count;
  }

  async markConfirmedAsync(id: string): Promise<WalEntry> {
    const entry = this.requireEntry(id);
    entry.status = "confirmed";
    entry.updatedAt = Date.now();
    const snapshot = { ...entry };
    await this.deleteEntryAsync(id);
    return snapshot;
  }

  async markRevertedAsync(id: string, errorZh: string): Promise<WalEntry> {
    const entry = this.requireEntry(id);
    entry.status = "reverted";
    entry.errorZh = errorZh;
    entry.updatedAt = Date.now();
    const snapshot = { ...entry };
    await this.deleteEntryAsync(id);
    return snapshot;
  }

  // Synchronous compatibility wrappers (fire-and-forget encrypted persist when key is unlocked)
  appendPending(input: Omit<WalEntry, "id" | "status" | "createdAt" | "updatedAt">): WalEntry {
    const now = Date.now();
    const entry: WalEntry = {
      ...input,
      id: `wal_${input.fleetId}_${now}_${Math.random().toString(36).slice(2, 8)}`,
      status: "pending",
      createdAt: now,
      updatedAt: now,
    };
    this.entries.push(entry);
    if (this.activeKey && this.activeAccount && typeof indexedDB !== "undefined") {
      const sessionSnap = this.captureSessionSnapshot();
      const snap = { ...entry };
      this.enqueueIdb(async () => {
        if (this.deletedIds.has(snap.id)) return;
        const enc = await this.encryptRecord(snap, sessionSnap);
        if (this.deletedIds.has(snap.id)) return;
        await idbPutRecord(enc);
      });
    }
    return { ...entry };
  }

  markSubmitted(id: string, txHash: string): WalEntry {
    const entry = this.requireEntry(id);
    entry.status = "submitted";
    entry.txHash = txHash;
    entry.updatedAt = Date.now();
    if (this.activeKey && this.activeAccount && typeof indexedDB !== "undefined") {
      const sessionSnap = this.captureSessionSnapshot();
      const snap = { ...entry };
      this.enqueueIdb(async () => {
        if (this.deletedIds.has(snap.id)) return;
        const enc = await this.encryptRecord(snap, sessionSnap);
        if (this.deletedIds.has(snap.id)) return;
        await idbPutRecord(enc);
      });
    }
    return { ...entry };
  }

  markConfirmed(id: string): WalEntry {
    const entry = this.requireEntry(id);
    entry.status = "confirmed";
    entry.updatedAt = Date.now();
    const snapshot = { ...entry };
    this.deleteEntry(id);
    return snapshot;
  }

  markReverted(id: string, errorZh: string): WalEntry {
    const entry = this.requireEntry(id);
    entry.status = "reverted";
    entry.errorZh = errorZh;
    entry.updatedAt = Date.now();
    const snapshot = { ...entry };
    this.deleteEntry(id);
    return snapshot;
  }

  getAll(): WalEntry[] {
    return this.entries.map((e) => ({ ...e }));
  }

  getUnresolved(): WalEntry[] {
    return this.entries.filter((e) => e.status === "pending" || e.status === "submitted").map((e) => ({ ...e }));
  }

  getById(id: string): WalEntry | undefined {
    const found = this.entries.find((e) => e.id === id);
    return found ? { ...found } : undefined;
  }

  private requireEntry(id: string): WalEntry {
    const found = this.entries.find((e) => e.id === id);
    if (!found) throw new Error(`WAL entry not found: ${id}`);
    return found;
  }
}

export class PendingCoordWal {
  private readonly storage: KeyValueStorageLike;
  private entries: WalEntry[] = [];

  constructor(storage: KeyValueStorageLike) {
    this.storage = storage;
    this.reload();
  }

  reload(): WalEntry[] {
    const raw = this.storage.getItem(WAL_STORAGE_KEY);
    if (!raw) {
      this.entries = [];
      return [];
    }
    try {
      const parsed = JSON.parse(raw);
      this.entries = Array.isArray(parsed) ? (parsed as WalEntry[]) : [];
    } catch {
      this.entries = [];
    }
    return this.getAll();
  }

  private persist(): void {
    this.storage.setItem(WAL_STORAGE_KEY, JSON.stringify(this.entries));
  }

  appendPending(input: Omit<WalEntry, "id" | "status" | "createdAt" | "updatedAt">): WalEntry {
    const now = Date.now();
    const entry: WalEntry = {
      ...input,
      id: `wal_${input.fleetId}_${now}_${Math.random().toString(36).slice(2, 8)}`,
      status: "pending",
      createdAt: now,
      updatedAt: now,
    };
    this.entries.push(entry);
    this.persist();
    return entry;
  }

  markSubmitted(id: string, txHash: string): WalEntry {
    const entry = this.requireEntry(id);
    entry.status = "submitted";
    entry.txHash = txHash;
    entry.updatedAt = Date.now();
    this.persist();
    return entry;
  }

  markConfirmed(id: string): WalEntry {
    const entry = this.requireEntry(id);
    entry.status = "confirmed";
    entry.updatedAt = Date.now();
    this.persist();
    return entry;
  }

  markReverted(id: string, errorZh: string): WalEntry {
    const entry = this.requireEntry(id);
    entry.status = "reverted";
    entry.errorZh = errorZh;
    entry.updatedAt = Date.now();
    this.persist();
    return entry;
  }

  getAll(): WalEntry[] {
    return this.entries.map((e) => ({ ...e }));
  }

  getUnresolved(): WalEntry[] {
    return this.entries.filter((e) => e.status === "pending" || e.status === "submitted").map((e) => ({ ...e }));
  }

  getById(id: string): WalEntry | undefined {
    const found = this.entries.find((e) => e.id === id);
    return found ? { ...found } : undefined;
  }

  private requireEntry(id: string): WalEntry {
    const found = this.entries.find((e) => e.id === id);
    if (!found) throw new Error(`WAL entry not found: ${id}`);
    return found;
  }
}
