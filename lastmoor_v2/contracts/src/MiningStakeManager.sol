// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IFleetRegistry,
    IPlanetManager,
    IFuelEconomy,
    ICombatRadar,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title MiningStakeManager
/// @notice Wave 2 (E05): Stake non-Pioneer ships on planets for passive mineral harvesting.
///         Recall pays FUEL fee to the current planet owner and credits net yield to fleet cargo
///         so recalled minerals enter future combat loot snapshots.
contract MiningStakeManager {
    struct StakeInfo {
        address owner;
        uint256 planetId;
        uint256 resourceId;
        uint64 startedAt;
        uint256 ratePerSec;
        bool active;
    }

    IWorldCore public immutable worldCore;

    uint256 public constant BASE_STAKE_RATE_PER_SEC = 5e14;
    uint256 public constant RECALL_BASE_FUEL = 10e18;
    uint256 public constant RECALL_FUEL_PER_HOUR = 1e18;
    uint256 public constant MAX_RECALL_FUEL = 200e18;

    mapping(uint256 => StakeInfo) private _stakes;

    error GamePaused();
    error NotShipOwner();
    error PioneerCannotStake();
    error ShipUnavailable();
    error FleetNotDockedAtPlanet();
    error FleetSpatiallyLocked();
    error FuelExtractorRequired();
    error VeinDepleted();
    error NotStaked();

    event ShipStaked(uint256 indexed shipId, address indexed owner, uint256 indexed planetId, uint256 resourceId, uint256 ratePerSec);
    event ShipRecalled(uint256 indexed shipId, address indexed owner, uint256 indexed planetId, uint256 netYield, uint256 fuelFeePaid, address feeRecipient);

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
    }

    function getStake(uint256 shipId) external view returns (StakeInfo memory) {
        return _stakes[shipId];
    }

    function stakeShip(uint256 shipId, uint256 planetId) external whenNotPaused {
        IShipRegistry ships = IShipRegistry(worldCore.modules(LastmoorKeys.SHIP_REGISTRY));
        if (ships.ownerOf(shipId) != msg.sender) revert NotShipOwner();
        IShipRegistry.Ship memory s = ships.getShip(shipId);
        if (s.shipType == LastmoorKeys.SHIP_PIONEER) revert PioneerCannotStake();
        if (s.stakedPlanetId != 0 || ships.isShipLocked(shipId) || ships.isDisabled(shipId)) revert ShipUnavailable();

        uint256 fid = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).ownerFleetId(msg.sender);
        if (fid == 0) revert FleetNotDockedAtPlanet();
        address radar = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fid)) revert FleetSpatiallyLocked();

        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        (uint256 dockedPlanet,, bool docked) = planets.getDockSession(fid);
        if (!docked || dockedPlanet != planetId) revert FleetNotDockedAtPlanet();

        IFuelEconomy fuelEco = IFuelEconomy(worldCore.modules(LastmoorKeys.FUEL_ECONOMY));
        if (address(fuelEco) == address(0) || fuelEco.fuelExtractorLevel(planetId) == 0) {
            revert FuelExtractorRequired();
        }
        if (planets.getPlanetVein(planetId) == 0) revert VeinDepleted();

        uint8 miningLv = planets.getPlanetBuildingLevel(planetId, LastmoorKeys.LINE_MINING);
        uint256 rate = BASE_STAKE_RATE_PER_SEC * (miningLv == 0 ? 1 : uint256(miningLv)) * (1 + uint256(s.cargoCap) / 800);
        uint256 rid = fuelEco.planetResourceType(planetId);
        if (rid == 0) rid = LastmoorKeys.ID_SILICON_IRON;

        _stakes[shipId] = StakeInfo({
            owner: msg.sender,
            planetId: planetId,
            resourceId: rid,
            startedAt: worldCore.gameTime(),
            ratePerSec: rate,
            active: true
        });

        ships.stakeShipForMining(msg.sender, shipId, uint64(planetId));
        emit ShipStaked(shipId, msg.sender, planetId, rid, rate);
    }

    function recallShip(uint256 shipId) external whenNotPaused returns (uint256 netYield, uint256 fuelFee) {
        StakeInfo memory st = _stakes[shipId];
        if (!st.active || st.owner != msg.sender) revert NotStaked();
        delete _stakes[shipId];

        uint64 gt = worldCore.gameTime();
        uint256 elapsed = gt > st.startedAt ? uint256(gt - st.startedAt) : 0;

        fuelFee = RECALL_BASE_FUEL + (elapsed / 3600) * RECALL_FUEL_PER_HOUR;
        if (fuelFee > MAX_RECALL_FUEL) fuelFee = MAX_RECALL_FUEL;

        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        address planetOwner = planets.ownerOf(st.planetId);
        IResourceVault vault = IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT));

        if (fuelFee > 0 && planetOwner != msg.sender) {
            vault.transferResource(msg.sender, planetOwner, LastmoorKeys.ID_FUEL, fuelFee);
        } else if (planetOwner == msg.sender) {
            fuelFee = 0;
        }

        uint256 rawYield = elapsed * st.ratePerSec;
        netYield = rawYield > 0 ? planets.consumeVein(st.planetId, rawYield) : 0;

        IShipRegistry(worldCore.modules(LastmoorKeys.SHIP_REGISTRY)).unstakeShipFromMining(msg.sender, shipId);

        uint256 fid = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).ownerFleetId(msg.sender);
        if (netYield > 0 && fid != 0) {
            vault.creditFleetCargo(fid, st.resourceId, netYield);
        }

        emit ShipRecalled(shipId, msg.sender, st.planetId, netYield, fuelFee, planetOwner);
    }
}
