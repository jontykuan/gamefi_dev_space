// U-01: Deterministic EIP-712 Salt Derivation (fixed domain + anti-phishing warning)
//       + Encrypted Deep-Space Coordinate Snapshot Base64 Copy/Paste Escape Hatch.
//
// Security boundary:
//   EIP-712 deterministically recovers `salt` across browsers/devices, NOT deep-space (x, y, z) coordinates.
//   Always dock at a public planet or Main Planet before switching devices, or export the encrypted Base64 snapshot.

import { keccak256, encodePacked, type Hex } from "viem";
import {
  exportEncryptedSaltVault,
  importEncryptedSaltVault,
  type FleetSecretRecord,
} from "../salt-vault.ts";

export const EIP712_SALT_DOMAIN_NAME = "Project Aether Salt Derivation";
export const EIP712_SALT_DOMAIN_VERSION = "1";
export const EIP712_ZERO_VERIFYING_CONTRACT = "0x0000000000000000000000000000000000000000" as const;

export const EIP712_PHISHING_WARNING_ZH =
  "【防釣魚警語】此 EIP-712 簽名僅用於在 Project Aether 本地派生艦隊 salt，絕不消耗任何資產或授權代幣轉移；請確認網域無誤後再簽署。";

export const EIP712_SALT_BOUNDARY_NOTICE_ZH =
  "【邊界提醒】EIP-712 僅救回 salt，無法救回深空私密座標 (x, y, z)。更換裝置前請先將艦隊停泊於主星或公開星球，或複製「加密座標快照 Base64」逃生口備份。";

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

export function buildEip712SaltTypedData(chainId: number, scope = "aether-fleet-salt-v1") {
  return {
    domain: {
      name: EIP712_SALT_DOMAIN_NAME,
      version: EIP712_SALT_DOMAIN_VERSION,
      chainId,
      verifyingContract: EIP712_ZERO_VERIFYING_CONTRACT,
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

export async function deriveSaltWithWallet(
  signer: Eip712TypedDataSigner,
  chainId: number,
  fleetId: bigint | number | string,
  nonce: bigint | number | string = 0
): Promise<{ salt: Hex; masterSignature: Hex; warningZh: string; boundaryNoticeZh: string }> {
  const typedData = buildEip712SaltTypedData(chainId);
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

/**
 * Exports encrypted deep-space coordinates as a single-line Base64 snapshot string
 * suitable for copy-paste across devices (escape hatch when fleet cannot dock before switching).
 */
export async function exportEncryptedCoordSnapshotB64(
  records: Record<string, FleetSecretRecord>,
  passphrase: string
): Promise<string> {
  const payload = await exportEncryptedSaltVault(records, passphrase);
  return utf8ToB64(typeof payload === "string" ? payload : JSON.stringify(payload));
}

/**
 * Restores deep-space coordinates from a single-line Base64 encrypted snapshot string.
 */
export async function importEncryptedCoordSnapshotB64(
  snapshotB64: string,
  passphrase: string
): Promise<Record<string, FleetSecretRecord>> {
  const json = b64ToUtf8(snapshotB64);
  return importEncryptedSaltVault(json, passphrase);
}
