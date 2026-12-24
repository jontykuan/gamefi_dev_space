#!/usr/bin/env bash
set -euo pipefail

# Lastmoor v2.0 — Deterministic Noir -> UltraHonk VK -> Optimized Solidity Verifier & Proof Benchmark
# Usage:
#   bash scripts/build-v2-verifiers.sh          # Build all 3 verifiers, proof fixtures, and benchmark
#   bash scripts/build-v2-verifiers.sh --check  # CI drift check

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERIFIER_DIR="$ROOT_DIR/contracts/src/verifier"
FIXTURE_DIR="$ROOT_DIR/contracts/test/fixtures"

CHECK_ONLY=0
if [[ "${1:-}" == "--check" ]]; then
  CHECK_ONLY=1
fi

command -v nargo >/dev/null 2>&1 || { echo "ERROR: nargo not found in PATH (expected 1.0.0)"; exit 1; }
command -v bb >/dev/null 2>&1 || { echo "ERROR: bb not found in PATH (expected 6.1.0)"; exit 1; }

declare -A CONTRACT_NAMES=(
  ["spawn"]="SpawnVerifier"
  ["move_abs"]="MoveAbsVerifier"
  ["radar_evade"]="RadarEvadeVerifier"
)

mkdir -p "$VERIFIER_DIR" "$FIXTURE_DIR"

for circuit in spawn move_abs radar_evade; do
  CDIR="$ROOT_DIR/circuits/$circuit"
  CNAME="${CONTRACT_NAMES[$circuit]}"
  OUT_SOL="$VERIFIER_DIR/${CNAME}.sol"
  TMP_DIR="$(mktemp -d)"

  echo "=========================================="
  echo "[Circuit: $circuit] Compiling..."
  (cd "$CDIR" && nargo compile)

  echo "[Circuit: $circuit] Generating UltraHonk EVM VK..."
  bb write_vk -t evm -b "$CDIR/target/${circuit}.json" -o "$TMP_DIR/vk"

  echo "[Circuit: $circuit] Generating Optimized Solidity Verifier (${CNAME})..."
  bb write_solidity_verifier -t evm --optimized -k "$TMP_DIR/vk/vk" -o "$TMP_DIR/${CNAME}.sol"
  # Rename default HonkVerifier contract to unique verifier name to avoid Solidity symbol collision
  sed -i "s/contract HonkVerifier/contract ${CNAME}/g" "$TMP_DIR/${CNAME}.sol"

  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    if ! diff -u "$OUT_SOL" "$TMP_DIR/${CNAME}.sol" >/dev/null; then
      echo "DRIFT DETECTED: $OUT_SOL does not match circuits/$circuit!"
      rm -rf "$TMP_DIR"
      exit 1
    fi
    echo "OK: $OUT_SOL matches circuits/$circuit."
    rm -rf "$TMP_DIR"
    continue
  fi

  mkdir -p "$CDIR/target/vk"
  cp "$TMP_DIR/vk/vk" "$CDIR/target/vk/vk"
  cp "$TMP_DIR/vk/vk_hash" "$CDIR/target/vk/vk_hash"
  cp "$TMP_DIR/${CNAME}.sol" "$OUT_SOL"

  if [[ -f "$CDIR/Prover.toml" ]]; then
    echo "[Circuit: $circuit] Executing witness + benchmarking bb prove..."
    (cd "$CDIR" && nargo execute witness)
    T0=$(python3 -c 'import time; print(int(time.perf_counter()*1000))')
    bb prove -t evm -b "$CDIR/target/${circuit}.json" -w "$CDIR/target/witness.gz" -k "$CDIR/target/vk/vk" -o "$TMP_DIR/proof"
    T1=$(python3 -c 'import time; print(int(time.perf_counter()*1000))')
    ELAPSED_MS=$((T1 - T0))
    echo "[Benchmark: $circuit] bb prove elapsed: ${ELAPSED_MS} ms (target < 2000 ms)"

    bb verify -t evm -k "$CDIR/target/vk/vk" -p "$TMP_DIR/proof/proof" -i "$TMP_DIR/proof/public_inputs"
    python3 -c 'import sys; sys.stdout.write("0x" + open(sys.argv[1], "rb").read().hex())' "$TMP_DIR/proof/proof" > "$FIXTURE_DIR/${circuit}_proof.hex"
    python3 -c 'import sys; sys.stdout.write("0x" + open(sys.argv[1], "rb").read().hex())' "$TMP_DIR/proof/public_inputs" > "$FIXTURE_DIR/${circuit}_public_inputs.hex"
  fi

  rm -rf "$TMP_DIR"
done

echo "DONE: All 3 v2.0 verifiers, fixtures, and benchmarks completed."
