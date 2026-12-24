# Lastmoor v2.1 Worklog & Verification Record

- **Baseline**: `https://github.com/jontykuan/gamefi_dev_space` (commit `7ac9a7d`)
- **Workflow**: Grill (`mattpocock/skills`) -> SSOT PRD (`docs/lastmoor_v2_1_prd.md`) -> Elephant-Goldfish Model (EGM 3-perspective isolated review, `docs/ADR-001-goldfish-amendments.md`) -> Vertical Tracer-Bullet TDD (`unclebob/ub-mode`) -> Two-Axis Code Review & Live Verification.

## 1. Phase 1 Audit Findings — Root-Cause Closure Matrix

| # | Audit Finding | Root-Cause Fix (v2.1) | Verification |
|---|---|---|---|
| 1 | `spawn` proof cross-account replay & unbound circuit context | Added `player: pub Field` and `chain_id: pub Field` (4 pub inputs) + `assert(salt != 0)` in `circuits/spawn/src/main.nr`; `FleetRegistry.mintPioneer` enforces `pubInputs[2]=msg.sender`, `pubInputs[3]=block.chainid`, and `usedSpawnCoordHash`. | `nargo test` 5/5 + `test_Adversarial_SpawnProofCrossAccountReplayRejected` (real UltraHonk verifier reverts with `SumcheckFailed()`). |
| 2 | `tow` coordHash incompatible with BN254 Poseidon2 | Replaced keccak string with verified BN254 `SILENTPORT_SALT_ZERO_HASH = 0x189f9f84612415eb7dc1b583c9925a5dc639d6db034601089022430bf09688b4` (`poseidon2([32768,32768,32768,0])`); removed 1/3 slow speed (normal flight speed `NORMAL_SECONDS_PER_UNIT = 10`). | `circuits/move_abs` post-tow `salt1=0` test + `test_CombatTimeout_Disabled_TowBeaconNormalSpeed_AndEmergencySelfRepair`. |
| 3 | `pendingMove` overwrite swallowing Escrow, transfer not invalidating pending, intent not binding escrow/drand | `PendingMoveAlreadyActive` guard; `MoveExploreIntent` expanded to 10 fields binding `maxEscrowWei` & `drandTargetOffset`; `EscrowRequiresIntent` & `EscrowExceedsMax`; transfer blocked while `MOVING`, transfer after `completeMove` triggers `OwnershipChanged` and enables 100% ETH refund via `cancelStaleEscrow`. | `test_Adversarial_EscrowRequiresIntentAndMaxEscrowEnforced` + `test_Adversarial_TransferBlockedWhileMoving_AndStaleEscrowRefundedAfterTransfer`. |
| 4 | Derelict berth bricking, `evict`/cancel resurrection, `emergencySelfRepair` state escape, missing `undock` | Added voluntary `PlanetManager.undock`; `evict` releases berth for expired OR `DERELICT`/purged fleets without resurrecting `DERELICT`; `FleetRegistry.emergencySelfRepair` strictly requires `STATUS_DISABLED`; `MarketExchange` records `previousStatus` & `FleetRegistry.setFleetStatus` never resurrects `DERELICT`/`DISABLED`. | `test_Adversarial_EmergencySelfRepairCannotEscapeActiveOrDockedOrP2P` + `test_Adversarial_DerelictDockedFleetEvictedWithoutResurrection`. |
| 5 | Radar hitting docked fleets, challenge stacking, boundary duplicate scans | `CombatRadar` skips `DOCKED`/`MOVING`/`DERELICT`/`MAIN_SECTOR_ID`, deduplicates clamped 7-sector boundary arrays, enforces `activeChallengeForTarget` anti-stacking, enforces spatial lock across `dock`/`tow`/`P2P`, and adds `minTier` filter. | `test_Adversarial_RadarSkipsDocked_AntiStacking_SpatialLock_AndMinTier` + `test_Adversarial_RadarBoundarySectorDedup`. |
| 6 | Backup gate empty-vault bypass, non-signable `radarDelegate`, fake-green startup, incomplete Tauri v2 shell | `MandatoryBackupGate` & `lib.rs` reject empty vaults & zero salt and require round-trip verified restore; `RadarDelegateDaemon` uses real `secp256k1` ECDSA + Keccak-256 Ethereum address derivation (cross-verified byte-for-byte with `cast wallet address`); `startup-verify.mjs` queries real JSON-RPC (`eth_chainId`, `eth_getCode`, `WorldCore.modules`); added `main.rs`, `build.rs`, `capabilities/default.json`, and `tauri::Builder::run()`. | `client_tauri/tests/boundary.test.mjs` live against `anvil` + `DeployLastmoorV2.s.sol` + native `bb` sidecar (`104 ms`). |

## 2. Anti-Sybil Option A (Locked via User Grill)

- Free T1 Pioneer (`1/address`, `3` free departure tickets): **cargo allowed** on free departure; capped at **64 cells Manhattan** (bypasses 3-axis AMM; `> 64` cells charges normal 3-axis fuel via `ResourceVault`).
- Silentport hourly repair pool: fixed `1_000e18` / hour, stepped weights `100 / 50 / 20` anchored to `Fleet.firstSeenAt`, plus **T1 lifetime Port Repair cap (`5_000e18`)**.
- Verified by `test_AntiSybil_FreeDepartureAllowsCargo_CapsAt64Cells_AndT1RepairCap`.

## 3. Verified Toolchain Metrics

### Noir Circuits (`nargo 1.0.0`, `bb 6.1.0`)
- `nargo test`: **14 / 14 passed** (`spawn` 5/5, `move_abs` 5/5, `radar_evade` 4/4).
- `bb prove -t evm` timings (gate `< 2,000 ms`):
  - `spawn`: **98 ms** (4 pub inputs, 7,616 B proof)
  - `move_abs`: **99 ms** (8 pub inputs, 7,616 B proof)
  - `radar_evade`: **86 ms** standalone / **104 ms** via Tauri sidecar (6 pub inputs, 7,232 B proof)

### Solidity Contracts (`forge 1.11.0`, Solc `0.8.39`, `evm_version = "osaka"`, `optimizer_runs = 200`, `via_ir = false`)
All 7 core contracts strictly `< 16,384 B` runtime bytecode:
- `WorldCore`: **1,708 B**
- `DrandQuicknetBeacon`: **5,665 B**
- `ResourceVault`: **8,564 B**
- `MarketExchange`: **10,421 B**
- `CombatRadar`: **13,061 B**
- `FleetRegistry`: **14,964 B**
- `NavigationEngine`: **15,287 B**
- `PlanetManager`: **16,219 B**

### Test Suites
- Foundry (`forge test -vv`): **14 / 14 passed** (`LastmoorV2Phase1Test` 6/6, `LastmoorV2AdversarialTest` 8/8; 0 failed, 0 skipped).
- Tauri Client + Live Anvil RPC (`node client_tauri/tests/boundary.test.mjs`): **3 / 3 suites passed** (empty-vault gate, `secp256k1` vs `cast wallet address` + ECDSA + `bb prove` 104 ms, live `anvil` `DeployLastmoorV2.s.sol` JSON-RPC check + fail-closed mismatch tests).

---

## 4. Lastmoor v2.2 Combat & Ship NFT Overhaul (2026-12-24)

### Scope & Locked Design (K 裁定 + Goldfish Round 2)
- **Independent ERC-721 Ship NFTs (`ShipRegistry.sol`)**: Warships (`101` Assault `1000/200/180/600`, `201` Shield `1400/500/120/1600`, `301` Disruptor `1100/300/150/800`) transferable; `0` Pioneer (`500/100/20/400`) Soulbound. 1-Address-1-Fleet model (`FleetRegistry.ownerFleetId`), O(1) combat lock, disabled-ship (`<=20%` durability) movement/attack block.
- **Batch-Staked Commit-Reveal Combat (`CombatEngine.sol`)**: Strictly-ascending `sortedShipIds[]` + `orderCommitHash` commit, O(N) bitmap `permIndices + salt` reveal, `101 > 201 > 301 > 101` & warships `> 0` Pioneer at `1.4x`, depleting 2:1 raw-damage shield pool, pairwise simultaneous hits + tail-stop focus-fire (0-durability stops cascade, never burns NFT), disabled ships deal 0 damage as meatshields.
- **Deposit, Non-FUEL Loot & Settlement**: Per-shipType FUEL deposit (Pioneer `50e18`, T1 warships `200e18`), non-FUEL cargo snapshot (`ID_SILICON_IRON`, `ID_RESONANCE_CRYSTAL`, `ID_HEX_STEEL`; `ID_FUEL` strictly excluded), immediate permissionless batched settlement (`settleCombatBatch`), `gameTime()` pause-frozen 10-minute commit/reveal windows, sector-wide shared radar escalation (`10 * 2^min(n-1, 4)` FUEL, max 16x), no post-combat cooldown.
- **Combat UI & Live E2E (`client_tauri/web/combat-ui.mjs`, `client_tauri/web/index.html`, `client_tauri/tests/combat-e2e.test.mjs`)**: Deterministic JS combat preview mirroring `CombatEngine.sol`, `LocalSaltStore`, dual-account live Anvil E2E + 3/3 `boundary.test.mjs` live checks.

### Verified v2.2 Metrics
- **Noir (`nargo 1.0.0`, `bb 6.1.0`)**: `14 / 14` tests passed (`spawn` 5/5, `move_abs` 5/5, `radar_evade` 4/4); live `bb prove` sidecar = **91 ms** (`< 2,000 ms`).
- **Solidity (`forge 1.11.0`, Solc `0.8.39`, `evm_version = "osaka"`, `optimizer_runs = 200`, `via_ir = false`)**: All 10 core contracts strictly `< 16,384 B` runtime bytecode (`WorldCore` 1,708 B, `DrandQuicknetBeacon` 5,665 B, `ResourceVault` 9,036 B, `ShipRegistry` 9,953 B, `MarketExchange` 10,421 B, `NavigationEngine` 15,287 B, `CombatRadar` 15,322 B, `FleetRegistry` 15,722 B, `CombatEngine` 15,940 B, `PlanetManager` 16,219 B).
- **Foundry (`forge test --summary`)**: **24 / 24 passed** (`LastmoorV22CombatTest` 10/10, `LastmoorV2AdversarialTest` 8/8, `LastmoorV2Phase1Test` 6/6; 0 failed, 0 skipped).
- **Dual-Account Live Anvil E2E & Client Boundary (`node client_tauri/tests/combat-e2e.test.mjs`)**: **PASS** (full live `DeployLastmoorV2.s.sol` broadcast -> `scanSector` -> Alice & Bob `commitFormation` -> `revealFormation` -> 6 permissionless `settleCombatBatch` txs -> exact `lootBps=874` / 8.74% match, 100% deposit refund, 0% FUEL looted, O(1) unlock + 3/3 `boundary.test.mjs` suites passed).

---

## 5. Lastmoor v2.2 Frontend & Integration Engineering (F00–F08, 2026-12-24)
- **Specs & Goldfish Audit**: `docs/lastmoor_v2_2_frontend_prd.md` (v1.1), `docs/WORK_ORDERS_FRONTEND_V2_2.md` (F00–F08), `docs/ADR-003-v2-2-frontend-goldfish.md` (11 BLOCKERs closed), `docs/BASE_SEPOLIA_BETA_CHECKLIST.md`.
- **Implemented Modules**: `DeployLastmoorV2.s.sol` (real drand pubkey guard for non-local chains), `scripts/export-manifest.mjs`, `scripts/import-aetherai-assets.mjs`, `scripts/deploy-base-sepolia.sh` (pinned to deployer `0xe21BeC18bdD3451A2AeCA8F9585DC96CE9e5b44b`), hardened Tauri v2 Rust core (`src-tauri/src/lib.rs`, `Cargo.toml`, `tauri.conf.json`, `capabilities/default.json`), `startup-verify.mjs` (12/12 modules + pause clock), `backup-gate.mjs` (scrypt KDF, Tow `salt=0` reset, crash-safe `pendingMove`, write-ahead combat salts), `event-sync.mjs` (10 contracts + adaptive chunking + reorg rollback), `game-clock.mjs`, `wallet-client.mjs`, `assetManifest.mjs`, and 7-Module 2.5D Command Console (`client_tauri/web/index.html`).
- **Verified**: `frontend-integration.test.mjs` PASS + `combat-e2e.test.mjs` PASS + `boundary.test.mjs` 3/3 PASS + `forge test` 24/24 PASS + `nargo test` 14/14 PASS. (Note: `cargo`/`rustc` not installed in cloud VM; Rust Tauri build to be run on local operator PC).


## 2026-12-24 (v2.2.1 — MUSE 測試回饋與 K 10:47 澄清修補)
- **指定目標發起戰鬥 (`CombatRadar.challengeTarget`)**：支援直接對 `(targetAddr, targetCoord)` 發起挑戰（同星區或相鄰星區、沿用掃描冷卻與星區燃料遞增、防疊加）。
- **空間鎖「鎖定前逃逸窗口」 (`CombatRadar.PRE_LOCK_WINDOW = 2 minutes`)**：挑戰建立後進入 2 分鐘 `gameTime` 逃逸窗，期間 `hasActiveSpatialLock` 為 `false`，守方離開座標或停泊後可無許可呼叫 `escapeChallenge(cid)` 使挑戰失效並退還保證金；窗口結束未離場即鎖進戰鬥狀態，後續移動/停泊遭阻斷。
- **船廠鑄船座標與設施門禁 (`ShipRegistry.buildShipAtShipyard` + `PlanetManager.isFleetAtShipyard`)**：僅允許於艦隊所在座標（或已停泊）且 `LINE_SHIPYARD >= 1` 的星球鑄造戰艦（消耗 `500 HEX_STEEL`）。
- **癱瘓船（≤20% 耐久）修復路徑與拖船信標相容**：
  - `ShipRegistry.emergencyRepairShip(shipId)`：深空高耗應急修復（燒 `200 FUEL + 100 SILICON_IRON`），將癱瘓船拉回 21% 耐久、解除艦隊移動鎖（不自動回盾）。
  - `ShipRegistry.shipyardRepairShip(shipId, planetId)`：於艦隊所在船廠星球全額恢復耐久與護盾。
  - `CombatRadar.activateTowBeacon`：同步支援 `ShipRegistry.hasDisabledActiveShip` 癱瘓艦隊觸發一次性高耗傳送回家。
- **驗證結果**：10 支核心合約於 `via_ir = false` 皆嚴格 `< 16,384 B`（`PlanetManager 16,229 B`、`CombatRadar 14,561 B`、`ShipRegistry 12,941 B`）；Foundry `26/26 PASS`、`frontend-integration.test.mjs` PASS、`combat-e2e.test.mjs` PASS。
