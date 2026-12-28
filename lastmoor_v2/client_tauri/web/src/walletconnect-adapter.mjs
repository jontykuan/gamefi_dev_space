/**
 * Lastmoor v2.3.12 — WalletConnect v2 EIP-1193 Adapter (Tauri WebView2 + Phantom hardened)
 * - Uses optionalChains: [84532] so Phantom mobile accepts Base Sepolia handshake
 * - Defaults Base Sepolia RPC to publicnode (avoids corporate proxy 401 on sepolia.base.org)
 * - Auto-switches / adds Base Sepolia (0x14a34) after enable()
 * - Supports session restore on restart & explicit disconnect() cleanup
 */

export const BASE_SEPOLIA_CHAIN_ID = 84532;
export const BASE_SEPOLIA_HEX = "0x14a34";
export const DEFAULT_BASE_SEPOLIA_RPC = "https://base-sepolia-rpc.publicnode.com";
const WC_PROJECT_ID_STORAGE_KEY = "lastmoor_wc_project_id_v1";

let activeWcProvider = null;

export function getSavedWcProjectId() {
  try {
    return (globalThis.localStorage?.getItem(WC_PROJECT_ID_STORAGE_KEY) || "").trim();
  } catch {
    return "";
  }
}

export function saveWcProjectId(projectId) {
  const clean = String(projectId || "").trim();
  if (!clean) throw new Error("INVALID_WC_PROJECT_ID: Project ID 不可為空");
  try {
    globalThis.localStorage?.setItem(WC_PROJECT_ID_STORAGE_KEY, clean);
  } catch {}
  return clean;
}

export function buildWcInitConfig({ projectId, rpcUrl = DEFAULT_BASE_SEPOLIA_RPC, showQrModal = true }) {
  const cleanPid = String(projectId || "").trim();
  if (!cleanPid) throw new Error("MISSING_WC_PROJECT_ID: 請先輸入 Reown / WalletConnect Project ID");
  return {
    projectId: cleanPid,
    // CRITICAL for Phantom mobile: use optionalChains instead of required chains so testnet handshake succeeds!
    optionalChains: [BASE_SEPOLIA_CHAIN_ID],
    showQrModal: Boolean(showQrModal),
    rpcMap: {
      [BASE_SEPOLIA_CHAIN_ID]: rpcUrl || DEFAULT_BASE_SEPOLIA_RPC,
    },
    metadata: {
      name: "Lastmoor",
      description: "Dark Forest Fully On-Chain Strategy Console",
      url: "https://lastmoor.app",
      icons: ["https://lastmoor.app/icon.png"],
    },
  };
}

export async function ensureBaseSepoliaChain(provider, rpcUrl = DEFAULT_BASE_SEPOLIA_RPC) {
  const currentHex = await provider.request({ method: "eth_chainId", params: [] });
  if (Number(BigInt(currentHex)) === BASE_SEPOLIA_CHAIN_ID) {
    return BASE_SEPOLIA_CHAIN_ID;
  }
  try {
    await provider.request({
      method: "wallet_switchEthereumChain",
      params: [{ chainId: BASE_SEPOLIA_HEX }],
    });
  } catch (switchErr) {
    const code = switchErr?.code ?? switchErr?.data?.originalError?.code;
    if (code === 4902 || /unrecognized chain|not added|4902/i.test(String(switchErr?.message || ""))) {
      await provider.request({
        method: "wallet_addEthereumChain",
        params: [
          {
            chainId: BASE_SEPOLIA_HEX,
            chainName: "Base Sepolia",
            nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
            rpcUrls: [rpcUrl || DEFAULT_BASE_SEPOLIA_RPC],
            blockExplorerUrls: ["https://sepolia.basescan.org"],
          },
        ],
      });
    } else {
      throw switchErr;
    }
  }
  const afterHex = await provider.request({ method: "eth_chainId", params: [] });
  if (Number(BigInt(afterHex)) !== BASE_SEPOLIA_CHAIN_ID) {
    throw new Error(`WC_CHAIN_SWITCH_FAILED: expected=${BASE_SEPOLIA_CHAIN_ID}:got=${Number(BigInt(afterHex))}`);
  }
  return BASE_SEPOLIA_CHAIN_ID;
}

export async function connectWalletConnect({
  projectId,
  rpcUrl = DEFAULT_BASE_SEPOLIA_RPC,
  providerLoader = null,
}) {
  const cfg = buildWcInitConfig({ projectId, rpcUrl, showQrModal: true });
  const EthereumProvider = providerLoader
    ? await providerLoader()
    : (await import("@walletconnect/ethereum-provider")).EthereumProvider;

  const wc = await EthereumProvider.init(cfg);
  await wc.enable();
  await ensureBaseSepoliaChain(wc, rpcUrl);
  activeWcProvider = wc;
  saveWcProjectId(projectId);
  return wc;
}

export async function restoreWalletConnectSession({
  projectId = getSavedWcProjectId(),
  rpcUrl = DEFAULT_BASE_SEPOLIA_RPC,
  providerLoader = null,
} = {}) {
  if (!projectId) return null;
  const cfg = buildWcInitConfig({ projectId, rpcUrl, showQrModal: false });
  const EthereumProvider = providerLoader
    ? await providerLoader()
    : (await import("@walletconnect/ethereum-provider")).EthereumProvider;
  const wc = await EthereumProvider.init(cfg);
  if (!wc.session) return null;
  activeWcProvider = wc;
  return wc;
}

export async function disconnectWalletConnect() {
  const wc = activeWcProvider;
  activeWcProvider = null;
  if (wc && typeof wc.disconnect === "function") {
    try {
      await wc.disconnect();
    } catch {}
  }
}

export function getActiveWcProvider() {
  return activeWcProvider;
}
