/**
 * F03 — Runtime-Split Dual-Key Wallet Policy (2A).
 * - Tauri Desktop WebView has NO window.ethereum: WalletConnect v2 (QR + wc: deep link) is primary.
 * - Browser Dev/Preview supports EIP-1193 + WalletConnect v2, but STRICTLY FORBIDS storing
 *   real Base Sepolia / Mainnet radarDelegate private keys in browser storage.
 */
export const RADAR_DELEGATE_DISCLOSURE =
  "On-chain (CombatEngine._resolveCallerSide), binding radarDelegate authorizes this local key for autonomous CombatRadar.respondRadarPing AND defender-only CombatEngine.commitFormation / revealFormation (never attacker actions or ERC-721 asset transfers).";

export function detectRuntimeMode(globalObj = globalThis) {
  const isTauri = Boolean(globalObj?.__TAURI_INTERNALS__ || globalObj?.__TAURI__);
  return isTauri ? "TAURI_DESKTOP" : "BROWSER_PREVIEW";
}

export function getAllowedWalletConnectors(runtimeMode) {
  if (runtimeMode === "TAURI_DESKTOP") {
    return ["walletconnect_v2"];
  }
  return ["eip1193_injected", "walletconnect_v2"];
}

export function assertDelegateStorageAllowed({ runtimeMode, chainId }) {
  if (runtimeMode === "BROWSER_PREVIEW" && Number(chainId) !== 31337) {
    throw new Error(
      `BROWSER_PREVIEW_KEY_STORAGE_FORBIDDEN: chainId=${chainId} requires Tauri OS-protected Rust Vault`
    );
  }
  return true;
}

export const FLEET_STATE_PRECEDENCE = [
  "DERELICT",
  "P2P_LOCKED",
  "COMBAT_LOCKED",
  "MOVING",
  "DISABLED",
  "DOCKED",
  "ACTIVE",
];

export function resolveFleetUiState({
  status,
  hasActiveSpatialLock = false,
  hasDisabledActiveShip = false,
}) {
  if (status === 5) return { state: "DERELICT", canMove: false, reason: "Fleet is DERELICT" };
  if (status === 3) return { state: "P2P_LOCKED", canMove: false, reason: "Locked by active Deep-Space P2P order" };
  if (hasActiveSpatialLock) return { state: "COMBAT_LOCKED", canMove: false, reason: "Locked by active Radar/Combat challenge" };
  if (status === 1) return { state: "MOVING", canMove: false, reason: "Fleet is currently in transit" };
  if (status === 4 || hasDisabledActiveShip) {
    return {
      state: "DISABLED",
      canMove: false,
      reason: "Active ship <= 20% durability: repair or Tow Beacon required before moving",
    };
  }
  if (status === 2) return { state: "DOCKED", canMove: false, reason: "Docked at planet (undock first to move)" };
  return { state: "ACTIVE", canMove: true, reason: null };
}
