# Lastmoor v2.3.10 Frontend — MUSE Red-Team Round 2 Hardened Handover

## 1. Automated Gate Results (v2.3.10)
- **ES Module Syntax**: 5 / 5 PASS (`app.mjs`, `src/v234-client.mjs`, `src/assets/assetManifest.mjs`, `combat-ui.mjs`, `src/tauri-bridge.mjs`)
- **ABI Signature Arity Gate**: `verifyV234AbiSignatures()` — **37 / 37 PASS**
- **Foundry `cast calldata` Byte-for-Byte Parity**: `initiateMove`, `dock`, `shipyardRepairShip`, `settleMining`, `buyAsset`, `commitFormation`, `revealFormation`, `createSectorOrder`, `createDeepSpaceOrder` — **ALL EXACT MATCH**
- **Adversarial Boundary & Failure-Path Suite**: **9 / 9 PASS** (covering H2, H3, H4-scan, H5, H6, M1–M4)
- **Production Visual Assets**: **64 / 64 PNGs** verified in `public/assets/production/`

## 2. Round 2 Boundary & Medium-Severity Remediation Log
### A. 高嚴重度邊界缺口（6/6 補齊）
1. **H2 切鏈誤送錯鏈**：
   - `refreshLiveChainState()` 先比對 `Number(live.chainId) !== Number(state.manifest.chainId)`，不符時立即執行 `invalidateLiveSession()` 卸載舊鏈 manifest 並中斷實鏈連線，絕不覆寫 `state.chainId`。
   - `connectProvider()` 綁定 EIP-1193 `chainChanged` / `accountsChanged` 事件監聽（並於切換時清理舊監聽器），切鏈瞬間立即卸載舊地址。
   - `FailClosedTxLock.run()` 新增 `manifestChainId` 強制比對（`MANIFEST_CHAIN_MISMATCH`）。
2. **H5 Poseidon2 閘門預設與過期驗證**：
   - `FailClosedTxLock.run()` 預設值改為 `poseidon2Verified = false`（省略即 fail-closed 阻斷）。
   - `refreshLiveChainState()` 的 `catch` 區塊、`connectProvider()` 開頭與 `chainChanged`/`accountsChanged` 全部重置 `state.poseidon2LiveVerified = false`，不保留 stale 驗證狀態。
3. **H6 Combat Salt WAL 驗值與防未上鏈 Reveal**：
   - 每次點擊 Commit 先重置 `commitSaltWalSaved = false` 與 `commitSaltHex = null`，不沿用上一局舊標記。
   - 驗證 `tauriVaultSaveCombatSalt()` 回傳值（須明確包含 `ok === true` / `saved === true` / 有效 `path` 或 `id`），否則拋出 `TAURI_VAULT_WAL_UNCONFIRMED` 阻斷 Commit。
   - 僅在 `sendCommitFormation` 鏈上確認回執後才將 `confirmedOnChain: true` 寫入 `saltStore`；`btnRevealBattle` 在實鏈模式檢查 `saved.confirmedOnChain === true`，阻斷任何未上鏈 salt 的 Reveal。
4. **H3 `FailClosedTxLock` 自驗雜湊與收據**：
   - 鎖層內部強制驗證 `txHash` 格式（`/^0x[0-9a-fA-F]{64}$/`）與 `receipt.status === "0x1"`；`LIVE_CHAIN` 缺有效雜湊或回執失敗直接拋錯記 `FAILED`，`OFFLINE_DEMO` 即使呼叫端誤傳假雜湊仍強制記 `DEMO_OK` 且 `txHash = null`。
5. **實鏈殘留 Demo 清理（`planets` / `enemyRoster` / `coord`）**：
   - `refreshLiveChainState()` 清空 demo 星球（`#101`/`#102`/`#103`）與 demo `enemyRoster`，僅顯示真實停泊星球（若有），並依 `fleetInfo.sectorId` 校正星圖基準星區中心座標。
6. **`scanSector` / `challengeScannedTarget` 讀回失敗隔離（同型 H4）**：
   - `sendScanSector` 與 `sendChallengeScannedTarget` 的後置 `eth_call` 讀回包進 `try/catch`，交易確認後讀回失敗回傳 `scanReadError`/`challengeReadError` 並記 `[SYNC-WARN]`，不標 `FAILED` 以免誘發重複掃描扣 FUEL。

### B. 中嚴重度殘留（4/4 補齊）
7. **M1 模式打錯字靜默改路**：`sendUseConsumable`（`shield_cell` | `repair_kit`）、`sendCargoTransfer`（`load` | `unload`）、`sendCancelOrder`（strict `boolean`）改為嚴格白名單校驗，打錯字直接拋錯。
8. **M2 `BROADCAST_UNKNOWN` 鎖死恢復**：`FailClosedTxLock` 新增 `reconcileBroadcastUnknown(provider)`（依 `txHash` 查回執轉 `CONFIRMED`/`FAILED`）與 `forceResetAfterAudit()`，`resetAfterReconcile()` 不再靜默略過；並於 `[6] 系統 → 節點診斷` 接線恢復按鈕。
9. **M3 Timeout 鎖卡死**：改以真正 `Promise.race` 的 `withTimeout(...)` 保護 preflight（`eth_accounts` / `eth_chainId`）與 `execute()`，超時即解鎖轉 `FAILED`。
10. **M4 Gas 寫死 5M 無預檢**：`sendTxAndWaitReceipt` 送單前先執行 `eth_estimateGas`（取 `1.25×` 並上限 5M）；若預估階段即 revert，直接拋出 `GAS_ESTIMATE_REVERTED` 阻斷送單。

## 3. Base Sepolia 上架前最後實機項目
- **Dell Tauri 桌面端 `initiateMove` 實機閉環**：本 VM 無桌面 Tauri / Barretenberg sidecar，需於 Dell 實機驗證 `tauriZkProveCircuit("move_abs", ...)` → `sendInitiateMove` → 鏈上收據確認全閉環後再發布 Base Sepolia。
