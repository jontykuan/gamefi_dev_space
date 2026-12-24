# Lastmoor v2.2 Frontend & Integration Work Orders (F00–F08)

- **Version**: v2.2-FE-WO-1.1 (Goldfish EGM Audited & Hardened)
- **SSOT**: `docs/lastmoor_v2_2_frontend_prd.md` & `docs/lastmoor_v2_2_prd.md`
- **Audit Record**: `docs/ADR-003-v2-2-frontend-goldfish.md`

---

## F00 — (Pre-Check / Optional Contract Patch) Per-Ship Mining & Repair Wrappers + Real Drand Pubkey
- **Context (Goldfish B3 & M1)**: `ShipRegistry.stakeShipForMining`, `unstakeShipFromMining`, and `repairShip` are `onlyModule` with no player-callable wrappers yet, and `DeployLastmoorV2.s.sol` currently passes `new bytes(256)` to `DrandQuicknetBeacon`.
- **Deliverables**:
  - Update `DeployLastmoorV2.s.sol` to read `DRAND_QUICKNET_PUBKEY` from env (defaulting to real drand quicknet G2 public key on Base Sepolia; test override on Anvil).
  - *(Decision Gate for K before F06)*: Either add player-callable per-ship mining stake/unstake & shipyard ship-repair wrappers (staying `< 16,384 B` with `via_ir = false`), OR explicitly keep v2.2 F06 scoped to fleet-level `PlanetManager.startMining`/`settleMining` and `FleetRegistry.emergencySelfRepair`.

## F01 — SSOT Deployment Manifest & Typed ABI Codegen Pipeline
- **Deliverables**:
  - `scripts/export-manifest.mjs`: parses `contracts/broadcast/DeployLastmoorV2.s.sol/<chainId>/run-latest.json` + `contracts/out/*.json` → emits `deployments/<chainId>.json` (all 12 module keys, `deployBlock`, ABI SHA-256) and typed TS ABIs (`client_tauri/web/src/abi/`).
  - `startup-verify.ts`: validates `eth_chainId`, `WorldCore` bytecode, all 12 `WorldCore.modules(key)` addresses/bytecodes, and initializes `(paused, pausedAt, totalPausedTime, gameTime)`.
- **Acceptance**: Live Anvil deploy → manifest export → `startup-verify` passes; tampering with any single module or `chainId` fails closed.

## F02 — Tauri v2 + React 19/Vite/TS Shell & Hardened Async Rust Sidecar
- **Deliverables**:
  - React 19 + Vite + TypeScript + `viem` scaffold (`client_tauri/web/package.json`, `vite.config.ts`, `tsconfig.json`) + `tauri.conf.json` (`beforeBuildCommand`, `devUrl`, WalletConnect v2 CSP, `externalBin` target-triple `bb`, `bundle.resources` for circuits/VKs/SHA-256 CRS, aligned v2.2 metadata).
  - `Cargo.toml` crates: `k256`, `tokio`, `tempfile`, `tauri-plugin-dialog`, `tauri-plugin-fs`, `tauri-plugin-opener`, `tauri-plugin-notification`.
  - Scoped `capabilities/default.json` (allowlist `bb` sidecar only; zero arbitrary shell).
  - Full `async fn` Rust IPC surface in `src-tauri/src/lib.rs` (zero caller paths/keys over IPC; `tauri::State` key custody; `app_data_dir()` SQLite): `vault_init_and_backup`, `vault_unlock`, `vault_save_coord`, `vault_save_pending_move`, `vault_reconcile_pending_move`, `vault_reset_after_tow`, `vault_save_combat_salt`, `vault_list_combat_salts`, `vault_get_combat_salt`, `vault_mark_salt_status`, `vault_export_bundle`, `vault_import_bundle`, `vault_get_delegate_address`, `vault_rotate_delegate`, `vault_sign_eip1559_tx`, `zk_prove_spawn`, `zk_prove_move_abs`, `zk_prove_radar_evade` (`2,000 ms` hard timeout, isolated `tempfile::tempdir()`).
  - Pluggable `src/assets/assetManifest.ts` (vector SVG default + optional `aetherai` sprite pack).
- **Acceptance**: `vite build` + `cargo check` clean; async `bb` sidecar proves all 3 circuits `< 2,000 ms` without blocking WebView UI.

## F03 — Dual-Key Wallet Layer (2A) & Crash-Safe Secret Vault
- **Deliverables**:
  - Runtime-split wallet adapter: **Desktop = WalletConnect v2 (QR + `wc:` deep link)**; **Browser Preview = EIP-1193 + WC v2** (hard block preventing real Base Sepolia/mainnet `radarDelegate` storage in browser).
  - Pre-flight `simulateContract` wrapper + clear disclosure modal when binding `setRadarDelegate` (noting defender-only combat commit/reveal authority on-chain).
  - Passphrase-KDF (Argon2id/scrypt) encrypted vault keyed by `(chainId, worldCore, fleetId)`, strict 32-byte hex validation, versioned restore check, crash-safe `pendingMove` journal reconciled on `(status, coordHash, moveNonce, receipt)`, `resetFleetAfterTow` (`salt = 0` verified against `getPublicPlanetCoord`), and write-ahead `combat_salts` lifecycle (`STAGED → COMMITTED → REVEALED → SETTLED/DISCARDED`) with post-commit re-export prompt.
- **Acceptance**: Simulated mid-move crash, dropped/replaced tx nonce, tow `salt=0` reset, and mid-commit crash all recover cleanly without secret loss.

## F04 — Zero-Backend 10-Contract Event Sync Engine & `gameTime()` Clock (3A)
- **Deliverables**:
  - SQLite schema (`WAL`, `synchronous=FULL`: `sync_cursor`, `block_hashes`, `event_logs`, `pending_moves`, `combat_salts`) + IndexedDB mirror for Web Preview.
  - `eventSync.ts`: syncs all **10 contracts** (`8 gameplay + WorldCore + DrandQuicknetBeacon`) with adaptive chunk bisection (`1,000 → 10` blocks), WS live tail + 4s HTTP fallback, 12-block reorg rollback, and targeted `multicall3` hydration (`ShipRegistry.isShipLocked`, `MarketExchange` order structs, `CombatEngine.getBattle` on commit/evade, `PlanetManager` snapshots).
  - `gameClock.ts`: block-timestamp + `WorldCore.(paused, pausedAt, totalPausedTime)` countdown engine; freezes gameplay timers when paused while keeping safety exits (`selfFinalize`, `cancelStaleEscrow`, `cancelSectorOrder`, `cancelDeepSpaceOrder`) enabled.
- **Acceptance**: Survives 12-block Anvil reorg (`evm_snapshot`/`evm_revert`), WS drop/reconnect, and `WorldCore.pause()`/`unpause()` without timer drift.

## F05 — 2.5D Tactical Star Map, Onboarding & Navigation UI
- **Deliverables**:
  - Onboarding wizard (`startup-verify` → Wallet → `MandatoryBackupGate` → ZK `mintPioneer` → bind/fund `radarDelegate`).
  - 2.5D Canvas tactical star map with Z-slice slider, Manhattan distance, Free Departure (`<= 64 cells`, cargo allowed, tickets/3), and `ResourceVault.quoteAxisFuel`.
  - State-precedence move guards (`DERELICT > P2P_LOCKED > COMBAT_LOCKED > MOVING > DISABLED > DOCKED > ACTIVE`), `completeMove`, multi-endpoint drand fetch + `finalizeExplore` (graceful `MoveNotActive` keeper-race reconciliation), `selfFinalize`, and `cancelStaleEscrow`.
- **Acceptance**: Real ZK spawn + free departure + paid move + drand explore + `selfFinalize` verified end-to-end on Anvil.

## F06 — Ship NFT Hangar, Planet Operations & Market Exchange UI
- **Deliverables**:
  - Hangar: Active / Staked / Locked (`isShipLocked`) / Disabled (`<= 20%`) views, Soulbound Pioneer lock, ERC-721 transfer, `emergencySelfRepair`, `activateTowBeacon` (`0` = Silentport) + `completeTow` (`resetFleetAfterTow`).
  - Planet console: Prepaid Dock / Undock / permissionless Evict, Mining (`startMining`/`settleMining`, plus per-ship staking if F00 adds wrappers), Refining, 5-line Upgrades, Silentport Hourly Port Repair Pool.
  - Market console: Sector Orders + Deep-Space P2P Orders with plaintext-coordinate warning, `radarDelegate` gas check, and persistent post-order **`COORDINATE COMPROMISED — MOVE RECOMMENDED`** badge until next move.
- **Acceptance**: Full dock/undock/evict, mining, self-repair, tow `salt=0` recovery, and P2P order lifecycle verified on Anvil.

## F07 — Radar Daemon & Full Combat Command Console
- **Deliverables**:
  - Sector scan launcher displaying live sector-wide shared escalation (`rangeMode=0`: `10 * 2^min(n-1, 4)` max 160 FUEL; `rangeMode=1`: `50 * 2^min(n-1, 4)` max 800 FUEL) + `minTier` filter.
  - Autonomous `RadarDelegateDaemon` calling `CombatRadar.respondRadarPing(cid, proof)` (with gas cap, balance alert, nonce mutex, drift check) + `tauri-plugin-notification` desktop alerts for inside-sphere scans and reveal-window openings.
  - Combat console: BigInt-exact `combat-ui.ts` preview (guarded against empty/zero inputs), opponent public roster viewer, drag-and-drop formation staking (`0 DMG MEATSHIELD` badge on disabled ships), FUEL deposit preview, write-ahead `commitFormation` / `revealFormation`, gas-sized resumable `settleCombatBatch` stepper (main wallet or optional `radarDelegate`), unified `CombatEngine.resolveTimeout(cid)` button (`eth_call`-gated), and full post-battle replay (`FUEL: 0% looted`).
- **Acceptance**: Dual-account Anvil E2E passes full `scan → commit → reveal → multi-batch settle`, `respondRadarPing` evade, and `resolveTimeout` paths with 100% `combat-ui.ts` parity.

## F08 — Dual-Environment Integration Verification (Anvil CI + Tauri Smoke + Base Sepolia)
- **Deliverables**:
  - Automated dual-account Anvil E2E suite (Playwright/Node) + native Tauri Rust integration test (real `bb` sidecar + `rusqlite` vault crash-recovery + reorg rollback + WS fallback).
  - Base Sepolia Closed-Beta Runbook (`docs/BASE_SEPOLIA_BETA_CHECKLIST.md`) with measurable gates: real drand quicknet pubkey verification, WalletConnect v2 desktop pairing, funded `radarDelegate`, adaptive `eth_getLogs` chunking, pause/unpause drill, and two-player live match sign-off.
- **Acceptance**: 100% green CI on Anvil + Tauri Rust smoke + signed Base Sepolia launch checklist.
