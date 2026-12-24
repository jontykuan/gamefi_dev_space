# Lastmoor v2.2 Product Requirements Document (SSOT)

- **Version**: v2.2 (Integrates v2.1 Security & Anti-Sybil Baseline + K's 2026-12-24 Combat & Ship NFT Specification)
- **Date**: 2026-12-24
- **Status**: Locked after Grill with K; pending Goldfish (EGM) Work-Order Review prior to T08–T11 implementation.
- **Hard Engineering Gates**:
  - Noir `nargo 1.0.0` / Barretenberg `bb 6.1.0` (`bb prove < 2,000 ms`).
  - Foundry `forge 1.11.0`, Solc `0.8.39`, `evm_version = "osaka"`, `optimizer = true`, `optimizer_runs = 200`, **`via_ir = false`**.
  - **Every core contract MUST remain strictly `< 16,384 B` runtime bytecode.**

---

## 1. Carried-Over v2.1 Core Guarantees (Unchanged)
1. **16-bit Coordinate Space**: `x, y, z ∈ [0, 65535]`, `COORD_OFFSET = 32768`, `MAIN_SECTOR_ID = 17592454483968`.
2. **ZK Circuits (Context-Bound)**:
   - `spawn.nr` (4 pub inputs: `coord_hash, main_sector_id, player, chain_id`, `salt != 0`).
   - `move_abs.nr` (8 pub inputs: `old_coord_hash, new_coord_hash, new_sector_id, abs_dx, abs_dy, abs_dz, fleet_id, move_nonce`).
   - `radar_evade.nr` (6 pub inputs: `coord_hash, cx, cy, cz, radius_sq, challenge_id`, `u128` overflow-safe).
3. **Public vs. Private Planets & Tow**: Public planets expose coordinates & real BN254 Poseidon2 `salt = 0` (`SILENTPORT_SALT_ZERO_HASH`); Tow Beacon runs at normal speed (`10 s/cell`).
4. **Anti-Sybil Option A**: Free Soulbound Pioneer (1/address, 3 free departure tickets allowing cargo up to 64 cells Manhattan), fixed hourly Silentport repair pool (`1_000e18`, `100/50/20` stepped weights, `5_000e18` T1 lifetime cap), pure prepaid docking + permissionless `evict`. Option B (refundable deposit) remains Future Contingency.
5. **WorldCore Pause & `gameTime()`**: All combat commit/reveal windows, docking timers, and derelict timers use `worldCore.gameTime()` so maintenance pauses freeze timers cleanly.

---

## 2. Architecture: Independent Ship NFTs + One-Address-One-Fleet Container
1. **Independent ERC-721 Ship NFTs (`ShipRegistry`)**:
   - Every ship (101 Assault, 201 Shield, 301 Disruptor) and every Planet (`PlanetManager`) is an independent transferable ERC-721 NFT.
   - **Pioneer (`shipType = 0`)**: Civilian starter ship, **Soulbound** (non-transferable after mint; 1 free Pioneer per address via `spawn.nr`).
   - Each Ship NFT stores independent mutable state: `shipType`, `maxDurability`, `durability`, `maxShield`, `shield`, `attack`, `cargoCap`, `stakedPlanetId` (0 if in fleet), `lockedChallengeId` (0 if free).
2. **One-Address-One-Fleet Container (`FleetRegistry`)**:
   - **One address = one Fleet** (`fleetId = uint256(uint160(owner))` or 1:1 `ownerToFleetId[owner]`). Eliminates multi-fleet self-attack loopholes.
   - All un-staked ships owned by `owner` automatically belong to `owner`'s single fleet and share the fleet's `coordHash`, `sectorId`, `status`, `moveNonce`, and `radarDelegate`.
   - **No roster size cap** (`ShipUnit` list is unbounded; settlement uses permissionless batching).
   - **Mining Staking**: Individual ships may be staked onto a planet to mine; while staked, they leave the active fleet (do not participate in combat, cannot be looted). Staked ship resources enter fleet cargo & loot snapshots only upon return (paying fuel fee to planet owner).
   - **Disabled Fleet Movement/Attack Lock**: A ship with `durability * 100 <= maxDurability * 20` (`≤ 20%`) is **DISABLED**. If ANY un-staked ship in a fleet is disabled, the fleet **cannot move and cannot initiate combat** until repaired (deep-space self-repair or Tow Beacon to a public planet). It **CAN still be challenged** while immobilized.

---

## 3. Ship Types, Counter Triangle & Shield Pool

### 3.1 Ship Base Stats (Parameter Table v2.2)
| `shipType` | Name | Transferable | Max Durability | Max Shield | Attack | Cargo Cap | Default Combat Deposit (`FUEL`) |
|---|---|---|---|---|---|---|---|
| `0` | Pioneer (開拓者) | Soulbound | `500` | `100` | `20` | `400` | `50e18` |
| `101` | Assault (突擊) | ERC-721 | `1000` | `200` | `180` | `600` | `200e18` |
| `201` | Shield (護盾) | ERC-721 | `1400` | `500` | `120` | `1600` | `200e18` |
| `301` | Disruptor (干擾) | ERC-721 | `1100` | `300` | `150` | `800` | `200e18` |

*(Deposit table is configurable per `shipType` in governance/parameters without contract redeployment.)*

### 3.2 Counter Triangle (`1.4x` = `14000 / 10000` bps)
- **Assault (101) > Shield (201) > Disruptor (301) > Assault (101)** (K 2026-12-24 ruling).
- **All warships (101 / 201 / 301) counter Pioneer (0)** at `1.4x`.
- Effective attack: `effAtk = isCounter ? (baseAtk * 14000) / 10000 : baseAtk`.

### 3.3 Shield Pool & Damage Formula (Raw-Damage 2:1 Conversion — K Ruling 2.1A)
- Shield is a persistent depleting pool (does NOT auto-regenerate; restored only at shipyard or via repair items/equipment).
- **Disabled No-Fire Rule (K Ruling #2)**: Any ship with `durability * 100 <= maxDurability * 20` (`≤ 20%`) **cannot fire** (deals `0` damage), even when placed in a combat slot to absorb hits. No two-stage distinction between `1–20%` and `0%`.
- When a ship with `effAtk > 0` hits a target with `(shield, durability)`:
  1. Each `1` point of shield absorbs `2` points of raw attack (`shieldDmg = min(shield, effAtk / 2)` — floor division).
  2. If `effAtk <= shield * 2`:
     - `newShield = shield - (effAtk / 2)`
     - `newDurability = durability` (shield holds).
  3. If `effAtk > shield * 2`:
     - `newShield = 0`
     - `overflowRaw = effAtk - (shield * 2)`
     - `newDurability = durability > overflowRaw ? durability - overflowRaw : 0`.
- Reaching `0` durability sets the ship to `0` (DISABLED, **never burned**); requires expensive deep-space self-repair (upgradeable via future NFT modules) or Tow Beacon back to a public planet.

---

## 4. Two-Layer Separation: Radar Discovery vs. Combat Commit-Reveal

### Layer 1: `CombatRadar` (Discovery & Spatial Lock)
1. **Docked Immunity**: Fleets `STATUS_DOCKED` at a planet are immune and skipped by radar sampling. Deep-space hovering fleets (or fleets hovering outside a planet without docking) can be challenged.
2. **Sector-Wide Shared Exponential Scan Fee (K Ruling 2.3)**:
   - Base fee: `10 FUEL` (`10e18`).
   - Within a rolling/10-minute sector window (`SCAN_ESCALATION_WINDOW = 600s` in `gameTime`), the `n`-th scan in that sector (shared across ALL scanners in that sector!) costs `10 * 2^(min(n-1, 4))` FUEL (capped at `16x = 160 FUEL`). Allows defenders to coordinate allies to economically "jam" a sector.
3. **Single Active Challenge**: At most 1 unresolved challenge per target fleet at any time (no stacking).
4. **Loot Snapshot on Challenge Creation**:
   - Captures defender's un-escrowed **non-FUEL** cargo resources (`ID_SILICON_IRON`, `ID_HEX_STEEL`, etc.; **strictly excludes `ID_FUEL`**).
   - Freezes the snapshotted cargo amounts in `ResourceVault` until challenge resolution so defender cannot drain cargo during combat.
5. **Spatial Lock**: While a challenge is active, the challenged fleet cannot `move` or initiate `dock` (preventing post-challenge escape-docking). Hovering non-positional actions remain allowed.

### Layer 2: `CombatEngine` (Batch Staking + Dual Commit-Reveal + Batched Settlement)
1. **Commit Window (`COMMIT_WINDOW = 10 minutes` `gameTime`)**:
   - **Defender Evade Option**: Defender (or `radarDelegate`) may submit valid `radar_evade.nr` proof during Commit Window to cancel challenge immediately (refunds attacker deposit if already committed, unlocks loot snapshot & ships).
   - **Dual Batch-Stake & Order Commit** (Attacker & Defender in parallel; `radarDelegate` allowed to commit/reveal on behalf of owner):
     - Each side submits:
       - `stakedShipIds[]`: non-empty sorted/canonical array of `shipId`s owned by that side (not staked for mining, not locked in another challenge). **On-chain knows WHICH ships are staked, NOT their battle order.**
       - `orderCommitHash = keccak256(abi.encode(challengeId, sideAddress, orderedShipIds, salt, block.chainid, address(this)))`.
     - **Attacker Deposit**: On Attacker commit, contract sums `shipDeposit[shipType]` across Attacker's `stakedShipIds[]` and escrows that `FUEL` from Attacker.
     - **Disabled Attacker Restriction**: Attacker's fleet cannot contain any disabled ship when initiating/committing combat; Defender MAY include disabled ships (`≤ 20%`) in their staked batch as meatshields (game theory).
     - Locked `stakedShipIds[]` cannot be transferred or staked elsewhere until settlement completes.
     - Transition: Once BOTH sides commit, `revealDeadline = gameTime() + 10 minutes`.
2. **Timeout / Forfeit Rules (Permissionless Trigger)**:
   - **Defender fails to commit within Commit Window (after Attacker committed)**: Attacker wins by default -> Attacker deposit refunded + **50% loot** of defender's non-FUEL snapshot (no ship battle).
   - **Attacker fails to commit within Commit Window**: Challenge cancelled (no loot, no penalty beyond scan fee).
   - **Reveal Window (`REVEAL_WINDOW = 10 minutes` `gameTime`)**:
     - Each side reveals `(orderedShipIds, salt)`. Contract verifies: (a) `orderedShipIds` is an exact permutation of that side's `stakedShipIds[]` (same length, exact same set, zero duplicates), and (b) matches `orderCommitHash`. Invalid reveal reverts (or counts as unrevealed).
     - **Both fail to reveal**: Attacker loses -> Attacker deposit transferred to Defender, loot = `0`.
     - **Attacker fails to reveal (Defender revealed)**: Attacker loses -> Attacker deposit transferred to Defender, loot = `0`.
     - **Defender fails to reveal (Attacker revealed)**: Defender loses -> Attacker deposit refunded, **50% loot** of defender's non-FUEL snapshot.
3. **Permissionless Batched Settlement (`settleCombatBatch(challengeId, maxSteps)`)**:
   - Defensive check: if Defender somehow became `STATUS_DOCKED` before lock, abort safely (refund deposit, unlock).
   - Let `N = attackerOrder.length`, `M = defenderOrder.length`, `P = min(N, M)`.
   - **Phase A — Pairwise Simultaneous Combat (`i = 0 .. P-1`)**:
     - Snapshot pre-pair `(attDur, attShield)` and `(defDur, defShield)` for `A[i]` and `D[i]`.
     - Both fire simultaneously based on pre-pair state (a ship with `preDur * 100 > maxDur * 20` fires even if killed in this same exchange; a ship with `preDur * 100 <= maxDur * 20` deals `0` damage).
     - Write updated `(durability, shield)` back to `ShipRegistry`.
   - **Phase B — Tail Focus-Fire (`k = P .. max(N, M)-1`)**:
     - Extra ships of the larger side focus-fire the smaller side's **last ship (`tail = smallerSide[P-1]`)**.
     - The tail ship **does NOT counter-attack** during focus-fire.
     - **Tail-Stop Rule (K Ruling 2.2)**: If `tail.durability == 0`, remaining focus-fire steps immediately stop (excess attacks do NOT cascade to earlier ships).
   - **Phase C — Immediate Finalization (on final batch step)**:
     - Compute remaining durability ratios over **deployed batch max durability** (in bps `0..10000`):
       - `attRatioBps = (sum(attRemainingDur) * 10000) / sum(attMaxDur)`
       - `defRatioBps = (sum(defRemainingDur) * 10000) / sum(defMaxDur)`
     - **Attacker Wins** iff `attRatioBps > defRatioBps`:
       - Refund 100% of Attacker FUEL deposit.
       - `lootBps = min(5000, attRatioBps - defRatioBps)` (no floor: 1% diff = 1% loot, hard cap 50%).
       - Transfer `lootBps` of Defender's snapshotted non-FUEL cargo to Attacker.
     - **Defender Wins or Tie** (`attRatioBps <= defRatioBps`):
       - Transfer 100% of Attacker FUEL deposit to Defender.
       - Loot = `0`.
     - Unlock all staked ships, release remaining cargo snapshot lock, clear active challenge (no post-battle cooldown immunity).

---

## 5. Parameter Table (v2.2 Defaults)
| Parameter | Default Value | Scope |
|---|---|---|
| `COMMIT_WINDOW` | `10 minutes` (`gameTime`) | `CombatEngine` |
| `REVEAL_WINDOW` | `10 minutes` (`gameTime`) | `CombatEngine` |
| `SCAN_BASE_COST` | `10e18` FUEL | `CombatRadar` |
| `SCAN_ESCALATION_WINDOW` | `10 minutes` (`gameTime`) | `CombatRadar` (per-sector shared) |
| `SCAN_MAX_MULTIPLIER` | `16` (`2^4`) | `CombatRadar` |
| `COUNTER_MULTIPLIER_BPS` | `14_000` (`1.4x`) | `CombatEngine` |
| `DISABLED_THRESHOLD_BPS` | `2_000` (`20%`) | `ShipRegistry` / `CombatEngine` |
| `MAX_LOOT_BPS` | `5_000` (`50%`, no floor) | `CombatEngine` |
| `DEPOSIT_PIONEER` | `50e18` FUEL | `CombatEngine` |
| `DEPOSIT_WARSHIP_T1` | `200e18` FUEL (101/201/301) | `CombatEngine` |
| `POST_COMBAT_COOLDOWN` | `0` (None) | `CombatRadar` |


## 2026-12-24 (v2.2.1 — MUSE 測試回饋與 K 10:47 澄清修補)
- **指定目標發起戰鬥 (`CombatRadar.challengeTarget`)**：支援直接對 `(targetAddr, targetCoord)` 發起挑戰（同星區或相鄰星區、沿用掃描冷卻與星區燃料遞增、防疊加）。
- **空間鎖「鎖定前逃逸窗口」 (`CombatRadar.PRE_LOCK_WINDOW = 2 minutes`)**：挑戰建立後進入 2 分鐘 `gameTime` 逃逸窗，期間 `hasActiveSpatialLock` 為 `false`，守方離開座標或停泊後可無許可呼叫 `escapeChallenge(cid)` 使挑戰失效並退還保證金；窗口結束未離場即鎖進戰鬥狀態，後續移動/停泊遭阻斷。
- **船廠鑄船座標與設施門禁 (`ShipRegistry.buildShipAtShipyard` + `PlanetManager.isFleetAtShipyard`)**：僅允許於艦隊所在座標（或已停泊）且 `LINE_SHIPYARD >= 1` 的星球鑄造戰艦（消耗 `500 HEX_STEEL`）。
- **癱瘓船（≤20% 耐久）修復路徑與拖船信標相容**：
  - `ShipRegistry.emergencyRepairShip(shipId)`：深空高耗應急修復（燒 `200 FUEL + 100 SILICON_IRON`），將癱瘓船拉回 21% 耐久、解除艦隊移動鎖（不自動回盾）。
  - `ShipRegistry.shipyardRepairShip(shipId, planetId)`：於艦隊所在船廠星球全額恢復耐久與護盾。
  - `CombatRadar.activateTowBeacon`：同步支援 `ShipRegistry.hasDisabledActiveShip` 癱瘓艦隊觸發一次性高耗傳送回家。
- **驗證結果**：10 支核心合約於 `via_ir = false` 皆嚴格 `< 16,384 B`（`PlanetManager 16,229 B`、`CombatRadar 14,561 B`、`ShipRegistry 12,941 B`）；Foundry `26/26 PASS`、`frontend-integration.test.mjs` PASS、`combat-e2e.test.mjs` PASS。
