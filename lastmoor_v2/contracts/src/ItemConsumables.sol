// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IFleetRegistry,
    IPlanetManager,
    ICombatRadar,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title ItemConsumables
/// @notice Hardened v2.3.1 consumables: proportional fleet durability recovery in useRepairKit
///         (eliminates 1-point ship damage farming +2500 bps fleet durability).
contract ItemConsumables {
    IWorldCore public immutable worldCore;

    uint256 public constant REPAIR_KIT_SILICON = 50e18;
    uint256 public constant REPAIR_KIT_HEX = 10e18;
    uint256 public constant SHIELD_CELL_CRYSTAL = 30e18;
    uint256 public constant SHIELD_CELL_SILICON = 20e18;
    uint256 public constant TOW_BEACON_HEX = 40e18;
    uint256 public constant TOW_BEACON_CRYSTAL = 20e18;

    uint16 public constant REPAIR_KIT_RESTORE_BPS = 4_000;
    uint16 public constant SHIELD_CELL_RESTORE_BPS = 5_000;
    uint16 public constant FLEET_REPAIR_BUMP_BPS = 2_500;

    error GamePaused();
    error InvalidQuantity();
    error InvalidItemId();
    error NotShipOwner();
    error ShipUnavailable();
    error FleetUnavailable();
    error FleetSpatiallyLocked();
    error PlanetFacilityRequired();
    error ShipAlreadyFull();

    event ConsumableCrafted(address indexed player, uint256 indexed itemId, uint256 quantity);
    event RepairKitUsed(address indexed player, uint256 indexed shipId, uint32 newDurability);
    event ShieldCellUsed(address indexed player, uint256 indexed shipId, uint32 newShield);

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
    }

    function craftConsumable(uint256 itemId, uint256 quantity) external whenNotPaused {
        if (quantity == 0) revert InvalidQuantity();
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        uint256 fid = fleets.ownerFleetId(msg.sender);
        if (fid == 0) revert FleetUnavailable();
        address radar = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fid)) revert FleetSpatiallyLocked();

        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        (uint256 planetId, uint64 paidUntil, bool docked) = planets.getDockSession(fid);
        if (!docked || worldCore.gameTime() >= paidUntil) revert PlanetFacilityRequired();
        if (
            planets.getPlanetBuildingLevel(planetId, LastmoorKeys.LINE_REFINING) == 0
                && planets.getPlanetBuildingLevel(planetId, LastmoorKeys.LINE_SHIPYARD) == 0
        ) {
            revert PlanetFacilityRequired();
        }

        IResourceVault vault = IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT));
        if (itemId == LastmoorKeys.ID_REPAIR_KIT) {
            vault.burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, REPAIR_KIT_SILICON * quantity);
            vault.burnResource(msg.sender, LastmoorKeys.ID_HEX_STEEL, REPAIR_KIT_HEX * quantity);
        } else if (itemId == LastmoorKeys.ID_SHIELD_CELL) {
            vault.burnResource(msg.sender, LastmoorKeys.ID_RESONANCE_CRYSTAL, SHIELD_CELL_CRYSTAL * quantity);
            vault.burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, SHIELD_CELL_SILICON * quantity);
        } else if (itemId == LastmoorKeys.ID_TOW_BEACON) {
            vault.burnResource(msg.sender, LastmoorKeys.ID_HEX_STEEL, TOW_BEACON_HEX * quantity);
            vault.burnResource(msg.sender, LastmoorKeys.ID_RESONANCE_CRYSTAL, TOW_BEACON_CRYSTAL * quantity);
        } else {
            revert InvalidItemId();
        }

        vault.mintResource(msg.sender, itemId, quantity);
        emit ConsumableCrafted(msg.sender, itemId, quantity);
    }

    function useRepairKit(uint256 shipId) external whenNotPaused {
        (IShipRegistry ships, IShipRegistry.Ship memory s, IFleetRegistry fleets, uint256 fid, IFleetRegistry.Fleet memory f) =
            _validateShipUse(shipId);
        if (s.durability >= s.maxDurability) revert ShipAlreadyFull();

        IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
            .burnResource(msg.sender, LastmoorKeys.ID_REPAIR_KIT, 1);

        uint32 addDur = uint32((uint256(s.maxDurability) * REPAIR_KIT_RESTORE_BPS) / 10_000);
        if (addDur == 0) addDur = 1;
        uint32 newDur = s.durability + addDur;
        if (newDur > s.maxDurability) newDur = s.maxDurability;
        uint32 actualAdded = newDur - s.durability;

        ships.repairShip(shipId, newDur, s.shield);

        // Proportional fleet durability recovery; < 5% actual ship repair grants 0 fleet bump (G6-B06)
        if (f.durabilityBps < 10_000 && uint256(actualAdded) * 100 >= uint256(s.maxDurability) * 5) {
            uint256 bump = (uint256(actualAdded) * 5_000) / uint256(s.maxDurability);
            if (bump > FLEET_REPAIR_BUMP_BPS) bump = FLEET_REPAIR_BUMP_BPS;
            uint16 newFleetBps = f.durabilityBps + uint16(bump);
            if (newFleetBps > 10_000) newFleetBps = 10_000;
            fleets.repairFleet(fid, newFleetBps);
        }

        emit RepairKitUsed(msg.sender, shipId, newDur);
    }

    function useShieldCell(uint256 shipId) external whenNotPaused {
        (IShipRegistry ships, IShipRegistry.Ship memory s,,,) = _validateShipUse(shipId);
        if (s.shield >= s.maxShield) revert ShipAlreadyFull();

        IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
            .burnResource(msg.sender, LastmoorKeys.ID_SHIELD_CELL, 1);

        uint32 addShd = uint32((uint256(s.maxShield) * SHIELD_CELL_RESTORE_BPS) / 10_000);
        if (addShd == 0) addShd = 1;
        uint32 newShd = s.shield + addShd;
        if (newShd > s.maxShield) newShd = s.maxShield;

        ships.repairShip(shipId, s.durability, newShd);
        emit ShieldCellUsed(msg.sender, shipId, newShd);
    }

    function _validateShipUse(uint256 shipId)
        internal
        view
        returns (
            IShipRegistry ships,
            IShipRegistry.Ship memory s,
            IFleetRegistry fleets,
            uint256 fid,
            IFleetRegistry.Fleet memory f
        )
    {
        ships = IShipRegistry(worldCore.modules(LastmoorKeys.SHIP_REGISTRY));
        if (ships.ownerOf(shipId) != msg.sender) revert NotShipOwner();
        s = ships.getShip(shipId);
        if (s.stakedPlanetId != 0 || ships.isShipLocked(shipId)) revert ShipUnavailable();

        fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        fid = fleets.ownerFleetId(msg.sender);
        if (fid == 0) revert FleetUnavailable();
        f = fleets.getFleet(fid);
        if (f.status == LastmoorKeys.STATUS_DERELICT) revert FleetUnavailable();

        address radar = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fid)) revert FleetSpatiallyLocked();
    }
}
