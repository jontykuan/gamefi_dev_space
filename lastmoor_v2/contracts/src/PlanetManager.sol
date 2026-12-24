// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {
    IWorldCore,
    IResourceVault,
    IFleetRegistry,
    IPlanetManager,
    ICombatRadar,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title PlanetManager
/// @notice Pure prepaid docking with voluntary undock & derelict-safe eviction, dual mining/refining lines,
///         5-line upgrades, shipyard T2/T3 builds, hourly Silentport repair with T1 lifetime cap,
///         valuation snapshot, and instant tax split on Planet NFT transfer.
contract PlanetManager is ERC721, IPlanetManager {
    struct Planet {
        bytes32 coordHash;
        bytes32 zeroSaltCoordHash;
        uint64 sectorId;
        uint64 lastActiveAt;
        uint256 veinRemaining;
        uint16 miningTaxBps;
        uint16 refineTaxBps;
        uint16 activeBerths;
        uint8[5] buildingLevels; // BERTH, COMM, SHIPYARD, MINING, REFINING
        bool isPublic;
    }

    struct DockSession {
        uint256 planetId;
        uint64 paidUntil;
        bool docked;
    }

    struct WorkSession {
        uint256 planetId;
        uint64 startedAt;
        uint16 lockedTaxBps;
        uint256 recipeId;
        bool active;
    }

    struct PlanetMarketSnapshot {
        uint256 planetId;
        uint64 sectorId;
        uint256 veinRemaining;
        uint256 pendingUnsettledTax;
        uint16 activeBerths;
        uint16 maxBerths;
        uint16 miningTaxBps;
        uint16 refineTaxBps;
        uint8[5] buildingLevels;
    }

    IWorldCore public immutable worldCore;

    uint16 public constant MAX_TAX_BPS = 2500;
    uint256 public constant BASE_MINING_RATE_PER_SEC = 1e15;
    uint256 public constant HOURLY_PORT_REPAIR_POOL = 1_000e18;
    uint256 public constant T1_LIFETIME_PORT_REPAIR_CAP = 5_000e18;
    uint256 public constant DOCK_FEE_PER_HOUR = 1e18;

    uint256 public nextPlanetId = 1;
    mapping(uint256 => Planet) private _planets;
    mapping(uint64 => uint256) public sectorCommRelayCount;

    mapping(uint256 => DockSession) private _dockSessions;
    mapping(uint256 => WorkSession) private _miningSessions;
    mapping(uint256 => WorkSession) private _refiningSessions;
    mapping(uint256 => uint256[]) private _planetActiveMiners;

    mapping(address => uint256) public claimableTax;
    mapping(address => uint256) public claimablePortRepair;
    mapping(uint256 => uint256) public t1LifetimeRepairEarned;

    mapping(uint64 => uint256) public epochTotalWeight;
    mapping(uint64 => mapping(address => uint256)) public epochPlayerWeight;
    mapping(uint64 => mapping(address => uint256)) public epochPlayerFleet;
    mapping(uint64 => mapping(address => bool)) public epochClaimed;

    error GamePaused();
    error UnauthorizedModule();
    error NotFleetOwner();
    error NotPlanetOwner();
    error InvalidHours();
    error CoordMismatch();
    error BerthFull();
    error FleetNotActive();
    error FleetSpatiallyLocked();
    error FleetNotDocked();
    error DockNotExpired();
    error AlreadyWorking();
    error NotWorking();
    error InvalidBuildingLine();
    error InvalidTaxRate();
    error EpochNotEnded();
    error AlreadyJoinedEpoch();
    error NothingToClaim();
    error ShipyardLevelTooLow();
    error ZeroCoordHash();

    event PlanetDiscovered(uint256 indexed planetId, address indexed owner, bytes32 coordHash, uint64 sectorId);
    event FleetDocked(uint256 indexed fleetId, uint256 indexed planetId, uint64 paidUntil);
    event FleetUndocked(uint256 indexed fleetId, uint256 indexed planetId);
    event FleetEvicted(uint256 indexed fleetId, uint256 indexed planetId, address indexed executor);
    event MiningStarted(uint256 indexed fleetId, uint256 indexed planetId, uint16 lockedTaxBps);
    event RefiningStarted(uint256 indexed fleetId, uint256 indexed planetId, uint256 recipeId, uint16 lockedTaxBps);
    event MiningSettled(uint256 indexed fleetId, uint256 indexed planetId, uint256 netYield, uint256 taxPaid);
    event RefiningSettled(uint256 indexed fleetId, uint256 indexed planetId, uint256 outputAmount, uint256 taxPaid);
    event BuildingUpgraded(uint256 indexed planetId, uint8 line, uint8 newLevel);
    event PortRepairJoined(uint64 indexed epoch, address indexed player, uint256 indexed fleetId, uint256 weight);
    event PortRepairClaimed(uint64 indexed epoch, address indexed player, uint256 reward);

    modifier whenNotPaused() {
        _checkNotPaused();
        _;
    }

    modifier onlyModule() {
        _checkModule();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert GamePaused();
    }

    function _checkModule() internal view {
        if (!worldCore.isModule(msg.sender)) revert UnauthorizedModule();
    }

    function _vault() internal view returns (address) {
        return worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
    }

    function _gt() internal view returns (uint64) {
        return worldCore.gameTime();
    }

    function _fleets() internal view returns (IFleetRegistry) {
        return IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
    }

    constructor(address worldCore_) ERC721("Lastmoor Planet", "LMPLN") {
        worldCore = IWorldCore(worldCore_);
    }

    function discoverPlanet(address finder, bytes32 coordHash, uint64 sectorId)
        external
        onlyModule
        returns (uint256 planetId)
    {
        planetId = nextPlanetId++;
        _planets[planetId] = Planet({
            coordHash: coordHash,
            zeroSaltCoordHash: bytes32(0),
            sectorId: sectorId,
            lastActiveAt: _gt(),
            veinRemaining: 100_000e18,
            miningTaxBps: 1000,
            refineTaxBps: 500,
            activeBerths: 0,
            buildingLevels: [uint8(1), 0, 0, 1, 0],
            isPublic: false
        });
        _mint(finder, planetId);
        emit PlanetDiscovered(planetId, finder, coordHash, sectorId);
    }

    function setPlanetTaxes(uint256 planetId, uint16 miningTaxBps, uint16 refineTaxBps) external whenNotPaused {
        _requirePlanetOwner(planetId);
        if (miningTaxBps > MAX_TAX_BPS || refineTaxBps > MAX_TAX_BPS) revert InvalidTaxRate();
        Planet storage p = _planets[planetId];
        p.miningTaxBps = miningTaxBps;
        p.refineTaxBps = refineTaxBps;
    }

    /// @notice Marks a planet public and sets its verified BN254 Poseidon2 salt=0 hash for Tow Beacon & public docking.
    function setPlanetPublic(uint256 planetId, bool isPublic, bytes32 zeroSaltCoordHash) external whenNotPaused {
        _requirePlanetOwner(planetId);
        if (isPublic && zeroSaltCoordHash == bytes32(0)) revert ZeroCoordHash();
        Planet storage p = _planets[planetId];
        p.isPublic = isPublic;
        if (isPublic) {
            p.zeroSaltCoordHash = zeroSaltCoordHash;
        }
    }

    function dock(uint256 fleetId, uint256 planetId, uint32 hoursToBuy) external whenNotPaused {
        if (hoursToBuy == 0 || hoursToBuy > 720) revert InvalidHours();
        (IFleetRegistry fleets, IFleetRegistry.Fleet memory f) = _requireFleetOwner(fleetId);
        if (f.status != LastmoorKeys.STATUS_ACTIVE) revert FleetNotActive();

        address radar = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fleetId)) {
            revert FleetSpatiallyLocked();
        }

        Planet storage p = _planets[planetId];
        bytes32 expectedHash = p.isPublic ? p.zeroSaltCoordHash : p.coordHash;
        if (f.coordHash != expectedHash) revert CoordMismatch();
        if (p.activeBerths >= _maxBerths(p)) revert BerthFull();

        address vault = _vault();
        if (vault != address(0)) {
            IResourceVault(vault).transferResource(
                msg.sender, ownerOf(planetId), LastmoorKeys.ID_FUEL, uint256(hoursToBuy) * DOCK_FEE_PER_HOUR
            );
        }

        uint64 gt = _gt();
        uint64 paidUntil = gt + uint64(hoursToBuy) * 3600;
        p.activeBerths += 1;
        p.lastActiveAt = gt;
        _dockSessions[fleetId] = DockSession({planetId: planetId, paidUntil: paidUntil, docked: true});
        fleets.setFleetStatus(fleetId, LastmoorKeys.STATUS_DOCKED);

        emit FleetDocked(fleetId, planetId, paidUntil);
    }

    /// @notice Voluntary undock: settles active work, releases berth, restores ACTIVE (or DISABLED if durability < 2000).
    function undock(uint256 fleetId) external whenNotPaused {
        (IFleetRegistry fleets,) = _requireFleetOwner(fleetId);
        DockSession storage ds = _dockSessions[fleetId];
        if (!ds.docked) revert FleetNotDocked();

        uint256 planetId = _releaseBerthAndWork(fleetId, _gt());
        fleets.setFleetStatus(fleetId, LastmoorKeys.STATUS_ACTIVE);
        emit FleetUndocked(fleetId, planetId);
    }

    /// @notice Permissionless eviction for expired berths OR derelict/purged fleets (prevents derelict berth bricking).
    function evict(uint256 fleetId) external whenNotPaused {
        DockSession storage ds = _dockSessions[fleetId];
        if (!ds.docked) revert FleetNotDocked();

        IFleetRegistry fleets = _fleets();
        IFleetRegistry.Fleet memory f = fleets.getFleet(fleetId);
        bool isDerelictOrGone = (f.owner == address(0) || f.status == LastmoorKeys.STATUS_DERELICT);

        uint64 gt = _gt();
        if (!isDerelictOrGone && gt <= ds.paidUntil) revert DockNotExpired();

        uint256 planetId = _releaseBerthAndWork(fleetId, gt);
        if (!isDerelictOrGone) {
            fleets.setFleetStatus(fleetId, LastmoorKeys.STATUS_ACTIVE);
        }
        emit FleetEvicted(fleetId, planetId, msg.sender);
    }

    function startMining(uint256 fleetId, uint256 planetId) external whenNotPaused {
        _requireFleetOwner(fleetId);
        _requireDockedAt(fleetId, planetId);
        if (_miningSessions[fleetId].active) revert AlreadyWorking();

        uint16 lockedTax = _planets[planetId].miningTaxBps;
        _miningSessions[fleetId] = WorkSession({
            planetId: planetId,
            startedAt: _gt(),
            lockedTaxBps: lockedTax,
            recipeId: 0,
            active: true
        });
        _planetActiveMiners[planetId].push(fleetId);
        emit MiningStarted(fleetId, planetId, lockedTax);
    }

    function startRefining(uint256 fleetId, uint256 planetId, uint256 recipeId) external whenNotPaused {
        _requireFleetOwner(fleetId);
        _requireDockedAt(fleetId, planetId);
        if (_refiningSessions[fleetId].active) revert AlreadyWorking();

        uint16 lockedTax = _planets[planetId].refineTaxBps;
        _refiningSessions[fleetId] = WorkSession({
            planetId: planetId,
            startedAt: _gt(),
            lockedTaxBps: lockedTax,
            recipeId: recipeId,
            active: true
        });
        emit RefiningStarted(fleetId, planetId, recipeId, lockedTax);
    }

    function settleMining(uint256 fleetId) external whenNotPaused returns (uint256 netYield, uint256 taxPaid) {
        _requireFleetOwner(fleetId);
        if (!_miningSessions[fleetId].active) revert NotWorking();
        return _settleMiningInternal(fleetId, _gt());
    }

    function settleRefining(uint256 fleetId, uint256 inputAmount)
        external
        whenNotPaused
        returns (uint256 netOut, uint256 taxPaid)
    {
        _requireFleetOwner(fleetId);
        WorkSession storage ws = _refiningSessions[fleetId];
        if (!ws.active) revert NotWorking();

        uint8 refLv = _planets[ws.planetId].buildingLevels[LastmoorKeys.LINE_REFINING];
        uint256 lossBps = refLv >= 5 ? 500 : 1500 - uint256(refLv) * 200;
        uint256 grossOut = (inputAmount * (10_000 - lossBps)) / 10_000;
        taxPaid = (grossOut * ws.lockedTaxBps) / 10_000;
        netOut = grossOut - taxPaid;

        address vault = _vault();
        if (vault != address(0)) {
            IResourceVault(vault).debitFleetCargo(fleetId, LastmoorKeys.ID_SILICON_IRON, inputAmount);
            IResourceVault(vault).creditFleetCargo(fleetId, LastmoorKeys.ID_HEX_STEEL, netOut);
            IResourceVault(vault).mintResource(ownerOf(ws.planetId), LastmoorKeys.ID_HEX_STEEL, taxPaid);
        }
        emit RefiningSettled(fleetId, ws.planetId, netOut, taxPaid);
    }

    function upgradeBuilding(uint256 planetId, uint8 line) external whenNotPaused {
        _requirePlanetOwner(planetId);
        if (line > LastmoorKeys.LINE_REFINING) revert InvalidBuildingLine();

        Planet storage p = _planets[planetId];
        uint8 prevLevel = p.buildingLevels[line];
        uint8 nextLevel = prevLevel + 1;

        address vault = _vault();
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, uint256(nextLevel) * 500e18);
        }

        p.buildingLevels[line] = nextLevel;
        p.lastActiveAt = _gt();

        if (line == LastmoorKeys.LINE_COMM && prevLevel < 2 && nextLevel >= 2) {
            sectorCommRelayCount[p.sectorId] += 1;
        }
        emit BuildingUpgraded(planetId, line, nextLevel);
    }

    function buildFleetAtShipyard(uint256 planetId, uint8 tier) external whenNotPaused returns (uint256 fleetId) {
        Planet storage p = _planets[planetId];
        if (p.buildingLevels[LastmoorKeys.LINE_SHIPYARD] < tier) revert ShipyardLevelTooLow();
        address vault = _vault();
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_HEX_STEEL, uint256(tier) * 1_000e18);
        }
        bytes32 spawnHash = p.isPublic ? p.zeroSaltCoordHash : p.coordHash;
        fleetId = _fleets()
            .mintTieredFleet(msg.sender, spawnHash, p.sectorId, tier);
    }

    function joinPortRepair(uint256 fleetId) external whenNotPaused {
        (IFleetRegistry fleets, IFleetRegistry.Fleet memory f) = _requireFleetOwner(fleetId);
        if (f.status == LastmoorKeys.STATUS_DERELICT) revert FleetNotActive();

        uint64 gt = _gt();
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
        if (epoch >= _gt() / 3600) revert EpochNotEnded();
        if (epochClaimed[epoch][msg.sender]) revert NothingToClaim();

        uint256 w = epochPlayerWeight[epoch][msg.sender];
        if (w == 0) revert NothingToClaim();

        epochClaimed[epoch][msg.sender] = true;
        reward = (HOURLY_PORT_REPAIR_POOL * w) / epochTotalWeight[epoch];

        uint256 fid = epochPlayerFleet[epoch][msg.sender];
        IFleetRegistry.Fleet memory f =
            _fleets().getFleet(fid);
        if (f.tier == 1) {
            uint256 earned = t1LifetimeRepairEarned[fid];
            if (earned >= T1_LIFETIME_PORT_REPAIR_CAP) {
                reward = 0;
            } else if (earned + reward > T1_LIFETIME_PORT_REPAIR_CAP) {
                reward = T1_LIFETIME_PORT_REPAIR_CAP - earned;
            }
            t1LifetimeRepairEarned[fid] = earned + reward;
        }

        claimablePortRepair[msg.sender] += reward;
        address vault = _vault();
        if (vault != address(0) && reward > 0) {
            IResourceVault(vault).mintResource(msg.sender, LastmoorKeys.ID_FUEL, reward);
        }
        emit PortRepairClaimed(epoch, msg.sender, reward);
    }

    function claimTax() external whenNotPaused returns (uint256 amount) {
        amount = claimableTax[msg.sender];
        if (amount == 0) revert NothingToClaim();
        claimableTax[msg.sender] = 0;
        address vault = _vault();
        if (vault != address(0)) {
            IResourceVault(vault).mintResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, amount);
        }
    }

    function getPlanetMarketSnapshot(uint256 planetId) external view returns (PlanetMarketSnapshot memory snap) {
        Planet storage p = _planets[planetId];
        uint64 gt = _gt();
        uint256 pendingTax = 0;
        uint256 simVein = p.veinRemaining;
        uint256[] storage miners = _planetActiveMiners[planetId];
        for (uint256 i = 0; i < miners.length; ++i) {
            WorkSession storage ws = _miningSessions[miners[i]];
            if (!ws.active || ws.planetId != planetId) continue;
            uint256 gross = _computeGrossMining(ws, p.buildingLevels[LastmoorKeys.LINE_MINING], gt);
            if (gross > simVein) gross = simVein;
            simVein -= gross;
            pendingTax += (gross * ws.lockedTaxBps) / 10_000;
        }

        snap = PlanetMarketSnapshot({
            planetId: planetId,
            sectorId: p.sectorId,
            veinRemaining: p.veinRemaining,
            pendingUnsettledTax: pendingTax,
            activeBerths: p.activeBerths,
            maxBerths: _maxBerths(p),
            miningTaxBps: p.miningTaxBps,
            refineTaxBps: p.refineTaxBps,
            buildingLevels: p.buildingLevels
        });
    }

    function hasAdjacentCommRelay(uint64 sectorA, uint64 sectorB) external view returns (bool) {
        if (LastmoorKeys.sectorManhattan(sectorA, sectorB) > 1) return false;
        return sectorCommRelayCount[sectorA] > 0 || sectorCommRelayCount[sectorB] > 0;
    }

    function getPublicPlanetCoord(uint256 planetId)
        external
        view
        returns (bytes32 zeroSaltCoordHash, uint64 sectorId, bool isPublic)
    {
        Planet storage p = _planets[planetId];
        return (p.zeroSaltCoordHash, p.sectorId, p.isPublic);
    }

    function _releaseBerthAndWork(uint256 fleetId, uint64 gt) internal returns (uint256 planetId) {
        DockSession storage ds = _dockSessions[fleetId];
        if (_miningSessions[fleetId].active) {
            _settleMiningInternal(fleetId, gt);
            _miningSessions[fleetId].active = false;
        }
        if (_refiningSessions[fleetId].active) {
            _refiningSessions[fleetId].active = false;
        }
        planetId = ds.planetId;
        ds.docked = false;
        if (_planets[planetId].activeBerths > 0) {
            _planets[planetId].activeBerths -= 1;
        }
    }

    function _requirePlanetOwner(uint256 planetId) internal view {
        if (ownerOf(planetId) != msg.sender) revert NotPlanetOwner();
    }

    function _requireFleetOwner(uint256 fleetId)
        internal
        view
        returns (IFleetRegistry fleets, IFleetRegistry.Fleet memory f)
    {
        fleets = _fleets();
        f = fleets.getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
    }

    function _requireDockedAt(uint256 fleetId, uint256 planetId) internal view {
        DockSession storage ds = _dockSessions[fleetId];
        if (!ds.docked || ds.planetId != planetId) revert FleetNotDocked();
    }

    function _settleMiningInternal(uint256 fleetId, uint64 gt) internal returns (uint256 netYield, uint256 taxPaid) {
        WorkSession storage ws = _miningSessions[fleetId];
        Planet storage p = _planets[ws.planetId];
        uint256 gross = _computeGrossMining(ws, p.buildingLevels[LastmoorKeys.LINE_MINING], gt);
        if (gross > p.veinRemaining) gross = p.veinRemaining;
        p.veinRemaining -= gross;
        ws.startedAt = gt;

        taxPaid = (gross * ws.lockedTaxBps) / 10_000;
        netYield = gross - taxPaid;
        claimableTax[ownerOf(ws.planetId)] += taxPaid;

        address vault = _vault();
        if (vault != address(0)) {
            IResourceVault(vault).creditFleetCargo(fleetId, LastmoorKeys.ID_SILICON_IRON, netYield);
        }

        emit MiningSettled(fleetId, ws.planetId, netYield, taxPaid);
    }

    function _computeGrossMining(WorkSession storage ws, uint8 miningLevel, uint64 gt) internal view returns (uint256) {
        if (gt <= ws.startedAt) return 0;
        return uint256(gt - ws.startedAt) * BASE_MINING_RATE_PER_SEC * (miningLevel == 0 ? 1 : uint256(miningLevel));
    }

    function _maxBerths(Planet storage p) internal view returns (uint16) {
        return uint16(p.buildingLevels[LastmoorKeys.LINE_BERTH]) * 4;
    }
}
