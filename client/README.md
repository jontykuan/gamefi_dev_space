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
