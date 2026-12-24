// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    IWorldCore,
    IResourceVault,
    IFleetRegistry,
    IPlanetManager,
    IFuelEconomy,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title FuelEconomy
/// @notice Planet tech-tree prerequisite #1 (Fuel Extractor), deterministic planet grade & resource type,
///         MasterChef-style global FUEL emission cap accumulator, prepaid-dock-bounded FUEL harvesting,
///         Shipyard Tow Beacon crafting, and Silentport hourly Port Repair pool.
contract FuelEconomy is IFuelEconomy {
    struct FuelHarvestSession {
        uint256 planetId;
        uint64 startedAt;
        uint64 lockedPaidUntil;
        uint256 lockedBaseRate;
        uint256 startAcc;
        bool active;
    }

    IWorldCore public immutable worldCore;

    uint8 public constant MAX_FUEL_EXTRACTOR_LEVEL = 10;
    uint256 public constant BASE_FUEL_PER_GRADE_LEVEL_HOUR = 10e18;
    uint256 public constant FUEL_EXTRACTOR_UPGRADE_SILICON = 250e18;
    uint256 public constant TOW_BEACON_COST_FUEL = 300e18;
    uint256 public constant TOW_BEACON_COST_HEX = 200e18;
    uint256 public constant HOURLY_PORT_REPAIR_POOL = 1_000e18;
    uint256 public constant T1_LIFETIME_PORT_REPAIR_CAP = 5_000e18;

    uint256 public globalFuelCapPerHour = 5_000e18;
    uint256 public totalGlobalFuelBaseline;
    uint256 public accFuelPerBaseline; // 1e18-scaled cumulative multiplier per 1 wei of planet baseline
    uint64 public lastCheckpointAt;

    mapping(uint256 => uint8) public planetGrade; // 1..3
    mapping(uint256 => uint256) public planetResourceType; // ID_SILICON_IRON / ID_RESONANCE_CRYSTAL / ID_HEX_STEEL
    mapping(uint256 => uint8) public fuelExtractorLevel; // 0..10 (prerequisite >= 1 for all other planet buildings)
    mapping(uint256 => FuelHarvestSession) public harvestSessions;

    // Silentport Port Repair Pool (moved from PlanetManager per ADR-004 G4-04)
    mapping(uint256 => uint256) public t1LifetimeRepairEarned;
    mapping(uint64 => uint256) public epochTotalWeight;
    mapping(uint64 => mapping(address => uint256)) public epochPlayerWeight;
    mapping(uint64 => mapping(address => uint256)) public epochPlayerFleet;
    mapping(uint64 => mapping(address => bool)) public epochClaimed;

    error GamePaused();
    error Unauthorized();
    error NotPlanetOwner();
    error PlanetNotRegistered();
    error NotFleetOwner();
    error FleetNotDocked();
    error FleetNotActive();
    error MaxLevelReached();
    error FuelExtractorNotBuilt();
    error AlreadyHarvesting();
    error NotHarvesting();
    error FleetNotAtShipyard();
    error MustBeInSilentport();
    error EpochNotEnded();
    error AlreadyJoinedEpoch();
    error NothingToClaim();

    event PlanetEconomyInitialized(uint256 indexed planetId, uint8 grade, uint256 resourceType);
    event FuelExtractorUpgraded(uint256 indexed planetId, uint8 newLevel, uint256 totalGlobalBaseline);
    event FuelHarvestStarted(uint256 indexed fleetId, uint256 indexed planetId, uint256 effectiveRatePerHour);
    event FuelHarvestSettled(uint256 indexed fleetId, uint256 indexed planetId, uint256 netFuel, uint256 taxPaid);
    event TowBeaconCrafted(address indexed player, uint256 indexed planetId);
    event PortRepairJoined(uint64 indexed epoch, address indexed player, uint256 indexed fleetId, uint256 weight);
    event PortRepairClaimed(uint64 indexed epoch, address indexed player, uint256 reward);

    modifier whenNotPaused() {
        _checkNotPaused();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert GamePaused();
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
        lastCheckpointAt = worldCore.gameTime();
    }

    function setGlobalFuelCap(uint256 newCapPerHour) external {
        if (msg.sender != worldCore.owner()) revert Unauthorized();
        _checkpointFuel();
        globalFuelCapPerHour = newCapPerHour;
    }

    function registerPlanet(uint256 planetId, bytes32 coordHash) external {
        if (!worldCore.isModule(msg.sender)) revert Unauthorized();
        if (planetGrade[planetId] != 0) return;
        uint256 h = uint256(keccak256(abi.encodePacked(planetId, coordHash)));
        uint8 grade = uint8((h % 3) + 1); // 1..3
        uint256 rRoll = (h >> 8) % 100;
        // 60% Silicon-Iron, 25% Resonance Crystal, 15% Hex-Steel rich vein
        uint256 rType = rRoll < 60
            ? LastmoorKeys.ID_SILICON_IRON
            : (rRoll < 85 ? LastmoorKeys.ID_RESONANCE_CRYSTAL : LastmoorKeys.ID_HEX_STEEL);
        planetGrade[planetId] = grade;
        planetResourceType[planetId] = rType;
        emit PlanetEconomyInitialized(planetId, grade, rType);
    }

    /// @notice Prerequisite #1 building: must reach Lv >= 1 before upgrading any other building on this planet.
    function upgradeFuelExtractor(uint256 planetId) external whenNotPaused {
        IPlanetManager pm = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        if (pm.ownerOf(planetId) != msg.sender) revert NotPlanetOwner();
        uint8 grade = planetGrade[planetId];
        if (grade == 0) revert PlanetNotRegistered();

        uint8 prevLv = fuelExtractorLevel[planetId];
        if (prevLv >= MAX_FUEL_EXTRACTOR_LEVEL) revert MaxLevelReached();
        uint8 nextLv = prevLv + 1;

        _checkpointFuel();

        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(
                msg.sender, LastmoorKeys.ID_SILICON_IRON, uint256(nextLv) * FUEL_EXTRACTOR_UPGRADE_SILICON
            );
        }

        uint256 prevBase = uint256(grade) * uint256(prevLv) * BASE_FUEL_PER_GRADE_LEVEL_HOUR;
        uint256 nextBase = uint256(grade) * uint256(nextLv) * BASE_FUEL_PER_GRADE_LEVEL_HOUR;
        totalGlobalFuelBaseline = totalGlobalFuelBaseline - prevBase + nextBase;
        fuelExtractorLevel[planetId] = nextLv;

        emit FuelExtractorUpgraded(planetId, nextLv, totalGlobalFuelBaseline);
    }

    function planetFuelBaseline(uint256 planetId) public view returns (uint256) {
        return uint256(planetGrade[planetId]) * uint256(fuelExtractorLevel[planetId]) * BASE_FUEL_PER_GRADE_LEVEL_HOUR;
    }

    /// @notice Planet FUEL extraction rate dampened by global emission cap when total baseline exceeds cap.
    function effectiveFuelRatePerHour(uint256 planetId) public view returns (uint256) {
        uint256 baseRate = planetFuelBaseline(planetId);
        if (baseRate == 0) return 0;
        uint256 tot = totalGlobalFuelBaseline;
        if (tot <= globalFuelCapPerHour || tot == 0) return baseRate;
        return (baseRate * globalFuelCapPerHour) / tot;
    }

    function startFuelHarvest(uint256 fleetId, uint256 planetId) external whenNotPaused {
        IFleetRegistry.Fleet memory f = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        (uint256 dockedPid, uint64 paidUntil, bool docked) =
            IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER)).getDockSession(fleetId);
        uint64 gt = worldCore.gameTime();
        if (!docked || dockedPid != planetId || gt >= paidUntil) revert FleetNotDocked();
        if (fuelExtractorLevel[planetId] == 0) revert FuelExtractorNotBuilt();
        if (harvestSessions[fleetId].active) revert AlreadyHarvesting();

        _checkpointFuel();
        uint256 baseRate = planetFuelBaseline(planetId);
        harvestSessions[fleetId] = FuelHarvestSession({
            planetId: planetId,
            startedAt: gt,
            lockedPaidUntil: paidUntil,
            lockedBaseRate: baseRate,
            startAcc: accFuelPerBaseline,
            active: true
        });
        emit FuelHarvestStarted(fleetId, planetId, effectiveFuelRatePerHour(planetId));
    }

    function settleFuelHarvest(uint256 fleetId) external whenNotPaused returns (uint256 netFuel, uint256 taxPaid) {
        if (IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(fleetId).owner != msg.sender) {
            revert NotFleetOwner();
        }
        if (!harvestSessions[fleetId].active) revert NotHarvesting();
        return _settleFuelHarvestInternal(fleetId);
    }

    /// @notice Called by PlanetManager before releasing berth on undock/evict so no dangling session can mint future hours.
    function settleFuelHarvestForFleet(uint256 fleetId) external returns (uint256 netFuel, uint256 taxPaid) {
        if (!worldCore.isModule(msg.sender)) revert Unauthorized();
        if (!harvestSessions[fleetId].active) return (0, 0);
        return _settleFuelHarvestInternal(fleetId);
    }

    /// @notice Official Shipyard crafting source for one-time Tow Beacon (ID_TOW_BEACON = 10).
    function craftTowBeacon(uint256 planetId) external whenNotPaused {
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        uint256 fid = fleets.ownerFleetId(msg.sender);
        if (fid == 0) revert FleetNotAtShipyard();
        bytes32 ch = fleets.getFleet(fid).coordHash;
        if (!IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER)).isFleetAtShipyard(fid, planetId, ch)) {
            revert FleetNotAtShipyard();
        }
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_FUEL, TOW_BEACON_COST_FUEL);
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_HEX_STEEL, TOW_BEACON_COST_HEX);
            IResourceVault(vault).mintResource(msg.sender, LastmoorKeys.ID_TOW_BEACON, 1);
        }
        emit TowBeaconCrafted(msg.sender, planetId);
    }

    /// @notice Hourly Silentport repair pool (strictly requires MAIN_SECTOR_ID; T1 lifetime cap enforced on claim).
    function joinPortRepair(uint256 fleetId) external whenNotPaused {
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status == LastmoorKeys.STATUS_DERELICT) revert FleetNotActive();
        if (f.sectorId != LastmoorKeys.MAIN_SECTOR_ID) revert MustBeInSilentport();

        uint64 gt = worldCore.gameTime();
        uint64 epoch = gt / 3600;
        if (epochPlayerWeight[epoch][msg.sender] != 0) revert AlreadyJoinedEpoch();

        uint64 age = gt > f.firstSeenAt ? gt - f.firstSeenAt : 0;
        uint256 weight = age < 7 days ? 100 : (age < 14 days ? 50 : 20);

        epochPlayerWeight[epoch][msg.sender] = weight;
        epochPlayerFleet[epoch][msg.sender] = fleetId;
        epochTotalWeight[epoch] += weight;
        fleets.touchActivity(fleetId);

        emit PortRepairJoined(epoch, msg.sender, fleetId, weight);
    }

    function claimPortRepair(uint64 epoch) external whenNotPaused returns (uint256 reward) {
        if (epoch >= worldCore.gameTime() / 3600) revert EpochNotEnded();
        if (epochClaimed[epoch][msg.sender]) revert NothingToClaim();

        uint256 w = epochPlayerWeight[epoch][msg.sender];
        if (w == 0) revert NothingToClaim();

        epochClaimed[epoch][msg.sender] = true;
        reward = (HOURLY_PORT_REPAIR_POOL * w) / epochTotalWeight[epoch];

        uint256 fid = epochPlayerFleet[epoch][msg.sender];
        IFleetRegistry.Fleet memory f = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(fid);
        if (f.tier == 1) {
            uint256 earned = t1LifetimeRepairEarned[fid];
            if (earned >= T1_LIFETIME_PORT_REPAIR_CAP) {
                reward = 0;
            } else if (earned + reward > T1_LIFETIME_PORT_REPAIR_CAP) {
                reward = T1_LIFETIME_PORT_REPAIR_CAP - earned;
            }
            t1LifetimeRepairEarned[fid] = earned + reward;
        }

        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0) && reward > 0) {
            IResourceVault(vault).mintResource(msg.sender, LastmoorKeys.ID_FUEL, reward);
        }
        emit PortRepairClaimed(epoch, msg.sender, reward);
    }

    function _checkpointFuel() internal {
        uint64 gt = worldCore.gameTime();
        uint64 prev = lastCheckpointAt;
        if (gt <= prev) return;
        lastCheckpointAt = gt;
        uint256 tot = totalGlobalFuelBaseline;
        if (tot == 0) return;
        uint256 dt = uint256(gt - prev);
        uint256 deltaAcc = tot <= globalFuelCapPerHour
            ? (dt * 1e18) / 3600
            : (dt * globalFuelCapPerHour * 1e18) / (tot * 3600);
        accFuelPerBaseline += deltaAcc;
    }

    function _settleFuelHarvestInternal(uint256 fleetId) internal returns (uint256 netFuel, uint256 taxPaid) {
        _checkpointFuel();
        FuelHarvestSession storage hs = harvestSessions[fleetId];
        uint256 pid = hs.planetId;
        uint64 gt = worldCore.gameTime();
        uint256 deltaAcc = accFuelPerBaseline - hs.startAcc;
        if (gt > hs.lockedPaidUntil && gt > hs.startedAt) {
            uint256 validElapsed = hs.lockedPaidUntil > hs.startedAt ? uint256(hs.lockedPaidUntil - hs.startedAt) : 0;
            deltaAcc = (deltaAcc * validElapsed) / uint256(gt - hs.startedAt);
        }
        uint256 gross = (hs.lockedBaseRate * deltaAcc) / 1e18;
        hs.active = false;

        taxPaid = (gross * 1000) / 10_000;
        netFuel = gross - taxPaid;

        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0) && gross > 0) {
            IResourceVault(vault).creditFleetCargo(fleetId, LastmoorKeys.ID_FUEL, netFuel);
            if (taxPaid > 0) {
                address planetOwner = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER)).ownerOf(pid);
                IResourceVault(vault).mintResource(planetOwner, LastmoorKeys.ID_FUEL, taxPaid);
            }
        }
        emit FuelHarvestSettled(fleetId, pid, netFuel, taxPaid);
    }
}
