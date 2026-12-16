# Noir / Barretenberg 工具鏈鎖定與驗證產物說明

與 `contracts/DEPENDENCIES.md` 同級，鎖定 `circuits/move_circuit` 的 ZK 編譯與 Verifier 產生工具鏈版本，避免因 Noir／Barretenberg 版本錯配導致 Verifier 驗不過或 VK 漂移。

## 鎖定版本

| 工具 | 鎖定版本 | 來源 / 實測平台 | 用途 |
|---|---|---|---|
| **Noir (`nargo`)** | `1.0.0` (`noirc 1.0.0+275d3ab1a5c916c6ea73e8d6b943f685f574500c`) | `noir-lang/noir` `v1.0.0` (`x86_64-unknown-linux-gnu`) | 編譯 `MoveCircuit`（原生 `std::hash::poseidon2_permutation`）與產生 Witness |
| **Barretenberg (`bb`)** | `6.1.0` | `AztecProtocol/aztec-packages` `v6.1.0` (`barretenberg-amd64-linux.tar.gz`) | UltraHonk `-t evm`（keccak + ZK）產出 VK、Proof 與 `--optimized` Solidity Verifier |

## 安裝範例（Linux x86_64）

```bash
# 1. 安裝 Noir 1.0.0（或使用 noirup -v 1.0.0）
mkdir -p "$HOME/.nargo/bin"
curl -sSL https://github.com/noir-lang/noir/releases/download/v1.0.0/noir-x86_64-unknown-linux-gnu.tar.gz \
  | tar -xz -C "$HOME/.nargo/bin"

# 2. 安裝 Barretenberg 6.1.0（或使用 bbup -v 6.1.0）
mkdir -p "$HOME/.bb/bin"
curl -sSL https://github.com/AztecProtocol/aztec-packages/releases/download/v6.1.0/barretenberg-amd64-linux.tar.gz \
  | tar -xz -C "$HOME/.bb/bin"

export PATH="$HOME/.nargo/bin:$HOME/.bb/bin:$PATH"
nargo --version && bb --version
```

## 重建與防漂移檢查

電路（`circuits/move_circuit/src/main.nr`）任何修改後，必須執行：

```bash
# 重新產出 VK、contracts/src/verifier/MoveVerifier.sol 與測試用 Proof Fixture
bash scripts/build-verifier.sh

# CI / 本機檢查產物是否與電路一致（有漂移時非零退出）
bash scripts/build-verifier.sh --check
```

## 實測鏈上驗證基準（Foundry `forge 1.10.1` / Solc `0.8.39`）

| 項目 | 實測 Gas | 驗證結果 |
|---|---|---|
| `Poseidon2CoordHasher.hashCoord` | **134,758** | 與 `nargo 1.0.0` 三組向量逐位元完全一致 |
| `HonkVerifier.verify`（`MoveVerifier.sol`, `--optimized`） | **645,250** | 真實 Proof 通過；10 個 Public Inputs 逐一竄改 10/10 全拒 |
| `GravityWaveRadar.respondToPing`（含真實 `HonkVerifier`） | **848,398** | 零改動直連 `IMoveVerifier`，完成 `coordHash` / `moveNonce` 更新與 8h 免疫 |
