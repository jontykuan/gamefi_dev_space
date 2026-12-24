# Lastmoor v2.2 — Base Sepolia Closed-Beta Launch & Verification Checklist (F08)

- **Target Network**: Base Sepolia (`chainId = 84532`)
- **Designated Deployer (Public Address)**: `0xe21BeC18bdD3451A2AeCA8F9585DC96CE9e5b44b`
- **Security Rule**: Private key is imported **strictly on the operator's local machine** (`cast wallet import deployer --interactive`); never transmitted over chat or cloud VMs.

## 1. Pre-Deployment Gates
- [ ] `forge test --summary` passes **24 / 24** (`LastmoorV22CombatTest` 10/10, `LastmoorV2AdversarialTest` 8/8, `LastmoorV2Phase1Test` 6/6).
- [ ] `nargo test` passes **14 / 14** (`spawn` 5/5, `move_abs` 5/5, `radar_evade` 4/4).
- [ ] `DRAND_QUICKNET_PUBKEY` env var populated with **real 256-byte drand quicknet BLS12-381 G2 public key** (deployment script reverts on zero bytes when `chainId != 31337`).
- [ ] `0xe21BeC18bdD3451A2AeCA8F9585DC96CE9e5b44b` funded with sufficient Base Sepolia ETH for 13 contract deployments + 12 `setModule` calls.

## 2. Deployment & SSOT Manifest Generation (Local PC)
```bash
cast wallet import deployer --interactive
export BASE_SEPOLIA_RPC_URL="https://sepolia.base.org"
export DRAND_QUICKNET_PUBKEY="0x..."
bash scripts/deploy-base-sepolia.sh
```
- [ ] `deployments/84532.json` generated with all 12 module keys, `deployBlock`, and `abiManifestHash`.
- [ ] `startup-verify` passes against Base Sepolia RPC (`requireAll12Modules: true`); tampering any module address fails closed.

## 3. Desktop Client & Dual-Account Closed-Beta Smoke
- [ ] Tauri v2 desktop build (`cargo tauri build`) bundles `bb-<target-triple>` sidecar and circuit artifacts (`.json`, `.vk`, SHA-256 CRS).
- [ ] WalletConnect v2 QR pairing succeeds inside Tauri WebView (CSP verified) with zero `window.ethereum` dependency.
- [ ] `MandatoryBackupGate` completes scrypt passphrase backup + round-trip restore before first spawn.
- [ ] Local `radarDelegate` funded with Base Sepolia gas allowance; `CombatRadar.respondRadarPing` proves `< 2,000 ms` asynchronously without UI freeze.
- [ ] Adaptive `eth_getLogs` chunking (`1,000 → 10` blocks) syncs all 10 contracts cleanly without RPC range-limit crashes.
- [ ] `WorldCore.pause()` freezes countdowns (`PAUSED (FROZEN)`) while keeping `selfFinalize`, `cancelStaleEscrow`, `cancelSectorOrder`, and `cancelDeepSpaceOrder` enabled.
- [ ] Two-player live match (`scanSector → commitFormation → revealFormation → settleCombatBatch`) completes with exact `combat-ui.mjs` parity and `0% FUEL` looted.
