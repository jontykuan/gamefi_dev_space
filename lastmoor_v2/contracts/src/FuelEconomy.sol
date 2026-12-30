// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    IShipRegistry,
    IWorldCore,
    IResourceVault,
    IFleetRegistry,
    IPlanetManager,
    IFuelEconomy,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title FuelEconomy
/// @notice Hardened v2.3.1 Planet tech-tree prerequisite #1 (Fuel Extractor), deterministic planet grade & mineral type,
///         strict PER-PLANET global FUEL emission cap (eliminates 40-fleet = 40x bypass), Shipyard Tow Beacon crafting,
///         and fleetId-bound Silentport hourly Port Repair pool (eliminates fleet-transfer sybil double-claim).
contract FuelEconomy is IFuelEconomy {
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
    uint256 public accFuelPerBaseline;
    uint64 public lastCheckpointAt;

    mapping(uint256 => uint8) public planetGrade;
    mapping(uint256 => uint256) public planetResourceType;
    mapping(uint256 => uint8) public fuelExtractorLevel;
    mapping(uint256 => uint256) public planetLastFuelAcc;

    // Silentport Port Repair Pool — strictly bound to fleetId per epoch (G6-B08)
    mapping(uint256 => uint256) public t1LifetimeRepairEarned;
    mapping(uint64 => uint256) public epochTotalWeight;
    mapping(uint64 => mapping(uint256 => uint256)) public epochFleetWeight;
    mapping(uint64 => mapping(uint256 => bool)) public epochFleetClaimed;

    error GamePaused();
    error Unauthorized();
    error NotPlanetOwner();
    error PlanetNotRegistered();
    error NotFleetOwner();
    error FleetNotActive();
    error MaxLevelReached();
    error FuelExtractorNotBuilt();
    error FleetNotAtShipyard();
    error MustBeInSilentport();
    error EpochNotEnded();
    error AlreadyJoinedEpoch();
    error NothingToClaim();

    event PlanetEconomyInitialized(uint256 indexed planetId, uint8 grade, uint256 resourceType);
    event FuelExtractorUpgraded(uint256 indexed planetId, uint8 newLevel, uint256 totalGlobalBaseline);
    event PlanetFuelSettled(uint256 indexed planetId, address indexed owner, uint256 mintedFuel);
    event TowBeaconCrafted(address indexed player, uint256 indexed planetId);
    event PortRepairJoined(uint64 indexed epoch, address indexed player, uint256 indexed fleetId, uint256 weight);
    event PortRepairClaimed(uint64 indexed epoch, address indexed player, uint256 indexed fleetId, uint256 reward);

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
        if (msg.sender != worldCore.modules(LastmoorKeys.PLANET_MANAGER)) revert Unauthorized();
        if (planetGrade[planetId] != 0) return;
        uint256 h = uint256(keccak256(abi.encodePacked(planetId, coordHash)));
        uint8 grade = uint8((h % 3) + 1);
        uint256 rRoll = (h >> 8) % 100;
        uint256 rType = rRoll < 60
            ? LastmoorKeys.ID_SILICON_IRON
            : (rRoll < 85 ? LastmoorKeys.ID_RESONANCE_CRYSTAL : LastmoorKeys.ID_HEX_STEEL);
        planetGrade[planetId] = grade;
        planetResourceType[planetId] = rType;
        emit PlanetEconomyInitialized(planetId, grade, rType);
    }

    /// @notice Prerequisite #1 building: settles accrued FUEL at old level before upgrading (G6-B02).
    function upgradeFuelExtractor(uint256 planetId) external whenNotPaused {
        IPlanetManager pm = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        if (pm.ownerOf(planetId) != msg.sender) revert NotPlanetOwner();
        uint8 grade = planetGrade[planetId];
        if (grade == 0) revert PlanetNotRegistered();

        uint8 prevLv = fuelExtractorLevel[planetId];
        if (prevLv >= MAX_FUEL_EXTRACTOR_LEVEL) revert MaxLevelReached();
        uint8 nextLv = prevLv + 1;

        // Settle prior accrued FUEL at prevLv so nextLv never applies retroactively
        if (prevLv > 0) {
            _settlePlanetFuelInternal(planetId, msg.sender);
        } else {
            _checkpointFuel();
            planetLastFuelAcc[planetId] = accFuelPerBaseline;
        }

        IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
            .burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, uint256(nextLv) * FUEL_EXTRACTOR_UPGRADE_SILICON);

        uint256 prevBase = uint256(grade) * uint256(prevLv) * BASE_FUEL_PER_GRADE_LEVEL_HOUR;
        uint256 nextBase = uint256(grade) * uint256(nextLv) * BASE_FUEL_PER_GRADE_LEVEL_HOUR;
        totalGlobalFuelBaseline = totalGlobalFuelBaseline - prevBase + nextBase;
        fuelExtractorLevel[planetId] = nextLv;

        emit FuelExtractorUpgraded(planetId, nextLv, totalGlobalFuelBaseline);
    }

    function planetFuelBaseline(uint256 planetId) public view returns (uint256) {
        return uint256(planetGrade[planetId]) * uint256(fuelExtractorLevel[planetId]) * BASE_FUEL_PER_GRADE_LEVEL_HOUR;
    }

    function effectiveFuelRatePerHour(uint256 planetId) public view returns (uint256) {
        uint256 baseRate = planetFuelBaseline(planetId);
        if (baseRate == 0) return 0;
        uint256 tot = totalGlobalFuelBaseline;
        if (tot <= globalFuelCapPerHour || tot == 0) return baseRate;
        return (baseRate * globalFuelCapPerHour) / tot;
    }

    /// @notice Strict per-planet FUEL settlement (strictly capped by globalFuelCapPerHour regardless of docked fleets).
    function settlePlanetFuel(uint256 planetId) external whenNotPaused returns (uint256 minted) {
        if (fuelExtractorLevel[planetId] == 0) revert FuelExtractorNotBuilt();
        address pOwner = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER)).ownerOf(planetId);
        if (msg.sender != pOwner && !worldCore.isModule(msg.sender)) revert NotPlanetOwner();
        return _settlePlanetFuelInternal(planetId, pOwner);
    }

    function craftTowBeacon(uint256 planetId) external whenNotPaused {
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        uint256 fid = fleets.ownerFleetId(msg.sender);
        if (fid == 0) revert FleetNotAtShipyard();
        bytes32 ch = fleets.getFleet(fid).coordHash;
        if (!IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER)).isFleetAtShipyard(fid, planetId, ch)) {
            revert FleetNotAtShipyard();
        }
        IResourceVault vault = IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT));
        vault.burnResource(msg.sender, LastmoorKeys.ID_FUEL, TOW_BEACON_COST_FUEL);
        vault.burnResource(msg.sender, LastmoorKeys.ID_HEX_STEEL, TOW_BEACON_COST_HEX);
        vault.mintResource(msg.sender, LastmoorKeys.ID_TOW_BEACON, 1);
        emit TowBeaconCrafted(msg.sender, planetId);
    }

    /// @notice Hourly Silentport repair pool strictly bound to fleetId per epoch (prevents transfer sybil).
    function joinPortRepair(uint256 fleetId) external whenNotPaused {
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status == LastmoorKeys.STATUS_DERELICT) revert FleetNotActive();
        if (f.sectorId != LastmoorKeys.MAIN_SECTOR_ID) revert MustBeInSilentport();

        uint64 gt = worldCore.gameTime();
        uint64 epoch = gt / 3600;
        if (epochFleetWeight[epoch][fleetId] != 0) revert AlreadyJoinedEpoch();

        // K Ruling v2.3.3: Port Repair Pool is newcomer starter funding (no damage gate; pure age weight)
        uint64 age = gt > f.firstSeenAt ? gt - f.firstSeenAt : 0;
        uint256 weight = age < 7 days ? 100 : (age < 14 days ? 50 : 20);

        epochFleetWeight[epoch][fleetId] = weight;
        epochTotalWeight[epoch] += weight;
        fleets.touchActivity(fleetId);

        emit PortRepairJoined(epoch, msg.sender, fleetId, weight);
    }

    function claimPortRepair(uint64 epoch) external whenNotPaused returns (uint256 reward) {
        if (epoch >= worldCore.gameTime() / 3600) revert EpochNotEnded();
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        uint256 fid = fleets.ownerFleetId(msg.sender);
        if (fid == 0) revert NothingToClaim();
        IFleetRegistry.Fleet memory f = fleets.getFleet(fid);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.sectorId != LastmoorKeys.MAIN_SECTOR_ID) revert MustBeInSilentport();
        if (epochFleetClaimed[epoch][fid]) revert NothingToClaim();

        uint256 w = epochFleetWeight[epoch][fid];
        if (w == 0) revert NothingToClaim();

        epochFleetClaimed[epoch][fid] = true;
        reward = (HOURLY_PORT_REPAIR_POOL * w) / epochTotalWeight[epoch];

        if (f.tier == 1) {
            uint256 earned = t1LifetimeRepairEarned[fid];
            if (earned >= T1_LIFETIME_PORT_REPAIR_CAP) {
                reward = 0;
            } else if (earned + reward > T1_LIFETIME_PORT_REPAIR_CAP) {
                reward = T1_LIFETIME_PORT_REPAIR_CAP - earned;
            }
            t1LifetimeRepairEarned[fid] = earned + reward;
        }

        if (reward > 0) {
            IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
                .mintResource(msg.sender, LastmoorKeys.ID_FUEL, reward);
        }
        emit PortRepairClaimed(epoch, msg.sender, fid, reward);
    }

    // ─── K Ruling v2.4.3 #2 + PRD §4 Anti-Sybil: Single-Ship Silentport Dispatch (Auto-Settled) ───
    struct PortDispatch {
        address owner;
        uint256 fleetId;
        uint64 startedAt;
        uint64 lastSettledAt;
        bool isFlagship;
        bool active;
    }

    uint256 public constant PORT_DISPATCH_FUEL_PER_HOUR = 120e18;
    mapping(uint256 => PortDispatch) public portDispatches;
    mapping(uint256 => uint256) public fleetFlagshipDispatched;
    mapping(uint256 => uint256) public portDispatchWeight;
    mapping(uint256 => uint256) public portDispatchLastAcc;
    uint256 public totalPortDispatchWeight;
    uint256 public accPortFuelPerWeight;
    uint64 public lastPortDispatchCheckpointAt;

    event ShipDispatchedToPort(uint256 indexed shipId, uint256 indexed fleetId, address indexed owner, bool isFlagship);
    event PortDispatchSettled(uint256 indexed shipId, address indexed owner, uint256 fuelMinted);
    event ShipRecalledFromPort(uint256 indexed shipId, uint256 indexed fleetId, address indexed owner, uint256 fuelMinted);

    function isFleetBlockedByPortDispatch(uint256 fleetId) external view returns (bool) {
        return fleetFlagshipDispatched[fleetId] > 0;
    }

    function _previewPortDispatchAcc(uint64 gt) internal view returns (uint256) {
        uint64 prev = lastPortDispatchCheckpointAt;
        if (prev == 0 || gt <= prev) return accPortFuelPerWeight;
        uint256 totW = totalPortDispatchWeight;
        if (totW == 0) return accPortFuelPerWeight;
        uint256 dt = uint256(gt - prev);
        // Uncongested: 1.2 FUEL/hr per weight (120 FUEL/hr at w=100); Congested: hard-capped at HOURLY_PORT_REPAIR_POOL (1,000 FUEL/hr)
        uint256 uncappedHourly = (totW * PORT_DISPATCH_FUEL_PER_HOUR) / 100;
        uint256 deltaAcc = uncappedHourly <= HOURLY_PORT_REPAIR_POOL
            ? (dt * PORT_DISPATCH_FUEL_PER_HOUR * 1e18) / (100 * 3600)
            : (dt * HOURLY_PORT_REPAIR_POOL * 1e18) / (totW * 3600);
        return accPortFuelPerWeight + deltaAcc;
    }

    function _checkpointPortDispatch() internal {
        uint64 gt = worldCore.gameTime();
        if (lastPortDispatchCheckpointAt == 0) {
            lastPortDispatchCheckpointAt = gt;
            return;
        }
        if (gt <= lastPortDispatchCheckpointAt) return;
        accPortFuelPerWeight = _previewPortDispatchAcc(gt);
        lastPortDispatchCheckpointAt = gt;
    }

    function pendingPortDispatchFuel(uint256 shipId) public view returns (uint256) {
        PortDispatch memory d = portDispatches[shipId];
        if (!d.active) return 0;
        uint256 w = portDispatchWeight[shipId];
        if (w == 0) return 0;
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(d.fleetId);
        if (f.owner != d.owner || f.status == LastmoorKeys.STATUS_DERELICT) return 0;

        uint256 curAcc = _previewPortDispatchAcc(worldCore.gameTime());
        uint256 lastAcc = portDispatchLastAcc[shipId];
        if (curAcc <= lastAcc) return 0;
        uint256 raw = (w * (curAcc - lastAcc)) / 1e18;

        if (f.tier == 1) {
            uint256 earned = t1LifetimeRepairEarned[d.fleetId];
            if (earned >= T1_LIFETIME_PORT_REPAIR_CAP) return 0;
            if (earned + raw > T1_LIFETIME_PORT_REPAIR_CAP) {
                raw = T1_LIFETIME_PORT_REPAIR_CAP - earned;
            }
        }
        return raw;
    }

    function dispatchShipToPort(uint256 shipId, bool isFlagship) external whenNotPaused {
        if (portDispatches[shipId].active) revert AlreadyJoinedEpoch();
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        uint256 fid = fleets.ownerFleetId(msg.sender);
        if (fid == 0) revert FleetNotActive();
        IFleetRegistry.Fleet memory f = fleets.getFleet(fid);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status == LastmoorKeys.STATUS_DERELICT) revert FleetNotActive();
        if (f.sectorId != LastmoorKeys.MAIN_SECTOR_ID) revert MustBeInSilentport();

        // Anti-Sybil: verify actual ship ownership & unlocked status in ShipRegistry
        address shipReg = worldCore.modules(LastmoorKeys.SHIP_REGISTRY);
        if (shipReg != address(0)) {
            if (IShipRegistry(shipReg).ownerOf(shipId) != msg.sender) revert NotFleetOwner();
            IShipRegistry.Ship memory sh = IShipRegistry(shipReg).getShip(shipId);
            if (sh.stakedPlanetId != 0 || IShipRegistry(shipReg).isShipLocked(shipId)) revert FleetNotActive();
        }

        _checkpointPortDispatch();
        uint64 gt = worldCore.gameTime();
        // PRD §4 stepped survival weight anchored to fleet.firstSeenAt: 0-7d=100, 8-14d=50, 15d+=20
        uint64 age = gt > f.firstSeenAt ? gt - f.firstSeenAt : 0;
        uint256 weight = age < 7 days ? 100 : (age < 14 days ? 50 : 20);

        portDispatches[shipId] = PortDispatch({
            owner: msg.sender,
            fleetId: fid,
            startedAt: gt,
            lastSettledAt: gt,
            isFlagship: isFlagship,
            active: true
        });
        portDispatchWeight[shipId] = weight;
        portDispatchLastAcc[shipId] = accPortFuelPerWeight;
        totalPortDispatchWeight += weight;

        if (isFlagship) {
            fleetFlagshipDispatched[fid] += 1;
        }
        fleets.touchActivity(fid);
        emit ShipDispatchedToPort(shipId, fid, msg.sender, isFlagship);
    }

    function settlePortDispatch(uint256 shipId) public whenNotPaused returns (uint256 minted) {
        PortDispatch storage d = portDispatches[shipId];
        if (!d.active) revert NothingToClaim();
        _checkpointPortDispatch();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(d.fleetId);
        uint256 w = portDispatchWeight[shipId];
        uint256 curAcc = accPortFuelPerWeight;
        uint256 prevAcc = portDispatchLastAcc[shipId];
        portDispatchLastAcc[shipId] = curAcc;
        d.lastSettledAt = worldCore.gameTime();

        if (f.owner == d.owner && f.status != LastmoorKeys.STATUS_DERELICT && w > 0 && curAcc > prevAcc) {
            minted = (w * (curAcc - prevAcc)) / 1e18;
            if (f.tier == 1) {
                uint256 earned = t1LifetimeRepairEarned[d.fleetId];
                if (earned >= T1_LIFETIME_PORT_REPAIR_CAP) {
                    minted = 0;
                } else if (earned + minted > T1_LIFETIME_PORT_REPAIR_CAP) {
                    minted = T1_LIFETIME_PORT_REPAIR_CAP - earned;
                }
                t1LifetimeRepairEarned[d.fleetId] = earned + minted;
            }
        }

        if (minted > 0) {
            IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
                .mintResource(d.owner, LastmoorKeys.ID_FUEL, minted);
        }
        emit PortDispatchSettled(shipId, d.owner, minted);
    }

    function recallShipFromPort(uint256 shipId) external whenNotPaused returns (uint256 minted) {
        PortDispatch storage d = portDispatches[shipId];
        if (!d.active) revert NothingToClaim();
        if (d.owner != msg.sender) revert NotFleetOwner();
        minted = settlePortDispatch(shipId);
        uint256 fid = d.fleetId;
        uint256 w = portDispatchWeight[shipId];
        if (w > 0 && totalPortDispatchWeight >= w) {
            totalPortDispatchWeight -= w;
        }
        portDispatchWeight[shipId] = 0;
        if (d.isFlagship && fleetFlagshipDispatched[fid] > 0) {
            fleetFlagshipDispatched[fid] -= 1;
        }
        d.active = false;
        emit ShipRecalledFromPort(shipId, fid, msg.sender, minted);
    }

    /// @notice GM rescue: forcefully recalls a stuck flagship dispatch from Silentport.
    function gmForceRecallPortDispatch(uint256 shipId) external {
        if (!worldCore.isGM(msg.sender)) revert NotFleetOwner();
        PortDispatch storage d = portDispatches[shipId];
        if (!d.active) revert NothingToClaim();
        _checkpointPortDispatch();
        uint256 fid = d.fleetId;
        address ownerAddr = d.owner;
        uint256 w = portDispatchWeight[shipId];
        if (w > 0 && totalPortDispatchWeight >= w) {
            totalPortDispatchWeight -= w;
        }
        portDispatchWeight[shipId] = 0;
        if (d.isFlagship && fleetFlagshipDispatched[fid] > 0) {
            fleetFlagshipDispatched[fid] -= 1;
        }
        d.active = false;
        emit ShipRecalledFromPort(shipId, fid, ownerAddr, 0);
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

    function _settlePlanetFuelInternal(uint256 planetId, address recipient) internal returns (uint256 minted) {
        _checkpointFuel();
        uint256 deltaAcc = accFuelPerBaseline - planetLastFuelAcc[planetId];
        planetLastFuelAcc[planetId] = accFuelPerBaseline;
        uint256 baseRate = planetFuelBaseline(planetId);
        minted = (baseRate * deltaAcc) / 1e18;
        if (minted > 0) {
            IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
                .mintResource(recipient, LastmoorKeys.ID_FUEL, minted);
        }
        emit PlanetFuelSettled(planetId, recipient, minted);
    }
}
