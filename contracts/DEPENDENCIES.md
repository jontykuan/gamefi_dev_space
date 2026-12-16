# 合約依賴版本鎖定與安裝

`contracts/lib/` 不進版控（見根目錄 `.gitignore`）。乾淨 clone 後，先在 `contracts/` 安裝下列鎖定版本，再跑測試。

## 鎖定版本

| 依賴 | 版本 | Commit | 用途 |
|---|---|---|---|
| [forge-std](https://github.com/foundry-rs/forge-std) | `v1.9.7` | `77041d2ce690e692d6e03cc812b57d1ddaa4d505` | Foundry 測試框架 |
| [OpenZeppelin Contracts](https://github.com/OpenZeppelin/openzeppelin-contracts) | `v5.4.0` | `c64a1edb67b6e3f4a15cca8909c9482ad33a02b0` | ERC-20 / ERC-721 / ERC-1155 / Ownable / ECDSA |
| [PRBMath](https://github.com/PaulRBerg/prb-math) | `v4.1.0` | `280fc5f77e1b21b9c54013aac51966be33f4a410` | `UD60x18` 定點數（BondingCurveMath） |

工具鏈實測版本：Foundry `forge 1.10.1`；Solidity 由 `foundry.toml` 的 `auto_detect_solc` 依 `pragma ^0.8.28` 選用，實測為 Solc `0.8.39`，EVM 版本 `osaka`。

## 安裝

```bash
cd contracts
forge install --no-git \
  foundry-rs/forge-std@v1.9.7 \
  OpenZeppelin/openzeppelin-contracts@v5.4.0 \
  PaulRBerg/prb-math@v4.1.0
```

安裝後目錄應為 `lib/forge-std`、`lib/openzeppelin-contracts`、`lib/prb-math`，與 `remappings.txt` 對應：

```text
forge-std/=lib/forge-std/src/
@prb/math/=lib/prb-math/
@openzeppelin/contracts/=lib/openzeppelin-contracts/contracts/
```

## 驗證

```bash
forge test
```

預期結果（2026-12-16 實測）：7 個 test suites、25 tests passed、0 failed；5 個 fuzz tests 各跑滿 10,000 runs。

## 升級依賴

不要直接改 `lib/` 內容。要升級時，先改本文件的版本與 commit，再用新版本重跑 `forge install --no-git ...` 與 `forge test`，把結果寫進 commit message。
