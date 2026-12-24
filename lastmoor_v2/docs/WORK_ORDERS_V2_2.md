# Lastmoor v2.2 Combat & Ship NFT Work Orders (T08–T11)

- **SSOT PRD**: `docs/lastmoor_v2_2_prd.md`
- **Hard Gates**: Solc `0.8.39`, `via_ir = false`, ALL core contracts `< 16,384 B` runtime bytecode, 100% real `bb` UltraHonk + Foundry + live Anvil dual-account E2E verification.

## T08: `ShipRegistry` (ERC-721 Ships) + One-Address-One-Fleet `FleetRegistry` Refactor
- **Scope**:
  - New `contracts/src/ShipRegistry.sol` (ERC-721, `< 16,384 B`):
    - Ship types `0` (Pioneer, Soulbound), `101` (Assault), `201` (Shield), `301` (Disruptor) with exact base stats.
    - Tracks per-ship `durability`, `shield`, `stakedPlanetId`, `lockedChallengeId`, and owner's un-staked ship index (`getOwnerActiveShips(address)`).
    - Enforces Soulbound on `shipType == 0`, blocks transfer while `lockedChallengeId != 0` or `stakedPlanetId != 0`.
    - Helper `hasDisabledActiveShip(address owner)` (`durability * 100 <= maxDurability * 20`).
    - Shipyard minting for 101/201/301 & repair hooks (shield + durability restore).
  - Refactor `FleetRegistry.sol` (`< 16,384 B`):
    - One-address-one-fleet container (`fleetId = ownerFleetId[player]`, auto-created on Pioneer mint).
    - Keeps ZK `spawn.nr` verification (4 pub inputs) & mints Soulbound Pioneer Ship NFT in `ShipRegistry`.
    - `setFleetMoving` checks `!shipRegistry.hasDisabledActiveShip(owner)`.
  - Update `ResourceVault.sol` (`< 16,384 B`):
    - Add cargo snapshot locking (`lockLootSnapshot(fleetId)` / `transferLootFromSnapshot` / `unlockLootSnapshot`) covering non-FUEL cargo IDs (`ID_SILICON_IRON`, `ID_HEX_STEEL`) while strictly excluding `ID_FUEL`.

## T09: Two-Layer `CombatRadar` + `CombatEngine`
- **Scope**:
  - Refactor `CombatRadar.sol` (`< 16,384 B`):
    - Layer 1 only: Discovery (`scanSector`), sector-wide shared exponential scan fee (`10 * 2^min(n-1, 4)` FUEL in 10-min `gameTime` window), docked immunity, non-stacking `activeChallengeForTarget`, `radar_evade.nr` escape, spatial lock (`hasActiveSpatialLock`), Tow Beacon (normal speed, `SILENTPORT_SALT_ZERO_HASH`).
    - On challenge creation, calls `ResourceVault.lockLootSnapshot(targetFleetId)` and hands challenge record to `CombatEngine`.
  - New `contracts/src/CombatEngine.sol` (`< 16,384 B`):
    - Layer 2 only:
      - `commitFormation(challengeId, sortedShipIds, orderCommitHash)` for Attacker & Defender (owner or `radarDelegate`; Attacker checks `!hasDisabledActiveShip` and escrows configurable per-`shipType` FUEL deposit; locks `sortedShipIds` in `ShipRegistry`).
      - `revealFormation(challengeId, orderedShipIds, salt)`: verifies permutation of `sortedShipIds` + `keccak256(abi.encode(challengeId, sideOwner, orderedShipIds, salt, block.chainid, address(this)))`.
      - `resolveTimeout(challengeId)`: permissionless trigger after `commitDeadline` or `revealDeadline` (`gameTime`), enforcing 50% loot on defender timeout/forfeit and deposit forfeit to defender on attacker timeout/forfeit or double-forfeit.
      - `settleCombatBatch(challengeId, maxSteps)`: permissionless batched execution of Phase A (pairwise simultaneous) -> Phase B (tail focus-fire with tail-stop on `durability == 0`) -> Phase C (immediate ratio comparison, deposit refund/transfer, 0..50% non-FUEL loot payout, ship & snapshot unlock).
      - Exact math: `1.4x` counter triangle (`101>201>301>101`, all warships `>0`), raw-damage 2:1 shield pool (`shieldLoss = min(shield, effAtk / 2)`, overflow `effAtk - shield*2` hits durability), `<=20%` disabled ships deal `0` damage.

## T10: Comprehensive Foundry Security, Adversarial & Large-Fleet Gas Test Suite
- **Scope**:
  - Update `DeployLastmoorV2.s.sol` to deploy & wire `ShipRegistry` + `CombatEngine`.
  - Write `contracts/test/LastmoorV22Combat.t.sol` covering:
    1. Dual commit-reveal happy path + exact pairwise & tail-stop math + 1.4x counter + 2:1 shield break + remaining durability write-back.
    2. Disabled ship (`<=20%`) blocks movement/initiating attack, CAN be placed by defender as meatshield, deals `0` damage.
    3. Cross-challenge/cross-chain commit replay rejected; permutation forgery / duplicate shipId / tampered salt rejected.
    4. Defender timeout & defender forfeit -> 50% non-FUEL loot (FUEL untouched!).
    5. Attacker forfeit / double forfeit / tie -> 0 loot, 100% deposit transferred to defender.
    6. `WorldCore.pause()` freezes commit/reveal `gameTime` windows cleanly.
    7. Spatial lock & ship lock block moving, docking, transferring staked ships, and draining snapshotted cargo.
    8. Sector-wide shared radar escalation (`10 -> 20 -> 40 -> 80 -> 160 -> 160` FUEL across multiple scanners).
    9. Large-fleet batched settlement (e.g., 35 ships vs 25 ships settled across multiple `settleCombatBatch` calls with bounded gas per tx).

## T11: Combat Frontend (Web/Tauri UI) + Live Dual-Account E2E Verification
- **Scope**:
  - Add `client_tauri/web/` (clean interactive UI connected via JSON-RPC to live Anvil):
    - Radar scan & challenge trigger + countdown timer.
    - Public enemy roster viewer + interactive formation order builder (drag/click to arrange staked batch).
    - Local secret salt generation & persistence + one-click Commit / Reveal / Batched Settle.
    - Rich battle report panel: pairwise matchups, counter badges, tail focus-fire log, before/after shield & durability bars, non-FUEL loot & deposit breakdown.
  - Run automated dual-account E2E script against live `anvil` (`DeployLastmoorV2.s.sol`), verifying full flow (scan -> dual commit -> dual reveal -> batched settle -> loot & deposit payout) and capturing rendered UI screenshots for acceptance.
