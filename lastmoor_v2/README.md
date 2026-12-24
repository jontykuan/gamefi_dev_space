# Lastmoor v2.0 — Phase 1 Core Backbone

Implements the Phase 1 development work order (`lastmoor_v2_0.md`) aligned with the Lastmoor v2.0 PRD (`lastmoor_v2_0_prd.md`) and `jontykuan/gamefi_dev_space` toolchain conventions (`nargo 1.0.0`, `bb 6.1.0`, `forge 1.11.0`, Solc `0.8.39`).

## Structure

- `circuits/`: Three BN254 + Poseidon2 Noir circuits (`spawn`, `move_abs`, `radar_evade`) with unit tests and `Prover.toml` vectors.
- `scripts/build-v2-verifiers.sh`: Deterministic build, `--check` drift detector, UltraHonk `--optimized` Solidity Verifier generator, and `bb prove` benchmark.
- `contracts/`: Six core Solidity modules (`WorldCore`, `FleetRegistry`, `NavigationEngine`, `PlanetManager`, `CombatRadar`, `MarketExchange`), shared interfaces, generated UltraHonk Verifiers, real proof fixtures, and Foundry integration tests (`test/LastmoorV2Phase1.t.sol`).
- `client_tauri/`: Tauri v2 client verification boundary (single-Multicall startup verification, native `bb` sidecar wrapper, AES-256-GCM SQLite vault & mandatory pre-first-move backup gate, background `radarDelegate` daemon, and runnable boundary tests).

## Quick Verification

```bash
# 1. Noir circuits (12/12 unit tests)
for c in spawn move_abs radar_evade; do (cd circuits/$c && nargo test); done

# 2. Rebuild Verifiers, real proofs & benchmark (< 2s)
bash scripts/build-v2-verifiers.sh

# 3. Install Foundry deps & run contract size + integration tests
cd contracts
forge install --no-git foundry-rs/forge-std@v1.9.7 OpenZeppelin/openzeppelin-contracts@v5.4.0
forge build --sizes
forge test -vv

# 4. Tauri v2 boundary tests (including live bb sidecar proving benchmark)
cd ../client_tauri
node tests/boundary.test.mjs
```
