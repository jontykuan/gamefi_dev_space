# Base Sepolia 部署與實測紀錄（2026-12-16）

- **網路**：Base Sepolia（Chain ID `84532`，RPC `https://sepolia.base.org`）
- **基準 Commit**：`08609ff`（`solc 0.8.39`、`evm_version = "osaka"`、`via_ir = false`）
- **部署者地址（兼 `rewardPool`）**：`0x72cc12D6783f635E6C4b2530EE13A70F3403CD38`
- **部署腳本**：`contracts/script/DeployAether.s.sol`（真實 `Poseidon2CoordHasher` + `HonkVerifier` / `MoveVerifier` + `DrandQuicknetBeacon`，未用任何 mock）
- **部署統計**：共 33 筆交易（19 筆合約／函式庫建置 + 14 筆授權 wiring），實際總消耗 **`22,901,849` gas**

## 1. 全部合約 / 函式庫部署清單

| 合約 / 函式庫 | Base Sepolia 地址 | 部署 Tx Hash | Gas |
|---|---|---|---|
| `CombatMath` | `0xbA6Fe63cd1cCeb39Da54a99fc73a8236E45816b1` | —（連結函式庫） | — |
| `SpawnMath` | `0xc5D1A0f7e8De6C845C9999fd08F839Cc7d587FC2` | —（連結函式庫） | — |
| `DrandQuicknetBeacon` | `0x826743b8Bc50E3Ac6aA795a0827921808c6E74fB` | `0x563b9db2450eb103a59ccb584fd654a35e9d37d006aee8b7214f816eb8e1c45d` | 1,491,539 |
| `Poseidon2CoordHasher` | `0x608fC878F19Cd281509339DF37aA607036E4d4b8` | `0x3bc49533ad1a7698a3fe8af0e6cc5c83095768c382ffde5e23d43adcc91bdc6a` | 1,610,904 |
| `HonkVerifier` (`MoveVerifier`) | `0xbCF0E769F50b44c1bDD9615a9ffF7e892e25CC03` | `0x21d994825d404ba7c46d94454f57e5436f9d05074969e702186c92d93a15c8c7` | 3,431,918 |
| `FleetStateMachine` | `0x78a70e1ca4Bf68284bc616ebCf34a6A06fA8274e` | `0xae97e5e84aa39b8c9751f4ccfaf63191acd3056d9c09d7d4ee4e14d4f76a22d5` | 1,046,307 |
| `FleetRoster` | `0x04852f0C0c7121053470726Eb1679a0628a0DB08` | `0xf92dd13ca059892ccfe00066ebe28a1ffa50e03919b0980d795d6a7f3993741e` | 623,372 |
| `FuelToken` | `0x47B1CA340C2c932E20091BD382e80989501091e2` | `0x375200d590bc6dbd674977d58f580e95dcb8a1c678edab0525a53ce862127e4e` | 706,051 |
| `DirectionTokens` | `0xA7E4B8830167D710955a71Ba22e67DBFa386cF87` | `0x8b1e8800c1b6191e07aef5ceddd52212a7ffde680553f7f3ae0b20516fcf7cfd` | 1,231,893 |
| `CargoLedger` | `0x365906707Ff085E65A71853A59f34aDf416f06eF` | `0x16469252d3861a97583ad4051354f5a0a33fcc95f56ec33dbebf3929415c8c74` | 1,073,266 |
| `PlanetNFT` | `0xe0B6600F5FBb44c7f4E1Ef3FbE32e88A233f9Df3` | `0x6ddf735a526606b9eee7271044aaed935d1664fc2a2fad41ecfb669bd56ccd8f` | 1,393,644 |
| `Exploration` | `0x8F8058cFae2FA14b16620e3d130445390C1CF1c1` | `0xf8aa77c124ca526291f60b024598c65d71dfca1275cda458b99ceb9c86e1b5aa` | 1,029,292 |
| `PlanetDocking` | `0x722c5A367AcEd993D6e3fc9f410219d005e690c7` | `0x214c1d1317cfe621644a32bc9b72a1bade87f0403c4bc921abfbb7c491e4e69c` | 635,933 |
| `Extractor` | `0x17b9b6cC373bdE44dcE3905661Be15a1A6544e6b` | `0x1172bde8753b0ba0bde4f1cd0b166150866ccd161d2ccf0c434644bbe7029517` | 753,301 |
| `PlanetInfra` | `0xbc9337c815525C89EbB5b7990E7422ba17EB40f2` | `0x5ce92605f6197bc97692ee991ce72b5c9aee672471a3c0a480acb4087723cc65` | 917,012 |
| `OrderbookMarket` | `0x8Fc705522756cFD4e1e72A83C770b31bc9EDb497` | `0x9cc22a347c127d2f897b7e04c329e7169f7d6191398f6a1e2fe2bafa5675ba73` | 1,054,543 |
| `GravityWaveRadar` | `0x1aA0558d85a0D734fd051e17eD0d29c6e01ac09c` | `0xd3413dd93f43ccb2ed1b68a56a612ba5dd6882841d1a5a68853dda21f36be637` | 2,086,059 |
| `SnapshotCombat` | `0x110a38765E70698B6cec396B6719d59a53a15Da1` | `0x180ff08268cdae3672f7bb1e19854dc8640e8cd3581f8ebd596157254eb48bc0` | 1,826,745 |
| `SessionKeyAccount` | `0x6F330C4f03993C6DaF70514d3fad15154ae6bDC7` | `0x0790a5b5d837ebaebeb2199986e42b26658ba78c9e862e4690f88a8723cf5381` | 628,125 |

## 2. `GravityWaveRadar` 真實 ZK 實測

| 動作 | Tx Hash | 區塊 | 實際 Gas | 備註 |
|---|---|---|---|---|
| `initiatePing`（真 drand Quicknet Round 1000） | `0x6b08fa80d23393a0a15fbeb2f902f94ce48bf0217172c8915206f890df4294a0` | `72483528` (`0x45202c8`) | **355,346** | Fleet `2`、Ping `1` |
| `respondToPing`（真 UltraHonk proof，`nargo 1.0.0` + `bb 6.1.0`） | `0x0e2a82a779d5f59a0db767bdc25e9e8ca1e20aa826053d14fec6abe84d65f8f8` | `72484611` | **845,369** | 本地測試對照：`848,398`（`-3,029` gas）；`moveNonce` 升為 `1`、`immuneUntil` +8h |

## 3. 時間戳對齊注意事項（Client / Prover 實作坑）

`GravityWaveRadar.respondToPing` 會以交易上鏈當下的 `block.timestamp - info.lastActionAt` 即時計算公開輸入 `elapsedSec`。只要 proof 內的 `elapsed_sec` 與上鏈區塊時間戳**相差 1 秒**，就會在 `HonkVerifier.verify` 階段 revert（實測消耗約 `296k` gas）。

由於 Base Sepolia 時間戳以 **1 秒**為單位遞增（且原生 `nargo 1.0.0` + `bb 6.1.0` 產證約 `0.35s`–`0.40s`），前端或 CLI 自動回應器在偵測到最新區塊時間戳跳秒後立即產證送出時，目標時間戳應取 **`cur_ts + 1`**（實測取 `cur_ts + 2` 會因提早 1 秒進塊而失敗）。
