export const DEFAULT_LOCAL_RPC_PORT = 8545;
export const DEFAULT_LOCAL_RPC_URL = `http://127.0.0.1:${DEFAULT_LOCAL_RPC_PORT}`;

/**
 * Resolves the canonical local Anvil JSON-RPC URL from explicit override,
 * environment variables (ANVIL_RPC_URL / RPC_URL / ANVIL_PORT), or the default 8545.
 */
export function resolveLocalRpcUrl(override?: string | null): string {
  const trimmed = override?.trim();
  if (trimmed) return trimmed;
  if (typeof process !== "undefined" && process.env) {
    const envUrl = process.env.ANVIL_RPC_URL?.trim() || process.env.RPC_URL?.trim();
    if (envUrl) return envUrl;
    const envPort = process.env.ANVIL_PORT?.trim();
    if (envPort && /^\d+$/.test(envPort)) {
      return `http://127.0.0.1:${envPort}`;
    }
  }
  return DEFAULT_LOCAL_RPC_URL;
}
