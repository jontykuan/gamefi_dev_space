# T-001｜drand Quicknet (BLS12-381) 鏈上驗證與中繼經濟模型實測報告

## 1. 架構隔離（Dependency Inversion）
- 介面：`contracts/src/interfaces/IRandomnessBeacon.sol`
- 實作 1（公鏈 / Prague EVM）：`DrandQuicknetBeacon.sol`，使用 EIP-2537 `BLS12_PAIRING_CHECK`（`0x0f`）與 Lazy Relay `drandRounds[round]`。
- 實作 2（PoA 私有鏈 / Anvil）：`LocalBlockhashBeacon.sol`。

## 2. Foundry Prague EVM 實測 Gas 數據
| 操作項目 | 實測 Gas | 備註 |
|---|---|---|
| EIP-2537 (`0x0f`) 2-Pair 配對預編譯 | **103,432** | `BLS12_PAIRING_CHECK` 基礎開銷 |
| `DrandQuicknetBeacon` 首次驗證 + 寫入 Storage（估算） | **~135,000** | Pairing (103,432) + SSTORE (22,100) + calldata/事件 |
| `LocalBeacon` 首次寫入 | **51,963** | `keccak256(blockhash)` + SSTORE |
| Lazy Relay 二次讀取（Storage Hit） | **24,795**（含交易基礎開銷；純 `SLOAD` 僅 2,100） | 同輪次第二人起免 pairing |
| 無效 BLS 證明（觸發 `PAIRING_GAS_CAP = 260,000`） | **< 270,000** | `BeaconVerificationGasExceeded` 安全中斷，不會吃光轉發 Gas |

## 3. Base L2 Gas 費 vs. `10 $FUEL` 補貼最低幣價門檻表
假設 `finalizeExplore` + 首次 `DrandQuicknetBeacon` 驗證總 Gas ≈ **185,000 gas**（含 L1 Data Fee 折算等效約 **220,000 gas**），ETH 價格 = **\$3,200**：

| Base L2 Gas Price (Gwei) | 單筆驗證成本 (ETH) | 單筆驗證成本 (USD) | 10 `$FUEL` 打平最低幣價 (USD / `$FUEL`) |
|---|---|---|---|
| 0.005 Gwei（常態） | 0.00000110 ETH | \$0.00352 | **\$0.000352** |
| 0.02 Gwei（輕度擁擠） | 0.00000440 ETH | \$0.01408 | **\$0.001408** |
| 0.10 Gwei（尖峰） | 0.00002200 ETH | \$0.07040 | **\$0.007040** |
| 0.50 Gwei（極端擁擠） | 0.00011000 ETH | \$0.35200 | **\$0.035200** |

**結論**：在 Base L2 常態（0.005–0.02 Gwei）下，只要 `$FUEL` 幣價高於 **\$0.0014**，`10 $FUEL` 的 `finalizeExplore` 補貼即可完全覆蓋首次 drand BLS12-381 懶惰寫入成本並產生正套利誘因。
