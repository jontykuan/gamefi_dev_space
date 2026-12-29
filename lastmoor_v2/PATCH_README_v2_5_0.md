# Lastmoor v2.5.0 Full Upgrade Patch（17 項設計裁定完整實裝）

> **致 MUSE 稽核團隊**：本補丁為 v2.5.0 全量升級包（合約 + 前端 + 測試），已於本地 Foundry 跑完 **8/8 測試套件、50/50 PASS**，前端全模組通過 `node --check` 與回歸檢查，並完整保留 `zk-wasm-worker.mjs`、`eth_requestAccounts` fallback、`LIVE_READONLY` 唯讀模式、`promotePendingFleetSecret` 雙槽晉升與 `vite ^6.0.0`。
>
> **部署注意**：本版包含合約規則與新狀態欄位（GM 權限、寂靜港單艦派遣、10 次全星域免費躍遷、單步拖曳信標、35% 探索權重），請於 Base Sepolia 測試網執行全新部署（依 K 裁定 A1 接受清檔重部）並同步更新 `deployments/84532.json`。

---

## 一、17 項設計裁定（K 2026-12-29）實裝對照

| # | 項目 | 實裝位置 | 說明 |
|---|---|---|---|
| 1 | 全面移除區塊鏈概念 | `index.html`, `app.mjs`, `v234-client.mjs` | 玩家介面移除合約名、錢包、鑄造、質押、Salt、epoch、WC、RPC、ABI 等工程詞，改為純遊戲語彙 |
| 2 | 寂靜港派遣取代維修池 | `FuelEconomy.sol`, `NavigationEngine.sol`, `app.mjs`, `v234-client.mjs` | 單艦派遣進寂靜港挖 FUEL（`120 FUEL/hr`），召回／結算自動入帳；主艦派遣中阻斷艦隊空間躍遷 |
| 3 | 空間躍遷用語統一 | `index.html`, `app.mjs` | 「發起座標航行」→「進入空間躍遷」；「完成航行」→「離開空間躍遷」 |
| 4 | 貨艙即錢包（前端整合） | `app.mjs` | 依 A3 裁定：底層合約維持錢包與可掠奪貨艙分離，前端整合顯示並隱藏手動裝卸（僅工程模式可見） |
| 5 | 拖曳信標道具化（單步立即拖回） | `CombatRadar.sol`, `app.mjs` | `activateTowBeacon` 改為單步立即拖回寂靜港並解除艦隊鎖定，不再拆三步操作 |
| 6 | 精煉條件顯示 | `app.mjs` | 無艦載精煉模組之艦隊明確提示僅可於停泊星球時使用星球精煉廠 |
| 7 | 星主與一般玩家選項分離 | `app.mjs` | 非星主隱藏「設施建設」升級表單與「星主管理」稅率設定，避免無效操作 |
| 8 | 偵測／戰鬥 5 步驟引導 | `app.mjs` | 改為 `1.掃描 → 2.挑戰 → 3.排陣 → 4.揭示 → 5.結算` 循序精靈，不再平行展開 |
| 9 | 系統頁正式／測試分離 | `app.mjs` | 預設僅顯示正式帳號登入與同步；工程診斷、QA 模擬與交易鎖恢復藏於「開啟工程／測試介面」（或 `?dev=1`） |
| 10 | GM 地址權限 | `WorldCore.sol`, `v234-client.mjs`, `app.mjs` | `WorldCore` 新增 `gm`（建構時設為 `owner`，且 `isGM(addr)` 同時認 `owner` 與 `gm`），支援 `setGM(address)` |
| 11 | 艦隊座標保險箱 | `index.html`, `app.mjs` | 金庫改名「艦隊座標保險箱」，附完整用途說明、同步狀態、密碼來源顯示與 AES-256-GCM 備份匯出入 |
| 12 | 修復星圖艦體消失 | `app.mjs` | Canvas 主艦繪製檢查 `fImg.complete && fImg.naturalWidth > 0`，未載入時繪製高對比向量主艦箭頭與艦隊標記 |
| 13 | 新手流程引導 | `app.mjs` | 於艦隊編組與空間躍遷顯示新手指南：出門前先派遣挖 FUEL、10 次免費躍遷（≤64 格內外皆可）、首跳離港探星 |
| 14 | 航行方向星塵與速度級距 | `app.mjs` | 空間躍遷期間依 `(dx, dy)` 反向繪製三層速度級距星塵拖尾（巡航／高速／超距）與動態格線 |
| 15 | 按鈕用途說明與正式／測試標示 | `app.mjs` | 所有主要功能按鈕加上 `title` 用途說明，正式與工程／測試按鈕明確分離標示 |
| 16 | 反死局經濟調整（A2） | `FleetRegistry.sol`, `NavigationEngine.sol`, `app.mjs` | `INITIAL_FREE_DEPARTURES = 10`（單次 ≤64 格，**寂靜港內外皆適用**）；`weightNewPlanet` 2000 → **3500（35%）** |
| 17 | GM 全套救援指令 | 8 個核心合約 + `v234-client.mjs` + `app.mjs` | 補 FUEL、重置卡死座標、強制結算躍遷、退戰鬥保證金、撤星區／深空掛單、解採礦鎖、強制完成拖曳、強制召回派遣 |

---

## 二、給 MUSE 的變更檔案清單

### 智能合約（10 個 `src` + 1 個 `script` + 5 個 `test`）
- `contracts/script/DeployLastmoorV2.s.sol`：預設部署改為三個 Groth16 驗證器（`SpawnGroth16Verifier`、`MoveAbsGroth16Verifier`、`RadarEvadeGroth16Verifier`），新世界部署一步到位相容前端 256B Groth16 證明。
- `contracts/src/interfaces/ILastmoorV2.sol`：新增 `isGM`、`isFleetBlockedByPortDispatch`、`gmGrantFuel`、`gmResetFleetCoord`、`gmForceFinalizePendingMove`、`gmForceRefundBattle`、`gmForceCancelSectorOrder`、`gmForceCancelDeepSpaceOrder`、`gmForceUnstakeShip`、`gmForceCompleteTow`、`gmForceRecallPortDispatch`、`dispatchShipToPort`、`settlePortDispatch`、`recallShipFromPort`、`pendingPortDispatchFuel` 等介面。
- `contracts/src/WorldCore.sol`：新增 `gm` 狀態、`setGM(address)`、`isGM(address)`。
- `contracts/src/FleetRegistry.sol`：`INITIAL_FREE_DEPARTURES = 10`；新增 `gmResetFleetCoord(fleetId, newCoordHash, newSectorId)`。
- `contracts/src/NavigationEngine.sol`：免費躍遷放寬為寂靜港內外皆適用（≤64 格）；`weightNewPlanet = 3500`；新增主艦寂靜港派遣阻斷檢查；新增 `gmForceFinalizePendingMove(fleetId)`。
- `contracts/src/FuelEconomy.sol`：新增寂靜港單艦派遣（`dispatchShipToPort`、`settlePortDispatch`、`recallShipFromPort`、`isFleetBlockedByPortDispatch`、`pendingPortDispatchFuel`、`gmForceRecallPortDispatch`），每小時自動累算 `120e18` FUEL。
- `contracts/src/ResourceVault.sol`：新增 `gmGrantFuel(to, amount)`。
- `contracts/src/CombatEngine.sol`：新增 `gmForceRefundBattle(challengeId)`（退還保證金並解鎖艦隻與雷達）。
- `contracts/src/CombatRadar.sol`：`activateTowBeacon` 改為單步立即拖回；新增 `gmForceCompleteTow(fleetId)`。
- `contracts/src/MarketExchange.sol`：新增 `gmForceCancelSectorOrder(orderId)` 與 `gmForceCancelDeepSpaceOrder(orderId)`。
- `contracts/src/MiningStakeManager.sol`：新增 `gmForceUnstakeShip(shipId)`。
- 測試檔案：
  - 新增 `contracts/test/LastmoorV25GMAndRules.t.sol`（3 個完整測試涵蓋 GM、10 次免費躍遷、35% 探索權重、寂靜港派遣與主艦阻斷、全套 GM 救援與權限拒絕測試）。
  - 更新 `LastmoorV23Economy.t.sol`、`LastmoorV2Adversarial.t.sol`、`LastmoorV2Phase1.t.sol`、`LastmoorV22Combat.t.sol` 配合 v2.5.0 規則。

### 前端（5 個檔案）
- `client_tauri/web/src/v234-client.mjs`：新增 18 個經 `cast sig` 逐一驗證之 v2.5.0 selector、11 個 `send*` 呼叫函式、以及 `fetchLiveWorldState` 的 `isGM`／`fleetBlockedByPortDispatch`／每艦派遣狀態同步。
- `client_tauri/web/app.mjs`：實裝全部 17 項 UI／UX 與 GM 救援控制台，保留全部既有防回歸修復。
- `client_tauri/web/index.html`：全面去 Web3 遊戲化用語。
- `client_tauri/web/package.json`：版號升至 `2.5.0`（保留 `vite ^6.0.0`）。
- `client_tauri/web/src/zk-wasm-worker.mjs`：完整隨包附帶。

---

## 三、本地驗收紀錄
- **Foundry**：`forge test --summary` — **8/8 套件，50/50 PASS（0 failed, 0 skipped）**。
- **JS 語法與回歸**：`node --check` 4 個核心模組全數通過；18 個 v2.5.0 4-byte selector 與 `cast sig` 逐位元組核對一致；`eth_requestAccounts`、`LIVE_READONLY`、`promotePendingFleetSecret`、`zk-wasm-worker.mjs` 零回歸。
