# Project Aether Client（T-402）

## 1. 鎖定版本與電路 Artifact
- **JS/WASM Prover**：`@noir-lang/noir_js@1.0.0` + `@aztec-foundation/bb.js@6.1.0`（`verifierTarget: 'evm'`）。禁止使用舊 scope `@aztec/bb.js`（v5 以下 transcript 規則與鏈上 `MoveVerifier.sol` 不相容）。
- **電路 Artifact**：`client/web/artifacts/move_circuit.json`，由 `circuits/move_circuit` 以 `nargo 1.0.0` 編譯產生，與 `contracts/src/verifier/MoveVerifier.sol` 同一 Verification Key 來源。電路改動後請執行：

```bash
cd client
npm install
npm run sync:circuit
npm run build:web
```

## 2. 公開輸入、座標 Salt 保存與時間戳對齊
- **10 個 Public Inputs** 嚴格對應 `GravityWaveRadar.buildMovePublicInputs`：`oldCoordHash`、`newCoordHash`、`sectorId`、`sectorMin`、`sectorMax`、`maxManhattan`、`speed`、`elapsedSec`、`oldNonce`、`newNonce`；其中 `oldCoordHash`、`sectorId`、`moveNonce`、`lastActionAt` 即時從鏈上 `FleetStateMachine.getFleetInfo` 讀取，不寫死範例值。
- **Salt 產生與保存**：新移動之 `newSalt` 由 `crypto.getRandomValues`（Web）或 `crypto.randomBytes`（CLI）隨機產生，僅於 `respondToPing` 上鏈成功後寫入瀏覽器 `localStorage`（key 為 `aether:fleet:<chainId>:<fsmAddress>:<fleetId>`）或 CLI `STATE_FILE`。**設計後果**：`coordHash = Poseidon2(x+2^31, y+2^31, z+2^31, salt)` 綁定隨機 `salt`，玩家若清除瀏覽器資料或遺失 `salt`，將無法證明舊座標（須謹慎備份）。
- **SRS 預載**：錢包／RPC 連線成功後立即於 Web Worker 執行 `Barretenberg.new` 與 `getVerificationKey({ verifierTarget: 'evm' })` 預載 SRS；就緒前送鏈按鈕維持停用。
- **時間戳對齊與單次重試**：產證以 `targetTs = cur_ts + 1` 推算 `elapsed_sec = targetTs - lastActionAt`，送出前再查一次最新區塊；若已過期則重產後再送，若上鏈因時間戳漂移 revert 則自動重產並重送 **1 次**，第二次仍失敗即停止並回報錯誤。

## 3. 星域探索與 drand Quicknet Relay
- **drand Quicknet 官方參數**：
  - Chain Hash：`52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971`
  - API 來源：`https://api.drand.sh/52db9ba70e0cc0f6eaf7803dd07447a1f5477735fd3f661792ba94600c84e971/info`（Genesis `1692803367`、Period `3` 秒）
- **簽名格式轉換（`client/src/drand.ts`）**：drand API 回傳 48-byte 壓縮 BLS12-381 G1 簽名，`DrandQuicknetBeacon.fulfillOrGet` 需 128-byte EIP-2537 未壓縮格式（64-byte `x` || 64-byte `y`，各自左補零至 64 bytes）。執行 `npm run test:drand` 可驗證 Round 1000 轉換結果與 `contracts/test/DrandQuicknetBeacon.t.sol` 逐位元組一致。
- **Keeper 離線補結算保險（`client/scripts/explore-keeper.ts`）**：玩家離線時可由 keeper 掃描未 `finalized` 的 `ChunkExploreStarted` 事件、向 `api.drand.sh` 取得對應 `targetRound` 簽名並代送 `finalizeExplore` 領取 `RELAY_REWARD`（10 FUEL）：

```bash
KEEPER_PRIVATE_KEY=0x... RPC_URL=https://sepolia.base.org npm run keeper:explore -- --once
```

## 4. 市場掛單與星球基建 Lv.0 引導
- 前端於 `placeOrder` 前先讀取 `PlanetInfra.infraLevel(planetId)` 與 `dailyQuotaLimit`；當星球為 `Lv.0`（每日配額上限 `0`）時，會封鎖直接掛單並提示星球主一鍵呼叫 `setInfraLevel(planetId, 1)`，同時將合約 revert 錯誤轉譯為中文說明。

## 5. 新手教學骨架（開拓者號引導）與多艦擴編
- **四步教學骨架**：前端控制台提供「領起始資源（`claimStarterPack`）→ 鑄造開拓者號 NFT（`mintPioneerShip`，自動計算 `Poseidon2` `coordHash` 並存本地 `localStorage`）→ 第一次探索（`exploreChunk` + `finalizeExplore`）→ 第一次隱匿／回應（`registerStealth` / `respondToPing`）」，每步皆含完成狀態判定與 `[STORY_PLACEHOLDER_STEP_*]` 劇情文案空位。
- **後續建艦**：開拓者號 NFT 限一地址終身鑄造一次（靈魂綁定不可轉移）；之後玩家可隨時呼叫 `FleetStateMachine.createFleetForSelf` 消耗 `FUEL`（提案值 `150 FUEL`，無數量上限）建立第二、第三支以上艦隊。
