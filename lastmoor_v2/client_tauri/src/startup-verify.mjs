import { keccak256 } from "./radar-daemon.mjs";

const MODULES_SELECTOR = keccak256(Buffer.from("modules(bytes32)")).subarray(0, 4).toString("hex");

async function jsonRpc(rpcUrl, method, params = []) {
  const res = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  if (!res.ok) {
    throw new Error(`RPC_HTTP_ERROR_${res.status}`);
  }
  const data = await res.json();
  if (data.error) {
    throw new Error(`RPC_ERROR: ${data.error.message || JSON.stringify(data.error)}`);
  }
  return data.result;
}

function encodeModulesCall(keyName) {
  const keyHash = keccak256(Buffer.from(keyName)).toString("hex");
  return "0x" + MODULES_SELECTOR + keyHash;
}

function decodeAddressWord(hexWord) {
  if (!hexWord || !hexWord.startsWith("0x") || hexWord.length < 66) {
    return "0x0000000000000000000000000000000000000000";
  }
  return "0x" + hexWord.slice(-40).toLowerCase();
}

/**
 * Live Startup Connectivity & On-Chain Module Integrity Gate.
 * Queries real JSON-RPC (`eth_chainId`, `eth_getCode`, `WorldCore.modules(bytes32)`).
 * Fails closed on any mismatch (zero fake green).
 */
export async function verifyStartupConnectivity({
  rpcUrl,
  expectedChainId,
  worldCoreAddress,
  expectedModules = {},
}) {
  if (!rpcUrl) throw new Error("MISSING_RPC_URL");
  if (!worldCoreAddress) throw new Error("MISSING_WORLD_CORE_ADDRESS");

  const chainHex = await jsonRpc(rpcUrl, "eth_chainId");
  const actualChainId = Number(BigInt(chainHex));
  if (actualChainId !== Number(expectedChainId)) {
    throw new Error(`CHAIN_ID_MISMATCH: expected ${expectedChainId}, got ${actualChainId}`);
  }

  const worldCode = await jsonRpc(rpcUrl, "eth_getCode", [worldCoreAddress, "latest"]);
  if (!worldCode || worldCode === "0x") {
    throw new Error(`WORLD_CORE_NO_CODE: ${worldCoreAddress}`);
  }

  const verifiedModules = {};
  for (const [keyName, expectedAddr] of Object.entries(expectedModules)) {
    const raw = await jsonRpc(rpcUrl, "eth_call", [
      { to: worldCoreAddress, data: encodeModulesCall(keyName) },
      "latest",
    ]);
    const onChainAddr = decodeAddressWord(raw);
    if (onChainAddr !== expectedAddr.toLowerCase()) {
      throw new Error(
        `MODULE_MISMATCH_${keyName}: expected ${expectedAddr.toLowerCase()}, on-chain ${onChainAddr}`
      );
    }
    const modCode = await jsonRpc(rpcUrl, "eth_getCode", [onChainAddr, "latest"]);
    if (!modCode || modCode === "0x") {
      throw new Error(`MODULE_NO_CODE_${keyName}: ${onChainAddr}`);
    }
    verifiedModules[keyName] = onChainAddr;
  }

  return {
    ok: true,
    chainId: actualChainId,
    worldCore: worldCoreAddress.toLowerCase(),
    verifiedModules,
  };
}
