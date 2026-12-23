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
  "lens",
  "deedMarket",
  "deedNft",
  "escrow",
  "docking",
  "mainPool",
  "ledger",
  "recipeEngine",
  "shipyard",
  "facilityRegistry",
  "shipRepair",
  "planetMarket",
  "combat",
] as const;

export const PINNED_84532_FROM_BLOCK = 75323117;

export const PINNED_84532_CORE_ANCHORS: Readonly<Record<string, `0x${string}`>> = Object.freeze({
  fsm: "0xfff5ab824d64f91584f0a64ba892a7082f3412e0",
  fuel: "0x22143ab430362e10707d4d7a4c4b71b9407b86e7",
  planets: "0xe9e928a3ea0ee10171042e32abfd529163d2b678",
  docking: "0x972cc967bb65e06b5c1fcf416a4646bd412fb4e4",
  mainPool: "0xf765e2c02872dbe3b3deb9011e5a0b58aa4d8790",
  exploration: "0x7a3f6475a957e4f3ec524be58bcae646257b2d09",
  pioneer: "0x678ca7f45a531380dce15e2c3d657f36f7b798c2",
  radar: "0x6c48e9caeb43e5e30314a5a32e877851bf967a44",
  hasher: "0xf12cb5db18ad5874b35eea3895ccbb9f47e9c4e8",
  infra: "0xe254e54107097ba68f76b284dbf59da3fa324481",
  market: "0x2b4d5992f492b15f034266d6732887e1f72e5a2d",
  ledger: "0xead5ed7de289f2f7935d7b5a07311628bd00da58",
});

export interface NetworkDeployment {
  chainId: number;
  name: string;
  rpc: string;
  fromBlock?: number;
  coreAddressAnchors?: Record<string, `0x${string}`>;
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
  step3: "先自寂靜港短距移動至深空座標（例如 (1, 0, 0)）並點擊完成航行，抵達後再發起第一次星域探索。",
  step4: "進入靜默模式隱藏座標，並於深空航行中維持訊號靜默。",
} as const;

/**
 * U-11: Strictly validates a NetworkDeployment at startup:
 * - Positive integer chainId (matching expectedChainId if provided)
 * - Every required contract address is a valid 40-hex EVM address and NOT the zero address.
 */
export interface DeploymentValidationOptions {
  manifestKey?: string | number | null;
  defaultChainId?: number | string | null;
  isProductionBundle?: boolean;
}

export function validateDeploymentConfig(
  dep: NetworkDeployment | null | undefined,
  expectedChainId?: number | null,
  options?: DeploymentValidationOptions
): { ok: true } | { ok: false; errors: string[] } {
  const errors: string[] = [];
  const manifestKeyRaw = options?.manifestKey;
  const manifestKeyStr =
    manifestKeyRaw !== undefined && manifestKeyRaw !== null ? String(manifestKeyRaw).trim() : "";
  const manifestKeyNum = manifestKeyStr !== "" ? Number(manifestKeyStr) : null;
  const defaultCidNum =
    options?.defaultChainId !== undefined && options?.defaultChainId !== null
      ? Number(options.defaultChainId)
      : null;
  const isProdBundle = options?.isProductionBundle === true;

  // U-24e: PRODUCTION mode strict whitelist — blocks null, undefined, missing, string "84532", and non-84532 values
  if (isProdBundle) {
    const rawDefault = options?.defaultChainId;
    if (typeof rawDefault !== "number" || !Number.isInteger(rawDefault) || rawDefault !== 84532) {
      errors.push(
        `PRODUCTION bundle defaultChainId 必須嚴格為數值 84532（目前為 ${typeof rawDefault}: ${String(rawDefault)}）`
      );
    }
    const rawKey = options?.manifestKey;
    if (typeof rawKey !== "string" || rawKey.trim() !== "84532") {
      errors.push(
        `PRODUCTION bundle manifestKey 必須嚴格為 "84532"（目前為 ${typeof rawKey}: ${String(rawKey)}）`
      );
    }
  }
  if (!dep || typeof dep !== "object") {
    return { ok: false, errors: errors.length > 0 ? errors : ["deployments.json 缺少有效的網路部署設定。"] };
  }
  const cid = Number(dep.chainId);
  if (typeof dep.chainId !== "number" || !Number.isInteger(cid) || cid <= 0) {
    errors.push(`無效的目標鏈編號 (chainId=${String(dep.chainId)}，必須為正整數 number)`);
  }
  if (manifestKeyNum !== null && Number.isInteger(manifestKeyNum) && manifestKeyNum > 0 && cid !== manifestKeyNum) {
    errors.push(`manifest key (${manifestKeyStr}) 與 net.chainId (${String(dep.chainId)}) 不符`);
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
      if (parsed.username || parsed.password) {
        errors.push(`禁止在 RPC URL 中包含帳密憑證：${parsed.origin}`);
      }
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
  // U-13b / U-17b: Reject ANY empty string, zero address, malformed address, or duplicate address across keys
  const seenAddrToKey = new Map<string, string>();
  for (const [key, val] of Object.entries(contracts)) {
    if (val === "" || (typeof val === "string" && val.trim() === "") || !isValidNonZeroAddress(val)) {
      errors.push(`合約地址為空、格式無效或為零地址：${key} = ${String(val)}`);
      continue;
    }
    const normAddr = String(val).trim().toLowerCase();
    const prevKey = seenAddrToKey.get(normAddr);
    if (prevKey) {
      errors.push(`偵測到重複合約地址：${key} 與 ${prevKey} 共用 ${normAddr}`);
    } else {
      seenAddrToKey.set(normAddr, key);
    }
  }
  if (dep.fromBlock !== undefined) {
    const fb = Number(dep.fromBlock);
    if (!Number.isInteger(fb) || fb < 1) {
      errors.push(`無效的部署起始區塊 fromBlock=${String(dep.fromBlock)}（必須為正整數）`);
    }
  }
  // U-24b / U-24c / U-24d: Decide 84532 anchor enforcement without relying on wallet connection:
  // enforce when expectedChainId, manifestKey, defaultChainId (in production), or net.chainId is 84532.
  const expectedCidNum = expectedChainId !== undefined && expectedChainId !== null ? Number(expectedChainId) : null;
  const shouldEnforce84532 =
    isProdBundle ||
    expectedCidNum === 84532 ||
    cid === 84532 ||
    manifestKeyNum === 84532;
  if (shouldEnforce84532) {
    if (cid !== 84532) {
      errors.push(`實際目標鏈為 Base Sepolia (84532)，但設定檔 chainId 為 ${String(cid)}（禁止降級竄改繞過錨點校驗）`);
    }
    if (Number(dep.fromBlock) !== PINNED_84532_FROM_BLOCK) {
      errors.push(`Base Sepolia (84532) fromBlock (${String(dep.fromBlock ?? "missing")}) 必須嚴格等於錨點 ${PINNED_84532_FROM_BLOCK}`);
    }
    const anchors = dep.coreAddressAnchors;
    if (!anchors || typeof anchors !== "object") {
      errors.push("Base Sepolia (84532) 缺少 coreAddressAnchors 錨點設定");
    } else {
      for (const [k, pinnedAddr] of Object.entries(PINNED_84532_CORE_ANCHORS)) {
        const mAnchor = String(anchors[k] || "").toLowerCase();
        const curAddr = String(contracts[k] || "").toLowerCase();
        if (mAnchor !== pinnedAddr) {
          errors.push(`設定檔核心地址錨點不符：${k} 為 ${mAnchor || "(missing)"}，預期 ${pinnedAddr}`);
        }
        if (curAddr !== pinnedAddr) {
          errors.push(`核心合約地址遭竄改或與錨點不符：${k} 為 ${curAddr || "(missing)"}，預期 ${pinnedAddr}`);
        }
      }
    }
  } else if (dep.coreAddressAnchors && typeof dep.coreAddressAnchors === "object") {
    for (const [k, anchorAddr] of Object.entries(dep.coreAddressAnchors)) {
      if (!isValidNonZeroAddress(anchorAddr)) {
        errors.push(`核心地址錨點無效：${k}=${String(anchorAddr)}`);
        continue;
      }
      const curAddr = contracts[k];
      if (isValidNonZeroAddress(curAddr) && String(curAddr).toLowerCase() !== String(anchorAddr).toLowerCase()) {
        errors.push(`核心地址錨點不符：${k} 目前為 ${String(curAddr)}，預期錨點為 ${String(anchorAddr)}`);
      }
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
function isAbortLikeError(err: unknown, signal?: AbortSignal): boolean {
  if (signal?.aborted) return true;
  if (err && typeof err === "object") {
    const e = err as { name?: string; code?: string; message?: string };
    if (e.name === "AbortError" || e.code === "ABORT_ERR") return true;
  }
  return false;
}

export async function verifyDeploymentRpcChainId(
  dep: NetworkDeployment,
  fetchImpl?: typeof fetch,
  signal?: AbortSignal
): Promise<{ ok: true; rpcChainId: number } | { ok: false; error: string; aborted?: boolean }> {
  const fetcher = fetchImpl ?? (typeof fetch === "function" ? fetch : undefined);
  if (!fetcher || !dep?.rpc) {
    return { ok: false, error: "無法連線 RPC 驗證鏈編號" };
  }
  try {
    const res = await fetcher(dep.rpc, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_chainId", params: [] }),
      ...(signal ? { signal } : {}),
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
    if (isAbortLikeError(err, signal)) {
      return { ok: false, aborted: true, error: `RPC eth_chainId 驗證已中止（暫時性逾時）：${String(err)}` };
    }
    return { ok: false, error: `RPC eth_chainId 驗證失敗：${String(err)}` };
  }
}

/**
 * U-14a: On-chain deployment verification (eth_getCode !== '0x' + basic read-only contract identity calls).
 */
export async function verifyDeploymentOnChain(
  dep: NetworkDeployment,
  fetchImpl?: typeof fetch,
  signal?: AbortSignal
): Promise<{ ok: true; checkedContracts: string[] } | { ok: false; error: string; aborted?: boolean }> {
  const fetcher = fetchImpl ?? (typeof fetch === "function" ? fetch : undefined);
  if (!fetcher || !dep?.rpc || !dep?.contracts) {
    return { ok: false, error: "無法連線 RPC 驗證合約位元碼" };
  }
  const rpcCall = async (method: string, params: unknown[]) => {
    const res = await fetcher(dep.rpc, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
      ...(signal ? { signal } : {}),
    });
    if (!res.ok) throw new Error(`RPC HTTP ${res.status}`);
    const json = (await res.json()) as { result?: string; error?: { message?: string } };
    if (json?.error) throw new Error(json.error.message || "RPC error");
    return String(json.result ?? "");
  };
  // U-16a: Full 31-key read-only identity probes with concrete characteristic return values (blocks contract swaps)
  type ContractProbe = {
    label: string;
    selector: string;
    expectedUint?: bigint;
    minUint?: bigint;
    expectedAddrKey?: string;
    codeOnly?: boolean;
  };
  const CONTRACT_IDENTITY_PROBES: Record<string, ContractProbe> = {
    fuel: { label: "decimals()", selector: "0x313ce567", expectedUint: 18n },
    fsm: { label: "AXIS_COST_PER_UNIT()", selector: "0x310a3218", expectedUint: 10n ** 16n },
    pioneer: { label: "STARTER_FUEL_GRANT()", selector: "0xf3caa8ba", expectedUint: 100n * 10n ** 18n },
    docking: { label: "MAIN_BERTH_REDOCK_COOLDOWN()", selector: "0x7a509dca", expectedUint: 21_600n },
    mainPool: { label: "REGEN_PERIOD()", selector: "0xf133b401", expectedUint: 604_800n },
    ledger: { label: "DEFAULT_CARGO_CAPACITY()", selector: "0x0481c6aa", expectedUint: 1_000n },
    planets: { label: "SECTOR_WIDTH()", selector: "0xc17783fa", expectedUint: 20_000n },
    infra: { label: "MIN_MAIN_PLANET_DOCKING_FEE()", selector: "0x59ec533b", expectedUint: 10n ** 17n },
    market: { label: "LISTING_FEE_BURN()", selector: "0x79b8ca03", expectedUint: 5n * 10n ** 18n },
    exploration: { label: "EXPLORE_COST()", selector: "0x9529ed7c", expectedUint: 55n * 10n ** 18n },
    radar: { label: "BASE_PING_COST()", selector: "0x2cd2f0cc", expectedUint: 10n * 10n ** 18n },
    recipeEngine: { label: "ITEM_RADAR_MODULE()", selector: "0x52cc0005", expectedUint: 20_002n },
    shipyard: { label: "HULL_ASSAULT_T1()", selector: "0x3a91a9fe", expectedUint: 101n },
    deedNft: { label: "nextDeedId()", selector: "0x985e3a64", minUint: 1n },
    deedMarket: { label: "deedNFT()", selector: "0xc7f01cac", expectedAddrKey: "deedNft" },
    escrow: { label: "fleetState()", selector: "0x355b13ed", expectedAddrKey: "fsm" },
    lens: { label: "MAX_RESOURCE_ID()", selector: "0xd44dd4f8", expectedUint: 8n },
    hasher: { label: "OFFSET_2_31()", selector: "0x143bffb9", expectedUint: 2_147_483_648n },
    planetMarket: { label: "facilityRegistry()", selector: "0x7744bc77", expectedAddrKey: "facilityRegistry" },
    roster: { label: "MAX_SHIPS_PER_FLEET()", selector: "0xdb250536", expectedUint: 16n },
    facilityRegistry: { label: "CLAIM_FEE_FUEL_BPS()", selector: "0xcb86a837", expectedUint: 50n },
    shipRepair: { label: "CRIPPLED_BASE_FUEL()", selector: "0x82c56f71", expectedUint: 60n * 10n ** 18n },
    combat: { label: "REVEAL_WINDOW_BLOCKS()", selector: "0xe4552e67", expectedUint: 100n },
    tokens: { label: "AXIS_ID_BASE()", selector: "0xf047bd85", expectedUint: 10_001n },
    gameConfig: { label: "MAX_EPOCHS()", selector: "0xc8b72f8f", expectedUint: 64n },
    beacon: { label: "BLS12_G1ADD_PRECOMPILE()", selector: "0x40b68327", expectedUint: 11n },
    planetVaultAndRepairBay: { label: "RES_SUPERCOND()", selector: "0x70119021", expectedUint: 7n },
    shipModuleManager: { label: "MAX_BEACON_SHARE_BPS()", selector: "0xcfcfb346", expectedUint: 3_000n },
    deepSpaceTrade: { label: "nextOfferId()", selector: "0x5f5d0655", minUint: 1n },
    derelictSalvage: { label: "DECAY_DURATION()", selector: "0x0050b5ae", expectedUint: 864_000n },
    moveVerifier: { label: "code-only", selector: "0x", codeOnly: true },
    planetDockingHarvestLib: { label: "code-only", selector: "0x", codeOnly: true },
    planetDockingBerthLib: { label: "code-only", selector: "0x", codeOnly: true },
  };
  try {
    const contractsMap = dep.contracts as Record<string, string>;
    const missingRequired = REQUIRED_DEPLOYMENT_CONTRACT_KEYS.filter((k) => !isValidNonZeroAddress(contractsMap[k]));
    if (missingRequired.length > 0) {
      return {
        ok: false,
        error: `deployments.json 缺少必要合約地址（${missingRequired.length}/22）：${missingRequired.join(", ")}`,
      };
    }
    const allEntries = Object.entries(contractsMap);
    const checkedContracts: string[] = [];
    for (const [k, addr] of allEntries) {
      if (!addr) {
        return { ok: false, error: `必要合約地址為空：${k}` };
      }
      if (!isValidNonZeroAddress(addr)) {
        return { ok: false, error: `必要合約地址無效：${k}` };
      }
      const code = await rpcCall("eth_getCode", [addr, "latest"]);
      if (!code || code === "0x" || code === "0x0") {
        return { ok: false, error: `鏈上找不到 ${k} 合約程式碼（空地址或部署未同步）：${addr}` };
      }
      const probe = CONTRACT_IDENTITY_PROBES[k];
      if (!probe) {
        return { ok: false, error: `未知的合約鍵名缺少身分探針定義：${k}` };
      }
      if (!probe.codeOnly) {
        const ret = await rpcCall("eth_call", [{ to: addr, data: probe.selector }, "latest"]);
        if (!ret || ret === "0x" || ret.length < 66) {
          return { ok: false, error: `${k} 合約介面探針失敗（${probe.label} 回傳異常，疑似地址錯置）：${addr}` };
        }
        const wordHex = "0x" + ret.slice(2, 66);
        const val = BigInt(wordHex);
        if (probe.expectedUint !== undefined && val !== probe.expectedUint) {
          return {
            ok: false,
            error: `${k} 合約特徵值不符（${probe.label} 預期 ${probe.expectedUint.toString()}，實測 ${val.toString()}，疑似合約對調）：${addr}`,
          };
        }
        if (probe.minUint !== undefined && val < probe.minUint) {
          return {
            ok: false,
            error: `${k} 合約特徵值異常（${probe.label} 實測 ${val.toString()} < ${probe.minUint.toString()}）：${addr}`,
          };
        }
        if (probe.expectedAddrKey) {
          const decodedAddr = ("0x" + ret.slice(26, 66)).toLowerCase();
          if (!isValidNonZeroAddress(decodedAddr)) {
            return {
              ok: false,
              error: `${k} 合約關聯位址為零（${probe.label}）：${addr}`,
            };
          }
          const expectedTarget = contractsMap[probe.expectedAddrKey];
          if (expectedTarget && decodedAddr !== expectedTarget.toLowerCase()) {
            return {
              ok: false,
              error: `${k} 合約關聯位址不符（${probe.label} 回傳 ${decodedAddr}，預期 ${probe.expectedAddrKey}=${expectedTarget}，疑似合約錯置）：${addr}`,
            };
          }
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
    if (isAbortLikeError(err, signal)) {
      return { ok: false, aborted: true, error: `鏈上合約位元碼驗證已中止（暫時性逾時）：${String(err)}` };
    }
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
    getCurrentAccount?: () => string | null | undefined;
    expectedSessionGeneration?: number;
  }): Promise<{ saltHex: Hex; saltDecimal: string; coordHash: string; walEntry: WalEntry }> {
    const normAcc = (params.account || "").toLowerCase();
    const assertAccountStillActive = () => {
      if (params.getCurrentAccount && normAcc) {
        const live = String(params.getCurrentAccount() || "").toLowerCase();
        if (live !== normAcc) {
          throw new Error(`簽章或 WAL 寫入期間帳號已切換（預期 ${normAcc}，目前 ${live || "未連線"}），已中止寫入。`);
        }
      }
    };
    assertAccountStillActive();
    const { masterSignature, walKey } = await this.ensureMasterSignature(
      params.signer,
      params.chainId,
      params.verifyingContract,
      params.account
    );
    assertAccountStillActive();
    const saltHex = deriveDeterministicSaltFromSignature(masterSignature, params.fleetId, params.nonce);
    const saltDecimal = BigInt(saltHex).toString();
    const coordHash = await params.computeCoordHash(
      Number(params.to.x),
      Number(params.to.y),
      Number(params.to.z),
      saltHex
    );
    assertAccountStillActive();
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
        // Only unlock session key if WAL is not already bound to this account, or after verifying live account
        assertAccountStillActive();
        if (
          typeof params.expectedSessionGeneration === "number" &&
          params.wal.getActiveAccount() === normAcc &&
          params.wal.getSessionGeneration() !== params.expectedSessionGeneration
        ) {
          throw new Error(
            `WAL 工作階段已變更（預期 gen=${params.expectedSessionGeneration}，目前 gen=${params.wal.getSessionGeneration()}），已中止寫入。`
          );
        }
        if (params.wal.getActiveAccount() !== normAcc) {
          params.wal.setSessionKey(params.account, walKey, params.chainId);
        }
      }
      const expectedGen =
        typeof params.expectedSessionGeneration === "number" && params.wal.getActiveAccount() === normAcc
          ? params.wal.getSessionGeneration()
          : params.wal.getSessionGeneration();
      walEntry = await params.wal.appendPendingAsync(entryInput, {
        account: normAcc || undefined,
        sessionGeneration: expectedGen,
      });
    } else {
      walEntry = params.wal.appendPending(entryInput);
    }
    return { saltHex, saltDecimal, coordHash, walEntry };
  }
}
