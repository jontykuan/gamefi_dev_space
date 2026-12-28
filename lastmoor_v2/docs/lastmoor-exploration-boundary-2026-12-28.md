# Lastmoor 探索邊界報告（2026-12-28，荷姆實測）

給 NEON 修復用。基準 branch `lastmoor-v2-3-11`，HEAD `255a961`。合約已部署 Base Sepolia（84532）WorldCore `0x0E2DFf1db6F461F8A16562229425A6c983Ee2f39`，gate PASS。v2.3.13 補丁已套用（`ae3f2c0`）＋ vite worker format（`c4bc460`）＋ RPC 唯讀模式（`d5af418`）＋ EIP-1193 eth_requestAccounts fallback（`255a961`）。

## 已成立（實機證據）

1. Tauri 桌面版 build＋開啟正常，DEMO 六頁籤可操作，金庫 delegate 地址推導正確。
2. 桌面唯讀 LIVE：RPC（publicnode）＋手填帳號，LIVE #84532、Poseidon2 H1 VERIFIED、FUEL/GT 為鏈上真值。
3. 瀏覽器版 LIVE：Phantom EIP-1193 連線成功（需 eth_requestAccounts fallback，已修），Poseidon2 VERIFIED。
4. move_abs WASM 證明：bb.js 6.1.0＋noir_js 1.0.0，Node 實跑 proof 7,616 bytes／415 ms，本地 verifyProof 通過，Foundry 呼叫 MoveAbsVerifier.verify PASS。
5. TxLock PROVING 前置分離、建置自動化（prepare script、bundle.icon、externalBin 移除）經稽核成立。

## 斷鏈（需修）

### B1. 新玩家出生路徑整條不存在（最重）
- 現象：LIVE 連線後 Fleet #0、艦隻 0 艘，艦隊頁只有「此帳號目前尚未持有任何鏈上艦隻」與待船廠解鎖的藍圖，無 spawn／建立 fleet 入口。
- 邊界：前端 app.mjs／v234-client.mjs 無 spawn 呼叫；合約介面 ILastmoorV2.sol 只有 `spawnDerelictStation`，無 mintFleet／createFleet 類函數；`circuits/spawn/` 電路存在但無呼叫端。不是 UI 沒接，是出生路徑未實作或入口不在前端可見範圍。
- 影響：initiateMove 閉環、單人全鏈路、封測全部卡在此。請確認 fleet 建立的設計入口（合約函數名、是否需 spawn ZK 證明、開拓者號發放方式）並接線前端。

### B2. spawn／radar_evade WASM 未接線（1/3）
- worker 通用、電路 JSON 已同步，但無 input builder 與呼叫端，僅 move_abs 接線。與 B1 一併處理。

### B3. demo fixture 混 live 畫面
- LIVE 連線後星圖仍顯示 DEMO 星球標籤（寂靜港 Silentport、離子風暴帶 I-04、遺棄殘骸艦 #77 等）與左側星球清單。live 狀態應清除或標示 demo 資料。

## 未測（待條件）

- WalletConnect 掃碼：Reown dashboard 維護中（2026-12-28），無 Project ID。adapter 邏輯稽核成立（optionalChains、4902 切鏈、session restore），Phantom 握手與 QR modal 在 WebView2 顯示未測。metadata url `lastmoor.app` 為假網域。
- WebView2 內 WASM 證明耗時未測（Node 415 ms；單執行緒 fallback 可能較慢，TxLock PROVING 上限 120 s）。
- MSI 安裝檔產出與安裝待 K 確認。
- 視窗最大化偶發原尺寸留黑邊（重開即正常）：CSS 100vw/100vh、canvas resize 監聽、resizable=true 皆正常，疑 WebView2 最大化 viewport 未更新，偶發未重現。

## 其他未定（K 裁定）

Drand relayer operator、星權總量、空投額、Clerk 定位、8³ 星區／spawn 熵、逃逸窗口公式。tauri.conf.json version 仍 2.3.12 未 bump。
