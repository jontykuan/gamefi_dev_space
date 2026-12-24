# ADR-001: Lastmoor v2.0 Goldfish Review & Grill Spec Amendments

- **Status**: Accepted
- **Date**: 2026-12-24
- **Drivers**: Phase 1 security audit findings (6 items) + Elephant-Goldfish Model (EGM) 3-perspective spec review + user Grill decisions.

## Decisions

1. **16-bit Coordinate Space & Overflow-Safe Circuits**:
   - Coordinates strictly bounded to `0..65535` (`COORD_OFFSET = 32768`, sector axes `0..8191`).
   - All 3 circuits assert `x <= 65535 && y <= 65535 && z <= 65535`.
   - `radar_evade.nr` computes `dx^2 + dy^2 + dz^2` in `u128` to prevent `u64` overflow DoS.
   - `move_abs.nr` widens `abs_dx + abs_dy + abs_dz` to `u64` before asserting `> 0`.

2. **Circuit Context Binding & Salt Rules**:
   - `spawn.nr`: 4 public inputs `(coord_hash, main_sector_id, player, chain_id)`, asserts `salt != 0`.
   - `move_abs.nr`: 8 public inputs `(old_coord_hash, new_coord_hash, new_sector_id, abs_dx, abs_dy, abs_dz, fleet_id, move_nonce)`.
   - `radar_evade.nr`: 6 public inputs `(coord_hash, cx, cy, cz, radius_sq, challenge_id)`.

3. **Real BN254 Poseidon2 `salt = 0` Tow Parity**:
   - `SILENTPORT_SALT_ZERO_HASH = poseidon2_permutation([32768, 32768, 32768, 0])[0]` computed directly via `nargo` (replacing invalid `keccak256` placeholder).
   - Tow Beacon uses normal speed (estimated from public `sectorId` Manhattan distance) + explicit `completeTow(fleetId)`.

4. **State Machine Invariants (Make Illegal States Impossible)**:
   - `Fleet.firstSeenAt` added for Port Repair stepped weights (`100 / 50 / 20`) + T1 lifetime Port Repair cap.
   - `emergencySelfRepair` strictly requires `status == STATUS_DISABLED`.
   - Voluntary `undock(fleetId)` added; `undock`, `evict`, `cancelDeepSpaceOrder`, `fillDeepSpaceOrder` never resurrect `DISABLED` or `DERELICT` to `ACTIVE`.
   - `FleetRegistry._update` forbids transfers while `MOVING`, increments `moveNonce`, and clears `radarDelegate`.

5. **Escrow, Anti-Sybil (Option A), and Radar Hardening**:
   - `MoveExploreIntent` binds `maxEscrowWei` and `drandTargetOffset`; `initiateMove` rejects overwriting active `pendingMoves[fleetId]` and rejects `msg.value > 0` without intent signature; `cancelStaleEscrow` refunds 100% ETH if ownership changed.
   - Free departure keeps cargo allowed, caps Manhattan distance at `<= 64`, bypasses 3-axis AMM pools.
   - `CombatRadar` deduplicates 7-sector boundary scans (`0`/`8191`), skips `MAIN_SECTOR_ID`, caps 1 active challenge per target, and re-verifies non-docked/non-moving + `targetCoordHashSnapshot` on `executeAttack`.

6. **Pre-Agreed Testing Seams**:
   - Circuits: `nargo test` + real `bb prove` (`< 2,000 ms`) with replay & overflow negative tests.
   - Contracts: External ABI adversarial tests via `forge test` + `forge build --sizes` (`< 16,384 B` per core contract).
   - Client: Real `bb` sidecar + real local `anvil` JSON-RPC Multicall3 + real secp256k1 `radarDelegate` signing + non-empty encrypted backup-restore gate + complete Tauri v2 Rust shell.
