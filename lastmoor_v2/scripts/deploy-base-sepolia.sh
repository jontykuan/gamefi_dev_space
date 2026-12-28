#!/usr/bin/env bash
set -euo pipefail

# Lastmoor v2.3.9 — Hardened Base Sepolia (Chain ID 84532) Deploy + Mandatory Release Gate
# Security guarantees (zero plaintext private keys):
#  1. Uses Foundry encrypted keystore (--account, prompts for password at runtime; NEVER reads DEPLOYER_PK)
#  2. Verifies keystore address == EXPECTED_DEPLOYER before broadcasting (protects WorldCore.owner() / pause())
#  3. Verifies live RPC chainId == 84532 via `cast chain-id` before broadcasting (prevents wrong-chain deploy)
#  4. Runs `scripts/post-deploy-gate.mjs 84532` immediately after broadcast (18/18 modules + Poseidon2 Noir H1)
#
# Required env:
#   BASE_SEPOLIA_RPC_URL  - HTTPS RPC endpoint for Base Sepolia
#   EXPECTED_DEPLOYER     - Expected 0x... deployer / initial WorldCore.owner() address
# Optional env:
#   DEPLOYER_ACCOUNT      - Foundry keystore account name (default: lastmoor-deployer)
#   BASESCAN_API_KEY      - Enables automatic contract verification on BaseScan

EXPECTED_CHAIN_ID=84532
DEPLOYER_ACCOUNT="${DEPLOYER_ACCOUNT:-lastmoor-deployer}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

if [[ -n "${DEPLOYER_PK:-}" ]]; then
  echo "[ERROR] DEPLOYER_PK plaintext env var is forbidden. Use Foundry keystore (--account $DEPLOYER_ACCOUNT)." >&2
  exit 1
fi
if [[ -z "${BASE_SEPOLIA_RPC_URL:-}" ]]; then
  echo "[ERROR] BASE_SEPOLIA_RPC_URL is not set." >&2
  exit 1
fi
if [[ -z "${EXPECTED_DEPLOYER:-}" ]]; then
  echo "[ERROR] EXPECTED_DEPLOYER (0x...) must be set to verify keystore owner before broadcast." >&2
  exit 1
fi
if [[ ! "$EXPECTED_DEPLOYER" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
  echo "[ERROR] EXPECTED_DEPLOYER is not a valid 20-byte Ethereum address: $EXPECTED_DEPLOYER" >&2
  exit 1
fi

echo "=== [1/4] Verifying RPC chainId == $EXPECTED_CHAIN_ID ==="
ACTUAL_CHAIN_ID="$(cast chain-id --rpc-url "$BASE_SEPOLIA_RPC_URL" | tr -d '[:space:]')"
if [[ "$ACTUAL_CHAIN_ID" != "$EXPECTED_CHAIN_ID" ]]; then
  echo "[ABORT] RPC chainId mismatch: expected=$EXPECTED_CHAIN_ID, got=$ACTUAL_CHAIN_ID" >&2
  exit 1
fi
echo "[OK] RPC chainId verified: $ACTUAL_CHAIN_ID"

echo "=== [2/4] Verifying Foundry keystore '$DEPLOYER_ACCOUNT' matches EXPECTED_DEPLOYER ==="
KEYSTORE_ADDR="$(cast wallet address --account "$DEPLOYER_ACCOUNT" | tr -d '[:space:]')"
if [[ "${KEYSTORE_ADDR,,}" != "${EXPECTED_DEPLOYER,,}" ]]; then
  echo "[ABORT] Deployer address mismatch: keystore($DEPLOYER_ACCOUNT)=$KEYSTORE_ADDR != EXPECTED_DEPLOYER=$EXPECTED_DEPLOYER" >&2
  exit 1
fi
echo "[OK] Deployer address verified: $KEYSTORE_ADDR"

VERIFY_FLAGS=()
if [[ -n "${BASESCAN_API_KEY:-}" ]]; then
  VERIFY_FLAGS=(--verify --etherscan-api-key "$BASESCAN_API_KEY")
fi

echo "=== [3/4] Broadcasting DeployLastmoorV2 to Base Sepolia ($EXPECTED_CHAIN_ID) ==="
(
  cd "$ROOT_DIR/contracts"
  forge script script/DeployLastmoorV2.s.sol:DeployLastmoorV2 \
    --rpc-url "$BASE_SEPOLIA_RPC_URL" \
    --account "$DEPLOYER_ACCOUNT" \
    --sender "$KEYSTORE_ADDR" \
    --broadcast --slow \
    "${VERIFY_FLAGS[@]}"
)

echo "=== [4/4] Running Mandatory Post-Deploy Release Gate (18/18 modules + Poseidon2 Noir H1) ==="
(
  cd "$ROOT_DIR"
  node scripts/post-deploy-gate.mjs "$EXPECTED_CHAIN_ID" "$BASE_SEPOLIA_RPC_URL"
)

echo "=== DONE: Base Sepolia ($EXPECTED_CHAIN_ID) deployed by $KEYSTORE_ADDR and release gate PASSED ==="
