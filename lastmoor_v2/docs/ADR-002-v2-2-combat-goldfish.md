# ADR-002: Lastmoor v2.2 Combat & Ship NFT Goldfish (EGM) Review Amendments

- **Date**: 2026-12-24
- **Review Perspectives**: Design Critic Goldfish, Implementation Readiness Goldfish, Cross-Spec Consistency Goldfish.

## Adopted Engineering & Security Fixes (Baked into T08–T11)
1. **O(1) Disabled-Ship Fleet Lock (`ShipRegistry`)**: Maintain `mapping(address => uint256) public disabledActiveShipCount` updated atomically on mint, transfer, stake/unstake, combat damage, and repair. Eliminates O(N) loop DoS on unbounded fleets.
2. **Minimal ERC-721 + Single-Slot Packing (`ShipRegistry`)**: No `ERC721Enumerable`; pack `shipType`, `durability`, `maxDurability`, `shield`, `maxShield`, `attack`, `stakedPlanetId`, `lockedChallengeId` tightly to stay well below `< 16,384 B` under `via_ir = false`.
3. **Disabled/Combat/Moving Transfer & Staking Guard (`ShipRegistry`)**: Block ERC-721 transfers and mining stakes whenever a ship is disabled (`<=20%`), locked in an active combat challenge, or while the owner's fleet is `MOVING` or `P2P_LOCKED` (prevents dumping a disabled ship to an alt to clear the move lock).
4. **Strict Ascending `sortedShipIds` + O(N) Bitmap Permutation Reveal (`CombatEngine`)**: Enforce `sortedShipIds[i] > sortedShipIds[i-1]` on commit (prevents duplicate `shipId` injection) and verify `permIndices` bijection in O(N) via a `uint256[]` memory bitmap on reveal.
5. **Lazy O(1) Ship Unlocking (`ShipRegistry` + `CombatEngine`)**: `ShipRegistry.isShipLocked(shipId)` checks `lockedChallengeId != 0 && combatEngine.isChallengeActive(lockedChallengeId)`. Flipping one challenge status word in `_finalizeChallenge()` unlocks unbounded fleets in O(1).
6. **Resumable Batched Settlement Cursor & Exact Ratio Cross-Multiplication (`CombatEngine`)**: Persist `{phase, cursor, attRemDur, attMaxDur, defRemDur, defMaxDur}` across `settleCombatBatch(challengeId, maxSteps)` calls; compare ratios via `attRem * defMax > defRem * attMax` to eliminate truncation ties.
7. **Single Atomic `_finalizeChallenge()` + CEI (`CombatEngine` + `ResourceVault`)**: All terminal paths (`radar_evade`, commit timeout, reveal timeout, Phase C) funnel through one finalizer clearing `activeChallengeForTarget`, unlocking `ResourceVault` non-FUEL loot snapshots, and settling FUEL deposits.
8. **Underflow-Safe Sector-Wide Scan Fee (`CombatRadar`)**: Single-slot `SectorScanWindow { uint64 windowStart; uint16 count; }`, computing `10e18 << (count > 4 ? 4 : count)` before incrementing `count`.
9. **Scoped `radarDelegate`**: Authorized for defensive `radar_evade`, `commitFormation`, and `revealFormation`; owner always retains direct control.
10. **Shipyard Alignment (`PlanetManager`)**: `buildShipAtShipyard(planetId, shipType)` mints ERC-721 `101/201/301` ships in `ShipRegistry` directly to the player's single-address fleet.

## Preserved K-Ruled Game Design Decisions (Not Overridden)
- **Sector-wide shared 16x radar escalation**: Intentional emergent ally "safe-zone jamming" mechanic.
- **Phase B tail-stop on 0 durability**: Preserves pairwise combat purity; excess tail hits do not cascade.
- **No post-combat cooldown**: Intentional "dock or flee" tension.
- **100% FUEL loot immunity**: Confirmed by K.
- **Future Tuning Note (from Design Critic)**: Because reveal-timeout penalty equals worst-case combat payout (100% deposit / 50% loot) without inflicting ship durability damage, monitor whether rational second-revealers withhold reveals in playtesting; if observed, add a reveal-timeout hull/shield penalty in v2.3.
