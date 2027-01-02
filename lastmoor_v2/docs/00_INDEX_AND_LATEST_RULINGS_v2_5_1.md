# Lastmoor（最後錨點）PRD 與開發筆記總索引（v2.5.1）

> **整理日期**：2027-01-02  
> **目標儲存庫**：`https://github.com/jontykuan/gamefi_dev_space`  
> **目前基線版本**：Lastmoor v2.5.1（Base Sepolia `84532` 主鏈路實測通過；Foundry `8/8` 測試套件、`51/51` 全部 PASS）

---

## 一、檔案目錄結構（共 27 份文件）

### 根目錄
- `00_INDEX_AND_LATEST_RULINGS_v2_5_1.md` — 本總索引、世界觀定稿詞彙表、已否決機制清單、v2.5.0–v2.5.1 設計裁定與推送指南
- `README.md` — 專案主說明文件

### `01_PRDs/`（核心 PRD 與 UI/美術規範，7 份）
1. `lastmoor_v2_1_prd.md` — Lastmoor v2.1 核心架構與 ZK 移動/探索 PRD
2. `lastmoor_v2_2_prd.md` — Lastmoor v2.2 戰鬥、偵測、聯盟與託管 PRD
3. `lastmoor_v2_2_frontend_prd.md` — Lastmoor v2.2 前端架構與互動規格
4. `lastmoor_v2_2_art_ui_prd.md` — Lastmoor v2.2 美術與 UI 設計規格
5. `lastmoor_v2_3_economy_prd.md` — Lastmoor v2.3 經濟系統與寂靜港反女巫（§4）PRD
6. `lastmoor_v2_3_uiux_spec_final.md` — Lastmoor v2.3 / v4.1 封版 UI/UX 最終規格
7. `ART_REFERENCE_STANDARDS.md` — 美術參考標準與視覺規範

### `02_ADRs/`（架構決策紀錄 / Goldfish 審查修訂，6 份）
1. `ADR-001-goldfish-amendments.md` — v2.1 基礎修訂
2. `ADR-002-v2-2-combat-goldfish.md` — v2.2 戰鬥與保證金修訂
3. `ADR-003-v2-2-frontend-goldfish.md` — v2.2 前端架構修訂
4. `ADR-004-v2-3-economy-goldfish.md` — v2.3 經濟模型修訂
5. `ADR-005-v2-3-wave2-goldfish.md` — v2.3 第二波修訂
6. `ADR-006-v2-3-1-goldfish.md` — v2.3.1 安全性與硬化修訂

### `03_Work_Orders/`（工程工單，4 份）
1. `WORK_ORDERS_V2_2.md` — v2.2 合約工程工單
2. `WORK_ORDERS_FRONTEND_V2_2.md` — v2.2 前端工程工單
3. `WORK_ORDERS_V2_3_ECONOMY.md` — v2.3 經濟合約工單
4. `WORK_ORDERS_V2_3_1_HARDENING.md` — v2.3.1 硬化與補丁工單

### `04_Checklists_and_Worklog/`（開發日誌與部署檢查表，4 份）
1. `WORKLOG.md` — 專案工程開發日誌
2. `PRE_DEPLOY_CHECKLIST.md` — 上鏈前檢查清單
3. `BASE_SEPOLIA_BETA_CHECKLIST.md` — Base Sepolia 測試網 Beta 驗收清單
4. `MUSE_HANDOVER_CHECKLIST.md` — 前端/視覺交接檢查清單

### `05_Patch_Notes/`（版本更新與實測修補紀錄，4 份）
1. `PATCH_README_v2_4_1.md` — v2.4.1 修補說明
2. `PATCH_README_v2_4_2.md` — v2.4.2 修補說明
3. `PATCH_README_v2_5_0.md` — v2.5.0 完整升級包（17 項設計裁定 + Groth16 預設部署）
4. `PATCH_README_v2_5_1.md` — v2.5.1 熱修包（寂靜港 `#0` 停泊介面修復 + PRD §4 反女巫校正）

---

## 二、世界觀與定稿詞彙表（2026-12-18 定案）

- **專案名稱**：**最後錨點 / Lastmoor**（棄用舊稱：Project Aether、以太計畫、星泊）
- **空間地點**：
  - **寂靜港 / Silentport**：公有安全港（Planet `#0`，不可私占、免呼叫 `dock`，直接透過派遣介面進港）
  - **遺棄地 / The Scuttle**：淘汰/封存區域
  - **深空 / Deep Space**：主要探索與隱匿航行區域
  - **公開星球 / Public Planet**、**隱藏星球 / Hidden Planet**
- **核心資產與資源**：
  - `PlanetDeedNFT`（星球開發特許狀）、`PlanetNFT`（星球）
  - `FUEL`（燃料）、`FOLD-X / Y / Z`（三軸折疊倍率）
  - 基礎礦物：**矽鐵**、**振晶**、**海克斯鋼**
- **艦船與狀態詞彙**：
  - **開拓者號（Pioneer）**、**靜默模式（Stealth Mode）**
  - **結構折損**（`maxHp` 衰減）、**停機封存（Mothballed）**、**遠程結算（`PaymentEscrow`）**
- **去區塊鏈化介面原則（v2.5.0 裁定）**：
  - 玩家正式介面全面移除合約名、錢包、鑄造、質押、Salt、epoch 等區塊鏈術語，統一改為遊戲化用語（如「進入空間躍遷 / 離開空間躍遷」、「艦隊座標保險箱」、「寂靜港派遣」）。

---

## 三、已明確否決的機制（設計紅線，2026-12-18 ~ 12-21）

以下機制經設計審查明確否決，後續版本不得重新引入：
- `fakeTrade` 標記
- 鏈上護航、保險、聲譽系統
- 治理權重機制
- 踢出泊位（kicking berths）
- 出生加成超過 `80%`
- 造船成本折扣
- 系統兜底承保（system underwriting）
- 移除主星高稅率設計
- 新手必出星球保底（guaranteed tutorial planet spawns）
- `abandonFleet` 帳號級負債

---

## 四、技術與密碼學不變量（Invariants）

- **合約大小與編譯器**：所有 V2 業務合約編譯後 bytecode 皆 `< 16,384 B`（`Solc 0.8.39`，`via_ir = false`，`evm_version = "osaka"`，`optimizer_runs = 200`）。
- **零知識證明（Groth16）**：256-byte Groth16 證明，較舊版驗證器降低約 14 倍 Gas（`Spawn` ~222k / `MoveAbs` ~236k / `RadarEvade` ~250k）；`DeployLastmoorV2.s.sol` 自 v2.5.0 起預設部署 `SpawnGroth16Verifier`、`MoveAbsGroth16Verifier`、`RadarEvadeGroth16Verifier`。
- **座標保險箱**：瀏覽器端 WebCrypto `AES-256-GCM` + `PBKDF2` 雙槽位（`active` / `pending`）加密儲存，支援密碼來源顯示與獨立設定頁。
- **雜湊一致性**：鏈上 `Poseidon2Hasher`（`4,301 B`）與 Noir / BN254 電路位元級完全一致。

---

## 五、v2.5.0 ~ v2.5.1 最新裁定與實測紀錄（2026-12-29）

### v2.5.0（17 項 K 設計裁定落地）
1. 全面去區塊鏈用語，正式介面遊戲化。
2. 港口維修池改為**寂靜港派遣**：單艦派遣進港挖 FUEL，主艦派遣時艦隊不可移動，補貼自動結算。
3. 航行用語統一為「進入空間躍遷 / 離開空間躍遷」。
4. 貨艙即錢包：裝入/卸回自動化並合一顯示。
5. 拖曳信標道具化：預設回歸座標，一步啟動即拖回。
6. 精煉依條件顯示：無精煉模組艦隊僅能於星球精煉。
7. 星域分離星主專屬與一般玩家選項。
8. 偵測/戰鬥 5 步驟引導（掃描 → 挑戰 → 排陣 → 揭示 → 結算）。
9. 系統頁分離正式功能與工程/測試介面。
10. 主地址設為 GM，新增完整 GM 救援權限（補 FUEL、重置艦隊座標、強制結算 `pendingMove` / 拖曳、退戰鬥保證金、解除採礦/派遣/市場託管鎖）。
11. 金庫改名「艦隊座標保險箱」，新增獨立設定頁、用途說明與密碼來源可見。
12. 修復星圖船艦圖示消失問題（含主艦向量繪製 fallback）。
13. 新手流程加入出門前先派遣挖 FUEL 引導。
14. 航行底圖星場依方向與速度級距動態反應。
15. 各功能按鈕補齊用途說明與正式/測試標示。
16. 經濟死局保底：10 次免費躍遷（半徑 `<= 64` 格，不限方向）+ 探索開星權重提升至 `35%`。
17. `DeployLastmoorV2.s.sol` 預設切換為三個 Groth16 驗證器。

### Base Sepolia（`84532`）實測結果
- `mintPioneer` → GM 補發 FUEL → 寂靜港派遣 → 自動結算全鏈路實測通過（實測 8 分鐘 FUEL `500 → 516`，符合 `120 FUEL/hr` 上限）。

### v2.5.1 熱修（PRD §4 反女巫校正 + 寂靜港停泊介面修復）
- **前端修復**：寂靜港（`#0`）屬公有安全港，不呼叫 `PlanetManager.dock`；星域列表顯示 `[公有安全港]` 並提供「前往派遣」導引。
- **反女巫校正（對齊 PRD §4 選項 A + H03 #4）**：
  - `FuelEconomy.sol` 的 `dispatchShipToPort` 強制檢查 `ShipRegistry.ownerOf` 擁有權與鎖定狀態。
  - 全服 O(1) 累計池：`HOURLY_PORT_REPAIR_POOL = 1_000e18 / hr`，隨參與人數自動稀釋。
  - 帳號存活階梯權重：`100 / 50 / 20`（錨定於 `firstSeenAt`）。
  - T1 艦隊終身補貼上限：`T1_LIFETIME_PORT_REPAIR_CAP = 5_000e18`（綁定 `fleetId`）。
- **自動化驗證**：Foundry `8/8` 測試套件、`51/51` 全部 PASS（含新增 `test_V251_PortDispatch_AntiSybil_PoolDilution_AgeWeight_T1Cap_Ownership`）。

---

## 六、推送至 GitHub（`jontykuan/gamefi_dev_space`）操作指令

因雲端沙盒環境未掛載您的 GitHub 推送憑證，請下載本壓縮檔後於本機執行：

```bash
git clone https://github.com/jontykuan/gamefi_dev_space.git
cd gamefi_dev_space

# 解壓縮至 repo 內的 lastmoor_docs/ 資料夾（或直接解壓於根目錄）
unzip /path/to/lastmoor_prd_and_notes_v2_5_1.zip -d .

git add lastmoor_docs_archive/
git commit -m "docs(lastmoor): archive v2.1-v2.5.1 PRDs, ADRs, work orders, checklists, and patch notes"
git push origin main
```
