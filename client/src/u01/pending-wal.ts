// U-01 / U-11 / U-15c: Pending Write-Ahead Log (WAL) for ZK deep-space movements & explorations.
// U-11: EncryptedIndexedDbWal using WebCrypto AES-GCM derived from account EIP-712 signature
//       so NO plaintext deep-space coordinates (x, y, z) or salt are stored in IndexedDB or localStorage.
// U-15c: Adds generationId reload guard + queued appends during reload, v3 AAD binding
//        (account + chainId + entryId + fleetId + action), strict IDB error propagation,
//        cross-tab tombstones, confirmed coord snapshot preservation, and accurate clearAll count.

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
  id: string; // U-22a: Scoped primary key `${chainId}:${account}:${entryId}`
  entryId?: string;
  account: string;
  chainId?: number;
  aadVersion?: number;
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

interface WalTombstoneStore {
  ids: Record<string, number>;
  clearedAt: Record<string, number>;
}

const WAL_STORAGE_KEY = "aether:u01:pending_wal:v1";
const WAL_TOMBSTONE_KEY = "aether:u15:wal_tombstones:v1";
const WAL_TOMBSTONE_CHANNEL = "aether_u15_wal_tombstones";
const WAL_TOMBSTONE_TTL_MS = 7 * 24 * 60 * 60 * 1000;
const WAL_TOMBSTONE_MAX_IDS = 500;
const IDB_NAME = "aether_u11_encrypted_wal";
const IDB_STORE = "wal_records";
const IDB_VERSION = 1;

export function buildScopedWalRecordKey(chainId: number, account: string, entryId: string): string {
  const normAccount = String(account || "").trim().toLowerCase();
  const cid = Number(chainId || 0);
  if (!normAccount) throw new Error("WAL IDB key 必須綁定有效帳號");
  return `${cid}:${normAccount}:${entryId}`;
}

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

function readTombstoneStore(): WalTombstoneStore {
  try {
    if (typeof globalThis.localStorage === "undefined") return { ids: {}, clearedAt: {} };
    const raw = globalThis.localStorage.getItem(WAL_TOMBSTONE_KEY);
    if (!raw) return { ids: {}, clearedAt: {} };
    const parsed = JSON.parse(raw);
    return {
      ids: parsed && typeof parsed.ids === "object" && parsed.ids ? parsed.ids : {},
      clearedAt: parsed && typeof parsed.clearedAt === "object" && parsed.clearedAt ? parsed.clearedAt : {},
    };
  } catch {
    return { ids: {}, clearedAt: {} };
  }
}

function writeTombstoneStore(store: WalTombstoneStore): void {
  try {
    if (typeof globalThis.localStorage === "undefined") return;
    const now = Date.now();
    // U-16b: Merge with latest persisted tombstones so concurrent tabs never clobber each other
    const latest = readTombstoneStore();
    const mergedIds: Record<string, number> = { ...latest.ids };
    for (const [k, ts] of Object.entries(store.ids)) {
      if (typeof ts === "number") mergedIds[k] = Math.max(mergedIds[k] || 0, ts);
    }
    const mergedCleared: Record<string, number> = { ...latest.clearedAt };
    for (const [acc, ts] of Object.entries(store.clearedAt)) {
      if (typeof ts === "number") mergedCleared[acc] = Math.max(mergedCleared[acc] || 0, ts);
    }
    const prunedIds: Record<string, number> = {};
    const idEntries = Object.entries(mergedIds)
      .filter(([, ts]) => typeof ts === "number" && now - ts <= WAL_TOMBSTONE_TTL_MS)
      .sort((a, b) => b[1] - a[1])
      .slice(0, WAL_TOMBSTONE_MAX_IDS);
    for (const [k, v] of idEntries) prunedIds[k] = v;

    const prunedCleared: Record<string, number> = {};
    for (const [acc, ts] of Object.entries(mergedCleared)) {
      if (typeof ts === "number" && now - ts <= WAL_TOMBSTONE_TTL_MS) {
        prunedCleared[acc] = ts;
      }
    }
    globalThis.localStorage.setItem(
      WAL_TOMBSTONE_KEY,
      JSON.stringify({ ids: prunedIds, clearedAt: prunedCleared })
    );
  } catch {
    // Ignore storage quota or private mode errors for auxiliary tombstone metadata
  }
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
    tx.onabort = () => {
      db.close();
      reject(tx.error || new Error("IndexedDB 寫入中止"));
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
    tx.onabort = () => { db.close(); reject(tx.error || new Error("IndexedDB 刪除中止")); };
  });
}

async function idbClearRecordsByAccount(account: string, chainId?: number): Promise<number> {
  const norm = account.toLowerCase();
  if (!norm) return 0;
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
        const keyStr = String(k || "");
        // U-22a: Only delete scoped `${chainId}:${account}:${id}` keys; never delete legacy/accountless records
        const matchesChainAndAccount =
          typeof chainId === "number" && chainId > 0
            ? keyStr.startsWith(`${chainId}:${norm}:`)
            : /^\d+:/.test(keyStr) && keyStr.includes(`:${norm}:`);
        if (!matchesChainAndAccount) continue;
        store.delete(k);
        deleted++;
      }
    };
    tx.oncomplete = () => { db.close(); resolve(deleted); };
    tx.onerror = () => { db.close(); reject(tx.error || new Error("IndexedDB 清空失敗")); };
    tx.onabort = () => { db.close(); reject(tx.error || new Error("IndexedDB 清空中止")); };
  });
}

/**
 * U-11 / U-15c Encrypted IndexedDB WAL:
 * Encrypts sensitive coordinate & salt fields with WebCrypto AES-GCM before writing to IndexedDB.
 * Plaintext entries are kept strictly in volatile memory for the current active account only and wiped on account switch.
 */
export class EncryptedIndexedDbWal {
  private entries: WalEntry[] = [];
  private activeAccount = "";
  private activeChainId = 0;
  private activeKey: CryptoKey | null = null;
  private deletedIds = new Set<string>();
  private clearedAtByAccount = new Map<string, number>();
  private generationId = 0;
  private sessionGeneration = 0;
  private activeReloadGen: number | null = null;
  private reloadInFlight = false;
  private pendingDuringReload: WalEntry[] = [];
  private idbQueue: Promise<void> = Promise.resolve();
  private tombstoneChannel: BroadcastChannel | null = null;

  constructor() {
    if (typeof BroadcastChannel !== "undefined") {
      try {
        this.tombstoneChannel = new BroadcastChannel(WAL_TOMBSTONE_CHANNEL);
        this.tombstoneChannel.onmessage = (ev: MessageEvent) => {
          const msg = ev?.data;
          if (!msg || typeof msg !== "object") return;
          if (msg.type === "delete" && typeof msg.id === "string") {
            this.deletedIds.add(msg.id);
            this.generationId++;
            this.entries = this.entries.filter((e) => e.id !== msg.id);
            this.pendingDuringReload = this.pendingDuringReload.filter((e) => e.id !== msg.id);
          } else if (msg.type === "clear" && typeof msg.account === "string") {
            const acc = msg.account.toLowerCase();
            const ts = Number(msg.ts || Date.now());
            const prev = this.clearedAtByAccount.get(acc) || 0;
            if (ts > prev) this.clearedAtByAccount.set(acc, ts);
            if (this.activeAccount && this.activeAccount === acc) {
              this.generationId++;
              this.entries = this.entries.filter((e) => e.createdAt > ts);
              this.pendingDuringReload = this.pendingDuringReload.filter((e) => e.createdAt > ts);
            }
          }
        };
      } catch {
        this.tombstoneChannel = null;
      }
    }
    // U-16b: Cross-tab storage event listener prevents tombstone loss when BroadcastChannel misses or is unavailable
    if (typeof globalThis.addEventListener === "function") {
      try {
        globalThis.addEventListener("storage", (ev: StorageEvent) => {
          if (ev.key !== WAL_TOMBSTONE_KEY) return;
          const store = readTombstoneStore();
          for (const id of Object.keys(store.ids)) {
            this.deletedIds.add(id);
          }
          for (const [acc, ts] of Object.entries(store.clearedAt)) {
            const prev = this.clearedAtByAccount.get(acc) || 0;
            if (ts > prev) this.clearedAtByAccount.set(acc, ts);
          }
          if (this.activeAccount) {
            const acc = this.activeAccount;
            const beforeLen = this.entries.length;
            this.entries = this.entries.filter((e) => !this.isTombstoned(e.id, acc, e.createdAt));
            this.pendingDuringReload = this.pendingDuringReload.filter((e) => !this.isTombstoned(e.id, acc, e.createdAt));
            if (this.entries.length !== beforeLen) this.generationId++;
          }
        });
      } catch {}
    }
  }

  private enqueueIdb<T = void>(op: () => Promise<T>): Promise<T> {
    const run = this.idbQueue.then(() => op());
    // Keep internal serialization chain alive on rejection while propagating errors to callers
    this.idbQueue = run.then(() => undefined, () => undefined);
    return run;
  }

  private buildAadV4(
    account: string,
    chainId: number,
    meta: {
      id: string;
      fleetId: string;
      action: string;
      status: string;
      txHash?: string;
      createdAt: number;
      updatedAt: number;
      errorZh?: string;
    }
  ): Uint8Array {
    return new TextEncoder().encode(
      JSON.stringify([
        "aether:wal:v4",
        account.toLowerCase(),
        Number(chainId || 0),
        meta.id,
        meta.fleetId,
        meta.action,
        meta.status,
        meta.txHash || "",
        Number(meta.createdAt || 0),
        Number(meta.updatedAt || 0),
        meta.errorZh || "",
      ])
    );
  }

  private recordDeleteTombstone(id: string): void {
    this.deletedIds.add(id);
    const ts = Date.now();
    const store = readTombstoneStore();
    store.ids[id] = ts;
    writeTombstoneStore(store);
    try {
      this.tombstoneChannel?.postMessage({ type: "delete", id, ts });
    } catch {}
  }

  private recordClearTombstone(account: string): number {
    const acc = account.toLowerCase();
    const ts = Date.now();
    if (acc) {
      this.clearedAtByAccount.set(acc, ts);
      const store = readTombstoneStore();
      store.clearedAt[acc] = Math.max(store.clearedAt[acc] || 0, ts);
      writeTombstoneStore(store);
      try {
        this.tombstoneChannel?.postMessage({ type: "clear", account: acc, ts });
      } catch {}
    }
    return ts;
  }

  private isTombstoned(id: string, account: string, createdAt: number): boolean {
    if (this.deletedIds.has(id)) return true;
    const acc = account.toLowerCase();
    const localClearedAt = this.clearedAtByAccount.get(acc) || 0;
    if (localClearedAt > 0 && createdAt <= localClearedAt) return true;
    const store = readTombstoneStore();
    if (typeof store.ids[id] === "number") {
      this.deletedIds.add(id);
      return true;
    }
    const storedClearedAt = store.clearedAt[acc] || 0;
    if (storedClearedAt > 0) {
      if (storedClearedAt > localClearedAt) this.clearedAtByAccount.set(acc, storedClearedAt);
      if (createdAt <= storedClearedAt) return true;
    }
    return false;
  }

  getSessionGeneration(): number {
    return this.sessionGeneration;
  }

  getActiveAccount(): string {
    return this.activeAccount;
  }

  clearMemory(): void {
    this.generationId++;
    this.sessionGeneration++;
    this.reloadInFlight = false;
    this.pendingDuringReload = [];
    this.entries = [];
    this.activeAccount = "";
    this.activeChainId = 0;
    this.activeKey = null;
    // U-20a: Keep deletedIds intact across switches so tombstoned records never resurrect as zombies
  }

  setSessionKey(account: string, key: CryptoKey, chainId = 0): void {
    const norm = account.toLowerCase();
    const nextChain = Number(chainId || 0);
    const changed =
      this.activeAccount !== norm ||
      (this.activeChainId && nextChain && this.activeChainId !== nextChain) ||
      this.activeKey !== key;
    if (changed) {
      this.generationId++;
      this.sessionGeneration++;
      this.reloadInFlight = false;
      this.pendingDuringReload = [];
      // U-20a: Always clear in-memory entries on any account/session transition (even from "") to prevent anonymous adoption
      this.entries = [];
    }
    this.activeAccount = norm;
    this.activeChainId = nextChain;
    this.activeKey = key;
  }

  private captureSessionSnapshot(expected?: { account?: string; sessionGeneration?: number }): {
    account: string;
    chainId: number;
    key: CryptoKey;
    sessionGeneration: number;
  } {
    if (!this.activeAccount || !this.activeKey) {
      throw new Error("WAL 加密金鑰尚未解鎖，請先完成錢包 EIP-712 簽章。");
    }
    if (expected?.account && expected.account.toLowerCase() !== this.activeAccount) {
      throw new Error(`WAL 帳號已切換（預期 ${expected.account.toLowerCase()}，目前 ${this.activeAccount}），已放棄過期寫入。`);
    }
    if (typeof expected?.sessionGeneration === "number" && expected.sessionGeneration !== this.sessionGeneration) {
      throw new Error(`WAL 工作階段已變更（預期 gen=${expected.sessionGeneration}，目前 gen=${this.sessionGeneration}），已放棄過期寫入。`);
    }
    return {
      account: this.activeAccount,
      chainId: this.activeChainId,
      key: this.activeKey,
      sessionGeneration: this.sessionGeneration,
    };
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
    const additionalData = this.buildAadV4(account, chainId, {
      id: entry.id,
      fleetId: entry.fleetId,
      action: entry.action,
      status: entry.status,
      txHash: entry.txHash,
      createdAt: entry.createdAt,
      updatedAt: entry.updatedAt,
      errorZh: entry.errorZh,
    });
    const cipherBuf = await globalThis.crypto.subtle.encrypt(
      { name: "AES-GCM", iv, additionalData: additionalData as BufferSource },
      key,
      encoded
    );
    const scopedKey = buildScopedWalRecordKey(chainId, account, entry.id);
    return {
      id: scopedKey,
      entryId: entry.id,
      account,
      chainId,
      aadVersion: 4,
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

  private async decryptRecord(
    rec: EncryptedWalRecord,
    account: string,
    recChainId: number,
    key: CryptoKey,
    logicalId: string
  ): Promise<ArrayBuffer> {
    // U-19b: Legacy v3 and older formats are permanently disabled (no auto-upgrade to v4; reject & prompt cache clear + re-sign)
    const ver = Number(rec.aadVersion || 0);
    if (ver < 4) {
      throw new Error(`偵測到已停用的舊版加密座標快取（aadVersion=${ver}），已拒絕載入；請清除本機快取並重新完成錢包簽章。`);
    }
    const iv = b64ToBytes(rec.iv);
    const cipher = b64ToBytes(rec.ciphertext);
    const aad = this.buildAadV4(account, recChainId, {
      id: logicalId,
      fleetId: rec.fleetId,
      action: rec.action,
      status: rec.status,
      txHash: rec.txHash,
      createdAt: rec.createdAt,
      updatedAt: rec.updatedAt,
      errorZh: rec.errorZh,
    });
    return await globalThis.crypto.subtle.decrypt(
      { name: "AES-GCM", iv: iv as BufferSource, additionalData: aad as BufferSource },
      key,
      cipher as BufferSource
    );
  }

  async reloadFromIdb(): Promise<WalEntry[]> {
    const snap = this.captureSessionSnapshot();
    const { account, chainId, key } = snap;
    if (typeof indexedDB === "undefined") {
      return this.getAll();
    }
    const myGen = ++this.generationId;
    this.activeReloadGen = myGen;
    this.reloadInFlight = true;
    this.pendingDuringReload = [];

    try {
      // Wait for any pending serialized writes before reading
      await this.idbQueue;
      if (myGen !== this.generationId || snap.sessionGeneration !== this.sessionGeneration || this.activeAccount !== account || this.activeChainId !== chainId) {
        return this.getAll();
      }
      const rawRecords = await idbGetRecordsByAccount(account);
      if (myGen !== this.generationId || snap.sessionGeneration !== this.sessionGeneration || this.activeAccount !== account || this.activeChainId !== chainId) {
        return this.getAll();
      }
      const decrypted: WalEntry[] = [];
      const legacyRejections: string[] = [];
      const expectedKeyPrefix = `${Number(chainId || 0)}:${account}:`;
      for (const rec of rawRecords) {
        // U-22a: Strictly reject accountless or cross-account records; never adopt or delete them
        if (!rec.account || String(rec.account).toLowerCase() !== account) {
          continue;
        }
        const recChainId = Number(rec.chainId ?? 0);
        if (chainId && rec.chainId != null && recChainId !== chainId) {
          continue;
        }
        // U-22a: Strictly require `${chainId}:${account}:${entryId}` scoped IDB primary key
        if (typeof rec.id !== "string" || !rec.id.startsWith(expectedKeyPrefix)) {
          // Do not delete or adopt legacy unscoped records; only report rejection if legacy aadVersion < 4
          const verLegacy = Number(rec.aadVersion || 0);
          if (verLegacy < 4) {
            legacyRejections.push(
              `偵測到已停用的舊版加密座標快取（紀錄 ${rec.id}，aadVersion=${verLegacy}），已拒絕載入；請清除本機快取並重新完成錢包簽章。`
            );
          }
          continue;
        }
        const logicalId = rec.entryId || rec.id.slice(expectedKeyPrefix.length);
        if (!logicalId || rec.id !== buildScopedWalRecordKey(recChainId, account, logicalId)) {
          continue;
        }
        if (this.isTombstoned(logicalId, account, rec.createdAt)) {
          continue;
        }
        // U-19b: Strictly reject legacy aadVersion < 4 (including v3); NEVER auto-upgrade or write v4
        const ver = Number(rec.aadVersion || 0);
        if (ver < 4) {
          legacyRejections.push(
            `偵測到已停用的舊版加密座標快取（紀錄 ${logicalId}，aadVersion=${ver}），已拒絕載入；請清除本機快取並重新完成錢包簽章。`
          );
          continue;
        }
        let entry: WalEntry;
        try {
          const plainBuf = await this.decryptRecord(rec, account, recChainId, key, logicalId);
          const secret = JSON.parse(new TextDecoder().decode(plainBuf));
          entry = {
            id: logicalId,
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
          };
        } catch {
          // Ignore records that fail AES-GCM auth tag verification
          continue;
        }
        decrypted.push(entry);
      }
      // Final stale-generation check before committing to memory
      if (myGen !== this.generationId || snap.sessionGeneration !== this.sessionGeneration || this.activeAccount !== account || this.activeChainId !== chainId) {
        return this.getAll();
      }
      const mergedById = new Map<string, WalEntry>();
      for (const item of decrypted) {
        if (!this.isTombstoned(item.id, account, item.createdAt)) {
          mergedById.set(item.id, item);
        }
      }
      // Merge any entries appended while reloadFromIdb was in-flight
      for (const queued of this.pendingDuringReload) {
        if (this.isTombstoned(queued.id, account, queued.createdAt)) continue;
        const existing = mergedById.get(queued.id);
        if (!existing || queued.updatedAt >= existing.updatedAt) {
          mergedById.set(queued.id, { ...queued });
        }
      }
      const merged = Array.from(mergedById.values()).sort((a, b) => a.createdAt - b.createdAt);
      this.entries = merged;
      if (legacyRejections.length > 0) {
        throw new Error(legacyRejections.join("；"));
      }
      return this.getAll();
    } finally {
      if (this.activeReloadGen === myGen) {
        this.reloadInFlight = false;
        this.activeReloadGen = null;
        this.pendingDuringReload = [];
      }
    }
  }

  private pruneOlderConfirmedForFleet(fleetId: string, keepId: string): string[] {
    const removedIds: string[] = [];
    this.entries = this.entries.filter((e) => {
      if (e.fleetId === fleetId && e.status === "confirmed" && e.id !== keepId) {
        removedIds.push(e.id);
        this.recordDeleteTombstone(e.id);
        return false;
      }
      return true;
    });
    return removedIds;
  }

  async appendAsync(
    input: Omit<WalEntry, "id" | "status" | "createdAt" | "updatedAt"> & { coordHash?: string; targetCoordHash?: string },
    expectedSession?: { account?: string; sessionGeneration?: number }
  ): Promise<WalEntry> {
    return this.appendPendingAsync({
      fleetId: input.fleetId,
      action: input.action,
      fromX: input.fromX,
      fromY: input.fromY,
      fromZ: input.fromZ,
      toX: input.toX,
      toY: input.toY,
      toZ: input.toZ,
      salt: input.salt,
      targetCoordHash: input.targetCoordHash ?? input.coordHash ?? "",
    }, expectedSession);
  }

  private isSameActiveSession(
    sessionSnap: { account: string; chainId: number; key: CryptoKey; sessionGeneration?: number },
    expectedGen?: number
  ): boolean {
    if (this.activeAccount !== sessionSnap.account) return false;
    if (this.activeChainId !== sessionSnap.chainId) return false;
    if (this.activeKey !== sessionSnap.key) return false;
    if (typeof sessionSnap.sessionGeneration === "number" && this.sessionGeneration !== sessionSnap.sessionGeneration) return false;
    if (expectedGen !== undefined && this.generationId !== expectedGen) return false;
    return true;
  }

  async appendPendingAsync(
    input: Omit<WalEntry, "id" | "status" | "createdAt" | "updatedAt">,
    expectedSession?: { account?: string; sessionGeneration?: number }
  ): Promise<WalEntry> {
    const sessionSnap = this.captureSessionSnapshot(expectedSession);
    const myGen = this.generationId;
    const store = readTombstoneStore();
    const clearedFloor = Math.max(
      this.clearedAtByAccount.get(sessionSnap.account) || 0,
      store.clearedAt[sessionSnap.account] || 0
    );
    const now = Math.max(Date.now(), clearedFloor + 1);
    const entry: WalEntry = {
      ...input,
      id: `wal_${input.fleetId}_${now}_${Math.random().toString(36).slice(2, 8)}`,
      status: "pending",
      createdAt: now,
      updatedAt: now,
    };
    const snap = { ...entry };
    if (typeof indexedDB !== "undefined") {
      // U-16b / U-17b: Persist to IndexedDB BEFORE exposing as durable, aborting if clear/accountsChanged fires mid-write
      await this.enqueueIdb(async () => {
        if (!this.isSameActiveSession(sessionSnap, myGen) || this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) {
          throw new Error("WAL 寫入期間帳號已切換或紀錄已清空，已中止寫入。");
        }
        const encrypted = await this.encryptRecord(snap, sessionSnap);
        if (!this.isSameActiveSession(sessionSnap, myGen) || this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) {
          throw new Error("WAL 寫入期間帳號已切換或紀錄已清空，已中止寫入。");
        }
        await idbPutRecord(encrypted);
        if (this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) {
          try { await idbDeleteRecord(buildScopedWalRecordKey(sessionSnap.chainId, sessionSnap.account, snap.id)); } catch {}
          throw new Error("WAL 寫入期間紀錄已清空或刪除，已回滾並中止寫入。");
        }
        if (!this.isSameActiveSession(sessionSnap, myGen)) {
          // U-21a: Account switched mid-put; Account A's encrypted record stays safely persisted under Account A in IDB,
          // and we abort before touching Account B's in-memory entries.
          throw new Error("WAL 寫入期間帳號已切換，已保留原帳號加密紀錄並中止目前工作階段寫入。");
        }
      });
    }
    if (!this.isSameActiveSession(sessionSnap, myGen) || this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) {
      throw new Error("WAL 寫入期間帳號已切換或紀錄已清空，已防止跨帳號殘留。");
    }
    this.entries.push(entry);
    if (this.reloadInFlight) {
      this.pendingDuringReload.push({ ...entry });
    }
    return { ...entry };
  }

  async markSubmittedAsync(
    id: string,
    txHash: string,
    expectedSession?: { account?: string; sessionGeneration?: number }
  ): Promise<WalEntry> {
    const sessionSnap = this.captureSessionSnapshot(expectedSession);
    const entry = this.requireEntry(id);
    if (this.isTombstoned(entry.id, sessionSnap.account, entry.createdAt)) {
      throw new Error(`WAL entry already deleted/tombstoned: ${id}`);
    }
    const prevStatus = entry.status;
    const prevTxHash = entry.txHash;
    const prevUpdatedAt = entry.updatedAt;
    const nextSnap: WalEntry = { ...entry, status: "submitted", txHash, updatedAt: Date.now() };
    if (typeof indexedDB !== "undefined") {
      try {
        await this.enqueueIdb(async () => {
          if (!this.isSameActiveSession(sessionSnap) || !this.entries.some((e) => e.id === id) || this.isTombstoned(nextSnap.id, sessionSnap.account, nextSnap.createdAt)) {
            throw new Error(`WAL entry deleted or session switched before markSubmitted: ${id}`);
          }
          const encrypted = await this.encryptRecord(nextSnap, sessionSnap);
          if (!this.isSameActiveSession(sessionSnap) || !this.entries.some((e) => e.id === id) || this.isTombstoned(nextSnap.id, sessionSnap.account, nextSnap.createdAt)) {
            throw new Error(`WAL entry deleted or session switched before markSubmitted write: ${id}`);
          }
          await idbPutRecord(encrypted);
        });
      } catch (err) {
        entry.status = prevStatus;
        entry.txHash = prevTxHash;
        entry.updatedAt = prevUpdatedAt;
        throw err;
      }
    }
    if (!this.isSameActiveSession(sessionSnap) || !this.entries.some((e) => e.id === id) || this.isTombstoned(nextSnap.id, sessionSnap.account, nextSnap.createdAt)) {
      throw new Error(`WAL entry missing or deleted after markSubmitted: ${id}`);
    }
    entry.status = nextSnap.status;
    entry.txHash = nextSnap.txHash;
    entry.updatedAt = nextSnap.updatedAt;
    if (this.reloadInFlight) {
      this.pendingDuringReload.push({ ...entry });
    }
    return { ...entry };
  }

  async deleteEntryAsync(id: string): Promise<boolean> {
    const acc = this.activeAccount;
    const cid = this.activeChainId;
    this.generationId++;
    this.recordDeleteTombstone(id);
    const idx = this.entries.findIndex((e) => e.id === id);
    if (idx !== -1) this.entries.splice(idx, 1);
    this.pendingDuringReload = this.pendingDuringReload.filter((e) => e.id !== id);
    if (typeof indexedDB !== "undefined" && acc) {
      const scopedKey = buildScopedWalRecordKey(cid, acc, id);
      await this.enqueueIdb(async () => {
        await idbDeleteRecord(scopedKey);
      });
    }
    return idx !== -1;
  }

  async clearAllAsync(targetAccount?: string): Promise<number> {
    const acc = (targetAccount || this.activeAccount || "").toLowerCase();
    this.generationId++;
    this.sessionGeneration++;
    this.reloadInFlight = false;
    this.pendingDuringReload = [];
    for (const e of this.entries) this.recordDeleteTombstone(e.id);
    if (acc) this.recordClearTombstone(acc);
    const memCount = this.entries.length;
    this.entries = [];
    let idbDeleted = 0;
    if (typeof indexedDB !== "undefined" && acc) {
      idbDeleted = await this.enqueueIdb(async () => {
        return await idbClearRecordsByAccount(acc, this.activeChainId || undefined);
      });
    }
    return Math.max(memCount, idbDeleted);
  }

  deleteEntry(id: string): boolean {
    const acc = this.activeAccount;
    const cid = this.activeChainId;
    this.generationId++;
    this.recordDeleteTombstone(id);
    const idx = this.entries.findIndex((e) => e.id === id);
    if (idx !== -1) this.entries.splice(idx, 1);
    this.pendingDuringReload = this.pendingDuringReload.filter((e) => e.id !== id);
    if (typeof indexedDB !== "undefined" && acc) {
      const scopedKey = buildScopedWalRecordKey(cid, acc, id);
      this.enqueueIdb(async () => {
        await idbDeleteRecord(scopedKey);
      }).catch(() => {});
    }
    return idx !== -1;
  }

  clearAll(targetAccount?: string): number {
    const acc = (targetAccount || this.activeAccount || "").toLowerCase();
    this.generationId++;
    this.sessionGeneration++;
    this.reloadInFlight = false;
    this.pendingDuringReload = [];
    for (const e of this.entries) this.recordDeleteTombstone(e.id);
    if (acc) this.recordClearTombstone(acc);
    const count = this.entries.length;
    this.entries = [];
    if (typeof indexedDB !== "undefined" && acc) {
      this.enqueueIdb(async () => {
        await idbClearRecordsByAccount(acc, this.activeChainId || undefined);
      }).catch(() => {});
    }
    return count;
  }

  /**
   * U-15c: Preserves the latest confirmed coordinate snapshot per fleet in memory & IndexedDB
   * (so page reloads / EIP-712 recovery retain the confirmed deep-space coordinate), while pruning
   * superseded older confirmed entries for the same fleet.
   */
  async markConfirmedAsync(id: string, expectedSession?: { account?: string; sessionGeneration?: number }): Promise<WalEntry> {
    const sessionSnap = this.captureSessionSnapshot(expectedSession);
    const entry = this.requireEntry(id);
    if (this.isTombstoned(entry.id, sessionSnap?.account || this.activeAccount, entry.createdAt)) {
      throw new Error(`WAL entry already deleted/tombstoned: ${id}`);
    }
    const prevStatus = entry.status;
    const prevUpdatedAt = entry.updatedAt;
    const snapshot: WalEntry = { ...entry, status: "confirmed", updatedAt: Date.now() };
    if (sessionSnap && typeof indexedDB !== "undefined") {
      try {
        await this.enqueueIdb(async () => {
          if (
            !this.isSameActiveSession(sessionSnap) ||
            !this.entries.some((e) => e.id === id) ||
            this.isTombstoned(snapshot.id, sessionSnap.account, snapshot.createdAt)
          ) {
            throw new Error(`WAL entry missing, deleted, or session switched before markConfirmed: ${id}`);
          }
          const encrypted = await this.encryptRecord(snapshot, sessionSnap);
          if (
            !this.isSameActiveSession(sessionSnap) ||
            !this.entries.some((e) => e.id === id) ||
            this.isTombstoned(snapshot.id, sessionSnap.account, snapshot.createdAt)
          ) {
            throw new Error(`WAL entry missing, deleted, or session switched before markConfirmed write: ${id}`);
          }
          await idbPutRecord(encrypted);
          if (this.isTombstoned(snapshot.id, sessionSnap.account, snapshot.createdAt)) {
            try { await idbDeleteRecord(buildScopedWalRecordKey(sessionSnap.chainId, sessionSnap.account, snapshot.id)); } catch {}
            throw new Error(`WAL entry deleted during markConfirmed: ${id}`);
          }
          if (!this.isSameActiveSession(sessionSnap) || !this.entries.some((e) => e.id === id)) {
            // U-21a: Preserve Account A's encrypted record in IDB; abort mutating Account B's memory
            throw new Error(`WAL session switched during markConfirmed: ${id}`);
          }
        });
      } catch (err) {
        entry.status = prevStatus;
        entry.updatedAt = prevUpdatedAt;
        throw err;
      }
    }
    if (
      (sessionSnap && !this.isSameActiveSession(sessionSnap)) ||
      !this.entries.some((e) => e.id === id) ||
      this.isTombstoned(snapshot.id, sessionSnap?.account || this.activeAccount, snapshot.createdAt)
    ) {
      throw new Error(`WAL entry missing or deleted; refusing to markConfirmed or prune snapshots: ${id}`);
    }
    entry.status = snapshot.status;
    entry.updatedAt = snapshot.updatedAt;
    const prunedIds = this.pruneOlderConfirmedForFleet(entry.fleetId, entry.id);
    if (this.reloadInFlight) {
      this.pendingDuringReload.push({ ...snapshot });
    }
    if (prunedIds.length > 0 && typeof indexedDB !== "undefined") {
      this.enqueueIdb(async () => {
        for (const oldId of prunedIds) {
          try { await idbDeleteRecord(buildScopedWalRecordKey(sessionSnap.chainId, sessionSnap.account, oldId)); } catch {}
        }
      }).catch(() => {});
    }
    return snapshot;
  }

  async markRevertedAsync(
    id: string,
    errorZh: string,
    expectedSession?: { account?: string; sessionGeneration?: number }
  ): Promise<WalEntry> {
    this.captureSessionSnapshot(expectedSession);
    const entry = this.requireEntry(id);
    entry.status = "reverted";
    entry.errorZh = errorZh;
    entry.updatedAt = Date.now();
    const snapshot = { ...entry };
    await this.deleteEntryAsync(id);
    return snapshot;
  }

  // Synchronous compatibility wrappers (U-20a: strictly bound to unlocked sessionGeneration + account; forbids anonymous entries)
  appendPending(
    input: Omit<WalEntry, "id" | "status" | "createdAt" | "updatedAt">,
    expectedSession?: { account?: string; sessionGeneration?: number }
  ): WalEntry {
    const sessionSnap = this.captureSessionSnapshot(expectedSession);
    const myGen = this.generationId;
    const store = readTombstoneStore();
    const clearedFloor = Math.max(
      this.clearedAtByAccount.get(sessionSnap.account) || 0,
      store.clearedAt[sessionSnap.account] || 0
    );
    const now = Math.max(Date.now(), clearedFloor + 1);
    const entry: WalEntry = {
      ...input,
      id: `wal_${input.fleetId}_${now}_${Math.random().toString(36).slice(2, 8)}`,
      status: "pending",
      createdAt: now,
      updatedAt: now,
    };
    this.entries.push(entry);
    if (this.reloadInFlight) {
      this.pendingDuringReload.push({ ...entry });
    }
    if (typeof indexedDB !== "undefined") {
      const snap = { ...entry };
      this.enqueueIdb(async () => {
        if (!this.isSameActiveSession(sessionSnap, myGen) || this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) return;
        const enc = await this.encryptRecord(snap, sessionSnap);
        if (!this.isSameActiveSession(sessionSnap, myGen) || this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) return;
        await idbPutRecord(enc);
        if (this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) {
          try { await idbDeleteRecord(buildScopedWalRecordKey(sessionSnap.chainId, sessionSnap.account, snap.id)); } catch {}
        }
      }).catch(() => {});
    }
    return { ...entry };
  }

  markSubmitted(
    id: string,
    txHash: string,
    expectedSession?: { account?: string; sessionGeneration?: number }
  ): WalEntry {
    const sessionSnap = this.captureSessionSnapshot(expectedSession);
    const entry = this.requireEntry(id);
    if (this.isTombstoned(entry.id, sessionSnap.account, entry.createdAt)) {
      throw new Error(`WAL entry already deleted/tombstoned: ${id}`);
    }
    entry.status = "submitted";
    entry.txHash = txHash;
    entry.updatedAt = Date.now();
    if (this.reloadInFlight) {
      this.pendingDuringReload.push({ ...entry });
    }
    if (typeof indexedDB !== "undefined") {
      const snap = { ...entry };
      this.enqueueIdb(async () => {
        if (!this.isSameActiveSession(sessionSnap) || this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) return;
        const enc = await this.encryptRecord(snap, sessionSnap);
        if (!this.isSameActiveSession(sessionSnap) || this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) return;
        await idbPutRecord(enc);
        if (this.isTombstoned(snap.id, sessionSnap.account, snap.createdAt)) {
          try { await idbDeleteRecord(buildScopedWalRecordKey(sessionSnap.chainId, sessionSnap.account, snap.id)); } catch {}
        }
      }).catch(() => {});
    }
    return { ...entry };
  }

  markConfirmed(
    id: string,
    expectedSession?: { account?: string; sessionGeneration?: number }
  ): WalEntry {
    const sessionSnap = this.captureSessionSnapshot(expectedSession);
    const entry = this.requireEntry(id);
    if (this.isTombstoned(entry.id, sessionSnap.account, entry.createdAt)) {
      throw new Error(`WAL entry already deleted/tombstoned: ${id}`);
    }
    entry.status = "confirmed";
    entry.updatedAt = Date.now();
    const snapshot = { ...entry };
    const prunedIds = this.pruneOlderConfirmedForFleet(entry.fleetId, entry.id);
    if (this.reloadInFlight) {
      this.pendingDuringReload.push({ ...snapshot });
    }
    if (typeof indexedDB !== "undefined") {
      this.enqueueIdb(async () => {
        if (!this.isSameActiveSession(sessionSnap) || this.isTombstoned(snapshot.id, sessionSnap.account, snapshot.createdAt)) return;
        const enc = await this.encryptRecord(snapshot, sessionSnap);
        if (!this.isSameActiveSession(sessionSnap) || this.isTombstoned(snapshot.id, sessionSnap.account, snapshot.createdAt)) return;
        await idbPutRecord(enc);
        if (this.isTombstoned(snapshot.id, sessionSnap.account, snapshot.createdAt)) {
          try { await idbDeleteRecord(buildScopedWalRecordKey(sessionSnap.chainId, sessionSnap.account, snapshot.id)); } catch {}
          return;
        }
        if (!this.isSameActiveSession(sessionSnap)) {
          return;
        }
        for (const oldId of prunedIds) {
          try { await idbDeleteRecord(buildScopedWalRecordKey(sessionSnap.chainId, sessionSnap.account, oldId)); } catch {}
        }
      }).catch(() => {});
    }
    return snapshot;
  }

  markReverted(
    id: string,
    errorZh: string,
    expectedSession?: { account?: string; sessionGeneration?: number }
  ): WalEntry {
    this.captureSessionSnapshot(expectedSession);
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
