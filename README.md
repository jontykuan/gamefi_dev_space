# Project Aether (`gamefi_dev_space`)

全鏈上暗黑森林策略與空間經濟遊戲開發工作區，依據 4 條平行軌道與 16 張工單完成建置與驗證。

## 目錄結構與工單對應

| 模組路徑 | 對應工單 | 說明 |
|---|---|---|
| `contracts/src/interfaces/` | T-001, T-101, T-103 | 鎖定 `IRandomnessBeacon`、`IFleetState`、`ICargoLedger` 三大核心介面 |
| `contracts/src/beacon/` | T-001 | `DrandQuicknetBeacon`（EIP-2537 BLS12-381 + Gas Cap 懶惰中繼）與 `LocalBlockhashBeacon` |
| `contracts/src/session/` | T-003 | `SessionKeyAccount`（`validUntil`、`maxFuelPerAction`、`maxTotalFuel`、`revoke`） |
| `contracts/src/core/` | T-101, T-103 | `FleetStateMachine`、`FuelToken`、6 方向 `DirectionTokens`、`CargoLedger`（16 格 + `LootLocked`） |
| `contracts/src/libraries/` | T-102 | `BondingCurveMath`（PRBMath `UD60x18`）、`SpawnMath`、`CombatMath` |
| `contracts/src/world/` | T-201 ~ T-205 | 兩步探索、停機坪懶惰驅逐、過熱採掘機 + ERC-4907、Lv.0–3 基建 + O(1) 黑名單、防搶跑掛單簿 |
| `contracts/src/combat/` | T-301, T-302 | `GravityWaveRadar`（O(1) Swap-and-Pop + 1x–16x 熱度）與 `SnapshotCombat`（快照鎖艙） |
| `circuits/move_circuit/` | T-002 | Noir 1.0.0 `MoveCircuit`（6 項約束 + `2^31` 偏移座標 JSON Schema） |
| `sim/` | T-303 | Python 3.11+ 蒙地卡羅模擬器（500 週期治理與 `SignalLost` 四方案比較） |
| `infra/` | T-401 | PoA `gasPrice = 0` 私有鏈、`genesis.json`、Raw RLP 重播驗證與空投 Merkle 工具 |
| `client/` | T-402 | 極簡 Web UI、Web Worker 證明計算與 Node.js/TS CLI 自動回應守護程式 |
| `docs/` | T-001, T-303 | Gas Benchmark 與蒙地卡羅參數定案報告 |

## 快速驗證指令

```bash
# 1. 合約單元、整合與 10,000 次 Fuzz 測試
cd contracts && forge test

# 2. Noir MoveCircuit 編譯與測試
cd circuits/move_circuit && nargo test && nargo compile

# 3. Python 蒙地卡羅模擬與空投 Merkle 驗證
python3 sim/monte_carlo.py
python3 infra/airdrop_merkle.py
```
