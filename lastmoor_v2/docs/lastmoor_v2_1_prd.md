# Lastmoor v2.1 核心架構與 PRD 變更規格書（SSOT）

> **修訂依據**：以 `lastmoor_v2_0_prd.md` 為基底，納入 Elephant-Goldfish Model（EGM）盲測與 Grill 拍板修訂。  
> **目標鏈**：Base L2（遵循 EIP-170 單合約 $< 24,576\text{ B}$ 上限，6 大核心業務合約目標單合約 $< 16,384\text{ B}$；3 份 Noir UltraHonk Verifier、`ResourceVault`、`DrandQuicknetBeacon` 獨立部署並於 `WorldCore.modules` 註冊）。

---

## 一、客戶端架構、帳號與基礎設施

* **PC 原生本機優先客戶端（Tauri v2）**：私密狀態 `(x, y, z, salt)` 與私人星圖存於本機加密 SQLite（移動前先寫入 `pending_moves` Write-Ahead 表，鏈上確認後才晉升為主狀態，防崩潰脫鉤）。
* **啟動驗證**：透過 **1 次 Multicall3** 核對 `chainId`、6 大核心合約＋外掛模組（`ResourceVault`、`DrandQuicknetBeacon`、3 份 ZK Verifier）之 `codehash`，以及 `WorldCore.modules` 實際指向位址。
* **本機證明 Sidecar**：封裝原生 Barretenberg（`bb`）執行檔，驗證 `spawn`、`move_abs`、`radar_evade` 單次證明時間 $< 2,000\text{ ms}$。
* **強制加密備份驗證**：以錢包衍生金鑰／使用者密語加密私密狀態；首次 `initiateMove` 離港前，必須對**非空且含有效艦隊紀錄**之金庫完成「匯出加密備份 → 驗算還原（比對 Poseidon2 雜湊一致）」才放行。
* **Clerk 帳號層與反女巫邊界（純 Web2）**：Clerk 負責登入、通知、暱稱與單一錢包綁定；反女巫偵測、幣流追查與封號（資產退還）**僅限 Web2 與官方客戶端層執行**，合約層不認識 Clerk、不設鏈上黑名單或管理員沒收後門。

---

## 二、空間模型、座標位寬與星區分層

* **座標空間鎖定（16-bit 無號整數）**：`x, y, z ∈ [0, 65535]`，中心偏移 `COORD_OFFSET = 32768`（$+2^{15}$）。三條 Noir 電路均強制約束 `x <= 65535 && y <= 65535 && z <= 65535`，杜絕高位元碰撞。
* **星區編碼**：固定 $8^3 = 512$ 格，`sx = x >> 3`（範圍 `0..8191`），`sectorId = (sx << 32) | (sy << 16) | sz`。
* **寂靜港主星區（`MAIN_SECTOR_ID`）**：中心點 `(32768, 32768, 32768)` 所在星區（`sx=sy=sz=4096`，`MAIN_SECTOR_ID = 17592454483968`）。主星區不生成其他星球且全域禁戰（`sectorId != MAIN_SECTOR_ID`）。
* **雜湊與情境綁定（BN254 Poseidon2）**：
  * `coordHash = poseidon2_permutation([x, y, z, salt])[0]`。
  * **`spawn.nr`**：公開輸入 `(coord_hash, main_sector_id, player, chain_id)`，強制 `salt != 0`，防止跨帳號／跨鏈重放與主星區 512 格窮舉。
  * **`move_abs.nr`**：公開輸入 `(old_coord_hash, new_coord_hash, new_sector_id, abs_dx, abs_dy, abs_dz, fleet_id, move_nonce)`，強制座標上界與 `(abs_dx + abs_dy + abs_dz) > 0`（以 `u64` 防溢位）。
  * **`radar_evade.nr`**：公開輸入 `(coord_hash, cx, cy, cz, radius_sq, challenge_id)`，距離平方改以 **`u128`** 運算杜絕 `u64` 溢位 DoS。

---

## 三、移動系統、三軸經濟與免費離港券

* **三軸幣現買現燒**：移動時直接支付 FUEL，依當下三軸 AMM 匯率現買對應軸幣並立即銷毀，零軸幣餘額帳本。
* **預設隱形**：抵達新 `coordHash` 即自然隱形；座標曝光後再次移動並更換隨機 `salt` 即恢復隱形。
* **免費離港券（保留載貨出港，僅限邊疆距離上限）**：
  * 僅在艦隊從 `MAIN_SECTOR_ID` 跨入深空時扣減次數，**完全不經過三軸池、不影響匯率**。
  * **允許攜帶主星修港所得貨艙出港**（不擋新手探索），但限制單次免費離港之總曼哈頓距離 $\le 64$ 格，防止免洗帳號零油費空降深空高價目標；並由 T1 船本身之小貨艙上限自然限制免費搬磚規模。

---

## 四、經濟模型、修港派工與反女巫設計

* **零 `bound` 雙帳本**：全經濟採單一自由資源帳本（`ResourceVault` ERC-1155：`FUEL=0`, `SILICON_IRON=1`, `RESONANCE_CRYSTAL=2`, `HEX_STEEL=3`, `TOW_BEACON=10`）。
* **寂靜港修港派工（Hourly Epoch）**：
  * 依 `gameTime() / 3600` 切分，每小時鎖定固定低額總獎池。
  * 階梯存活權重依 `age = gameTime() - fleet.firstSeenAt` 鎖定：`0–7 天 = 100`、`8–14 天 = 50`、`15 天以上 = 20`。
  * **T1 終生修港領取上限**：單艘免費 T1 設有終生修港領取上限（足以覆蓋新手啟動探索油料），兼顧新手前期體感與遏止靜止免洗號無限印鈔。
* **反女巫分層策略（v2.0 採方案 A）**：
  * 鏈上維持免費鑄造 T1（每地址限 1 艘），靠「固定低額小時池稀釋 ＋ T1 終生修港上限 ＋ 離港券 64 格上限 ＋ T1 小貨艙 ＋ T1 廢船不掉稀有素材 ＋ 雷達 `minTier` 濾波」經濟收斂；身分風控與幣流追查（封號並退還資產）由 Web2／Clerk 層執行。
  * *未來預備方案（Out of Scope for v2.0）*：若未來女巫規模惡化，可於後續版本納入可退還小額押金作為真玩家驗證門檻。
* **虛擬遊戲時鐘 `gameTime()`**：`paused ? pausedAt - totalPausedTime : block.timestamp - totalPausedTime`。維護暫停時所有遊戲計時凍結；**唯獨 `drand` 回合換算讀取真實 `block.timestamp`**。

---

## 五、探索系統、EIP-712 意圖與 Gas Escrow

* **逐意圖 EIP-712 授權**：`MoveExploreIntent` 嚴格綁定 `(chainId, deployment, account, fleetId, moveNonce, targetCoordHash, allowedSteps, maxFuelCost, maxGasPrice, maxEscrowWei, drandTargetOffset, deadline[gameTime])`。
* **防覆寫與所有權失效**：`pendingMoves[fleetId]` 進行中禁止覆寫；艦隊轉移嚴禁於 `MOVING` 狀態執行，轉移時強制遞增 `moveNonce` 並清空 `radarDelegate`。若所有權變更導致待結算意圖失效，Keeper 不可執行，原玩家可透過 `cancelStaleEscrow` 100% 領回 ETH。
* **無許可結算**：`completeMove`、`finalizeExplore`（接 `DrandQuicknetBeacon`）同筆交易實報實銷撥付 Keeper 並退還剩餘 ETH；`selfFinalize` 100% 退還 Escrow。

---

## 六、停泊、公開／非公開星球、採礦精煉與 14+14 廢棄

* **公開星球 vs 非公開星球**：
  * **公開星球**（寂靜港與公開船廠）：座標公開可查閱，採 `salt = 0`，鏈上儲存真實 BN254 Poseidon2 `zeroSaltCoordHash = poseidon2([x, y, z, 0])`。飛往公開星球即自然曝光。
  * **非公開星球**：座標不公開查閱，僅知曉對應 `(x, y, z, salt)` 之艦隊能對齊 `planet.coordHash` 並瞬發停泊。
* **純預繳停泊與狀態機**：
  * 支援主動 `undock(fleetId)`（結算採礦／精煉並釋放泊位）與到期無許可 `evict(fleetId)`。
  * 廢棄（`DERELICT`）或癱瘓（`DISABLED`）艦隊在 `undock`／`evict` 時**絕不可復活為 `ACTIVE`**；廢棄艦隊之泊位必須可無許可釋放，避免泊位磚化。
* **雙線開發與造船廠**：採礦（`startMining`／`settleMining`，即時結算 $\min(\text{應計}, \text{剩餘})$）、高級精煉（`startRefining`／`settleRefining`）、造船廠（`buildFleetAtShipyard` 建造 T2/T3）、鎖稅（`lockedTaxBps`/`lockedRefineTaxBps`）、星權轉移（OZ v5 `_update` 即時切帳）與 `getPlanetMarketSnapshot`。
* **14+14 廢棄託管**：滿 14 天 `markDerelict`（禁於 `MOVING` 狀態呼叫），滿 28 天惰性清理 ＋ `purgeExpired(limit)`。

---

## 七、交易系統（星區市場 ＋ 深空懸停 P2P）

* **星區市場**：同星區或通訊塔相鄰 6 星區（曼哈頓距離 $\le 1$）無害掛單與動態交易稅。
* **深空懸停 P2P**：深空未停泊（懸停）無法走星區通訊網，必須以座標交易；`createDeepSpaceOrder` 公開明文 `(x, y, z)` 並鎖定發起方為 `P2P_LOCKED`（記錄 `previousStatus`），接單方飛至相同 `coordHash` 完成交割。撤單或成交後恢復原耐久對應狀態（`durabilityBps < 2000 ? DISABLED : ACTIVE`，絕不復活癱瘓船），雙方須再移動換新 `salt` 恢復隱形。

---

## 八、雷達、空間鎖戰鬥、緊急自修與拖曳信標

* **主動聲納**：`scanSector` 公開掃描中心、1 區或 7 區（邊界座標 `0`/`8191` 嚴格去重且跳過 `MAIN_SECTOR_ID`）、`minTier` 濾波、隨機抽樣 $N$ 艘非停泊／非移動／非廢棄艦隊，**單一目標同時至多 1 筆活躍挑戰**（防疊加抽乾代理 Gas）。
* **空間鎖與開火**：超時未回 `respondRadarPing` 默認命中，但 `executeAttack` 必重驗目標非 `DOCKED`/`MOVING`/`DERELICT` 且 `coordHash == targetCoordHashSnapshot`（已移動或停泊則解除空間鎖）；戰敗掠奪 30% 貨艙，耐久歸零轉 `DISABLED`。
* **緊急自修**：`emergencySelfRepair` 嚴格限定 `status == DISABLED`，消耗 2 倍材料修至 `2000 bps` 恢復 `ACTIVE`（不得用來逃離 `DOCKED`/`P2P_LOCKED`/`MOVING`）。
* **拖曳信標（正常航速）**：移除 1/3 慢速設定，改以**正常航速**（依公開 `sectorId` 曼哈頓距離估算航時）拖回指定公開船廠或寂靜港；抵達執行 `completeTow` 後強制寫入真實 BN254 Poseidon2 `salt = 0` 目標座標雜湊（`SILENTPORT_SALT_ZERO_HASH` 或公開星球 `zeroSaltCoordHash`），確保拖回後可正常產出下一筆 `move_abs` 證明。
