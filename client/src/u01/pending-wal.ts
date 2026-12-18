// U-01: Pending Write-Ahead Log (WAL) for ZK deep-space movements & explorations.
// Persists target (x, y, z, salt, coordHash) BEFORE broadcasting tx so browser refreshes never lose coordinates.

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

const WAL_STORAGE_KEY = "aether:u01:pending_wal:v1";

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
