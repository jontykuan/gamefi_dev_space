# Infra 與本地開發網說明（T-401）

## 1. 本地開發網：`docker-compose.anvil.yml`（主力）
- 採用 `anvil --hardfork osaka`（Chain ID `420690`、`--block-time 2`、`--gas-price 0`）。
- 支援 **Cancun `MCOPY`** 與 **Prague EIP-2537 BLS12-381 預編譯**，可完整部署並執行真實 `MoveVerifier`（UltraHonk）與 `DrandQuicknetBeacon`。

```bash
docker compose -f infra/docker-compose.anvil.yml up -d
```

## 2. Geth Clique PoA：`docker-compose.yml`（僅限出塊與重播驗證）
- 使用 `ethereum/client-go:v1.13.15` 搭配 `infra/genesis.json`（Shanghai Clique PoA，2 秒出塊，`gasPrice = 0`）。
- **定位限制**：Geth `v1.14+` 已移除 Clique PoA 挖礦，而 `v1.13.15` Clique PoA 最高僅支援到 Shanghai，無法執行 `MoveVerifier`（Cancun `mcopy`）與 `DrandQuicknetBeacon`（Prague EIP-2537）。因此本設定**僅保留作出塊穩定性與 Raw RLP 重播驗證用途**，不跑完整遊戲合約。
- `SIGNER_KEY`、`SIGNER_ADDR`、`SIGNER_PASSWORD` 須以環境變數注入，禁止寫死預設私鑰。

```bash
# 匯出主節點 Raw RLP 交易並於第二個乾淨節點重播比對 State Root
python3 infra/replay_verify.py export http://127.0.0.1:8545 /tmp/exported.rlp --from-block 1
python3 infra/replay_verify.py replay http://127.0.0.1:8547 /tmp/exported.rlp --primary-rpc http://127.0.0.1:8545
```
