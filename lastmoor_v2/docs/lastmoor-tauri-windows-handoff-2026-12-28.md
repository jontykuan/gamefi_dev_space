# Lastmoor Tauri Windows 版 — 問題與處理經過交接（2026-12-28）

給 NEON：以下為荷姆（Muse）與 K 在 2026-12-28 下午把 Lastmoor v2.3.11 前端＋v2.3.9 合約在 Windows（公司 Dell Latitude 5440）跑起來的完整經過。錯誤重試過程省略，只留問題、根因、已採取的處置與未解項。

## 背景

- Repo：`jontykuan/gamefi_dev_space`，branch `lastmoor-v2-3-11`（main 未動）。K 的 clone：`D:\cykuan\app\gamefi_dev_space`。
- 合約已部署 Base Sepolia（84532）：WorldCore `0x0E2DFf1db6F461F8A16562229425A6c983Ee2f39`，18 模組，post-deploy gate PASS（18/18、Poseidon2 H1 OK、paused=false）。部署由 K 持 keystore 在 Dell 親自廣播。
- 前端：`lastmoor_v2/client_tauri/`（Tauri 2 + Vite + 原生 JS app.mjs），v2.3.11 RC 經四輪紅隊複驗可上 Base Sepolia，前提是 Tauri initiateMove 實機閉環未測。

## 已解決的問題（依發生順序）

1. **Windows 保留名 `aux`**：前端資產路徑 `vfx/aux/` 在 Windows 無法 checkout。處置：改名 `auxiliary` 並同步引用（commit `f86fc41`）。
2. **k256 不存在的 feature**：Cargo.toml 寫了 `keccak256` feature（k256 無此 feature），且 delegate 地址推導誤用 SHA3-256。處置：移除 feature、改用 sha3 crate 的 Keccak256（commit `a9762ec`）。實機驗證：金庫委託頁 delegate 地址正確推導。
3. **MSVC 工具鏈缺失**：Dell 有 BuildTools 17.14.47 但未勾 VCTools 工作負載；winget 安裝失敗（退出碼 1）、vswhere 空輸出誤導。處置：圖形介面「修改」勾選 C++ 工作負載，MSVC 14.44.35207。
4. **bb sidecar 不存在**：`src-tauri/binaries/bb-x86_64-pc-windows-msvc.exe` 缺失。Barretenberg bb 官方只出 Linux/macOS 二進位（bbup、GitHub release、npm 皆無 Windows 版）。處置（暫時）：放佔位 exe 讓 build 通過；ZK 證明 fail-closed、移動功能不可用。**未解，見下。**
5. **電路產物目錄缺失**：tauri.conf.json resources 指向 `resources/circuits/*` 但目錄不存在。處置：複製三個電路 JSON（move_abs/spawn/radar_evade 的 target/*.json）進 `src-tauri/resources/circuits/`。注意：此複製是手動步驟，未進 repo、未自動化，換機 build 會再踩。
6. **app 圖示缺失**：`icons/icon.ico` 不存在，tauri-build 失敗。處置：`cargo tauri icon` 用現有 emblem PNG 生成。後續 MSI 打包仍報 `Couldn't find a .ico icon`，app 本體 exe 已產出，改用 `cargo tauri build --no-bundle` 繞過。**MSI 打包未解。**
7. **Tauri command 巨集重複定義（E0255）**：六個 `#[tauri::command]` 定義在 lib.rs 根模組、generate_handler 也在同模組，`__cmd__*` 巨集重複匯入。處置：六個 command 移入 `mod commands { use super::*; ... }`，handler 改 `commands::xxx`（commit `4eda363`）。註：先試 `crate::` 路徑反而觸發 macro_expanded_macro_exports deny，已廢棄。
8. **manifest 找不到（MANIFEST_NOT_FOUND_FOR_CHAIN_84532）**：部署 manifest 放在 `web/deployments/84532.json`，Vite 不複製進 dist。處置：移到 `web/public/deployments/84532.json`（commit `fc020de`）。前端 fail-closed 正確擋下連線（不跨鏈 fallback），行為正確。
9. **RPC 401**：`https://sepolia.base.org` 在 K 的公司網路回 401（荷姆環境測 200，疑公司代理）。處置：改用 `https://base-sepolia-rpc.publicnode.com`，連通。

## 未解問題（需要 NEON 處理或給方案）

### A. LIVE 連線無 signer（當前卡點）

- 現象：RPC 連通後前端拋 `NO_SIGNER_ACCOUNT_AVAILABLE`。`connectProvider` 要求 `eth_accounts` 有帳號；純 JSON-RPC provider 沒有帳號。Tauri WebView 內也沒有 `window.ethereum` 錢包外掛，所以 LIVE 路徑目前只有瀏覽器版能走，桌面版進不了 LIVE。
- K 已選定方向：**WalletConnect 掃碼**（手機 Phantom 簽名），不用本機 keystore 持鑰、不用唯讀模式。
- 已實作（commit `0a68312`）：系統頁新增「WalletConnect 掃碼」按鈕，動態 import `@walletconnect/ethereum-provider`（已加進 web/package.json dependencies ^2.17.0），`EthereumProvider.init({ projectId, chains: [84532], showQrModal: true, rpcMap })` 後 `enable()`，再走既有 `connectProvider(wc, ...)`。Project ID 第一次按鈕時 prompt 輸入、存 localStorage。
- 卡點：**Reown dashboard 維護中**（2026-12-28 16:39 K 截圖：The Reown dashboard is under maintenance），拿不到 Project ID，無法實測。
- 待驗證：WC provider 的 `request`/`on` 介面與既有 connectProvider（含 chainChanged/accountsChanged 監聽、refreshLiveChainState、交易送出路徑）是否完全相容；QR modal 在 Tauri WebView 內是否正常顯示；Phantom 對 Base Sepolia（84532）的 WC 支援與切鏈行為；session 持久化（重開 app 是否要重掃）。

### B. bb Windows 證明路徑

- Barretenberg 無 Windows 二進位，sidecar 目前是佔位 exe，ZK 證明（spawn/move_abs/radar_evade）在 Windows 桌面版不可用，initiateMove 實機閉環未測——這是 v2.3.11 上架前提的唯一未測核心路徑。
- 候選方案（未定案）：(1) WSL 跑 Linux bb、sidecar 改呼叫 wsl 橋接；(2) bb.js WASM 在 WebView/Node 內證明；(3) 其他。需評估證明耗時（前端 execute 有 60 秒上限含證明時間，逾時鎖 BROADCAST_UNKNOWN 需人工解鎖）、打包體積、玩家安裝門檻（WSL 對一般玩家太重）。

### C. 建置自動化缺口

- 電路 JSON 複製、icon 生成、bb sidecar 放置都是手動步驟，未寫進 build script / CI；換一台 Windows 機器會依序重踩第 4、5、6 項。
- MSI 打包 `Couldn't find a .ico icon` 未解（icon 已生成但 bundler 找不到，疑 tauri.conf.json bundle icon 路徑未宣告）。

## 其他狀態

- App 本體可開、畫面正常、DEMO 模式完整（星圖、金庫委託、系統診斷頁皆可操作）；ABI 校驗 OK (37)、64 張美術資產載入。
- Drand relayer operator 未定案、未啟動。
- 單人全鏈路驗收、10 玩家封測未啟動。
- 推送紀律：branch `lastmoor-v2-3-11`，不進 main；每次推送經 K 明確同意。
