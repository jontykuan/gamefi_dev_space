# Project Aether (`gamefi_dev_space`)

全鏈上暗黑森林策略與空間經濟遊戲開發工作區，依據 4 條平行軌道與 16 張工單建置骨架；各工單完成狀況以 GitHub Issues 的 DoD 為準。T-303 蒙地卡羅模擬延後至測試版完善後再寫，本倉庫不含 `sim/`。

## 目錄結構與工單對應

| 模組路徑 | 對應工單 | 說明 |
|---|---|---|
| `contracts/src/interfaces/` | T-001, T-101, T-103 | 鎖定 `IRandomnessBeacon`、`IFleetState`、`ICargoLedger` 三大核心介面 |
| `contracts/src/beacon/` | T-001 | `DrandQuicknetBeacon`（EIP-2537 BLS12-381 + Gas Cap 懶惰中繼）與 `LocalBlockhashBeacon` |
| `contracts/src/session/` | T-003 | `SessionKeyAccount`（**Session Key 雛形，非 ERC-4337**：未接 `EntryPoint`／bundler，僅驗證 `validUntil`、`maxFuelPerAction`、`maxTotalFuel`、`revoke`；真 4337 待玩法驗證後再投入） |
| `contracts/src/core/` | T-101, T-103 | `FleetStateMachine`、`FuelToken`、6 方向 `DirectionTokens`、`CargoLedger`（16 格 + `LootLocked`） |
| `contracts/src/libraries/` | T-102 | `BondingCurveMath`（PRBMath `UD60x18`）、`SpawnMath`、`CombatMath` |
| `contracts/src/world/` | T-201 ~ T-205 | 兩步探索、停機坪懶惰驅逐、過熱採掘機 + ERC-4907、Lv.0–3 基建 + O(1) 黑名單、防搶跑掛單簿 |
| `contracts/src/combat/` | T-301, T-302 | `GravityWaveRadar`（O(1) Swap-and-Pop + 1x–16x 熱度）與 `SnapshotCombat`（快照鎖艙） |
| `circuits/move_circuit/` | T-002 | Noir 1.0.0 `MoveCircuit`（6 項約束 + `2^31` 偏移座標 JSON Schema；工具鏈鎖定見 `circuits/TOOLCHAIN.md`） |
| `infra/` | T-401 | 本地開發網為 `docker-compose.anvil.yml`（`anvil --hardfork osaka`，可跑真 `MoveVerifier` 與 EIP-2537 beacon）；`docker-compose.yml`（Geth Clique PoA，最高 Shanghai）僅保留作出塊與 Raw RLP 重播驗證用途；空投 Merkle 工具 |
| `client/` | T-402 | 極簡 Web UI、Web Worker 證明計算與 Node.js/TS CLI 自動回應守護程式 |
| `docs/` | T-001, T-301 | Gas Benchmark 報告與 `base-sepolia-deployment.md`（Base Sepolia 部署與 `respondToPing` 實測表） |

## 快速驗證指令

```bash
# 1. 安裝合約依賴（版本鎖定見 contracts/DEPENDENCIES.md；lib/ 不進版控）
cd contracts
forge install --no-git \
  foundry-rs/forge-std@v1.9.7 \
  OpenZeppelin/openzeppelin-contracts@v5.4.0 \
  PaulRBerg/prb-math@v4.1.0 \
  zemse/poseidon2-evm@428df96fd6eab8de4f74547d281254f6e0e5ffa2

# 2. 合約單元、整合與 10,000 次 Fuzz 測試（預期 32 passed）
forge test

# 3. 本地開發網（Anvil Osaka，支援完整真實合約）
docker compose -f ../infra/docker-compose.anvil.yml up -d

# 4. Noir MoveCircuit 編譯與測試
cd ../circuits/move_circuit && nargo test && nargo compile

# 5. 空投 Merkle 驗證
python3 ../../infra/airdrop_merkle.py
```
