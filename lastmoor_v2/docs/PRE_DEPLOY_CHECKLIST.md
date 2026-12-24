# Lastmoor v2.3.7 — 測試網部署前準備與門禁手冊（Pre-Deploy Checklist）

## 1. 自動化部署與門禁流程（可直接執行）

### Step 1：部署合約至目標測試網
```bash
cd contracts
forge script script/DeployLastmoorV2.s.sol:DeployLastmoorV2 \
  --rpc-url "$TESTNET_RPC_URL" \
  --private-key "$DEPLOYER_PK" \
  --broadcast --verify
```

### Step 2：執行強制部署後門禁（Fail-Closed）
```bash
node scripts/post-deploy-gate.mjs "$CHAIN_ID" "$TESTNET_RPC_URL"
```
此腳本會自動完成：
1. 執行 `scripts/export-manifest.mjs <chainId>` 產生 `deployments/<chainId>.json` 與最新 16-ABI `client_tauri/web/src/abi/index.mjs`。
2. 逐一校驗 `WorldCore.modules(...)` **18/18 模組地址與非空 bytecode**（特別防堵 `POSEIDON2_HASHER` 漏註冊造成 `challengeTarget` / `createDeepSpaceOrder` 全磚化）。
3. 對鏈上 `Poseidon2Hasher.hashCoord([32771,32769,32775], 987654321)` 實打 `eth_call`，確認與 Noir H1 向量 `0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4` 一致。
4. 驗證 17 個關鍵具名 ABI 函式簽章與 `WorldCore.paused() == false`。
5. 產出機器可讀報告 `deployments/<chainId>.gate-report.json`；任何一項失敗皆回傳非零退出碼。

---

## 2. 仍需人工／本機環境補齊的項目（Sandbox 無法代辦）

1. **測試網目標鏈、金鑰與權限分離**
   - 選定目標 EVM 測試網（如 Base Sepolia）與穩定 RPC。
   - 準備測試網 Deployer 私鑰與 `WorldCore.owner()` 多簽／管理地址（避免日常操作與部署熱鑰混用）。
2. **Tauri 桌面端編譯與 `bb` Sidecar 實機煙霧測試**
   - 在本機執行 `cargo tauri build`（需攜帶目標 OS 的 Barretenberg `bb` 二進位檔至 `src-tauri/binaries/`）。
   - **Rust `lib.rs` 已知待修項目**：`vault_get_delegate_address` 目前尚未引入 `Keccak-256`（`sha3` crate）推導 EIP-55 地址（暫取未壓縮公鑰末 20 bytes），在編譯正式 Tauri 桌面版前須改為 `Keccak256(uncompressed_pubkey[1..])[12..32]`，與 `cast wallet address` 對齊。
   - 在測試網實機跑通一次完整閉環：`mintPioneer` → 加密金庫備份 → `zk_prove_circuit("move_abs")` + 單次 CSPRNG Salt 輪換 → `scanSector` → `challengeScannedTarget` → `commit`/`reveal`/`settle`。
3. **Drand Quicknet Relayer 排程**
   - 確認測試網由哪個 bot/cron 週期性向 `DrandQuicknetBeacon` 提交 quicknet 脈衝，確保探索事件與廢棄星站抽獎能正常結算。
4. **K 最終規則與數值定錨**
   - 確認維持現行實裝：① 護盾損傷不計入勝負／掠奪比例；② 戰鬥掠奪不含 FUEL（0%）。
   - 確認測試網先以現行 `FuelEconomy` 產出基準線開測，再依實測遙測數據調參。
