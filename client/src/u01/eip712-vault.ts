import { t } from "../s16/strings.js";
// U-01 / U-11: Deterministic EIP-712 Salt Derivation (locked verifyingContract + anti-phishing warning)
//       + WebCrypto AES-GCM WAL key derivation + Encrypted Deep-Space Coordinate Snapshot Base64 Escape Hatch.

import { keccak256, encodePacked, type Hex } from "viem";
import {
  exportEncryptedSaltVault,
  importEncryptedSaltVault,
  type FleetSecretRecord,
} from "../salt-vault.ts";
import bundledDeployments from "../../web/deployments.json";

export const EIP712_SALT_DOMAIN_NAME = "Project Aether Salt Derivation";
export const EIP712_SALT_DOMAIN_VERSION = "1";
export const EIP712_ZERO_VERIFYING_CONTRACT = "0x0000000000000000000000000000000000000000" as const;

export const EIP712_PHISHING_WARNING_ZH = t("error.eip712PhishingWarning");

export const EIP712_SALT_BOUNDARY_NOTICE_ZH =
  "【邊界提醒】EIP-712 僅救回 salt，無法救回深空私密座標 (x, y, z)。更換裝置前請先將艦隊停泊於寂靜港或公開星球，或複製「加密座標快照 Base64」逃生口備份。";

const VALID_NONZERO_ADDR_RE = /^0x[0-9a-fA-F]{40}$/;

export function isValidNonZeroAddress(addr: unknown): addr is `0x${string}` {
  if (typeof addr !== "string") return false;
  const trimmed = addr.trim();
  return VALID_NONZERO_ADDR_RE.test(trimmed) && trimmed.toLowerCase() !== EIP712_ZERO_VERIFYING_CONTRACT;
}

export function resolveDefaultVerifyingContract(chainId: number): `0x${string}` {
  const nets = (bundledDeployments as unknown as { networks?: Record<string, { contracts?: { fsm?: string } }> })?.networks || {};
  const byChain = nets[String(chainId)]?.contracts?.fsm;
  if (isValidNonZeroAddress(byChain)) return byChain;
  for (const net of Object.values(nets)) {
    if (isValidNonZeroAddress(net?.contracts?.fsm)) return net.contracts.fsm;
  }
  throw new Error("EIP-712 verifyingContract 未設定或為無效零地址，請確認 deployments.json。");
}

export interface Eip712TypedDataSigner {
  signTypedData(params: {
    domain: {
      name: string;
      version: string;
      chainId: number;
      verifyingContract: `0x${string}`;
    };
    types: {
      SaltDerivation: readonly [
        { name: "purpose"; type: "string" },
        { name: "warning"; type: "string" },
        { name: "scope"; type: "string" },
      ];
    };
    primaryType: "SaltDerivation";
    message: {
      purpose: string;
      warning: string;
      scope: string;
    };
  }): Promise<Hex>;
}

/**
 * U-11: Locks EIP-712 domain verifyingContract to the actual deployed main contract (e.g. FleetStateMachine)
 * from deployments.json. Explicitly rejects the zero address.
 */
export function buildEip712SaltTypedData(
  chainId: number,
  verifyingContractOrScope?: string,
  scopeArg?: string
) {
  let verifyingContract: `0x${string}`;
  let scope = scopeArg ?? "aether-fleet-salt-v1";

  if (typeof verifyingContractOrScope === "string" && verifyingContractOrScope.startsWith("0x")) {
    if (!isValidNonZeroAddress(verifyingContractOrScope)) {
      throw new Error("EIP-712 verifyingContract 禁止使用零地址或無效合約地址。");
    }
    verifyingContract = verifyingContractOrScope.trim() as `0x${string}`;
  } else {
    if (typeof verifyingContractOrScope === "string" && verifyingContractOrScope.length > 0) {
      scope = verifyingContractOrScope;
    }
    verifyingContract = resolveDefaultVerifyingContract(chainId);
  }

  return {
    domain: {
      name: EIP712_SALT_DOMAIN_NAME,
      version: EIP712_SALT_DOMAIN_VERSION,
      chainId,
      verifyingContract,
    },
    types: {
      SaltDerivation: [
        { name: "purpose", type: "string" },
        { name: "warning", type: "string" },
        { name: "scope", type: "string" },
      ] as const,
    },
    primaryType: "SaltDerivation" as const,
    message: {
      purpose: "Project Aether Deterministic Salt Master Seed",
      warning: EIP712_PHISHING_WARNING_ZH,
      scope,
    },
  };
}

/**
 * Deterministically derives a BN254-safe (248-bit / 31-byte masked) salt from an EIP-712 signature,
 * fleetId, and step nonce. Produces identical salt on any browser/device for the same wallet & chain.
 */
export function deriveDeterministicSaltFromSignature(
  masterSignature: Hex,
  fleetId: bigint | number | string,
  nonce: bigint | number | string = 0
): Hex {
  const raw = keccak256(
    encodePacked(
      ["bytes", "uint256", "uint256"],
      [masterSignature, BigInt(fleetId), BigInt(nonce)]
    )
  );
  // Mask top byte to 0x00 so value is strictly < BN254 scalar field modulus (~254 bits)
  return (`0x00${raw.slice(4)}`) as Hex;
}

/**
 * U-11: Derives a non-extractable WebCrypto AES-GCM-256 key from the account's EIP-712 masterSignature
 * bound to (account, chainId, verifyingContract) for encrypting IndexedDB WAL records.
 */
export async function deriveWalAesGcmKey(
  masterSignature: Hex,
  account: string,
  chainId: number,
  verifyingContract: string
): Promise<CryptoKey> {
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) {
    throw new Error("目前環境不支援 WebCrypto SubtleCrypto，無法加密本機座標日誌。");
  }
  const material = new TextEncoder().encode(
    `aether:u11:wal-aes-gcm:v1:${masterSignature.toLowerCase()}:${account.toLowerCase()}:${chainId}:${verifyingContract.toLowerCase()}`
  );
  const digest = await subtle.digest("SHA-256", material);
  return subtle.importKey("raw", digest, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
}

export async function deriveSaltWithWallet(
  signer: Eip712TypedDataSigner,
  chainId: number,
  fleetId: bigint | number | string,
  nonce: bigint | number | string = 0,
  verifyingContract?: string
): Promise<{ salt: Hex; masterSignature: Hex; warningZh: string; boundaryNoticeZh: string }> {
  const typedData = buildEip712SaltTypedData(chainId, verifyingContract);
  const masterSignature = await signer.signTypedData(typedData);
  const salt = deriveDeterministicSaltFromSignature(masterSignature, fleetId, nonce);
  return {
    salt,
    masterSignature,
    warningZh: EIP712_PHISHING_WARNING_ZH,
    boundaryNoticeZh: EIP712_SALT_BOUNDARY_NOTICE_ZH,
  };
}

function utf8ToB64(text: string): string {
  if (typeof Buffer !== "undefined") {
    return Buffer.from(text, "utf8").toString("base64");
  }
  const bytes = new TextEncoder().encode(text);
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin);
}

function b64ToUtf8(b64: string): string {
  const cleaned = b64.trim();
  if (typeof Buffer !== "undefined") {
    return Buffer.from(cleaned, "base64").toString("utf8");
  }
  const bin = atob(cleaned);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return new TextDecoder().decode(bytes);
}

export async function exportEncryptedCoordSnapshotB64(
  records: Record<string, FleetSecretRecord>,
  passphrase: string
): Promise<string> {
  if (!passphrase || passphrase.trim().length < 4) {
    throw new Error("請輸入至少 4 字元的備份加密密碼（系統禁止使用預設密碼）。");
  }
  const payload = await exportEncryptedSaltVault(records, passphrase);
  return utf8ToB64(typeof payload === "string" ? payload : JSON.stringify(payload));
}

export async function importEncryptedCoordSnapshotB64(
  snapshotB64: string,
  passphrase: string
): Promise<Record<string, FleetSecretRecord>> {
  const json = b64ToUtf8(snapshotB64);
  return importEncryptedSaltVault(json, passphrase);
}
