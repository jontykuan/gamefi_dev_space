# 合約依賴版本鎖定與安裝

`contracts/lib/` 不進版控（見根目錄 `.gitignore`）。乾淨 clone 後，先在 `contracts/` 安裝下列鎖定版本，再跑測試。

## 鎖定版本

| 依賴 | 版本 | Commit | 用途 |
|---|---|---|---|
| [forge-std](https://github.com/foundry-rs/forge-std) | `v1.9.7` | `77041d2ce690e692d6e03cc812b57d1ddaa4d505` | Foundry 測試框架 |
| [OpenZeppelin Contracts](https://github.com/OpenZeppelin/openzeppelin-contracts) | `v5.4.0` | `c64a1edb67b6e3f4a15cca8909c9482ad33a02b0` | ERC-20 / ERC-721 / ERC-1155 / Ownable / ECDSA |
| [PRBMath](https://github.com/PaulRBerg/prb-math) | `v4.1.0` | `280fc5f77e1b21b9c54013aac51966be33f4a410` | `UD60x18` 定點數（BondingCurveMath） |
| [poseidon2-evm](https://github.com/zemse/poseidon2-evm) | `main` | `428df96fd6eab8de4f74547d281254f6e0e5ffa2` | BN254 Poseidon2 (`t=4`) 常數，對齊 Noir `poseidon2_permutation` |

工具鏈實測版本：Foundry `forge 1.10.1`；Solidity 由 `foundry.toml` 的 `auto_detect_solc` 依 `pragma ^0.8.28` 選用，實測為 Solc `0.8.39`，EVM 版本 `osaka`（`via_ir = false`）。
Noir / Barretenberg 工具鏈鎖定請見 [`circuits/TOOLCHAIN.md`](../circuits/TOOLCHAIN.md)。

## 安裝

```bash
cd contracts
forge install --no-git \
  foundry-rs/forge-std@v1.9.7 \
  OpenZeppelin/openzeppelin-contracts@v5.4.0 \
  PaulRBerg/prb-math@v4.1.0 \
  zemse/poseidon2-evm@428df96fd6eab8de4f74547d281254f6e0e5ffa2
```

安裝後目錄應為 `lib/forge-std`、`lib/openzeppelin-contracts`、`lib/prb-math`、`lib/poseidon2-evm`，與 `remappings.txt` 對應：

```text
forge-std/=lib/forge-std/src/
@prb/math/=lib/prb-math/
@openzeppelin/contracts/=lib/openzeppelin-contracts/contracts/
@poseidon2/=lib/poseidon2-evm/src/
```

## 驗證

```bash
forge test
```

預期結果（2026-12-16 實測）：9 個 test suites、32 tests passed、0 failed；5 個 fuzz tests 各跑滿 10,000 runs（含真實 UltraHonk Verifier 與 Poseidon2 向量對拍）。
