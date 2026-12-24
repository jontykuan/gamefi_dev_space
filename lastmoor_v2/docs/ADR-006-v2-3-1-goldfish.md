# ADR-006: Lastmoor v2.3.1 Hardening — 三路金魚隔離審查裁決

**日期**：2026-12-24
**審查範圍**：`docs/WORK_ORDERS_V2_3_1_HARDENING.md`（`H01`–`H04`，涵蓋 MUSE 38 項對抗測試與 K 的 4 項強制裁決）
**硬性閘門**：Solc `0.8.39`, `evm_version = "osaka"`, `optimizer_runs = 200`, `via_ir = false`, **全部 15 個合約 runtime bytecode 嚴格 `< 16,384 B`**。

---

## 一、核心安全與戰鬥裁決（Track A: `G6-A01`–`G6-A10`）

1. **`WorldCore.setModule` Reference Counting（`G6-A01`）**：
   - 新增 `mapping(address => uint256) public moduleRefCount`，`prev == impl` 時直接短路；僅當 `moduleRefCount[prev]` 遞減至 `0` 時才設 `isModule[prev] = false`。
2. **嚴格縮限跨模組權限矩陣（`G6-A02`）**：
   - 修正 `CombatRadar.clearTowOnTransfer` 僅允許 `FLEET_REGISTRY` 呼叫；`CombatRadar.clearChallengeOnSettlement` 僅允許 `COMBAT_ENGINE`。
   - `FleetRegistry`: `setFleetMoving`/`completeFleetMove`/`popNextValidDerelict` → `NAVIGATION_ENGINE`；`resetCoordAfterTow` → `COMBAT_RADAR`；`repairFleet` → `ITEM_CONSUMABLES`；`setFleetStatus` → `PLANET_MANAGER`/`MARKET_EXCHANGE`；`touchActivity` → `COMBAT_RADAR`/`MARKET_EXCHANGE`/`FUEL_ECONOMY`；`mintTieredFleet` → `worldCore.owner()` 或 `NAVIGATION_ENGINE`（保留安全權限）；刪除無用舊函式 `applyCombatDamage` 或僅限 `COMBAT_ENGINE`。
   - `ShipRegistry`: `mintShip` → `FLEET_REGISTRY`/`EQUIPMENT_AND_STATIONS`；`lockShipsForCombat`/`applyShipCombatResult` → `COMBAT_ENGINE`；`repairShip` → `ITEM_CONSUMABLES`；`stakeShipForMining`/`unstakeShipFromMining` → `MINING_STAKE_MANAGER`。
   - `EquipmentAndStations`: `onBattleSettled` → `COMBAT_ENGINE`；`spawnDerelictStation` → `NAVIGATION_ENGINE`。
   - `PlanetManager`: `discoverPlanet` → `NAVIGATION_ENGINE`；`consumeVein` → `MINING_STAKE_MANAGER`；`releaseDerelictBerth` → `FLEET_REGISTRY`。
   - `FuelEconomy`: `registerPlanet` / `settleFuelHarvestForFleet` → `PLANET_MANAGER`。
   - `ResourceVault`: `lockLootSnapshot` → `COMBAT_RADAR`；`settleLootSnapshot`/`unlockLootSnapshot` → `COMBAT_ENGINE`；`buyAndBurnAxes` → `NAVIGATION_ENGINE`；**徹底刪除舊版 `lootFleetCargo`**。
   - `CombatEngine`: `registerChallenge`/`cancelByEvade` → `COMBAT_RADAR`。
3. **`DrandQuicknetBeacon` 建構子 EIP-2537 驗簽與零點防護（`G6-A03`）**：
   - 建構子拒絕全零 256-byte 公鑰，並以非無窮遠合法 `G1_GEN` 呼叫 `BLS12_PAIRING_PRECOMPILE (0x0f)` 驗證自訂 G2 公鑰合法性與子群成員資格（僅建構子一次消耗，不增加 runtime bytecode）。
   - `fulfillOrGet` 拒絕全零 128-byte `proof`（identity G1），杜絕常數隨機數退化。
   - 同步修正 `DeployLastmoorV2.s.sol`：本地鏈 `chainid == 31337` 改傳 `new bytes(0)` 以使用正版預設 Quicknet G2 公鑰。
4. **`NavigationEngine` 與 `FleetRegistry` 狀態鎖定（`G6-A04`）**：
   - `initiateMove` 檢查 `ICombatRadar.hasActiveSpatialLock(fleetId)`，封鎖鎖後逃逸。
   - `FleetRegistry._update` 檢查 `INavigationEngine.hasPendingMove(tokenId)`，封鎖 `completeMove` 後轉移磚化與舊主退 escrow 套利。
   - `selfFinalize` 加上 `whenNotPaused` 並強制等待 `SELF_FINALIZE_GRACE = 1 hours` 安全寬限期。
   - Keeper 報銷 gas price 上限：`cap = block.basefee > 0 ? min(pm.maxGasPrice, block.basefee + 2 gwei) : pm.maxGasPrice`，同時防範主網/L2 keeper 抬價與相容 Foundry `basefee == 0` 測試。
5. **雷達空間鎖、單場不變量與雙向轉移鎖（`G6-A05`, `G6-A06`, `G6-A07`）**：
   - **徹底刪除 `CombatRadar.executeAttack`**。
   - `_isChallengeActive` 不再因 `_isEscaped` 靜默回傳 `false`，確保在 `escapeChallenge` 或結算正式標記 `ch.resolved = true` 前，同一目標嚴格只能有 1 場挑戰／戰鬥。
   - `CombatEngine.cancelByEvade` 允許 `b.phase < PHASE_SETTLE_PAIRS`（解決鎖前雙方提早 commit 後逃逸導致 `cancelByEvade` revert 的卡死漏洞）。
   - `scanSector` / `challengeTarget` 嚴格限定目標 `STATUS_ACTIVE`，驗證 `LastmoorKeys.coordToSector(coord)` 落於掃描星區／目標星區；`_sampleScanTargets` 採 `prevrandao` 輪轉起點抽樣。
   - `CombatRadar` 維護 `activeScannerChallengeCount[scannerFleetId]`（所有結束路徑精準扣減），`ShipRegistry._update` 同時封鎖目標鎖與攻方活躍挑戰中的戰艦轉移。
   - `CombatEngine.commitFormation` 設最低保證金地板 `MIN_COMBAT_DEPOSIT_FUEL = 200e18`，防範 50 FUEL 逼揭露棄權。
6. **設計裁決複核（`G6-A08`, `G6-A09`）**：
   - **護盾公式（維持 K Ruling 2.1A：`1140`）**：`v2.2 PRD` 明確規定每 1 點護盾吸收 2 點原始傷害，擊穿後剩餘 `overflowRaw = effAtk - shield * 2` 以 1:1 扣耐久（`1400 - (1260 - 1000) = 1140`）；MUSE 預期的 `1270` 係誤將擊穿溢出再除 2。合約數學正確，維持不變。
   - **掃描成本共享（維持 K Ruling 2.3）**：星區共享指數遞增掃描費（上限 16×）係 v2.2 刻意設計之盟友協防干擾機制，維持不變。

---

## 二、經濟、星球 FUEL 儲備自動採集與波次 2 加固裁決（Track B: `G6-B01`–`G6-B11`）

1. **星球 FUEL 儲備自動採集＋質押效率加成＋抽稅（`G6-B01`，K 裁決 #3、#4）**：
   - `MiningStakeManager` 新增 `planetFuelReserve[planetId]`、`depositPlanetFuel` / `withdrawPlanetFuel`、`lastAutoMineAt`、`accMineralPerShare`、`pendingAutoMine`、`planetStakedShipCount`、`planetTotalStakeWeight`。
   - **不設任何最低 FUEL 儲備門檻或硬限**：無油時自動採集停擺（`actualDt = min(rawDt, reserve / burnRate)`）；礦脈枯竭時按比例退回未耗燃料，無下溢、無空轉產出。
   - 質押非開拓者船（每星上限 `MAX_STAKED_SHIPS = 20` 防溢位）：每艘提供 `+20%` 採集效率（`effBps = 10_000 + stakedCount * 2_000`），基礎份額 `10_000 / effBps` 與質押份額抽稅（`miningTaxBps`）歸星主直接領取（`claimPlanetAutoMine`），質押者依權重透過 `accMineralPerShare` 公平分潤。
   - `PlanetManager.setPlanetTaxes` 變更稅率前先觸發 `MiningStakeManager.checkpointPlanet(planetId)`，杜絕事後調稅溯及既往。
   - **`recallShip` 強制付油費＋防跨座標傳送**：移除自有星免油費例外（自有星歸建燃燒 FUEL，非自有星付給星主）；驗證呼叫者艦隊停泊於該星球（或同 `coordHash` 作為滿泊位防死鎖退路）始可入貨艙。
2. **單星全域 FUEL 排放上限（`G6-B02`）**：
   - `FuelEconomy` 改採每星獨立 `planetLastFuelAcc[planetId]` 結算（升級 `fuelExtractorLevel` 前必先結算舊等級待領額，防新等級回溯乘算），徹底杜絕多泊位艦隊倍增繞過 `globalFuelCapPerHour`。
3. **一次性廢棄星站與無裝備掠奪（`G6-B03`, `G6-B04`，K 裁決 #1、#2）**：
   - `EquipmentAndStations.onBattleSettled` 僅限 `COMBAT_ENGINE`，**徹底移除遠古裝備戰敗掉落轉移與 `_inBattleDrop`**，僅保留一般設備 `-20` 耐久磨損。
   - `NavigationEngine` 啟用 `weightAbandonedStation = 500`，擲出時呼叫 `EquipmentAndStations.spawnDerelictStation(coordHash, sectorId)` 生成真實有限星站；`startStationExplore(stationId)` 驗 `active && fleet.coordHash == station.coordHash` 後立即設 `active = false` 永久消耗；`claimStationExplore()` 不重驗座標／狀態以防探索期間移動或遇襲導致 session 磚化。
4. **其餘經濟／道具／市場漏洞修復（`G6-B05`–`G6-B10`）**：
   - `ShipRegistry._update` 阻擋裝備遠古裝備的船隻轉移（P0）。
   - `ItemConsumables.useRepairKit` 艦隊耐久加成改為與實際修復船體耐久比例連動（`< 5%` 修復量加成為 `0`）。
   - `AssetMarketplace` 新增 `activeListingId` 防重複掛單、最低掛單價（`0.001 ETH` / `10e18` 資源）與稅率無條件進位、售星前強制 `activeBerths == 0 && planetStakedShipCount == 0`。
   - `FuelEconomy` 修港池改綁 `fleetId`（`epochFleetJoined`/`epochFleetClaimed`），且 `claimPortRepair` 覆核艦隊仍在靜默港。
   - `MarketExchange` 動態稅率密度增量要求單筆 `>= 50e18` 且同交易對每小時僅計 1 次；深空 P2P 驗證 `coordToSector(plaintextCoords) == f.sectorId` 並收 `100 bps` 無條件進位協議稅燃燒。
   - `PlanetManager`：停泊費 20% 無條件燃燒（自有星亦須付 20% 維護燃料）、`isFleetAtShipyard` 與 `startRefining` 嚴格驗 `docked && gt < paidUntil`、`discoverPlanet` 擋重複 `coordHash`、`setPlanetPublic` 鎖定首次公開座標。

---

## 三、Bytecode `< 16,384 B` 精簡策略（Track C: `G6-C01`–`G6-C14`）

- **`PlanetManager`（原 `16,190 B`）**：合併 16 個未於測試參照之 custom errors 為 `Unauthorized()`/`InvalidParam()`/`InvalidState()`（保留 `FleetSpatiallyLocked`, `FuelExtractorRequired`, `InvalidRecipe`, `NotWorking`）；以單一 `_mod(bytes32)` + `_requireModule(bytes32)` 取代重複 helper；`planetCoordExists` 改 `private`；3 個未外部讀取之 constant 改 `internal`；合併 `_requireDockedAt(fid, pid, checkExpiry)`；預期回收 `~1,100–1,450 B`。
- **`FleetRegistry`（原 `15,658 B`）**：合併 8 個未於測試參照之 custom errors（保留全部 7 個測試參照 error）；6 個內部常數改 `internal constant`；以 `_requireModule` / `_requireModule2` 取代 `onlyModule`；預期回收 `~650–880 B`。
- **`NavigationEngine` / `CombatRadar` / `MiningStakeManager`**：`via_ir = false` 下抽離 `_calcKeeperPaid`、`_sampleScanTargets` 內層 scope 與 `_checkpointPlanet`，杜絕 stack-too-deep。


---

## v2.3.2 Hardening Addendum (2026-12-24 17:40 — K Rulings & MUSE v2.3.1 Re-Audit Closure)

### Binding K Rulings Confirmed
1. **Shield Formula (`1140`, K Ruling 2.1A)**: Confirmed retained — `1` shield absorbs `2` raw attack, post-break overflow applies `1:1` to durability.
2. **Combat Deposit Floor (`MIN_COMBAT_DEPOSIT_FUEL = 200e18`)**: Confirmed retained to prevent low-cost reveal-forfeit griefing even on single-Pioneer attacks.
3. **Two-Phase Radar Scan**: `CombatRadar.scanSector` now returns and stores up to 5 sampled target fleet IDs (`SCAN_RESULT_TTL = 5 minutes`, emits `RadarScanCompleted`) without auto-creating challenges; players explicitly invoke `challengeScannedTarget(scannerFleetId, targetFleetId)` for Phase 2.
4. **Own-Planet Docking 20% Burn Sink**: Intentional net-equivalent of paying `100%` dock fee and receiving `80%` owner share back (only the `20%` protocol burn is charged, preventing 0-cost docking without redundant self-transfer).

### Security & Ledger Hardening Applied
- **`CombatRadar.respondRadarPing`**: Enforces active target challenge match (`activeChallengeForTarget[target] == challengeId`) and `coordHash` snapshot equality.
- **`EquipmentAndStations.onBattleSettled`**: Enforces per-`battleId` idempotency (`battleWearRecorded[battleId]`), preventing duplicate condition wear.
- **`NavigationEngine`**: `selfFinalize` grace raised to `1 hours` and forfeits `gasEscrowWei` to treasury when skipping exploration; `_settleEscrow` unconditionally caps keeper `effPrice <= block.basefee + MAX_KEEPER_PRIORITY_FEE` (even when `basefee == 0`) and caps `gasUsed <= 450_000`.
- **`PlanetManager.setPlanetPublic`**: No longer writes unverified `zeroSaltCoordHash` into `_planetCoordExists`, eliminating permanent coordinate pollution; unpublishing clears `zeroSaltCoordHash`.
- **`MarketExchange`**: Anti-sybil wash tax raised to `MIN_DENSITY_VOLUME = 250e18`, requires taker fleet age `>= 24 hours`, and caps hourly density bump at `MAX_HOURLY_DENSITY_BUMP = 5` (`<= +50 bps/hr`).
- **`FuelEconomy.joinPortRepair`**: Anti-sybil 9:1 guard — requires fleet to be genuinely damaged (`durabilityBps < 10_000`) and weights shares proportionally to missing durability.
- **`CombatEngine` / `FleetRegistry` / `ShipRegistry`**: Synchronizes ship-level battle damage and shipyard/emergency repairs bidirectionally with `FleetRegistry.durabilityBps` and `STATUS_DISABLED` (`< 2000 bps`).


---

## v2.3.3 Addendum (2026-12-24 — K Rulings 1A / 2C / 3A / 4A & WO-1..WO-3)

- **WO-1 (`FuelEconomy.joinPortRepair`)**: Removed damage-required gate and damage-proportional scaling; restored pure fleet-age stepped weights (`0–7d = 100`, `7–14d = 50`, `>14d = 20`) as newcomer starter funding.
- **WO-2 (Unified Ship/Fleet Durability SSOT)**: `ShipRegistry` tracks O(1) `activeTotalDurability[owner]` & `activeTotalMaxDurability[owner]` and syncs exact `fleetDurabilityBps(owner)` into `FleetRegistry.syncFleetDurability` on every ship mint, combat update, repair, mining stake/unstake, and transfer. Fleet-level `STATUS_DISABLED` triggers strictly when unified `durabilityBps < 2000` (preventing 1-ship PvP immunity exploits while `hasDisabledActiveShip` still blocks movement and scanning). Removed redundant fleet durability writes in `CombatEngine._finalizeSettlement` and `ItemConsumables.useRepairKit`.
- **WO-3 / Ruling 1A (`CombatRadar.challengeTarget` & `LastmoorKeys.coordToSector`)**: `challengeTarget(scannerFleetId, targetAddr, scannerCoord, targetCoord)` requires the attacker to expose plaintext `scannerCoord` + `targetCoord`, enforces `[0, 65535]` bounds with clean `LastmoorKeys.InvalidCoord()` revert (eliminating arithmetic panic), verifies both sectors and `distSq <= RADAR_RADIUS_SQ`, and emits `DirectChallengeIssued`.
- **WO-3 / Ruling 2C (Commit-Triggered Formation-Scaled Spatial Lock)**: Challenges start unlocked (`lockAt = 0`) until the attacker commits via `CombatEngine.commitFormation`, which calls `CombatRadar.activateSpatialLock(challengeId, shipCount)` to schedule `lockAt = gt + clamp(60 + (n - 1) * 20, 60, 300)` (`1 ship = 60s`, `4 ships = 120s`, `13+ ships = 300s cap`). Escaping during the escape window refunds the attacker's deposit and unlocks attacker ships; `cancelByEvade` reverts `InvalidPhase()` once defender commits.
- **Rulings 3A & 4A (Confirmed Frozen)**: Shield damage stays excluded from win/loss & loot ratio (hull only); combat loot snapshot permanently excludes FUEL.
- **Verification**: `forge test --summary` **42/42 PASS**; all 15 business contracts strictly `< 16,384 B` runtime bytecode (`NavigationEngine` 16,218 B, `PlanetManager` 16,194 B, `FleetRegistry` 15,381 B, `CombatRadar` 14,962 B, `CombatEngine` 14,762 B, `ShipRegistry` 14,252 B).


---

## v2.3.4 Addendum — On-Chain Poseidon2 Exact `coordHash` Verification & Dual-Ledger Closure (2026-12-24, Option A Approved by K)

### 1. Standalone BN254 `Poseidon2Hasher` (`src/crypto/Poseidon2Hasher.sol`, 4,301 B runtime)
- Deployed as a standalone module registered under `LastmoorKeys.POSEIDON2_HASHER` (wired in `DeployLastmoorV2.s.sol`).
- Implements BN254 Poseidon2 (`t=4, d=5, Rf=8, Rp=56`) bit-for-bit identical to Noir / Barretenberg `std::hash::poseidon2_permutation` (~30.4k gas per `hashCoord` call).
- Rejects `salt == 0` and `salt >= BN254_FR` with `InvalidFieldElement()`.
- Verified bit-exact in Foundry against real Noir circuit vectors (`circuits/spawn/Prover.toml` `H1` and `circuits/move_abs/Prover.toml` `H2`).

### 2. Cryptographic Preimage Enforcement on Attacker & Deep-Space P2P Exposure
- **`CombatRadar.challengeTarget(scannerFleetId, targetAddr, scannerCoord, scannerSalt, targetCoord)`**: Verifies `IPoseidon2Hasher(hasher).hashCoord(scannerCoord, scannerSalt) == scanner.coordHash` before allowing a direct challenge. Attackers can no longer spoof a fake coordinate within the same sector and must genuinely expose their true coordinates ("hunter becomes prey").
- **`MarketExchange.createDeepSpaceOrder(fleetId, plaintextCoords, makerSalt, ...)`**: Verifies `IPoseidon2Hasher(hasher).hashCoord(plaintextCoords, makerSalt) == fleet.coordHash`, closing deep-space P2P fake-coordinate spoofing.

### 3. `FleetRegistry` Dual-Ledger Residual Closure
- Permanently removed dead code `FleetRegistry.applyCombatDamage` and `FleetRegistry.repairFleet` (and from `IFleetRegistry`).
- Gated `FleetRegistry.emergencySelfRepair` so it reverts `InvalidState()` whenever `LastmoorKeys.SHIP_REGISTRY` is registered, preventing players in full V2 deployments from wasting 500 `SILICON_IRON` on a fleet-only repair that would be overwritten by `ShipRegistry` SSOT (players use `ShipRegistry.emergencyRepairShip(shipId)`).

### 4. Verification
- `forge build --sizes --skip test`: All 16 business contracts strictly `< 16,384 B` runtime (`NavigationEngine` 16,218 B, `PlanetManager` 16,194 B, `CombatRadar` 15,216 B, `FleetRegistry` 15,008 B, `MarketExchange` 12,997 B, `Poseidon2Hasher` 4,301 B).
- `forge test --summary`: **43/43 PASS** across all 6 suites (`LastmoorV22CombatTest` 12, `LastmoorV231MuseRedTeamTest` 8, `LastmoorV2AdversarialTest` 8, `LastmoorV2Phase1Test` 6, `LastmoorV23Wave2Test` 5, `LastmoorV23EconomyTest` 4).
