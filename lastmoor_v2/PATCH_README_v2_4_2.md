# Lastmoor v2.4.2 — Base Sepolia Live Playtest Fixes (WO-1 ~ WO-4)

基於 2026-12-29 Base Sepolia (#84532) 實機測試回饋，完整修復四張工單，並補齊 `zk-wasm-worker.mjs` 與 `zk-prover.mjs` 協定對齊。

## 變更清單

1. **WO-1（P0：金庫密碼前置閘門＋雙槽 Active／Pending 加密密鑰）**
   - `client_tauri/web/src/fleet-secret-store.mjs`：新增獨立加密 `Pending` 槽位（`savePendingFleetSecretEncrypted` / `loadPendingFleetSecretEncrypted` / `promotePendingFleetSecret` / `clearPendingFleetSecret`），雙槽全程 AES-256-GCM + PBKDF2-SHA256 零明文。
   - `client_tauri/web/app.mjs`：
     - `mintPioneer` 與 `initiateMove` 改於產證／廣播**前**強制呼叫 `ensureVaultPassphrase()`，未輸入密碼直接阻斷，杜絕無密碼裸奔。
     - `initiateMove` 成功後僅將目標座標與新 Salt 寫入 `Pending` 槽位，**不再提早覆蓋 `Active` 槽位**（修正航行途中同步退回 `32772,32772,32772` 的缺陷）。
     - `refreshLiveChainState()` 於 `completeMove` / `selfFinalize` 更新鏈上 `coordHash` 後，自動偵測 `Pending` 槽位吻合並晉升為 `Active` 主密鑰，根除結算後 `SECRET-MISSING`。

2. **WO-2（P0：`pendingMoves` 鏈上讀取與 ETA／結算按鈕狀態機）**
   - `client_tauri/web/src/v234-client.mjs`：`fetchLiveWorldState()` 補讀 `NavigationEngine.pendingMoves(uint256)`（selector `0x7bb3b6ee`），回傳 `arrivalGameTime`、`moveCompleted`、`exploreFinalized`、`newCoordHash` 與 `active`。
   - `client_tauri/web/app.mjs`：頂部 HUD 與航行面板即時每秒倒數 ETA 與 `selfFinalize` 1 小時寬限期；未達 `arrivalGameTime` 鎖定「完成航行」，未滿寬限期鎖定「結算探索」，避免盲按 revert。

3. **WO-3（P1：座標輸入失焦修復＋快捷鍵隔離＋航行底圖動畫）**
   - `client_tauri/web/app.mjs`：
     - `navTx` / `navTy` / `navTz` 輸入事件改為局部更新 `#navDzBadge`、`#navDistVal`、`#navFuelVal`、`#navNoticeBox` 與按鈕狀態，不再重建整個工作卡 DOM（修正輸入失焦與數字鍵誤觸選單）。
     - `keydown` 監聽器額外排除 `Numpad*`、組合修飾鍵與 `closest("input, textarea, select, [contenteditable]")`。
     - 航行中於 Canvas 繪製流動航線、脈衝進度光點與即時 `TRANSIT ETA` 標記。

4. **WO-4（P1：免費出發規則對齊＋維修池 Epoch 自動化＋寂靜港新手引導）**
   - `client_tauri/web/src/v234-client.mjs`：補讀 `FuelEconomy.epochFleetWeight(uint64,uint256)`（`0x9a9c7fae`）與 `epochFleetClaimed(uint64,uint256)`（`0x83077c80`），回傳當前／上期維修池參與與可領狀態。
   - `client_tauri/web/app.mjs`：
     - `computeMoveFuelQuote()` 對齊合約規則：免費出發**僅限離開主星區 (`MAIN_SECTOR_ID`) 且距離 ≤ 64 格**；主星區內移動且 FUEL=0 於送單前直接提示阻斷。
     - 維修池領取期數自動帶入 `currentEpoch - 1`（不再預設 `0`），顯示本期編號、結算倒數與已參與狀態。
     - LIVE 模式保留公有主星區「寂靜港 Silentport」地標，並於艦隊總覽提供新手 2 步啟航引導（免費離港 ≤64 格／加入維修池領取起始 FUEL）。

5. **Worker 協定對齊（補齊 v2.4.1 漏檔）**
   - `client_tauri/web/src/zk-wasm-worker.mjs`：補入補丁包並同時相容 flat `{ id, circuitName, inputs, baseUrl }` 與 enveloped `{ id, type: "PROVE", payload }` 訊息格式，直接回傳 `{ id, ok: true, proofHex, publicInputs, elapsedMs, proofBytes }`。
