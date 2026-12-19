// U-08a / U-11: Auto-loaded deployments.json registry with strict startup validation +
// unified EIP-712 deterministic salt & AES-GCM WAL key session (locked verifyingContract).

import type { Hex } from "viem";
import {
  buildEip712SaltTypedData,
  deriveDeterministicSaltFromSignature,
  deriveWalAesGcmKey,
  isValidNonZeroAddress,
  EIP712_PHISHING_WARNING_ZH,
  EIP712_SALT_BOUNDARY_NOTICE_ZH,
  type Eip712TypedDataSigner,
} from "../u01/eip712-vault.ts";
import { EncryptedIndexedDbWal, PendingCoordWal, type WalEntry } from "../u01/pending-wal.ts";
import bundledDeployments from "../../web/deployments.json";

export interface DeploymentContracts {
  radar: `0x${string}`;
  fsm: `0x${string}`;
  pioneer: `0x${string}`;
  hasher: `0x${string}`;
  exploration: `0x${string}`;
  fuel: `0x${string}`;
  infra: `0x${string}`;
  market: `0x${string}`;
  planets: `0x${string}`;
  lens: `0x${string}`;
  deedMarket: `0x${string}`;
  deedNft: `0x${string}`;
  escrow: `0x${string}`;
  docking: `0x${string}`;
  mainPool: `0x${string}`;
  ledger: `0x${string}`;
  recipeEngine: `0x${string}`;
  shipyard: `0x${string}`;
  facilityRegistry: `0x${string}`;
  shipRepair: `0x${string}`;
  planetMarket: `0x${string}`;
  combat: `0x${string}`;
}

export const REQUIRED_DEPLOYMENT_CONTRACT_KEYS: readonly (keyof DeploymentContracts)[] = [
  "radar",
  "fsm",
  "pioneer",
  "hasher",
  "exploration",
  "fuel",
  "infra",
  "market",
  "planets",
  "docking",
  "mainPool",
  "ledger",
] as const;

export interface NetworkDeployment {
  chainId: number;
  name: string;
  rpc: string;
  contracts: DeploymentContracts;
}

export interface DeploymentsManifest {
  defaultChainId: number;
  networks: Record<string, NetworkDeployment>;
}

export const DEFAULT_TUTORIAL_COORDS = {
  sectorId: 1,
  x: 16,
  y: 32,
  z: 48,
} as const;

export const TACTICAL_HINTS_ZH = {
  step1: "領取配給起始補給 100 FUEL，作為整備開拓者號與首次深空探索的啟動燃料。",
  step2: "開拓者號永久豁免報廢；預設座標已自動帶入，直接整備即可啟航。",
  step3: "鎖定目前座標發起探索，結算後有機會發現新星球或獲返還燃料。",
  step4: "進入靜默模式隱藏座標，並於深空航行中維持訊號靜默。",
} as const;

/**
 * U-11: Strictly validates a NetworkDeployment at startup:
 * - Positive integer chainId (matching expectedChainId if provided)
 * - Every required contract address is a valid 40-hex EVM address and NOT the zero address.
 */
export function validateDeploymentConfig(
  dep: NetworkDeployment | null | undefined,
  expectedChainId?: number | null
): { ok: true } | { ok: false; errors: string[] } {
  const errors: string[] = [];
  if (!dep || typeof dep !== "object") {
    return { ok: false, errors: ["deployments.json 缺少有效的網路部署設定。"] };
  }
  const cid = Number(dep.chainId);
  if (!Number.isInteger(cid) || cid <= 0) {
    errors.push(`無效的目標鏈編號 (chainId=${String(dep.chainId)})`);
  }
  if (expectedChainId != null && Number(expectedChainId) > 0 && cid !== Number(expectedChainId)) {
    errors.push(`網路 chainId 不符：預期 ${expectedChainId}，設定檔為 ${cid}`);
  }
  const contracts = (dep.contracts || {}) as Record<string, unknown>;
  for (const key of REQUIRED_DEPLOYMENT_CONTRACT_KEYS) {
    const val = contracts[key];
    if (!isValidNonZeroAddress(val)) {
      errors.push(`必要合約地址無效或為零地址：${key} = ${String(val ?? "(missing)")}`);
    }
  }
  // Any populated optional contract must also be a valid non-zero EVM address (never 0x000...000 or malformed hex)
  for (const [key, val] of Object.entries(contracts)) {
    if (typeof val === "string" && val.trim() !== "" && !isValidNonZeroAddress(val)) {
      errors.push(`合約地址格式無效或為零地址：${key} = ${val}`);
    }
  }
  if (errors.length > 0) {
    return { ok: false, errors };
  }
  return { ok: true };
}

export async function loadDeploymentsManifest(
  url = "./deployments.json",
  fetchImpl?: typeof fetch
): Promise<DeploymentsManifest> {
  const fetcher = fetchImpl ?? (typeof fetch === "function" ? fetch : undefined);
  if (fetcher) {
    try {
      const res = await fetcher(url, { cache: "no-store" });
      if (res.ok) {
        const json = (await res.json()) as DeploymentsManifest;
        if (json && json.networks && Object.keys(json.networks).length > 0) {
          return json;
        }
      }
    } catch {
      // Fallback to bundled deployments.json (e.g., offline / Node test runner)
    }
  }
  return bundledDeployments as unknown as DeploymentsManifest;
}

export function selectNetworkDeployment(
  manifest: DeploymentsManifest,
  chainId?: number | string | null
): NetworkDeployment {
  const key = chainId != null ? String(chainId) : String(manifest.defaultChainId);
  return (
    manifest.networks[key] ??
    manifest.networks[String(manifest.defaultChainId)] ??
    Object.values(manifest.networks)[0]
  );
}

/**
 * Unified EIP-712 session salt & WAL key manager:
 * - Caches masterSignature & derived AES-GCM CryptoKey in volatile memory for the active (account, chainId, verifyingContract) only.
 * - Cleared immediately on accountsChanged or chainChanged so the new account MUST re-sign EIP-712.
 */
export class UnifiedEip712SaltSession {
  private cachedSignature: Hex | null = null;
  private cachedChainId: number | null = null;
  private cachedVerifyingContract: string | null = null;
  private cachedAccount: string | null = null;
  private cachedWalKey: CryptoKey | null = null;

  clearSession(): void {
    this.cachedSignature = null;
    this.cachedChainId = null;
    this.cachedVerifyingContract = null;
    this.cachedAccount = null;
    this.cachedWalKey = null;
  }

  hasCachedSignature(): boolean {
    return this.cachedSignature !== null;
  }

  getCachedWalKey(): CryptoKey | null {
    return this.cachedWalKey;
  }

  async ensureMasterSignature(
    signer: Eip712TypedDataSigner,
    chainId: number,
    verifyingContract?: string,
    account?: string
  ): Promise<{ masterSignature: Hex; verifyingContract: `0x${string}`; walKey: CryptoKey | null; warningZh: string; boundaryNoticeZh: string }> {
    const typedData = buildEip712SaltTypedData(chainId, verifyingContract);
    const resolvedContract = typedData.domain.verifyingContract;
    const normAcc = (account || "").toLowerCase();

    if (
      this.cachedSignature &&
      this.cachedChainId === chainId &&
      this.cachedVerifyingContract?.toLowerCase() === resolvedContract.toLowerCase() &&
      (!normAcc || this.cachedAccount === normAcc)
    ) {
      return {
        masterSignature: this.cachedSignature,
        verifyingContract: resolvedContract,
        walKey: this.cachedWalKey,
        warningZh: EIP712_PHISHING_WARNING_ZH,
        boundaryNoticeZh: EIP712_SALT_BOUNDARY_NOTICE_ZH,
      };
    }

    const sig = await signer.signTypedData(typedData);
    this.cachedSignature = sig;
    this.cachedChainId = chainId;
    this.cachedVerifyingContract = resolvedContract;
    this.cachedAccount = normAcc || null;

    let walKey: CryptoKey | null = null;
    if (normAcc && globalThis.crypto?.subtle) {
      walKey = await deriveWalAesGcmKey(sig, normAcc, chainId, resolvedContract);
      this.cachedWalKey = walKey;
    }

    return {
      masterSignature: sig,
      verifyingContract: resolvedContract,
      walKey,
      warningZh: EIP712_PHISHING_WARNING_ZH,
      boundaryNoticeZh: EIP712_SALT_BOUNDARY_NOTICE_ZH,
    };
  }

  async deriveAndRecordWal(params: {
    signer: Eip712TypedDataSigner;
    chainId: number;
    verifyingContract?: string;
    account?: string;
    wal: PendingCoordWal | EncryptedIndexedDbWal;
    fleetId: bigint | number | string;
    nonce: bigint | number | string;
    action: "move" | "explore" | "stealth_register";
    from: { x: string | number; y: string | number; z: string | number };
    to: { x: string | number; y: string | number; z: string | number };
    computeCoordHash: (x: number, y: number, z: number, saltHex: Hex) => Promise<string> | string;
  }): Promise<{ saltHex: Hex; saltDecimal: string; coordHash: string; walEntry: WalEntry }> {
    const { masterSignature, walKey } = await this.ensureMasterSignature(
      params.signer,
      params.chainId,
      params.verifyingContract,
      params.account
    );
    const saltHex = deriveDeterministicSaltFromSignature(masterSignature, params.fleetId, params.nonce);
    const saltDecimal = BigInt(saltHex).toString();
    const coordHash = await params.computeCoordHash(
      Number(params.to.x),
      Number(params.to.y),
      Number(params.to.z),
      saltHex
    );
    const entryInput = {
      fleetId: String(params.fleetId),
      action: params.action,
      fromX: String(params.from.x),
      fromY: String(params.from.y),
      fromZ: String(params.from.z),
      toX: String(params.to.x),
      toY: String(params.to.y),
      toZ: String(params.to.z),
      salt: saltHex,
      targetCoordHash: coordHash,
    };
    let walEntry: WalEntry;
    if (params.wal instanceof EncryptedIndexedDbWal) {
      if (params.account && walKey) {
        params.wal.setSessionKey(params.account, walKey);
      }
      walEntry = await params.wal.appendPendingAsync(entryInput);
    } else {
      walEntry = params.wal.appendPending(entryInput);
    }
    return { saltHex, saltDecimal, coordHash, walEntry };
  }
}
