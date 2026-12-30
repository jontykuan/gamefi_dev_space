# Lastmoor v2.5.1 Hotfix Patch（防女巫對齊 PRD §4 + 寂靜港 dock 修復）

> **致 MUSE / NEON**：本熱修補丁為最小範圍增量包（僅 4 個程式碼檔），可在現有 v2.5.0 上直接套用。合約端僅修改 `FuelEconomy.sol`，可透過 `WorldCore.pause() → setModule(FUEL_ECONOMY, newFuelEconomy) → unpause()` 熱替換（免清檔、免重部整個世界）。

## 變更摘要

1. **`contracts/src/FuelEconomy.sol`（對齊 PRD §4 反女巫方案 A ＋ H03 #4）**
   - **艦隻歸屬與鎖定驗證**：`dispatchShipToPort(shipId, isFlagship)` 強制驗證 `IShipRegistry.ownerOf(shipId) == msg.sender`、非採礦質押中且非戰鬥鎖定中；且艦隊不得為 `STATUS_DERELICT`。
   - **全服固定小時池 O(1) 累積器**：沿用 `HOURLY_PORT_REPAIR_POOL = 1,000 FUEL/hr` 全服總池上限。人少時單艦依存活權重封頂（`0–7天=120`、`8–14天=60`、`15天+=24 FUEL/hr`），人多或女巫湧入時按總權重自動稀釋，全服總鑄造量嚴格 ≤ `1,000 FUEL/hr`；前端「召回／結算自動入帳」體驗與 4-byte ABI 完全不變。
   - **T1 終生上限**：補回 `T1_LIFETIME_PORT_REPAIR_CAP = 5,000 FUEL`（綁 `fleetId`，並驗 `f.owner == d.owner` 杜絕轉移雙領）。
2. **`contracts/test/LastmoorV25GMAndRules.t.sol`**
   - 新增 `test_V251_PortDispatch_AntiSybil_PoolDilution_AgeWeight_T1Cap_Ownership`：實證跨帳號 `shipId` revert、20 帳號同時派遣全服合計嚴格等於 `1,000 FUEL/hr`、15 天後權重降至 `20`（`24 FUEL/hr`）、T1 終生領滿 `5,000 FUEL` 後後續產出歸零。
   - 全套件 Foundry 驗證：**8/8 測試套件，51/51 PASS**。
3. **`client_tauri/web/app.mjs` & `package.json`（`2.5.1`）**
   - 修復 `renderSectorPlanets`：寂靜港（`p.id === 0 / isHub`）不再顯示會必 revert 的 `PlanetManager.dock`「停泊」按鈕，改為顯示 `[公有安全港]` 與「前往派遣」按鈕；其他已探星球僅於 `dist === 0` 時啟用「停泊」。
