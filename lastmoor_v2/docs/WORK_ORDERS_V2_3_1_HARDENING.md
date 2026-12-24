# Lastmoor v2.3.1 Hardening Work Orders (MUSE 38-Test Red-Team Re-Audit + K 2026-12-24 Rulings)

**基準版本**：v2.3 Complete (`2026-12-24 11:49`, 35/35 Foundry tests PASS, all 15 contracts `< 16,384 B`)
**硬性工程閘門**：Solc `0.8.39`, `evm_version = "osaka"`, `optimizer_runs = 200`, `via_ir = false`, **全部 15 個合約 runtime bytecode 嚴格 `< 16,384 B`**。

---

## K 的 4 項強制設計裁決（2026-12-24 12:14）

1. **廢棄空間站一次性消耗**：廢棄星站跟棄船一樣，必須是鏈上真實生成的有限一次性實體，「採完就該沒了」，不可由玩家任意填 `stationId` 無限連刷。
2. **道具與裝備一律不列入掠奪範圍**：移除 `EquipmentAndStations.onBattleSettled` 的遠古裝備戰敗掉落轉移；消耗品與裝備完全排除於任何掠奪快照與戰利品結算之外。
3. **自有星直接入帳 vs. 歸建必付油費**：自有星產出可直接入星主餘額，但**任何船隻歸建回艦隊都必須付 FUEL 油費**（移除自有星免歸建費），且歸建貨物不得跨座標憑空傳送。
4. **星球消耗 FUEL 自動採集＋質押效率加成＋抽稅（不設硬門檻）**：
   - 星球建置採集場後，由星主自行存入星球 FUEL 儲備（`planetFuelReserve[planetId]`），消耗 FUEL 自動採集該星礦脈；**沒放 FUEL 就不採**（結算依剩餘儲備燃料截斷時間）。
   - 其他玩家可前來質押非開拓者船隻，提升該星採集效率並依質押權重分潤，同時由星主抽採礦稅（`miningTaxBps`）。
   - **不設最低 FUEL 儲備硬限或質押門檻**：公開查詢 `planetFuelReserve(planetId)`，由玩家質押前自行檢視，讓社群與市場淘汰不負責任的星主。

---

## 開發工單（Work Orders）

### Ticket `H01` — 核心權限隔離（Scoped RBAC）、Beacon 驗證與導航託管加固
**涵蓋合約**：`WorldCore.sol`, `DrandQuicknetBeacon.sol`, `NavigationEngine.sol`, `FleetRegistry.sol`, `ResourceVault.sol`
1. **`WorldCore.setModule` 誤撤銷修復**：新增 `mapping(address => uint256) public moduleRefCount`，僅當舊地址 `refCount` 歸零時才設 `isModule[prev] = false`。
2. **嚴格縮限跨模組呼叫權限（消除 `isModule` 任意跨呼叫）**：
   - `FleetRegistry`: `setFleetMoving` / `completeFleetMove` / `popNextValidDerelict` 僅限 `NAVIGATION_ENGINE`；`applyCombatDamage` / `resetCoordAfterTow` / `clearTowOnTransfer` 僅限 `COMBAT_RADAR` 或 `COMBAT_ENGINE`；`repairFleet` 僅限 `ITEM_CONSUMABLES`；`setFleetStatus` 僅限 `PLANET_MANAGER` 或 `MARKET_EXCHANGE`。
   - `ShipRegistry`: `mintShip` 僅限 `FLEET_REGISTRY` 或 `EQUIPMENT_AND_STATIONS`；`lockShipsForCombat` / `applyShipCombatResult` 僅限 `COMBAT_ENGINE`；`stakeShipForMining` / `unstakeShipFromMining` 僅限 `MINING_STAKE_MANAGER`；`repairShip` 僅限 `ITEM_CONSUMABLES`。
   - `EquipmentAndStations`: `onBattleSettled` 僅限 `COMBAT_ENGINE`；`spawnDerelictStation` 僅限 `NAVIGATION_ENGINE`。
   - `PlanetManager`: `discoverPlanet` 僅限 `NAVIGATION_ENGINE`；`consumeVein` 僅限 `MINING_STAKE_MANAGER`；`releaseDerelictBerth` 僅限 `FLEET_REGISTRY`。
   - `FuelEconomy`: `registerPlanet` / `settleFuelHarvestForFleet` 僅限 `PLANET_MANAGER`。
   - `ResourceVault`: `lockLootSnapshot` 僅限 `COMBAT_RADAR`；`settleLootSnapshot` / `unlockLootSnapshot` 僅限 `COMBAT_ENGINE`；`buyAndBurnAxes` 僅限 `NAVIGATION_ENGINE`。**徹底刪除舊版 `lootFleetCargo`**。
3. **`DrandQuicknetBeacon` 公鑰與點驗證加固**：
   - 建構子驗證自訂 `_quicknetPubKeyG2` 不可為全零且必須通過 EIP-2537 曲線／配對有效性檢查（拒絕垃圾公鑰）。
   - `fulfillOrGet` 拒絕零點（identity G1）`proof`，防止常數隨機數退化。
4. **`NavigationEngine` 空間鎖、轉移磚化、Pause 跳探索與 Keeper 搬空修復**：
   - `initiateMove` 檢查 `ICombatRadar.hasActiveSpatialLock(fleetId)`，鎖後禁止逃逸。
   - 新增 `hasPendingMove(uint256 fleetId) external view returns (bool)`；`FleetRegistry._update` 禁止在 `hasPendingMove(tokenId)` 為 true 時轉移艦隊（根治 `completeMove` 後轉移磚化＋舊主全額退 escrow）。
   - `selfFinalize` 加上 `whenNotPaused` 且強制需等待安全寬限期（`gt >= pm.arrivalGameTime + SELF_FINALIZE_GRACE`，例如 `1 hours`）方可跳過探索退回 escrow。
   - Keeper 報銷 `effectiveGasPrice = min(tx.gasprice, min(pm.maxGasPrice, block.basefee + 2 gwei))`（當 `block.basefee > 0`），防止 keeper 故意拉高 `tx.gasprice` 搬空 escrow。
5. **`FleetRegistry.markDerelict` 清泊位帳**：
   - 停泊過期標記為 `STATUS_DERELICT` 時，同步呼叫 `IPlanetManager.releaseDerelictBerth(fleetId)` 扣除 `activeBerths` 並清理停泊／採礦／精煉／燃料 session。

---

### Ticket `H02` — 雷達與戰鬥引擎空間鎖、舊函式刪除與對抗漏洞修復
**涵蓋合約**：`CombatRadar.sol`, `CombatEngine.sol`, `ShipRegistry.sol`
1. **徹底刪除 `CombatRadar.executeAttack` 舊函式本體**，確保即使部署未註冊 `COMBAT_ENGINE` 也不會復活舊疊加路徑。
2. **空間鎖與逃逸狀態機收斂**：
   - `_isChallengeActive(fleetId, requireLocked)` 不再因 `_isEscaped` 靜默回傳 `false`，確保在 `escapeChallenge` 顯式取消前，同一目標嚴格只能有 1 場活躍挑戰／戰鬥（根治逃離後第二挑戰與第一場並存）。
   - `escapeChallenge(challengeId)` 僅允許在 `worldCore.gameTime() <= ch.deadline` 內呼叫，且因鎖後 `initiateMove`／`dock`／`transfer` 皆已封鎖，僅鎖前逃逸可觸發。
3. **掃描目標與座標校驗**：
   - `scanSector` 與 `challengeTarget` 嚴格限定目標為 `STATUS_ACTIVE`（排除 `STATUS_P2P_LOCKED`、`STATUS_DISABLED`、`STATUS_DOCKED`、`STATUS_MOVING`、`STATUS_DERELICT`）。
   - `scanSector` 驗證 `scanCenter` 落於掃描星區集合內（`LastmoorKeys.coordToSector(scanCenter)` 屬於本次掃描星區），杜絕全圖 `scanCenter` 二分搜尋。
   - `_sampleScanTargets` 使用輪轉起點 `uint256(keccak256(abi.encodePacked(block.prevrandao, scannerFleetId, gt))) % len` 抽樣，消除固定前 5 隻以外永久免疫。
   - `challengeTarget` 驗證 `LastmoorKeys.coordToSector(targetCoord) == target.sectorId`。
   - 掃描成本改採每艦隊獨立遞增視窗（`scannerScanWindows[scannerFleetId]`）或評估是否保留 K Ruling 2.3（由金魚審查裁決）。
4. **戰鬥引擎與攻方戰艦鎖定**：
   - **攻方未 commit 戰艦防轉走**：`CombatRadar` 追蹤 `activeScannerChallengeCount[scannerFleetId]`（建立挑戰 `+1`、取消／結算 `-1`），`ShipRegistry._update` 檢查目標鎖與攻方活躍挑戰數，雙向封鎖轉移。
   - **棄揭露低額保證金防刷**：`CombatEngine.commitFormation` 設最低保證金地板 `MIN_COMBAT_DEPOSIT_FUEL = 200e18`（攻方單派開拓者仍須繳 200 FUEL 保證金，杜絕 50 FUEL 逼揭露後棄權）。
   - **護盾傷害公式複核**：比對 `v2.2 PRD`（K Ruling 2.1A：`overflowRaw = effAtk - shield*2` → `1140`）與 MUSE 預期（`1270`），由金魚審查確認是否維持 K Ruling 2.1A 或調整。

---

### Ticket `H03` — 星球 FUEL 儲備自動採集、單星全域上限、停泊／精煉／修港池與市場加固
**涵蓋合約**：`FuelEconomy.sol`, `PlanetManager.sol`, `MiningStakeManager.sol`, `MarketExchange.sol`
1. **單星全域 FUEL 排放上限（根治 40 艦隊 = 40 倍繞 cap）**：
   - `FuelEconomy` 改為**以星球為單位**結算 FUEL 產出（`planetLastFuelAcc[planetId]`），每顆星每小時總產出嚴格等於 `planetFuelBaseline(planetId) * deltaAcc / 1e18`，與停泊艦隊數量無關。
   - 星主可直接領取或將該星產出注入 `planetFuelReserve`，徹底封死多泊位倍增通膨。
2. **星球 FUEL 儲備自動採集＋質押分潤抽稅（落實 K 裁決 #3、#4）**：
   - `MiningStakeManager` 管理星球燃料儲備 `planetFuelReserve[planetId]`（星主可 `depositPlanetFuel` / `withdrawPlanetFuel`，無硬性最低門檻）。
   - 星球建立採集場（`LINE_MINING >= 1` 且 `fuelExtractorLevel >= 1`）後，自動消耗 `planetFuelReserve` 採集該星礦脈；燃料耗盡則停產（結算自動截斷至有油時段）。
   - 外部玩家質押非開拓者船（無最低 FUEL 儲備門檻），每艘質押船提供效率加成（例如 `+20%`／船，並以 MasterChef 累積器 `accMineralPerShare` 公平分潤），質押者分得份額扣除 `miningTaxBps` 給星主，自有星剩餘自動採集份額直接入星主餘額（`claimPlanetAutoMine`）。
   - **歸建強制付油費＋座標檢查**：`recallShip` 移除自有星免油費例外，**所有歸建一律支付 FUEL 費用**（自有星歸建費用燒毀或依規則扣繳），且驗證呼叫者艦隊目前停泊於該星球，杜絕跨座標傳送貨物。
3. **停泊、船廠、精煉與星球鑄造修復**：
   - `PlanetManager.isFleetAtShipyard` 嚴格要求 `ds.docked && ds.planetId == planetId && _gt() < ds.paidUntil`（未停泊或停泊過期不可鑄船／修船）。
   - `PlanetManager.startRefining` 驗證 `_gt() < _dockSessions[fleetId].paidUntil`（停泊過期不可開精煉）。
   - `PlanetManager.discoverPlanet` 檢查 `if (planetCoordExists[coordHash]) revert CoordAlreadyUsed()`，杜絕同 `coordHash` 重複鑄星。
   - `PlanetManager.setPlanetPublic` 一旦設為公開並綁定 `zeroSaltCoordHash` 後鎖定不可任意替換假座標。
   - `PlanetManager.dock`：停泊費 20% 協議燃燒、80% 歸星主（即使是自有星球停泊也須燃燒 20% 維護燃料，杜絕零成本 720 小時永久免傷停泊）。
4. **修港池防女巫與艦隊轉移雙領（`FuelEconomy.sol`）**：
   - `epochFleetJoined[epoch][fleetId]` 與 `epochFleetClaimed[epoch][fleetId]` 綁定 `fleetId`（而非僅綁 `msg.sender`），且 `claimPortRepair` 驗收時再次確認艦隊仍在 `MAIN_SECTOR_ID`。
5. **市場洗稅與深空假座標繞稅修復（`MarketExchange.sol`）**：
   - `fillSectorOrder` 動態稅率計數要求 `buyAmount >= MIN_DENSITY_VOLUME (50e18)` 且同一交易對 `(maker, taker)` 每小時最多只計入 1 次密度增量（防兩地址互洗把全星區稅率洗到 1000 bps）。
   - `createDeepSpaceOrder` 驗證 `LastmoorKeys.coordToSector(plaintextCoords) == f.sectorId`，並對深空 P2P 交易收取最低協議稅（例如 `100 bps` 燃燒，向上取整），消除假座標零稅套利。

---

### Ticket `H04` — 船隻轉移裝備鎖、一次性廢棄星站、無裝備掠奪、維修包與資產市場加固
**涵蓋合約**：`ShipRegistry.sol`, `EquipmentAndStations.sol`, `ItemConsumables.sol`, `AssetMarketplace.sol`, `NavigationEngine.sol`
1. **P0 船隻轉移繞裝備鎖修復（`ShipRegistry._update`）**：
   - 轉移船隻前檢查 `IEquipmentAndStations(eqMod).shipEquippedAncientGear(tokenId) != 0` → `revert ShipLocked()`。
2. **落實 K 裁決 #2 — 道具與裝備不列入掠奪範圍（`EquipmentAndStations.sol`）**：
   - `onBattleSettled` 嚴格限定 `msg.sender == worldCore.modules(LastmoorKeys.COMBAT_ENGINE)`。
   - **完全移除遠古裝備戰敗掉落轉移邏輯**（保留一般設備 `-20` 耐久磨損）。
3. **落實 K 裁決 #1 — 廢棄空間站改為一次性消耗實體（`EquipmentAndStations.sol` + `NavigationEngine.sol`）**：
   - `NavigationEngine` 啟用 `weightAbandonedStation = 500`，探索擲出 `ABANDONED_STATION` 時呼叫 `EquipmentAndStations.spawnDerelictStation(coordHash, sectorId)` 產生真實 `stationId`。
   - `DerelictStation { bytes32 coordHash; uint64 sectorId; bool active; }`；`startStationExplore(stationId)` 檢查 `station.active == true`、艦隊 `STATUS_ACTIVE` 且 `fleet.coordHash == station.coordHash`，立即將 `station.active = false` 鎖定消耗，領取後永久消失不可重複刷。
4. **維修包刷艦隊耐久修復（`ItemConsumables.sol`）**：
   - `useRepairKit` 艦隊耐久回復量改為與「實際修復的船隻耐久比例」成正比：`fleetBump = min(FLEET_REPAIR_BUMP_BPS, (actualAdded * 5_000) / s.maxDurability)`，且實際修復量 `< 5%` 時艦隊耐久加成為 `0`，根治損 1 點連刷 `+2500 bps`。
5. **資產市場雙重掛單、1 wei 零稅與帶人售星修復（`AssetMarketplace.sol`）**：
   - 新增 `mapping(address => mapping(uint256 => uint256)) public activeListingId`，禁止同 NFT 重複掛單（取消或成交時清零）。
   - 設最低掛單價（`MIN_PRICE_ETH = 0.001 ether`、`MIN_PRICE_RESOURCE = 10e18`）並採稅率無條件進位 `(price * marketTaxBps + 9_999) / 10_000`，根治 1 wei 小號零稅成交。
   - 掛單與成交星球前檢查 `PlanetManager.getPlanetActiveBerths(tokenId) == 0` 且 `MiningStakeManager.planetStakedShipCount(tokenId) == 0`，禁止星球帶著他人停泊艦隊或質押船出售。

---

## Bytecode 警戒線（v2.3 基線）
| 合約 | v2.3 大小 | 餘裕 | 本輪變更風險 |
|---|---:|---:|---|
| `PlanetManager` | `16,190 B` | **`194 B`** | **極高** — 必須同步精簡或搬移非核心 view/helper |
| `FleetRegistry` | `15,658 B` | **`726 B`** | **中** — 新增 `hasPendingMove` + `releaseDerelictBerth` + scoped RBAC 須精簡 |
| `NavigationEngine` | `15,287 B` | `1,097 B` | 低〜中 |
| `CombatRadar` | `15,055 B` | `1,329 B` | 刪除 `executeAttack` 會**大幅縮減**體積 |
| `CombatEngine` | `14,505 B` | `1,879 B` | 低 |
| `EquipmentAndStations` | `14,109 B` | `2,275 B` | 刪除戰敗掉落會釋放空間，足夠容納一次性星站 |
| `ShipRegistry` | `13,034 B` | `3,350 B` | 低 |
| `MarketExchange` | `11,601 B` | `4,783 B` | 低 |
| `FuelEconomy` | `11,154 B` | `5,230 B` | 低 |
| `ResourceVault` | `11,149 B` | `5,235 B` | 刪除 `lootFleetCargo` 進一步縮減 |
| `ItemConsumables` | `7,082 B` | `9,302 B` | 極低 |
| `MiningStakeManager` | `6,757 B` | `9,627 B` | 極低 — 最適合承載星球 FUEL 儲備自動採集與質押分潤 |
| `AssetMarketplace` | `6,193 B` | `10,191 B` | 極低 |
| `DrandQuicknetBeacon` | `5,665 B` | `10,719 B` | 極低 |
| `WorldCore` | `1,708 B` | `14,676 B` | 極低 |
