# ADR-003: Lastmoor v2.2 Frontend & Integration Goldfish (EGM) Audit Record

- **Date**: 2026-12-24
- **Audited Artifacts**: `docs/lastmoor_v2_2_frontend_prd.md` (v1.0 → v1.1), `docs/WORK_ORDERS_FRONTEND_V2_2.md` (v1.0 → v1.1)
- **Method**: 3 isolated Goldfish subagents (zero prior conversation history) auditing against actual v2.2 Solidity contracts and `client_tauri/` codebase.

## Resolved BLOCKER Findings (11 Total)
1. **Track 1 — `radarDelegate` On-Chain Combat Scope (`CombatEngine.sol:463-471`)**: On-chain `_resolveCallerSide` unconditionally authorizes defender's `radarDelegate` for defensive commit/reveal (never attacker's). Updated PRD §2.1 & F03 to disclose exact authority explicitly instead of claiming an unenforceable opt-in toggle.
2. **Track 1 — Tow `salt = 0` vs `ZERO_SALT_FORBIDDEN` (`backup-gate.mjs:19-21`)**: Added dedicated `vault_reset_after_tow` (`resetFleetAfterTow`) allowing `salt = 0` only when verified against `getPublicPlanetCoord` / `SILENTPORT_SALT_ZERO_HASH`.
3. **Track 1 — Plaintext Private Key & Non-EVM Signing (`radar-daemon.mjs:130,147`)**: Locked Rust `k256` EIP-1559 transaction signing inside `src-tauri`, forbidding raw private key bytes in JS memory.
4. **Track 2 — Non-Existent `evadeRadarPing` (`CombatRadar.sol:149`)**: Corrected to exact signature `CombatRadar.respondRadarPing(uint256,bytes)`.
5. **Track 2 — Non-Existent `settleDefenderTimeout` / `settleRevealTimeout` (`CombatEngine.sol:252`)**: Corrected to unified permissionless entrypoint `CombatEngine.resolveTimeout(uint256)`.
6. **Track 2 — `ShipRegistry` `onlyModule` Gap (`ShipRegistry.sol:144,159-177`)**: `stakeShipForMining`, `unstakeShipFromMining`, and `repairShip` lack player-callable wrappers in v2.2 contracts. Added explicit **F00** decision gate (either add compact wrappers `< 16,384 B` or scope F06 to fleet-level mining & `emergencySelfRepair`).
7. **Track 3 — Sidecar Arbitrary Binary Execution (`lib.rs:79-107`)**: Removed caller-supplied `bb_bin_path`/`db_path`/`key_hex` IPC args; locked `app.shell().sidecar("bb")`, `BaseDirectory::Resource`, `app_data_dir()`, `tempfile::tempdir()`, and scoped `capabilities/default.json`.
8. **Track 3 — No `window.ethereum` in Tauri WebView & Missing WC v2 CSP (`tauri.conf.json:18`)**: Split wallet policy by runtime (Desktop = WalletConnect v2 QR/deep-link primary; Browser Preview = EIP-1193 + WC v2) and added explicit WC v2 CSP directives.
9. **Track 3 — Missing Witness & CRS Bundling (`tauri.conf.json:24-26`)**: Locked `noir_js` WASM witness generation + target-triple `bb-<target-triple>` sidecar + `bundle.resources` for `.json`/`.vk`/SHA-256-verified CRS.
10. **Track 3 — Missing Vite Scaffold & Rust Crates (`Cargo.toml`, `lib.rs`)**: Enumerated full F02 deliverables (`package.json`, `vite.config.ts`, `k256`, `tokio`, `tempfile`, `tauri-plugin-*`, full 18-command IPC surface).
11. **Track 3 — Sync Main-Thread Proving Freeze (`lib.rs:78-102`)**: Mandated `async fn` Rust commands on `tokio::process::Command` with `2,000 ms` hard timeout.

## Resolved HIGH & MEDIUM Highlights
- **Lazy Combat Lock (`ShipRegistry.sol:98-104`)**: UI must hydrate `isShipLocked(id)` via `multicall3`, never trusting cached `lockedChallengeId != 0`.
- **10-Contract Sync & Adaptive Chunking**: Expanded from 7 to all 10 contracts (`8 gameplay + WorldCore + DrandQuicknetBeacon`) with `1,000 → 10` block adaptive bisection for Base Sepolia RPC limits.
- **Pause-Exempt Safety Exits**: Keep `selfFinalize`, `cancelStaleEscrow`, `cancelSectorOrder`, and `cancelDeepSpaceOrder` enabled during `WorldCore.pause()`.
- **7-Sector Radar Escalation & Real Drand Pubkey**: Documented `rangeMode=1` (`50 * 2^min(n-1, 4)` max 800 FUEL) and added F00/F08 gate to replace `DeployLastmoorV2.s.sol:50`'s zero-byte drand pubkey before Base Sepolia.
- **UX Resilience**: Added optional `radarDelegate` execution for permissionless `settleCombatBatch` (avoiding WC v2 popup storms), persistent `COORDINATE COMPROMISED — MOVE RECOMMENDED` post-P2P badge, OS notifications via `tauri-plugin-notification`, and native Tauri Rust smoke tests in F08.
