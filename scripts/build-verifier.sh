#!/usr/bin/env sh
set -eu

# Project Aether — Deterministic MoveCircuit -> VK -> MoveVerifier.sol build & drift-check script
# Usage:
#   sh scripts/build-verifier.sh          # Rebuild VK, MoveVerifier.sol, and test fixtures
#   sh scripts/build-verifier.sh --check  # Verify committed MoveVerifier.sol matches circuit (CI drift check)

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CIRCUIT_DIR="$ROOT_DIR/circuits/move_circuit"
VERIFIER_OUT="$ROOT_DIR/contracts/src/verifier/MoveVerifier.sol"
FIXTURE_DIR="$ROOT_DIR/contracts/test/fixtures"

CHECK_ONLY=0
if [ "${1:-}" = "--check" ]; then
  CHECK_ONLY=1
fi

command -v nargo >/dev/null 2>&1 || { echo "ERROR: nargo not found in PATH (expected 1.0.0)"; exit 1; }
command -v bb >/dev/null 2>&1 || { echo "ERROR: bb not found in PATH (expected 6.1.0)"; exit 1; }

echo "[1/3] Compiling Noir MoveCircuit..."
(cd "$CIRCUIT_DIR" && nargo compile)

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "[2/3] Generating UltraHonk EVM Verification Key (-t evm)..."
bb write_vk -t evm -b "$CIRCUIT_DIR/target/move_circuit.json" -o "$TMP_DIR/vk"

echo "[3/3] Generating Optimized Solidity Verifier (-t evm --optimized)..."
bb write_solidity_verifier -t evm --optimized -k "$TMP_DIR/vk/vk" -o "$TMP_DIR/MoveVerifier.sol"

if [ "$CHECK_ONLY" -eq 1 ]; then
  if diff -u "$VERIFIER_OUT" "$TMP_DIR/MoveVerifier.sol" >/dev/null; then
    echo "OK: MoveVerifier.sol is in sync with circuits/move_circuit (no drift)."
    exit 0
  else
    echo "DRIFT DETECTED: contracts/src/verifier/MoveVerifier.sol does not match circuits/move_circuit!"
    echo "Run 'sh scripts/build-verifier.sh' to regenerate."
    exit 1
  fi
fi

mkdir -p "$(dirname "$VERIFIER_OUT")" "$CIRCUIT_DIR/target/vk" "$FIXTURE_DIR"
cp "$TMP_DIR/vk/vk" "$CIRCUIT_DIR/target/vk/vk"
cp "$TMP_DIR/vk/vk_hash" "$CIRCUIT_DIR/target/vk/vk_hash"
cp "$TMP_DIR/MoveVerifier.sol" "$VERIFIER_OUT"

if [ -f "$CIRCUIT_DIR/Prover.toml" ]; then
  echo "[Fixture] Regenerating real UltraHonk proof fixture from Prover.toml..."
  (cd "$CIRCUIT_DIR" && nargo execute witness)
  bb prove -t evm -b "$CIRCUIT_DIR/target/move_circuit.json" -w "$CIRCUIT_DIR/target/witness.gz" -k "$CIRCUIT_DIR/target/vk/vk" -o "$TMP_DIR/proof"
  bb verify -t evm -k "$CIRCUIT_DIR/target/vk/vk" -p "$TMP_DIR/proof/proof" -i "$TMP_DIR/proof/public_inputs"
  python3 -c 'import sys; sys.stdout.write("0x" + open(sys.argv[1], "rb").read().hex())' "$TMP_DIR/proof/proof" > "$FIXTURE_DIR/move_proof.hex"
  python3 -c 'import sys; sys.stdout.write("0x" + open(sys.argv[1], "rb").read().hex())' "$TMP_DIR/proof/public_inputs" > "$FIXTURE_DIR/move_public_inputs.hex"
fi

echo "DONE: Verifier and fixtures updated."
