# Lastmoor v2.4.1 — Groth16 + AES-256-GCM + MUSE Audit Remediation Patch

此補丁完整修復 MUSE 稽核 v2.4.0 時指出的全部 3 項阻斷項，並保留已通過稽核的 13 項玩家行動、WebCrypto AES-256-GCM 密鑰金庫與 Groth16 14 倍 Gas 降幅。

## 三項阻斷項修復清單

1. **阻斷一（Ceremony 種子硬編碼與 Toxic Waste）— 已整條重做**
   - `circuits_groth16/build_groth16.mjs`：全面移除硬編碼開發種子與本地 `newAccumulator`。
   - **Phase-1**：改用公開多方永續儀式檔 **PSE Perpetual Powers of Tau Round 80 (`ppot_0080_12.ptau`)**（80 位獨立參與者，`sha256=35e163120e724a60853d0dd76ec54037f7c7b00584392255f71a4341d5a05c50`）。
   - **Phase-2**：改用 OS CSPRNG `crypto.randomBytes(64)` 產生一次性 512-bit 隨機熵，**不列印、不落盤、不入庫**，並在貢獻後立即刪除中間檔 `*_0000.zkey`，最後以 `snarkjs.zKey.verifyFromR1cs` 逐一驗證三顆 `*_final.zkey`。
   - 已以新儀式產物重編全部 3 份 Solidity Verifier、9 份前端電路產物（`.wasm` / `_final.zkey` / `_vk.json`）與 `Groth16Verifiers.t.sol` 真證明向量。

2. **阻斷二（`UpgradeVerifiersGroth16.s.sol` 無法編譯與執行）— 已修復並通過 Foundry 實測**
   - 修正 `LastmoorKeys` 匯入路徑為 `../src/interfaces/ILastmoorV2.sol`。
   - 實作安全切換順序：`deploy 3 verifiers` → 檢查 `paused()` 後 `pause()` → `setModule` × 3 → 鏈上指標 `require` 驗證 → `unpause()`（縮短暫停視窗並滿足 `whenPaused` 修飾子）。
   - 支援選用環境變數 `MANIFEST_PATH`，自動以 `vm.writeJson` 同步 `.modules.{SPAWN,MOVE_ABS,RADAR_EVADE}_VERIFIER`。
   - 新增 `Groth16Verifiers.t.sol::test_upgrade_script_on_worldcore_pause_setModule_unpause()`，在真實 `WorldCore` 上驗證未暫停必 revert `MustBePaused()`、腳本執行全通且新 Verifier 驗真證明通過。

3. **阻斷三（`app.mjs` 回歸與 `vite` 無故降版）— 已補齊並還原**
   - `client_tauri/web/app.mjs`：`connectProvider()` 新增 `eth_requestAccounts` fallback（修復 Phantom 錢包首次連線報 `NO_SIGNER_ACCOUNT_AVAILABLE`）；直連公開 RPC 無簽署帳號時自動進入 **RPC 唯讀模式 (`LIVE_READONLY`)** 並於 `runGuardedAction` 硬性阻斷寫入交易。
   - `client_tauri/web/package.json`：`vite` 還原為 `^6.0.0`（不再降版至 `5.4.0`）。

## 實測驗證數據

- `forge test --match-path test/Groth16Verifiers.t.sol -vv`：**4/4 PASS**
  - `SpawnGroth16Verifier.verify`: **222,348 gas**
  - `RadarEvadeGroth16Verifier.verify`: **236,042 gas**
  - `MoveAbsGroth16Verifier.verify`: **249,827 gas**
  - `test_upgrade_script_on_worldcore_pause_setModule_unpause`: **PASS**
- 前端 `.mjs` 語法檢查與 `build_groth16.mjs` 零硬編碼種子稽核：**全數通過**。
