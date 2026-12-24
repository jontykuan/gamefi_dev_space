# Lastmoor v2.3 經濟與資產鏈升級 PRD（SSOT）

- **版本**：v2.3.0-rc1
- **日期**：2026-12-24
- **狀態**：待金魚審查（EGM）後核定實施
- **基準**：v2.2.1 (`muse_fixed`)，所有核心合約於 `via_ir = false` 嚴格維持 `< 16,384 B`

---

## 1. 背景與核心裁定（2026-12-24）

### 1.1 K 裁定三條紅線
1. **移除新手 FUEL 起始包**：`mintPioneer` 已具 `INITIAL_FREE_DEPARTURES = 3` 新手移動豁免，不贈送任何 FUEL 起始包。
2. **星球建設升級樹與 FUEL 專屬前置建築**：
   - 不同星球具有不同天然礦脈資源（矽鐵／共振晶／六角鋼），但皆可開採 FUEL。
   - **FUEL 採集設施（`FuelExtractor`）為星球第一項前置基礎建設**；必須先升級至 `Lv >= 1`，才能升級其他 5 線建築（`BERTH` / `COMM` / `SHIPYARD` / `MINING` / `REFINING`）。
   - **全域排放上限壓制**：單星 FUEL 基準產率依 `planetGrade × fuelExtractorLevel × 10 FUEL/hr` 建立，再乘以全鏈衰減係數 `min(1, globalFuelCapPerHour / totalGlobalFuelBaseline)`，避免星球增加造成通膨失控。
3. **交易座標與停泊硬門禁**：
   - **非星球同座標 P2P 交易**：所有直接點對點交易僅能在**非星球座標**且**雙方同座標 (`taker.coordHash == maker.coordHash`)** 進行，禁止自買自賣。
   - **跨星區／星區市場交易**：雙方（買賣家）皆必須處於**星球停泊狀態 (`STATUS_DOCKED`)**，禁止於深空跨星區直接對交易，禁止自買自賣。
   - **封堵 ERC-1155 自由轉移繞稅**：禁止玩家間直接 `safeTransferFrom`，所有資源流轉須經合約模組或官方市場。

---

## 2. 兩波交付範圍（12 項 V2 升級要求全覆蓋）

### Wave 1（P0 — 現有合約斷鏈閉合與防弊清零）
- **E01 雙帳本閉合與自由轉移封堵（`ResourceVault`）**：新增 `unloadCargoToWallet` / `loadCargoFromWallet`（須停泊或位於靜默港、排除戰鬥快照鎖定）；覆寫 `_update` 禁止非模組玩家間轉帳。
- **E02 星球燃料升級樹、全域上限、共振晶與 Tow 信標產出（`FuelEconomy` + `PlanetManager`）**：
  - `FuelEconomy.sol` 承接星球等級（1–3）、資源類別（矽鐵 60% / 共振晶 25% / 六角鋼 15%）、`FuelExtractor`（Lv 0–10，前置門檻）、全域上限壓制採集、船廠鑄造 `Tow Beacon`（`300 FUEL + 200 HEX_STEEL`）。
  - `PlanetManager.sol` 移除 `buildFleetAtShipyard`（堵死遠端二艦隊 P0 漏洞）、強制 `FuelExtractor >= 1` 與建築上限 `Lv.10`、採礦截斷 `min(gameTime, paidUntil)` 且鎖定開採等級防回溯、精煉驗 `recipeId == 1`／`LINE_REFINING >= 1`／單次 session 消耗、修港池限靜默港且清帳。
- **E03 嚴格一地址一 Fleet、防劫持與交易座標門禁（`FleetRegistry` + `CombatRadar` + `MarketExchange`）**：
  - `FleetRegistry`：轉移同步更新 `ownerFleetId`（對方已有 fleet 則 revert）並清除 `towSessions`；停泊未過期禁止 `markDerelict`；`emergencySelfRepair` 支援 `durabilityBps < 2000`（1%–19%）。
  - `CombatRadar`：`CombatEngine` 啟用時禁止舊 `executeAttack` 疊加 80% 掠奪；`completeTow` 限艦主本人呼叫。
  - `MarketExchange`：落實 K 裁定 #3（跨星區需雙方停泊；直接 P2P 需非星球同座標；全面禁自買自賣）。
- **E04 硬門檻回歸與位元組瘦身**：所有核心合約（含 `FleetRegistry`、`PlanetManager`）於 `via_ir = false` 嚴格 `< 16,384 B`；全量 Foundry + 前端整合 + 雙帳號 E2E 測試全綠。

### Wave 2（P1 — 新模組合約，各嚴格 `< 16,384 B`）
- **E05 質押採礦歸建與回復消耗品（`MiningStakeManager` + `ItemConsumables`）**：船 NFT 質押採礦、對質押星主付燃料費歸建（歸建後始計入戰鬥與掠奪快照）；護盾／耐久回復道具。
- **E06 裝備槽、遠古裝備 NFT、藍圖、廢棄星站與 NFT 二級市場（`EquipmentAndStations` + `AssetMarketplace`）**：
  - 裝備槽綁船 NFT + 一般設備耗資源回復；
  - 遠古裝備 NFT（小幅乘法加成、限量首賣、戰敗機率掠奪掉落、廢棄星站產出）；
  - 特殊船藍圖（燒圖紙換船）＋廢棄星站探索（綁 `DrandQuicknetBeacon`）；
  - 船／星球／裝備二級市場（只抽遊戲內市場稅、不設版稅）與穩定 `tokenURI` 託管接口。
