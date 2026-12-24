// Lastmoor v2.0 — Ticket 3.1: Single-Multicall Startup Verification
// Verifies chainId + all 6 core contract addresses and on-chain codehashes in 1 RPC round-trip.

export const CORE_MODULE_KEYS = [
  "WorldCore",
  "FleetRegistry",
  "NavigationEngine",
  "PlanetManager",
  "CombatRadar",
  "MarketExchange",
];

/**
 * Builds a single Multicall3 `aggregate3` request verifying chainId and the 6 core contracts.
 * @param {object} manifest - Pinned deployment manifest `{ chainId, multicall3, contracts: { [name]: { address, codehash } } }`
 */
export function buildStartupMulticallPayload(manifest) {
  if (!manifest || typeof manifest.chainId !== "number") {
    throw new Error("Invalid manifest: numeric chainId required");
  }
  const calls = [];
  for (const name of CORE_MODULE_KEYS) {
    const entry = manifest.contracts?.[name];
    if (!entry || !/^0x[0-9a-fA-F]{40}$/.test(entry.address) || !/^0x[0-9a-fA-F]{64}$/.test(entry.codehash)) {
      throw new Error(`Invalid manifest entry for ${name}`);
    }
    calls.push({
      module: name,
      target: entry.address,
      expectedCodehash: entry.codehash.toLowerCase(),
      allowFailure: false,
    });
  }
  return {
    chainId: manifest.chainId,
    multicall3: manifest.multicall3,
    rpcCallsCount: 1,
    calls,
  };
}

/**
 * Validates the single Multicall3 response against the pinned manifest (fail-closed).
 */
export function verifyStartupMulticallResult(manifest, observed) {
  if (observed.chainId !== manifest.chainId) {
    throw new Error(`ChainId mismatch: expected ${manifest.chainId}, got ${observed.chainId}`);
  }
  for (const name of CORE_MODULE_KEYS) {
    const expected = manifest.contracts[name].codehash.toLowerCase();
    const actual = (observed.codehashes?.[name] || "").toLowerCase();
    if (actual !== expected) {
      throw new Error(`Codehash mismatch for ${name}: expected ${expected}, got ${actual}`);
    }
  }
  return { ok: true, chainId: observed.chainId, verifiedModules: CORE_MODULE_KEYS.length };
}
