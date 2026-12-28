# Lastmoor v2.3.8 — Base Sepolia (84532) 測試網部署與運維手冊

## 已拍板規則與部署基準（2026-12-25 K 核定）
1. **目標測試網**：Base Sepolia（`chainId = 84532`）。
2. **戰鬥與掠奪規則**：維持現行實裝（護盾損傷不計入勝負／掠奪比例；戰鬥掠奪不含 FUEL 0%）。
3. **經濟參數**：先以現行 `FuelEconomy` 基準線開測，收集實測數據後調參。
4. **Drand Quicknet Relayer**：使用內建零依賴腳本 `scripts/drand-quicknet-relayer.mjs`。

---

## 一鍵部署與強制門禁流程

### Step 1：部署合約並自動執行門禁（18/18 模組 + Poseidon2 Noir H1）
```bash
export BASE_SEPOLIA_RPC_URL="https://sepolia.base.org"   # 建議改用付費/穩定 RPC
export DEPLOYER_PK="0x..."
# export BASESCAN_API_KEY="..."  # 選填：自動驗證合約源碼

bash scripts/deploy-base-sepolia.sh
```
腳本會依序執行：
1. `forge script script/DeployLastmoorV2.s.sol:DeployLastmoorV2 --broadcast --slow`
2. `node scripts/post-deploy-gate.mjs 84532 "$BASE_SEPOLIA_RPC_URL"`（由當次受信任 broadcast 直接產生 `deployments/84532.json` 與 `client_tauri/web/src/abi/index.mjs`，驗證 18/18 模組、Poseidon2 Noir H1 向量、17/17 ABI 簽章與 `paused == false`，產出 `deployments/84532.gate-report.json`）。

### Step 2：啟動 Drand Quicknet Relayer（探索事件與廢棄星站抽獎必備）
```bash
# 單次驗證（不花 gas）
node scripts/drand-quicknet-relayer.mjs --self-test
node scripts/drand-quicknet-relayer.mjs --round latest --dry-run

# 背景常駐監聽（每 15 秒檢查並補送最新 Quicknet 脈衝；已上鏈自動跳過）
export RPC_URL="$BASE_SEPOLIA_RPC_URL"
export RELAYER_PK="0x..."   # 建議使用與 Deployer 分離的少量 ETH 熱鑰
node scripts/drand-quicknet-relayer.mjs --chain 84532 --watch --interval 15000
```

### Step 3：本機 Tauri 桌面版編譯與開測煙霧驗證
1. 拉取 MUSE 修完 `client_tauri/src-tauri/src/lib.rs`（`Keccak-256` 推導 `radarDelegate` 地址＋清除舊錯誤紀錄）的 branch。
2. 放入目標 OS 的 `bb` 二進位檔後執行 `cargo tauri build`。
3. 連線 Base Sepolia（`84532`）跑通一次玩家完整閉環：`mintPioneer` → 加密金庫備份 → `move_abs`（自動輪換單次 CSPRNG Salt）→ `scanSector` → `challengeScannedTarget` → `commit` / `reveal` / `settle`。
