# ADR-005: Lastmoor v2.3 Wave 2 (E05–E06) Goldfish Review & Architectural Dispositions

- **Date**: 2026-12-24
- **Status**: Accepted (Implementation Ready)
- **Scope**: Wave 2 Tickets `E05` (`MiningStakeManager`, `ItemConsumables`) & `E06` (`EquipmentAndStations`, `AssetMarketplace`, `tokenURI` metadata, `CombatEngine`/`PlanetManager`/`ShipRegistry` hooks)
- **Auditors**: 2-way isolated Goldfish subagents (Mechanics & Security Auditor + Bytecode & Interface Auditor)
- **Hard Gates**: `solc 0.8.39`, `evm_version = "osaka"`, `optimizer_runs = 200`, `via_ir = false`, ALL contracts strictly `< 16,384 B` runtime bytecode.

---

## 1. Bytecode Budget & Core Contract Trimming Dispositions

Before adding Wave 2 hooks, `CombatEngine` (`15,940 B`, `444 B` headroom) and `PlanetManager` (`16,286 B`, `98 B` headroom) are close to the `16,384 B` ceiling.

### 1.1 `CombatEngine.sol` (`15,940 B` → Target `< 15,600 B` post-hook)
- **Trim**:
  1. Replace `ERC1155Holder` inheritance with a minimal 3-line `onERC1155Received` returning `0xf23a6e61` (`~350–450 B` saved).
  2. Extract `_abortBattle`, `_payoutFuel`, and `_mod` internal helpers to deduplicate repeated require/transfer sequences (`~350–450 B` saved).
  3. Remove redundant `PairSnap` memory struct copy in `_resolveSinglePair` (`~120–160 B` saved).
- **Wave 2 Hooks**:
  1. Register `shipDepositFuel[SHIP_VANGUARD (401)]` in constructor (e.g., `60e18` FUEL).
  2. Call `IEquipmentAndStations(eq).getShipBonuses(shipId)` returning `(uint16 atkBps, uint16 defBps)` (baseline `10_000`). Scale outgoing damage by `atkBps / 10_000` and incoming shield/hull damage by `10_000 / defBps`. This preserves `ShipRegistry` base `maxDurability`/`maxShield` so durability ratios never desync.
  3. Call `IEquipmentAndStations(eq).onBattleSettled(challengeId, winner, loser, loserShipIds, isTimeout)` only when `eq != address(0) && lootBps > 0`, passing the loser's participating ships (`_defOrder.length > 0 ? _defOrder : _defSorted` or attacker equivalent).

### 1.2 `PlanetManager.sol` (`16,286 B` → Target `< 16,250 B` post-hook)
- **Trim**:
  1. Add `_fuelEco()` internal helper, extract `_nextFleetStatus(uint16)`, hoist storage reads of `_planets[planetId].activeBerths`, and use `_ownerOf` internally where safe (`~220–320 B` saved).
- **Wave 2 Additions**:
  1. Add hardcoded `pure _baseURI()` returning `"https://lastmoor.gg/meta/planets/"` (`~90 B`).
  2. Add minimal `getPlanetVein(uint256 planetId) external view returns (uint256)` and `consumeVein(uint256 planetId, uint256 maxAmount) external onlyModule returns (uint256 taken)` for `MiningStakeManager`.

### 1.3 `ShipRegistry.sol` (`12,941 B`, `3,443 B` headroom)
- Add `SHIP_VANGUARD = 401` to `LastmoorKeys` and `_baseStats` (HP `1800`, Shield `600`, Atk `240`, Cargo `1200`).
- Expose `stakeShipForMining(address owner, uint256 shipId, uint64 planetId)` and `unstakeShipFromMining(address owner, uint256 shipId)` on `IShipRegistry` in `ILastmoorV2.sol`.
- Add `_baseURI()` returning `"https://lastmoor.gg/meta/ships/"` (with admin-updatable `baseURI` + `freezeMetadata()` optional or pure URI for maximum compactness).

---

## 2. Collision-Free Keys & ERC-1155 Resource IDs

- **New `LastmoorKeys` Module Constants**:
  - `MINING_STAKE_MANAGER = keccak256("MINING_STAKE_MANAGER")`
  - `ITEM_CONSUMABLES = keccak256("ITEM_CONSUMABLES")`
  - `EQUIPMENT_AND_STATIONS = keccak256("EQUIPMENT_AND_STATIONS")`
  - `ASSET_MARKETPLACE = keccak256("ASSET_MARKETPLACE")`
  - `SHIP_VANGUARD = 401`
- **ERC-1155 IDs (`ResourceVault`)**:
  - Existing: `0` FUEL, `1` SILICON_IRON, `2` RESONANCE_CRYSTAL, `3` HEX_STEEL, `10` TOW_BEACON.
  - New: `20` `ID_REPAIR_KIT`, `21` `ID_SHIELD_CELL`, `30` `ID_BLUEPRINT_VANGUARD`.
  - None overlap with combat loot snapshot `[1, 2, 3]`; all inherit `ResourceVault._update` P2P transfer ban.

---

## 3. Security Invariants for Wave 2 Contracts

### 3.1 `MiningStakeManager.sol` (`E05`)
- **Stake**:
  - Caller must own `shipId`, ship must not be locked/staked, and `shipType != SHIP_PIONEER` (prevents soft-locking the soulbound starter ship).
  - Caller's fleet must be `STATUS_DOCKED` at `planetId` and `!hasActiveSpatialLock(fid)`.
  - Planet must have `FuelExtractor >= 1` and active vein > 0.
  - Locks `startedAt`, `ratePerSec` (derived from ship cargo/mining bonus and planet mining level at stake time — no retroactive upgrade exploit), and `resourceId` (planet's natural vein).
  - Calls `IShipRegistry.stakeShipForMining(msg.sender, shipId, uint64(planetId))`.
- **Recall (`recallShip`)**:
  - CEI: delete stake record before external calls.
  - Computes elapsed harvest capped by `IPlanetManager.consumeVein(planetId, rawYield)`.
  - Computes recall FUEL fee (`baseRecallFee + perHourFee * hours`, capped) and pays it to the **current** `IPlanetManager.ownerOf(planetId)` (handles planet ownership transfer cleanly) via `IResourceVault.transferResource(msg.sender, currentPlanetOwner, ID_FUEL, fuelFee)`.
  - Calls `IShipRegistry.unstakeShipFromMining(msg.sender, shipId)`.
  - Credits net harvested mineral directly into fleet cargo via `IResourceVault.creditFleetCargo(fid, rid, netYield)` so recalled resources enter future combat loot snapshots.

### 3.2 `ItemConsumables.sol` (`E05`)
- **Crafting** (`craftConsumable`): Requires fleet `STATUS_DOCKED` at a planet with `REFINING >= 1` (or `SHIPYARD >= 1`). Burns balance-side resources (`SILICON_IRON` / `HEX_STEEL` / `RESONANCE_CRYSTAL`) and mints `ID_REPAIR_KIT (20)`, `ID_SHIELD_CELL (21)`, or `ID_TOW_BEACON (10)` (closing the Tow Beacon production gap from V1).
- **Usage** (`useRepairKit`, `useShieldCell`):
  - Strict guards: caller owns `shipId`, `!isShipLocked(shipId)`, `stakedPlanetId == 0`, fleet `status != STATUS_DERELICT`, `!hasActiveSpatialLock(fid)`.
  - Reverts `ShipAlreadyFull` if the target stat (durability or shield) is already at max.
  - Burns 1 consumable via `IResourceVault.burnResource` BEFORE calling `IShipRegistry.repairShip` (+ syncing `IFleetRegistry.repairFleet` if fleet durability < max).

### 3.3 `EquipmentAndStations.sol` (`E06`)
- **Standard Equipment Slots**: Per-ship weapon/armor module levels (tier 1–3) bound to `shipId`, repaired using balance-side resources (`SILICON_IRON` / `HEX_STEEL`).
- **Ancient Gear ERC-721 NFTs**:
  - Small multiplicative combat bonus strictly capped at `<= 1500 bps` (+15% max, P2W ceiling enforced on-chain).
  - `_update` blocks transfers while `equippedToShip[gearId] != 0` unless invoked internally during `onBattleSettled` force-unequip.
  - **Limited Primary Sale**: `buyAncientGearPrimary()` with hard `MAX_PRIMARY_SUPPLY` cap, `nonReentrant`, and pull-withdrawal treasury (`withdrawTreasury()`).
  - **Combat Defeat Drop (`onBattleSettled`)**: `onlyModule` (`CombatEngine`). On non-timeout combat defeat (or when `lootBps > 0`), checks loser's participating ships for equipped Ancient Gear; deterministically selects at most 1 equipped gear item (using `keccak256(challengeId, loserShipIds)`), force-unequips it, and transfers it to `winner`.
- **Derelict Station Exploration (Drand Two-Step)**:
  - `startStationExplore(uint256 stationId)`: requires fleet `STATUS_IDLE` (not docked/locked/derelict), burns exploration FUEL fee, records `targetRound = beacon.latestRound() + 2` (or future round), locks exploration session per player.
  - `claimStationExplore()`: verifies `beacon.getRandomness(targetRound) != 0`, derives loot deterministically from Drand randomness: mints `RESONANCE_CRYSTAL`, `ID_TOW_BEACON`, `ID_BLUEPRINT_VANGUARD`, or an Ancient Gear NFT (respecting supply cap).
- **Special Ship Blueprint Burning (`redeemVanguardBlueprint`)**:
  - Requires fleet `STATUS_DOCKED` at a planet with `SHIPYARD >= 2` and `!hasActiveSpatialLock(fid)`.
  - Burns `1` `ID_BLUEPRINT_VANGUARD (30)` + `HEX_STEEL` + `RESONANCE_CRYSTAL` via `ResourceVault`, then mints `SHIP_VANGUARD (401)` via `IShipRegistry.mintShip` and attaches it to the player's fleet.
- **Metadata**: `_baseURI()` returning `"https://lastmoor.gg/meta/ancient-gear/"`.

### 3.4 `AssetMarketplace.sol` (`E06`)
- **Non-Custodial Approval-Based ERC-721 Marketplace**:
  - Allowlisted NFT collections: `ShipRegistry`, `PlanetManager`, `EquipmentAndStations`.
  - Allowlisted payment modes: `PAY_ETH (0)`, `PAY_FUEL (1)`, `PAY_HEX_STEEL (2)`.
  - **Anti-Wash & Live State Guards (Checked at BOTH `listAsset` AND `buyAsset`)**:
    - `SelfTradeForbidden` (`msg.sender != seller`).
    - Verify `IERC721(nft).ownerOf(tokenId) == seller` and approval exists.
    - If `nft == ShipRegistry`: verify `shipType != SHIP_PIONEER`, `!isShipLocked(tokenId)`, `stakedPlanetId == 0`, and no Ancient Gear equipped on `tokenId`.
    - If `nft == EquipmentAndStations`: verify `equippedToShip[tokenId] == 0`.
  - **Revenue & Tax**:
    - In-game market tax only (`marketTaxBps`, default `500 bps` = 5%, capped at `1000 bps` = 10%). **Zero creator royalties**.
    - `nonReentrant` + pull-withdrawal (`pendingWithdrawals[addr]`, `withdraw()`) for ETH proceeds & treasury tax.
