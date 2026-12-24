#!/usr/bin/env bash
# Lastmoor v2.2 — Local PC Safe Deployment Script for Base Sepolia (Chain ID: 84532)
# Private key stays 100% on your local machine via Foundry Keystore (NEVER paste keys in chat).
set -euo pipefail

EXPECTED_DEPLOYER="0xe21BeC18bdD3451A2AeCA8F9585DC96CE9e5b44b"
KEYSTORE_ACCOUNT="${KEYSTORE_ACCOUNT:-deployer}"
RPC_URL="${BASE_SEPOLIA_RPC_URL:?Set BASE_SEPOLIA_RPC_URL first}"
: "${DRAND_QUICKNET_PUBKEY:?Set DRAND_QUICKNET_PUBKEY (256-byte real drand quicknet G2 pubkey hex)}"

ACTUAL_ADDR=$(cast wallet address --account "$KEYSTORE_ACCOUNT")
if [[ "${ACTUAL_ADDR,,}" != "${EXPECTED_DEPLOYER,,}" ]]; then
  echo "[FAIL] Keystore account '$KEYSTORE_ACCOUNT' resolves to $ACTUAL_ADDR, expected $EXPECTED_DEPLOYER"
  exit 1
fi

echo "[1/3] Verified local keystore deployer: $ACTUAL_ADDR"
echo "[2/3] Broadcasting DeployLastmoorV2 to Base Sepolia (84532)..."
(
  cd contracts
  forge script script/DeployLastmoorV2.s.sol:DeployLastmoorV2 \
    --rpc-url "$RPC_URL" \
    --account "$KEYSTORE_ACCOUNT" \
    --broadcast \
    --slow \
    -g 200
)

echo "[3/3] Exporting SSOT manifest & typed ABIs -> deployments/84532.json ..."
node scripts/export-manifest.mjs 84532
echo "[DONE] Base Sepolia deployment & frontend SSOT manifest ready!"
