// U-08a: Auto-loaded deployments.json registry + unified EIP-712 deterministic salt & WAL enforcement.
// Zero manual contract address entry; zero random salt generation.

import type { Hex } from "viem";
import {
  buildEip712SaltTypedData,
  deriveDeterministicSaltFromSignature,
  EIP712_PHISHING_WARNING_ZH,
  EIP712_SALT_BOUNDARY_NOTICE_ZH,
  type Eip712TypedDataSigner,
} from "../u01/eip712-vault.ts";
import { PendingCoordWal, type WalEntry } from "../u01/pending-wal.ts";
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
  step1: "領取綁定起始補給 100 $FUEL，作為鑄造開拓者號與首次深空探索的啟動燃料。",
  step2: "開拓者號永久豁免報廢；預設座標已自動帶入，直接鑄造即可啟航。",
  step3: "鎖定目前座標雜湊發起探索，結算後有機會發現新星球或獲返還燃料。",
  step4: "進入隱匿狀態隱藏座標，並以 EIP-712 派生鹽值回應重力波雷達掃描。",
} as const;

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
 * Unified EIP-712 session salt manager:
 * - Caches masterSignature in memory for the current session only (never stores raw signature in localStorage).
 * - In incognito / new browser, re-signing EIP-712 deterministically restores the exact same salt for any (fleetId, nonce).
 * - Always writes a PendingCoordWal entry BEFORE broadcasting mint or move transactions.
 */
export class UnifiedEip712SaltSession {
  private cachedSignature: Hex | null = null;
  private cachedChainId: number | null = null;

  clearSession(): void {
    this.cachedSignature = null;
    this.cachedChainId = null;
  }

  async ensureMasterSignature(
    signer: Eip712TypedDataSigner,
    chainId: number
  ): Promise<{ masterSignature: Hex; warningZh: string; boundaryNoticeZh: string }> {
    if (this.cachedSignature && this.cachedChainId === chainId) {
      return {
        masterSignature: this.cachedSignature,
        warningZh: EIP712_PHISHING_WARNING_ZH,
        boundaryNoticeZh: EIP712_SALT_BOUNDARY_NOTICE_ZH,
      };
    }
    const typedData = buildEip712SaltTypedData(chainId);
    const sig = await signer.signTypedData(typedData);
    this.cachedSignature = sig;
    this.cachedChainId = chainId;
    return {
      masterSignature: sig,
      warningZh: EIP712_PHISHING_WARNING_ZH,
      boundaryNoticeZh: EIP712_SALT_BOUNDARY_NOTICE_ZH,
    };
  }

  async deriveAndRecordWal(params: {
    signer: Eip712TypedDataSigner;
    chainId: number;
    wal: PendingCoordWal;
    fleetId: bigint | number | string;
    nonce: bigint | number | string;
    action: "move" | "explore" | "stealth_register";
    from: { x: string | number; y: string | number; z: string | number };
    to: { x: string | number; y: string | number; z: string | number };
    computeCoordHash: (x: number, y: number, z: number, saltHex: Hex) => Promise<string> | string;
  }): Promise<{ saltHex: Hex; saltDecimal: string; coordHash: string; walEntry: WalEntry }> {
    const { masterSignature } = await this.ensureMasterSignature(params.signer, params.chainId);
    const saltHex = deriveDeterministicSaltFromSignature(masterSignature, params.fleetId, params.nonce);
    const saltDecimal = BigInt(saltHex).toString();
    const coordHash = await params.computeCoordHash(
      Number(params.to.x),
      Number(params.to.y),
      Number(params.to.z),
      saltHex
    );
    const walEntry = params.wal.appendPending({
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
    });
    return { saltHex, saltDecimal, coordHash, walEntry };
  }
}
