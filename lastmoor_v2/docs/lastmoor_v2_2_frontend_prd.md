# Lastmoor v2.2 Frontend & Integration Engineering PRD (SSOT)

- **Version**: v2.2-FE-1.1 (Goldfish EGM Audited & Hardened)
- **Date**: 2026-12-24
- **Parent Spec**: `docs/lastmoor_v2_2_prd.md` (Contract & Game Mechanics SSOT)
- **Audit Record**: `docs/ADR-003-v2-2-frontend-goldfish.md`
- **Locked Architecture Decisions (K 2026-12-24)**:
  - **1A — Client Shell & Stack**: Tauri v2 Desktop App + React 19 / Vite / TypeScript + `viem` + async Rust native Barretenberg (`bb`) sidecar (`< 200 ms` proving target, `< 2,000 ms` hard gate) + `noir_js` WASM witness generator, plus browser Dev/Preview mode (Anvil/test-only).
  - **2A — Wallet & Signing Model**:
    - **Tauri Desktop**: **WalletConnect v2 (QR + `wc:` deep link)** as primary External Main Wallet (no injected `window.ethereum` in WebView) + Local OS-protected Encrypted Vault deriving `radarDelegate` (secp256k1 inside Rust `k256`).
    - **Browser Dev/Preview**: EIP-1193 injected wallet + WalletConnect v2 (strictly forbidden from storing real Base Sepolia/mainnet `radarDelegate` private keys).
  - **3A — Zero-Backend Chain Sync**: Direct JSON-RPC / WebSocket event subscription + local SQLite (Tauri, WAL mode) / IndexedDB (web preview) incremental event cache across all **10 contracts** (`8 gameplay + WorldCore + DrandQuicknetBeacon`) with adaptive chunk bisection (`1,000 → 10` blocks), 12-block reorg rollback, and targeted `multicall3` hydration.
  - **4A — Functional Scope & Map**: All 7 gameplay domains functionally wired + 2.5D/Canvas tactical star map & command console (v2.2 prioritizes 100% state-machine coverage and dual-environment E2E; 3D/cinematic art polish deferred to v2.3).
  - **5 — Engineering Redlines (Engine-Locked)**: SSOT Deployment Manifest (`deployments/<chainId>.json`), Dual Local-Secret Durability (Coordinate Vault + Write-Ahead Combat Salt Store), and Dual-Environment Acceptance (Anvil Automated E2E + Tauri Rust Smoke + Base Sepolia Closed Beta).

---

## 1. System Architecture & Hard Boundaries

### 1.1 Process, IPC & Security Topology
1. **React / TypeScript Renderer (`client_tauri/web/`)**:
   - Owns UI state, 2.5D Canvas tactical star map, `viem` read/write clients, WalletConnect v2 / EIP-1193 connector, `noir_js` WASM witness generation, and deterministic combat preview (`combat-ui.ts`, BigInt-exact with empty/zero guards).
   - **Zero Secret Leakage**: Renderer NEVER receives raw `radarDelegate` private key bytes or vault decryption keys (`key_hex`) over IPC, and NEVER passes filesystem paths (`bb_bin_path`, `db_path`, `out_dir`) to Rust.
2. **Tauri v2 Rust Core (`client_tauri/src-tauri/`)**:
   - Holds unlocked vault key strictly in Rust process memory (`tauri::State`), resolves SQLite path strictly via `app_handle.path().app_data_dir()`, and resolves bundled `bb-<target-triple>` sidecar strictly via `app.shell().sidecar("bb")` with circuit artifacts (`.json`, `.vk`, SHA-256-verified CRS) in `BaseDirectory::Resource`.
   - All `zk_prove_*` commands MUST be **`async fn`** running on `tokio::process::Command` with isolated `tempfile::tempdir()` per call and a **hard `2,000 ms` timeout** (never blocking the WebView main thread).
   - `capabilities/default.json` scopes sidecar execution to an explicit `bb` allowlist (zero arbitrary shell execution); `tauri.conf.json` configures CSP explicitly for WalletConnect v2 (`frame-src https://verify.walletconnect.com https://verify.walletconnect.org`, `connect-src 'self' https: wss:`, `img-src`, `style-src`, `font-src`) plus `tauri-plugin-opener` and `tauri-plugin-notification`.
3. **SSOT Deployment Manifest (`deployments/<chainId>.json`)**:
   - Generated automatically by `scripts/export-manifest.mjs` from `contracts/broadcast/DeployLastmoorV2.s.sol/<chainId>/run-latest.json` + ABI SHA-256 hashes from `contracts/out/`.
   - **Zero hardcoded addresses or hand-copied ABIs**. Contains `chainId`, `deployBlock`, `worldCore`, `abiManifestHash`, and all **12 `WorldCore` module keys** (`FLEET_REGISTRY`, `SHIP_REGISTRY`, `NAVIGATION_ENGINE`, `PLANET_MANAGER`, `COMBAT_RADAR`, `COMBAT_ENGINE`, `MARKET_EXCHANGE`, `RESOURCE_VAULT`, `DRAND_BEACON`, `SPAWN_VERIFIER`, `MOVE_ABS_VERIFIER`, `RADAR_EVADE_VERIFIER`).

### 1.2 Startup Fail-Closed Gate (`startup-verify`)
Before unlocking gameplay writes or `RadarDelegateDaemon`, the client MUST verify:
1. `eth_chainId` strictly equals `manifest.chainId`.
2. `eth_getCode(manifest.worldCore)` is non-empty.
3. All 12 module keys in `WorldCore.modules(key)` match `manifest` byte-for-byte AND have non-empty runtime bytecode.
4. `WorldCore.paused()`, `pausedAt()`, `totalPausedTime()`, and `gameTime()` are fetched to initialize the pause-aware clock.
- **Failure behavior**: Hard blocking banner displaying exact mismatch; all gameplay writes and `RadarDelegateDaemon` remain locked (zero fake green).

---

## 2. Wallet, Signing & Local Secret Durability (2A + #5)

### 2.1 Dual-Key Responsibility Split & Exact On-Chain Authority
| Action Category | Signer | Exact On-Chain Scope & UX |
|---|---|---|
| Spawn (`FleetRegistry.mintPioneer`), Move (`NavigationEngine.initiateMove` / `completeMove`), Dock/Undock, Upgrade, Market Orders, Ship Transfer, Attacker `commitFormation` / `revealFormation` | External Main Wallet (WC v2 on Desktop; EIP-1193/WC v2 on Web Preview) | Pre-flight `eth_call` simulation before wallet prompt |
| `FleetRegistry.setRadarDelegate(fleetId, delegateAddr)` / Revoke (`address(0)`) | External Main Wallet | Explicit disclosure: on-chain (`CombatEngine._resolveCallerSide`), binding `radarDelegate` grants **autonomous `CombatRadar.respondRadarPing`** AND **defender-only `commitFormation` / `revealFormation`** authority (never attacker) |
| Background `CombatRadar.respondRadarPing(challengeId, proof)` | Local Rust Vault `radarDelegate` (`k256` EIP-1559 signer) | Autonomous via `RadarDelegateDaemon` (`bb prove < 2,000 ms`), protected by gas cap, low-balance alert, retry backoff, and per-delegate nonce mutex |
| Permissionless `CombatEngine.settleCombatBatch(cid, maxSteps)` & `resolveTimeout(cid)` | Main Wallet OR optional local `radarDelegate` (zero custody risk) | Prevents N sequential mobile WC v2 signing popups during multi-batch settlement |

- **Delegate Drift Detection**: Because `FleetRegistry.markDerelict` and ERC-721 transfer reset `radarDelegate = address(0)`, the client continuously checks on-chain `Fleet.radarDelegate` against local vault address and surfaces an explicit re-bind or revoke control.

### 2.2 Dual Local-Secret Durability (Zero Irreversible Loss)
All vault records are keyed by `(chainId, worldCore, fleetId)` and encrypted via **Argon2id/scrypt passphrase KDF** (salt stored in versioned header, compatible with hardware wallets and ERC-1271 smart wallets).
1. **Fleet Coordinate Vault (`x, y, z, salt, moveNonce`)**:
   - `MandatoryBackupGate`: rejects empty vaults, zero salt (for private coords), and malformed non-32-byte hex; requires encrypted backup export + version-checked round-trip decrypt verification before first spawn/move.
   - **Crash-Safe `pendingMove` Journal**: Written atomically to SQLite (`WAL` + `synchronous=FULL`) BEFORE wallet prompt with `{ chainId, worldCore, fleetId, walletAddress, expectedOldMoveNonce, expectedOldCoordHash, oldCoord, newCoord, newSalt, newCoordHash, newSectorId, walletTxNonce, txHash, state: PREPARED | BROADCAST | CONFIRMED_INIT | CONFIRMED_COMPLETE | FAILED }`. On restart, reconciles against `(Fleet.status, coordHash, moveNonce, txReceipt)` (since `moveNonce` increments only on `completeFleetMove`) and offers Speed Up / Re-sync / Discard if dropped/replaced.
   - **Tow Recovery (`resetFleetAfterTow`)**: Dedicated method allowing `salt = 0` ONLY when verified on-chain against `IPlanetManager.getPublicPlanetCoord` / `SILENTPORT_SALT_ZERO_HASH` (`0x189f9f84...`), preserving backup gate integrity and prompting re-backup on the next private move.
2. **Combat Order Salt Store (`combat_salts` SQLite table)**:
   - **Write-Ahead Persistence**: `commitFormation` is blocked until `(chainId, combatEngine, challengeId, sideOwner, sortedShipIds, orderedShipIds, permIndices, saltHex, commitHash, state)` is fsynced to disk.
   - **Lifecycle States**: `STAGED | TX_SUBMITTED | COMMITTED | REVEALED | SETTLED | DISCARDED`, reconciled against tx receipts and 12-block reorgs.
   - **Unified Recovery Bundle**: Single versioned encrypted export covers coordinates + active combat salts; upon `COMMITTED`, UI offers one-click re-export (warning that switching devices without the active salt causes forfeit).

---

## 3. Zero-Backend Chain Sync & Pause-Aware Clock (3A)

### 3.1 Incremental Event Sync Engine & `multicall3` Hydration
- **Watched Contracts (10)**: `WorldCore`, `ResourceVault`, `ShipRegistry`, `FleetRegistry`, `NavigationEngine`, `PlanetManager`, `CombatRadar`, `CombatEngine`, `MarketExchange`, `DrandQuicknetBeacon`.
- **Adaptive Chunking**: Starts at `1,000` blocks/chunk from `sync_cursor` (default `deployBlock`); on RPC range-limit error, automatically bisects down to `10` blocks with exponential backoff on HTTP 429.
- **Live Tail & Reorg Rollback**: WebSocket (`logs` + `newHeads`) with automatic 4s HTTP polling fallback on disconnect; stores `block_hashes` for a 12-block horizon and rolls back cached rows `> commonAncestor` on parentHash mismatch.
- **Targeted `multicall3` Hydration (Compensating Missing Contract Events/Getters)**:
  - `ShipRegistry` (plain ERC-721): index `Transfer` logs from `deployBlock` + hydrate `getShip(id)` and **`isShipLocked(id)`** (NEVER trust cached `lockedChallengeId != 0`, which is lazily unlocked via `CombatEngine.isChallengeActive`).
  - `MarketExchange`: hydrate `sectorOrders(id)` / `deepSpaceOrders(id)` on `SectorOrderCreated` / `DeepSpaceOrderCreated`.
  - `CombatEngine`: hydrate `getBattle(cid)` on every `FormationCommitted` and `CombatRadar.RadarPingEvaded` (since transition to `PHASE_REVEAL` and `cancelByEvade` emit no `CombatEngine` event).
  - `PlanetManager`: hydrate `getPlanetMarketSnapshot(pid)` and `getPublicPlanetCoord(pid)` on Planet Console open (since `setPlanetTaxes`/`setPlanetPublic`/`claimTax` emit no events).

### 3.2 `gameTime()` Pause-Aware Clock & Safety-Exit Policy
- Anchor all game timers to latest block timestamp + `(WorldCore.paused, pausedAt, totalPausedTime)` (never raw `Date.now()`), resyncing on `Paused`/`Unpaused` events and WS reconnects.
- When `paused == true`: display **`PAUSED (FROZEN)`** and freeze gameplay timers, while keeping **pause-exempt safety exits enabled**: `NavigationEngine.selfFinalize`, `NavigationEngine.cancelStaleEscrow`, `MarketExchange.cancelSectorOrder`, and `MarketExchange.cancelDeepSpaceOrder`.

---

## 4. Complete 7-Module Contract Wiring & UI Specification (4A)

### 4.1 Fleet State Precedence (Preventing Illegal UI States)
`DERELICT > P2P_LOCKED > COMBAT_LOCKED > MOVING > DISABLED > DOCKED > ACTIVE`

### 4.2 Module-to-UI Matrix (Exact Verified Signatures)
1. **Onboarding & Spawn (`FleetRegistry` + `spawn.nr`)**:
   - `startup-verify` → Connect Wallet → `MandatoryBackupGate` → Pick secret coord in `MAIN_SECTOR_ID` → `noir_js` witness + async Rust `bb prove` → `FleetRegistry.mintPioneer` → Bind & fund `radarDelegate`.
2. **2.5D Tactical Star Map & Navigation (`NavigationEngine` + `DrandQuicknetBeacon` + `move_abs.nr`)**:
   - Sector grid + Z-layer slice slider + 3D HUD `(x, y, z)`.
   - Shows Manhattan distance, **Free Departure** (`<= 64 cells`, cargo allowed, remaining tickets/3), or live 3-axis AMM FUEL quote (`ResourceVault.quoteAxisFuel`).
   - Explicit move blockers for `ShipRegistry.hasDisabledActiveShip(owner)`, `CombatRadar.hasActiveSpatialLock(fleetId)`, or non-ACTIVE status.
   - `initiateMove` → travel countdown → `completeMove` → real drand quicknet fetch (multi-endpoint fallback) → `finalizeExplore` (reconciles `MoveNotActive` race against `ExploreFinalized` logs), plus `selfFinalize` (100% ETH escrow safety exit) and `cancelStaleEscrow`.
3. **Ship NFT Hangar & Recovery (`ShipRegistry` + `FleetRegistry` + `CombatRadar`)**:
   - Tabs: **Active / Staked / Locked (via `isShipLocked`) / Disabled (`<= 20%`)**.
   - Soulbound badge on Pioneer (`0`); ERC-721 transfer blocked on Pioneer or locked/staked ships.
   - `FleetRegistry.emergencySelfRepair(fleetId)` (fleet-level repair) and `CombatRadar.activateTowBeacon(fleetId, targetPublicPlanetId)` (`0` = Silentport) → normal-speed countdown → `completeTow` + `resetFleetAfterTow`.
   - *(Contract Scope Note — Goldfish B3)*: Individual ship `stakeShipForMining` / `unstakeShipFromMining` / `repairShip` on `ShipRegistry` are currently `onlyModule` without player-callable wrappers; tracked as **F00 (Optional v2.2.1 Contract Wrapper Patch)** before per-ship mining/repair UI activates, while fleet-level `PlanetManager.startMining`/`settleMining` and `FleetRegistry.emergencySelfRepair` wire immediately in F06.
4. **Planet Operations (`PlanetManager`)**:
   - Public/Private badge, **Prepaid Dock** (locked tax + expiry), **Undock**, permissionless **Evict** (expired/derelict), Fleet Mining (`startMining`/`settleMining`), Refining, 5-line Building Upgrades (`BERTH`, `COMM`, `SHIPYARD`, `MINING`, `REFINING`), and Silentport Hourly Port Repair Pool (stepped weights `100/50/20`, T1 `5,000` lifetime cap).
5. **Market Exchange (`MarketExchange`)**:
   - **Sector Orders**: create, fill, cancel with live dynamic tax preview.
   - **Deep-Space P2P Orders**: High-contrast pre-creation warning (plaintext `(x,y,z)` published permanently + `STATUS_P2P_LOCKED` + `radarDelegate` gas check), plus persistent **`COORDINATE COMPROMISED — MOVE RECOMMENDED`** badge after fill/cancel until fleet moves to a new hidden coordinate.
6. **Radar & Passive Defense (`CombatRadar` + `radar_evade.nr`)**:
   - Sector scan launcher showing live **sector-wide shared escalation cost**: 1-sector (`rangeMode = 0`) `10 * 2^min(n-1, 4)` FUEL (max 160); 7-sector (`rangeMode = 1`) `50 * 2^min(n-1, 4)` FUEL (max 800), plus `minTier` filter.
   - Background `RadarDelegateDaemon` calling `CombatRadar.respondRadarPing(challengeId, proof)` automatically when outside sphere; triggers **desktop OS notification (`tauri-plugin-notification`)** when scanned inside sphere or when reveal window opens.
7. **Combat Command Console (`CombatEngine` + `CombatRadar`)**:
   - Opponent public active roster viewer (order hidden).
   - Drag-and-drop formation staking; disabled ships selectable as `0 DMG (MEATSHIELD)`; live FUEL deposit preview (`50` Pioneer / `200` T1 warship).
   - Write-ahead salt persist → `commitFormation(cid, sortedShipIds, commitHash)` → `revealFormation(cid, permIndices, salt)`.
   - Gas-aware `settleCombatBatch(cid, maxSteps)` resumable stepper (main wallet or optional `radarDelegate`), unified timeout button calling **`CombatEngine.resolveTimeout(cid)`** (gated by `eth_call` simulation + `paused == false`), and full post-battle replay (pairwise hits, `1.4x` counters, 2:1 shield absorption/overflow, tail-stop focus-fire, `FUEL: 0% looted` non-FUEL loot breakdown, deposit payout).

---

## 5. UI Visual Assets & AetherAI (`aetherforgeai.com`) Strategy

- **Vector-First HUD Core**: Layout panels, 2.5D star map canvas, radar rings, durability/shield gauges, and drag-and-drop slots are pure **CSS / SVG / Canvas** (DPI-independent, dark-forest sci-fi telemetry theme).
- **Pluggable Asset Slot Manifest (`src/assets/assetManifest.ts`)**: Typed icon slots (`ships[0|101|201|301]`, `resources[0|1|2|3|10]`, `planets[public|private|silentport]`). Defaults to cohesive built-in geometric sci-fi SVGs; supports dropping in curated/AI-generated icons from AetherAI (`aetherforgeai.com`, AetherAI Free Asset License permits commercial/open-source game use & modification/recoloring, forbidding only standalone raw pack redistribution) via `ASSET_THEME=aetherai`.

---

## 6. Dual-Environment Acceptance Criteria

1. **Anvil Local Automated CI Suite**:
   - Live `DeployLastmoorV2.s.sol` broadcast → `export-manifest.mjs` → `startup-verify` pass + tamper fail-closed.
   - Dual-account headless E2E covering ZK `spawn`/`move_abs`/`radar_evade`, `scan → commit → reveal → multi-batch settle`, `resolveTimeout`, 12-block reorg rollback (`evm_snapshot`/`evm_revert`), WS drop/4s HTTP fallback, pause-frozen clock + safety-exit availability, and `combat-ui.ts` parity.
   - Native Tauri Rust integration smoke test exercising real `bb` sidecar (`< 2,000 ms`, non-blocking async) + `rusqlite` vault/salt crash-recovery.
2. **Base Sepolia Closed-Beta Verification**:
   - Pre-flight check verifying `DrandQuicknetBeacon` deployed with **real drand quicknet BLS12-381 public key** (NOT `new bytes(256)` zero placeholder).
   - Real WalletConnect v2 desktop pairing + funded `radarDelegate` + adaptive `eth_getLogs` chunking + full two-player live match and backup/restore drill.
