import { keccak256 } from "./radar-daemon.mjs";

const MODULES_SELECTOR = keccak256(Buffer.from("modules(bytes32)")).subarray(0, 4).toString("hex");
const PAUSED_SELECTOR = keccak256(Buffer.from("paused()")).subarray(0, 4).toString("hex");
const PAUSED_AT_SELECTOR = keccak256(Buffer.from("pausedAt()")).subarray(0, 4).toString("hex");
const TOTAL_PAUSED_SELECTOR = keccak256(Buffer.from("totalPausedTime()")).subarray(0, 4).toString("hex");
const GAME_TIME_SELECTOR = keccak256(Buffer.from("gameTime()")).subarray(0, 4).toString("hex");

export const ALL_12_MODULE_KEYS = [
  "FLEET_REGISTRY",
  "SHIP_REGISTRY",
  "NAVIGATION_ENGINE",
  "PLANET_MANAGER",
  "COMBAT_RADAR",
  "COMBAT_ENGINE",
  "MARKET_EXCHANGE",
  "RESOURCE_VAULT",
  "DRAND_BEACON",
  "SPAWN_VERIFIER",
  "MOVE_ABS_VERIFIER",
  "RADAR_EVADE_VERIFIER",
];

async function jsonRpc(rpcUrl, method, params = []) {
  const res = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  if (!res.ok) throw new Error(`RPC_HTTP_ERROR_${res.status}`);
  const data = await res.json();
  if (data.error) throw new Error(`RPC_ERROR: ${data.error.message || JSON.stringify(data.error)}`);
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

function decodeUint(hexWord) {
  if (!hexWord || hexWord === "0x") return 0n;
  return BigInt(hexWord);
}

/**
 * F01 Live Startup Connectivity, 12-Module Integrity & Pause-Aware Clock Gate.
 * Fails closed on any mismatch (zero fake green).
 */
export async function verifyStartupConnectivity({
  rpcUrl,
  expectedChainId,
  worldCoreAddress,
  expectedModules = {},
  requireAll12Modules = false,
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

  if (requireAll12Modules) {
    for (const k of ALL_12_MODULE_KEYS) {
      if (!expectedModules[k]) {
        throw new Error(`MANIFEST_MISSING_MODULE_${k}`);
      }
    }
  }

  const verifiedModules = {};
  for (const [keyName, expectedAddr] of Object.entries(expectedModules)) {
    if (!expectedAddr) throw new Error(`EMPTY_EXPECTED_ADDR_${keyName}`);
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

  // Fetch WorldCore pause-aware clock state
  const [pausedRaw, pausedAtRaw, totalPausedRaw, gameTimeRaw] = await Promise.all([
    jsonRpc(rpcUrl, "eth_call", [{ to: worldCoreAddress, data: "0x" + PAUSED_SELECTOR }, "latest"]),
    jsonRpc(rpcUrl, "eth_call", [{ to: worldCoreAddress, data: "0x" + PAUSED_AT_SELECTOR }, "latest"]),
    jsonRpc(rpcUrl, "eth_call", [{ to: worldCoreAddress, data: "0x" + TOTAL_PAUSED_SELECTOR }, "latest"]),
    jsonRpc(rpcUrl, "eth_call", [{ to: worldCoreAddress, data: "0x" + GAME_TIME_SELECTOR }, "latest"]),
  ]);

  return {
    ok: true,
    chainId: actualChainId,
    worldCore: worldCoreAddress.toLowerCase(),
    verifiedModules,
    clock: {
      paused: decodeUint(pausedRaw) !== 0n,
      pausedAt: Number(decodeUint(pausedAtRaw)),
      totalPausedTime: Number(decodeUint(totalPausedRaw)),
      gameTime: Number(decodeUint(gameTimeRaw)),
    },
  };
}
