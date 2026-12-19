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
  const rpcUrl = String(dep.rpc || "").trim();
  if (!rpcUrl) {
    errors.push("缺少有效的 RPC URL");
  } else {
    try {
      const parsed = new URL(rpcUrl);
      const isLocalhost =
        parsed.hostname === "127.0.0.1" ||
        parsed.hostname === "localhost" ||
        parsed.hostname === "::1" ||
        parsed.hostname === "[::1]";
      if (parsed.protocol !== "https:" && !(parsed.protocol === "http:" && isLocalhost)) {
        errors.push(`非本機 RPC 必須使用 HTTPS：${rpcUrl}`);
      }
    } catch {
      errors.push(`RPC URL 格式無效：${rpcUrl}`);
    }
  }
  const contracts = (dep.contracts || {}) as Record<string, unknown>;
  for (const key of REQUIRED_DEPLOYMENT_CONTRACT_KEYS) {
    const val = contracts[key];
    if (!isValidNonZeroAddress(val)) {
      errors.push(`必要合約地址無效或為零地址：${key} = ${String(val ?? "(missing)")}`);
    }
  }
  // U-13b: Reject ANY empty string, zero address, or malformed address in contracts map
  for (const [key, val] of Object.entries(contracts)) {
    if (val === "" || (typeof val === "string" && val.trim() === "") || !isValidNonZeroAddress(val)) {
      errors.push(`合約地址為空、格式無效或為零地址：${key} = ${String(val)}`);
    }
  }
  if (errors.length > 0) {
    return { ok: false, errors };
  }
  return { ok: true };
}

/**
 * U-13b: Bundled deployments.json is the sole root of trust (no unverified remote fetch override).
 */
export async function loadDeploymentsManifest(): Promise<DeploymentsManifest> {
  return JSON.parse(JSON.stringify(bundledDeployments)) as DeploymentsManifest;
}

/**
 * U-13b: Strict network lookup — NEVER silently falls back to another chain when an explicit chainId is requested.
 */
export function selectNetworkDeployment(
  manifest: DeploymentsManifest,
  chainId?: number | string | null
): NetworkDeployment | null {
  if (!manifest || !manifest.networks) return null;
  if (chainId != null && String(chainId).trim() !== "") {
    return manifest.networks[String(chainId).trim()] ?? null;
  }
  return manifest.networks[String(manifest.defaultChainId)] ?? null;
}

/**
 * U-13b: Verify live RPC eth_chainId matches deployment chainId.
 */
export async function verifyDeploymentRpcChainId(
  dep: NetworkDeployment,
  fetchImpl?: typeof fetch
): Promise<{ ok: true; rpcChainId: number } | { ok: false; error: string }> {
  const fetcher = fetchImpl ?? (typeof fetch === "function" ? fetch : undefined);
  if (!fetcher || !dep?.rpc) {
    return { ok: false, error: "無法連線 RPC 驗證鏈編號" };
  }
  try {
    const res = await fetcher(dep.rpc, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_chainId", params: [] }),
    });
    if (!res.ok) return { ok: false, error: `RPC HTTP ${res.status}` };
    const json = (await res.json()) as { result?: string; error?: { message?: string } };
    if (json?.error || !json?.result) {
      return { ok: false, error: `RPC eth_chainId 回傳異常：${json?.error?.message || "空回應"}` };
    }
    const rpcChainId = parseInt(json.result, 16);
    if (rpcChainId !== Number(dep.chainId)) {
      return {
        ok: false,
        error: `RPC 實測 chainId (${rpcChainId}) 與目標部署鏈 (${dep.chainId}) 不符`,
      };
    }
    return { ok: true, rpcChainId };
  } catch (err) {
    return { ok: false, error: `RPC eth_chainId 驗證失敗：${String(err)}` };
  }
}

/**
 * U-14a: On-chain deployment verification (eth_getCode !== '0x' + basic read-only contract identity calls).
 */
export async function verifyDeploymentOnChain(
  dep: NetworkDeployment,
  fetchImpl?: typeof fetch
): Promise<{ ok: true; checkedContracts: string[] } | { ok: false; error: string }> {
  const fetcher = fetchImpl ?? (typeof fetch === "function" ? fetch : undefined);
  if (!fetcher || !dep?.rpc || !dep?.contracts) {
    return { ok: false, error: "無法連線 RPC 驗證合約位元碼" };
  }
  const rpcCall = async (method: string, params: unknown[]) => {
    const res = await fetcher(dep.rpc, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
    });
    if (!res.ok) throw new Error(`RPC HTTP ${res.status}`);
    const json = (await res.json()) as { result?: string; error?: { message?: string } };
    if (json?.error) throw new Error(json.error.message || "RPC error");
    return String(json.result ?? "");
  };
  // U-15a: Minimal read-only identity probes per contract key (4-byte selectors from forge artifacts)
  const CONTRACT_IDENTITY_PROBES: Record<string, { label: string; selector: string }> = {
    fuel: { label: "decimals()", selector: "0x313ce567" },
    fsm: { label: "AXIS_COST_PER_UNIT()", selector: "0x310a3218" },
    pioneer: { label: "PIONEER_HULL_MODEL_ID()", selector: "0xd7fe2d08" },
    docking: { label: "ACC_PRECISION()", selector: "0x32fcd966" },
    mainPool: { label: "CRYSTAL_WEIGHT()", selector: "0x507265bf" },
    ledger: { label: "DEFAULT_CARGO_CAPACITY()", selector: "0x0481c6aa" },
    planets: { label: "MAX_PLANET_SCALE()", selector: "0x400ccb9a" },
    infra: { label: "MIN_MAIN_PLANET_DOCKING_FEE()", selector: "0x59ec533b" },
    market: { label: "DEFAULT_BASE_TAX_BPS()", selector: "0x8e431adb" },
    exploration: { label: "DEFAULT_FIRST_DISCOVERY_BONUS_BPS()", selector: "0x9bc703c4" },
    radar: { label: "BASE_PING_COST()", selector: "0x2cd2f0cc" },
    recipeEngine: { label: "AXIS_X()", selector: "0xe57242c0" },
    shipyard: { label: "ADMIN_TAX_TIMELOCK()", selector: "0xd7f272c3" },
    deedNft: { label: "nextDeedId()", selector: "0x985e3a64" },
    deedMarket: { label: "ADMIN_TAX_TIMELOCK()", selector: "0xd7f272c3" },
    escrow: { label: "fleetState()", selector: "0x355b13ed" },
    lens: { label: "MAX_RESOURCE_ID()", selector: "0xd44dd4f8" },
    hasher: { label: "OFFSET_2_31()", selector: "0x143bffb9" },
    planetMarket: { label: "ADMIN_TAX_TIMELOCK()", selector: "0xd7f272c3" },
    roster: { label: "HULL_PIONEER()", selector: "0xccc14056" },
  };
  try {
    const allEntries = Object.entries(dep.contracts as Record<string, string>);
    const checkedContracts: string[] = [];
    for (const [k, addr] of allEntries) {
      if (!addr) continue;
      if (!isValidNonZeroAddress(addr)) {
        return { ok: false, error: `必要合約地址無效：${k}` };
      }
      const code = await rpcCall("eth_getCode", [addr, "latest"]);
      if (!code || code === "0x" || code === "0x0") {
        return { ok: false, error: `鏈上找不到 ${k} 合約程式碼（空地址或部署未同步）：${addr}` };
      }
      const probe = CONTRACT_IDENTITY_PROBES[k];
      if (probe) {
        const ret = await rpcCall("eth_call", [{ to: addr, data: probe.selector }, "latest"]);
        if (!ret || ret === "0x" || ret.length < 66) {
          return { ok: false, error: `${k} 合約介面探針失敗（${probe.label} 回傳異常，疑似地址錯置）：${addr}` };
        }
      }
      checkedContracts.push(k);
    }
    const symHex = await rpcCall("eth_call", [{ to: dep.contracts.fuel, data: "0x95d89b41" }, "latest"]);
    if (!symHex || symHex === "0x" || symHex.length < 66) {
      return { ok: false, error: `fuel 合約介面驗證失敗（symbol() 回傳異常）：${dep.contracts.fuel}` };
    }
    const decHex = await rpcCall("eth_call", [{ to: dep.contracts.fuel, data: "0x313ce567" }, "latest"]);
    if (!decHex || decHex === "0x" || BigInt(decHex) !== 18n) {
      return { ok: false, error: `fuel 合約介面驗證失敗（decimals() 非 18）：${dep.contracts.fuel}` };
    }
    return { ok: true, checkedContracts };
  } catch (err) {
    return { ok: false, error: `鏈上合約位元碼驗證失敗：${String(err)}` };
  }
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
      normAcc !== "" &&
      this.cachedAccount === normAcc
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
        params.wal.setSessionKey(params.account, walKey, params.chainId);
      }
      walEntry = await params.wal.appendPendingAsync(entryInput);
    } else {
      walEntry = params.wal.appendPending(entryInput);
    }
    return { saltHex, saltDecimal, coordHash, walEntry };
  }
}
