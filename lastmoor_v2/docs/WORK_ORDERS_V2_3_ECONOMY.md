# Lastmoor v2.3 工單清冊（Work Orders — 供金魚審查）

- **SSOT**：`docs/lastmoor_v2_3_economy_prd.md`
- **編譯硬門檻**：Solc `0.8.39`、`evm_version = "osaka"`、`optimizer_runs = 200`、**`via_ir = false`**、**所有核心合約嚴格 `< 16,384 B`**。

---

## Wave 1（P0 — 經濟斷鏈閉合與漏洞清零）

### Ticket E01：ResourceVault 雙帳本閉合與防繞稅
- **修改範圍**：`contracts/src/ResourceVault.sol`、`ILastmoorV2.sol`
- **要求**：
  1. 新增 `unloadCargoToWallet(fleetId, id, amount)` 與 `loadCargoFromWallet(fleetId, id, amount)`，限制僅於停泊 (`STATUS_DOCKED`) 或靜默港 (`MAIN_SECTOR_ID`) 且無空間鎖時操作，並尊重 `lockedFleetCargo`（不得轉出戰鬥鎖定快照）。
  2. 覆寫 `_update` 禁止非模組地址進行玩家間 ERC-1155 直接轉移（防繞稅與繞過座標門禁）。
- **驗收**：單元測試涵蓋正常卸載／裝載、戰鬥中鎖定貨艙禁卸載、玩家間直接 `safeTransferFrom` revert。

### Ticket E02：FuelEconomy 前置升級樹、全域上限、共振晶與 PlanetManager 漏洞修補
- **修改範圍**：`contracts/src/FuelEconomy.sol`（新增）、`contracts/src/PlanetManager.sol`
- **要求**：
  1. `FuelEconomy`：星球等級 1–3 與資源類別（含共振晶 ID 2）；`upgradeFuelExtractor`（Lv 0–10）更新 `totalGlobalFuelBaseline`；`effectiveFuelRatePerHour` 套用 `globalFuelCapPerHour` 衰減；`startFuelHarvest` / `settleFuelHarvest` 受 `paidUntil` 截斷；`craftTowBeacon` 於船廠星鑄造 Tow 信標。
  2. `PlanetManager`：移除 `buildFleetAtShipyard`；`upgradeBuilding` 檢查 `fuelExtractorLevel >= 1` 與 `MAX_BUILDING_LEVEL = 10`；`WorkSession` 鎖定開採等級防回溯；採礦受 `paidUntil` 截斷並依星球資源類別產出；精煉驗 `recipeId == 1`、`LINE_REFINING >= 1` 且結算消耗 session；修港池限靜默港且清帳；**Runtime Bytecode 嚴格 `< 16,384 B`**。
- **驗收**：未建 FuelExtractor 升級其他建築 revert；多星超上限觸發等比衰減；過期停泊不續採；0 級／錯配方精煉 revert；`PlanetManager < 16,384 B`。

### Ticket E03：嚴格一地址一 Fleet、交易座標／停泊門禁與防雙重掠奪
- **修改範圍**：`contracts/src/FleetRegistry.sol`、`contracts/src/CombatRadar.sol`、`contracts/src/MarketExchange.sol`
- **要求**：
  1. `FleetRegistry`：移除任何起始包；轉移同步更新 `ownerFleetId`（對方已有 fleet 則 revert）並清除 `towSessions`；停泊未過期禁 `markDerelict`；`emergencySelfRepair` 涵蓋 `durabilityBps < 2000`；**Runtime Bytecode 嚴格 `< 16,384 B`**。
  2. `CombatRadar`：`COMBAT_ENGINE` 存在時停用舊 `executeAttack`；`completeTow` 限艦主呼叫。
  3. `MarketExchange`：星區市場買賣雙方皆須 `STATUS_DOCKED`；深空 P2P 須非星球座標且雙方 `coordHash` 一致；全面禁止自買自賣。
- **驗收**：二艦隊轉移 revert；轉移後陌生人 `completeTow` revert；非停泊跨星區交易 revert；星球座標上開 P2P revert；自買自賣 revert；`FleetRegistry < 16,384 B`。

### Ticket E04：全量回歸與部署腳本同步
- **修改範圍**：`DeployLastmoorV2.s.sol`、測試套件（`LastmoorV2Phase1.t.sol`、`LastmoorV2Adversarial.t.sol`、`LastmoorV22Combat.t.sol`、新增 `LastmoorV23Economy.t.sol`）、`export-manifest.mjs`、`startup-verify.mjs`
- **要求**：註冊 `FUEL_ECONOMY` 模組；所有既有測試與新增 E01–E03 測試 100% 通過；前端整合與雙帳號 E2E 測試全綠。

---

## Wave 2（P1 — 新模組合約，待 Wave 1 綠燈後啟動）

### Ticket E05：`MiningStakeManager.sol` + `ItemConsumables.sol`
- 船 NFT 質押採礦／對星主付燃料費歸建（歸建後進戰鬥與掠奪快照）；護盾與耐久回復道具。

### Ticket E06：`EquipmentAndStations.sol` + `AssetMarketplace.sol`
- 裝備槽綁船 NFT、一般設備回復、遠古裝備 NFT（小幅乘法、限量首賣、戰敗機率掉落、廢棄星站產出）、特殊船藍圖、廢棄星站探索、船／星／裝備二級市場（遊戲內市場稅，無版稅）與穩定 `tokenURI`。
