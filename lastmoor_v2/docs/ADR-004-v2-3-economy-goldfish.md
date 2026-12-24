# ADR-004: Lastmoor v2.3 Economy & Asset Chain — Goldfish Audit Amendments

- **Date**: 2026-12-24
- **Status**: Accepted & Binding for Wave 1 (`E01`–`E04`) & Wave 2 (`E05`–`E06`)
- **Reviewers**: 2 isolated Goldfish subagents (`Economy & Exploit Auditor`, `Bytecode & State Auditor`)
- **Audited Scope**: `docs/lastmoor_v2_3_economy_prd.md`, `docs/WORK_ORDERS_V2_3_ECONOMY.md`, `ILastmoorV2.sol`, `FuelEconomy.sol`, `ResourceVault.sol`, `MarketExchange.sol`, `PlanetManager.sol`, `FleetRegistry.sol`, `CombatRadar.sol`, `ShipRegistry.sol`

---

## 1. BLOCKER Findings & Binding Dispositions

| ID | Source | Severity | Finding | Binding Disposition |
|---|---|---|---|---|
| **G4-01** | `FuelEconomy.sol` (`settleFuelHarvest`) | **BLOCKER** | `effEnd` fell back to `paidUntil` when undocked or docked at another planet, enabling future-hour FUEL minting on early undock or planet switch. | Store `lockedPaidUntil` in `FuelHarvestSession`; add module-only `settleFuelHarvestForFleet(uint256 fleetId)` called by `PlanetManager._releaseBerthAndWork` before clearing `ds.docked`; clamp `effEnd = min(gt, hs.lockedPaidUntil)`. |
| **G4-02** | `FuelEconomy.sol` (`startFuelHarvest` / `settleFuelHarvest`) | **BLOCKER** | `lockedRatePerHour` locked undampened start-of-session rate for up to 720h, defeating `globalFuelCapPerHour / totalGlobalFuelBaseline` dampening. | Replace with MasterChef-style global accumulator `accFuelPerBaseline` (`1e18` scale) checkpointed before every `totalGlobalFuelBaseline` or `globalFuelCapPerHour` mutation; compute yield from `(planetBaseline * deltaAcc) / 1e18` clamped to `lockedPaidUntil`. |
| **G4-03** | `PlanetManager.sol` (`_settleMiningInternal` / `claimTax`) | **BLOCKER** | `claimTax()` always minted `ID_SILICON_IRON` even when mining tax accrued on Resonance Crystal or Hex-Steel planets. | Mint `taxPaid` directly in `rid` (`ID_SILICON_IRON` / `ID_RESONANCE_CRYSTAL` / `ID_HEX_STEEL`) to `ownerOf(ws.planetId)` inside `_settleMiningInternal` (consistent with `FuelEconomy.settleFuelHarvest`) and remove untyped `claimableTax` / `claimTax()`. |
| **G4-04** | `PlanetManager.sol` (`17,356 B` > `16,384 B`) | **BLOCKER** | Exceeded strict `16,384 B` runtime bytecode cap by `+972 B` under `via_ir = false`. | Extract Port Repair subsystem (`joinPortRepair`, `claimPortRepair`, epoch mappings/events/errors) into `FuelEconomy.sol`; remove dead `claimablePortRepair` and redundant `claimTax()`. Target `< 15,200 B`. |
| **G4-05** | `FleetRegistry.sol` (`16,615 B` > `16,384 B`) | **BLOCKER** | Exceeded strict `16,384 B` runtime bytecode cap by `+231 B` under `via_ir = false`. | Factor `_setSector`, `_advanceDerelictQueue`, `_requireOwner`, and `_module(bytes32)`; trim unnecessary public getters. Target `< 15,700 B`. |

---

## 2. MAJOR Findings & Binding Dispositions

| ID | Source | Severity | Finding | Binding Disposition |
|---|---|---|---|---|
| **G4-06** | `FleetRegistry.sol` (`mintPioneer` / `mintTieredFleet`) | **MAJOR** | Did not guard `ownerFleetId[to] != 0`, allowing transferred fleet orphaning or second-fleet mint. | Enforce `if (ownerFleetId[to] != 0) revert RecipientAlreadyHasFleet();` in both functions. |
| **G4-07** | `FleetRegistry.sol` (`_purgeFleet`) | **MAJOR** | Burn left `ownerFleetId[prevOwner]` non-zero, permanently blocking the address from receiving a fleet. | Clear `ownerFleetId[prevOwner] = 0` in `_purgeFleet` before deleting `_fleets[fleetId]`. |
| **G4-08** | `FleetRegistry.sol` (`_update`) | **MAJOR** | Allowed ERC-721 transfer while `STATUS_P2P_LOCKED` or spatially locked in combat. | Block transfer in `_update` when `f.status == STATUS_P2P_LOCKED` or `ICombatRadar(radar).hasActiveSpatialLock(tokenId)` (matching `ShipRegistry._update`). |
| **G4-09** | `PlanetManager.sol` (`undock` / `evict`) | **MAJOR** | Unconditionally restored `STATUS_ACTIVE` even when `durabilityBps < 2000`, resurrecting disabled fleets. | Restore `f.durabilityBps < 2000 ? STATUS_DISABLED : STATUS_ACTIVE`. |
| **G4-10** | `PlanetManager.sol` (`setPlanetPublic`) | **MAJOR** | No check against `SILENTPORT_SALT_ZERO_HASH` or already-registered `planetCoordExists`. | Revert if `zeroSaltCoordHash == SILENTPORT_SALT_ZERO_HASH` or already registered by another planet. |
| **G4-11** | `PlanetManager.sol` (`startMining` / `_planetActiveMiners`) | **MAJOR** | `startMining` did not check `gt < ds.paidUntil`, and `_planetActiveMiners` grew unboundedly. | Enforce `gt < ds.paidUntil` in `startMining`; swap-and-pop `_planetActiveMiners` on settlement/release. |
| **G4-12** | `PlanetManager.sol` (`startRefining` / `settleRefining`) | **MAJOR** | `settleRefining` read live `LINE_REFINING` level (retroactive upgrade boost). | Snapshot `lockedLevel` in `WorkSession` at `startRefining` (reusing `lockedMiningLevel` slot). |
| **G4-13** | `MarketExchange.sol` (`fillSectorOrder`) | **MAJOR** | Verified taker is `STATUS_DOCKED` but did not verify maker is still `STATUS_DOCKED` at `o.sectorId`. | Check `makerFleet.status == STATUS_DOCKED && makerFleet.sectorId == o.sectorId` in `fillSectorOrder`. |
| **G4-14** | `MarketExchange.sol` (`hourlyTradeCount` / self-asset) | **MAJOR** | Global `hourlyTradeCount` enabled `1 wei` wash-trade tax griefing; no `sellResourceId != buyResourceId` check. | Key `hourlyTradeCount` by `(sectorId, hourBucket)` and reject `sellResourceId == buyResourceId`. |
| **G4-15** | `MarketExchange.sol` (`fillDeepSpaceOrder`) | **MAJOR** | Allowed `MOVING`/`DERELICT`/`P2P_LOCKED` takers and skipped `isPlanetCoord` re-check on fill. | Require `taker.status == STATUS_ACTIVE` and `!IPlanetManager(pm).isPlanetCoord(taker.coordHash)` in `fillDeepSpaceOrder`. |
| **G4-16** | `ResourceVault.sol` (`_requireDockedOrSafeAndUnlocked`) | **MAJOR** | `atSafePort` allowed `DERELICT` and `P2P_LOCKED` fleets to bridge cargo at Silentport. | Restrict `atSafePort` to `f.status == STATUS_ACTIVE || f.status == STATUS_DISABLED`. |
| **G4-17** | `FleetRegistry.sol` / `CombatEngine.sol` (Wave 2 Readiness) | **MAJOR** | `ItemConsumables` (`E05`) needs `onlyModule` `repairFleet` hook; `CombatEngine` (`15,940 B`) has only `444 B` headroom for `E06` ancient gear hooks. | Add minimal `repairFleet` to `FleetRegistry` after trim; keep `E06` hook in `CombatEngine` to a single `view` stat-bonus read + post-defeat callback (trim `CombatEngine` first if needed). |

---

## 3. MINOR Findings & Dispositions

- **G4-18 (`FleetRegistry.emergencySelfRepair`)**: Capture `uint8 prev = f.status;` before mutating so `FleetStatusChanged` emits accurate `oldStatus`.
- **G4-19 (`PlanetManager.upgradeBuilding`)**: Revert if `FUEL_ECONOMY == address(0)` instead of silently skipping the `FuelExtractor >= 1` prerequisite.
- **G4-20 (`FuelEconomy.upgradeFuelExtractor`)**: Revert if planet has not been registered (`grade == 0`) instead of silently hardcoding Grade 1 Silicon-Iron.
- **G4-21 (`ILastmoorV2.sol`)**: Update NatSpec header from `v2.2` to `v2.3` and add `settleFuelHarvestForFleet` + `repairFleet` interface entries.
