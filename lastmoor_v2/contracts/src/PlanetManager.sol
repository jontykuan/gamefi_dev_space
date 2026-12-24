// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IWorldCore, IFleetRegistry, IPlanetManager, LastmoorKeys} from "./interfaces/ILastmoorV2.sol";

/// @title PlanetManager
/// @notice Pure prepaid docking, instant dock/evict, dual mining & refining lines with entry-locked taxes,
///         5-line building upgrades, hourly Silentport repair dispatch with stepped age weights,
///         market valuation snapshots, and instant tax accounting split on Planet NFT transfer.
contract PlanetManager is ERC721, IPlanetManager {
    struct Planet {
        bytes32 coordHash;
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
        uint64 paidUntil; // WorldCore.gameTime()
        bool docked;
    }

    struct WorkSession {
        uint256 planetId;
        uint64 startedAt;
        uint16 lockedTaxBps;
        uint256 recipeId; // 0 for mining, >0 for refining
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

    uint256 public nextPlanetId = 1;
    mapping(uint256 => Planet) private _planets;
    mapping(uint64 => uint256) public sectorCommRelayCount;

    mapping(uint256 => DockSession) private _dockSessions;
    mapping(uint256 => WorkSession) private _miningSessions;
    mapping(uint256 => WorkSession) private _refiningSessions;
    mapping(uint256 => uint256[]) private _planetActiveMiners;

    mapping(address => uint256) public claimableTax;
    mapping(address => uint256) public claimablePortRepair;

    mapping(uint64 => uint256) public epochTotalWeight;
    mapping(uint64 => mapping(address => uint256)) public epochPlayerWeight;
    mapping(uint64 => mapping(address => bool)) public epochClaimed;

    error GamePaused();
    error UnauthorizedModule();
    error NotFleetOwner();
    error NotPlanetOwner();
    error InvalidHours();
    error CoordMismatch();
    error BerthFull();
    error FleetNotActive();
    error FleetNotDocked();
    error DockNotExpired();
    error AlreadyWorking();
    error NotWorking();
    error InvalidBuildingLine();
    error InvalidTaxRate();
    error EpochNotEnded();
    error AlreadyJoinedEpoch();
    error NothingToClaim();

    event PlanetDiscovered(uint256 indexed planetId, address indexed owner, bytes32 coordHash, uint64 sectorId);
    event FleetDocked(uint256 indexed fleetId, uint256 indexed planetId, uint64 paidUntil);
    event FleetEvicted(uint256 indexed fleetId, uint256 indexed planetId, address indexed executor);
    event MiningStarted(uint256 indexed fleetId, uint256 indexed planetId, uint16 lockedTaxBps);
    event RefiningStarted(uint256 indexed fleetId, uint256 indexed planetId, uint256 recipeId, uint16 lockedTaxBps);
    event MiningSettled(uint256 indexed fleetId, uint256 indexed planetId, uint256 netYield, uint256 taxPaid);
    event BuildingUpgraded(uint256 indexed planetId, uint8 line, uint8 newLevel);
    event PortRepairJoined(uint64 indexed epoch, address indexed player, uint256 indexed fleetId, uint256 weight);
    event PortRepairClaimed(uint64 indexed epoch, address indexed player, uint256 reward);

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    modifier onlyModule() {
        if (!worldCore.isModule(msg.sender)) revert UnauthorizedModule();
        _;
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
            sectorId: sectorId,
            lastActiveAt: worldCore.gameTime(),
            veinRemaining: 100_000e18,
            miningTaxBps: 1000,
            refineTaxBps: 500,
            activeBerths: 0,
            buildingLevels: [uint8(1), 0, 0, 1, 0],
            isPublic: false
        });
        _safeMint(finder, planetId);
        emit PlanetDiscovered(planetId, finder, coordHash, sectorId);
    }

    function setPlanetTaxes(uint256 planetId, uint16 miningTaxBps, uint16 refineTaxBps) external whenNotPaused {
        _requirePlanetOwner(planetId);
        if (miningTaxBps > MAX_TAX_BPS || refineTaxBps > MAX_TAX_BPS) revert InvalidTaxRate();
        Planet storage p = _planets[planetId];
        p.miningTaxBps = miningTaxBps;
        p.refineTaxBps = refineTaxBps;
    }

    function setPlanetPublic(uint256 planetId, bool isPublic) external whenNotPaused {
        _requirePlanetOwner(planetId);
        _planets[planetId].isPublic = isPublic;
    }

    function dock(uint256 fleetId, uint256 planetId, uint32 hoursToBuy) external whenNotPaused {
        if (hoursToBuy == 0 || hoursToBuy > 720) revert InvalidHours();
        (IFleetRegistry fleets, IFleetRegistry.Fleet memory f) = _requireFleetOwner(fleetId);
        if (f.status != LastmoorKeys.STATUS_ACTIVE) revert FleetNotActive();

        Planet storage p = _planets[planetId];
        if (f.coordHash != p.coordHash) revert CoordMismatch();
        if (p.activeBerths >= _maxBerths(p)) revert BerthFull();

        uint64 gt = worldCore.gameTime();
        uint64 paidUntil = gt + uint64(hoursToBuy) * 3600;
        p.activeBerths += 1;
        p.lastActiveAt = gt;
        _dockSessions[fleetId] = DockSession({planetId: planetId, paidUntil: paidUntil, docked: true});
        fleets.setFleetStatus(fleetId, LastmoorKeys.STATUS_DOCKED);

        emit FleetDocked(fleetId, planetId, paidUntil);
    }

    function evict(uint256 fleetId) external whenNotPaused {
        DockSession storage ds = _dockSessions[fleetId];
        if (!ds.docked) revert FleetNotDocked();
        uint64 gt = worldCore.gameTime();
        if (gt <= ds.paidUntil) revert DockNotExpired();

        if (_miningSessions[fleetId].active) {
            _settleMiningInternal(fleetId, gt);
            _miningSessions[fleetId].active = false;
        }
        if (_refiningSessions[fleetId].active) {
            _refiningSessions[fleetId].active = false;
        }

        uint256 planetId = ds.planetId;
        ds.docked = false;
        _planets[planetId].activeBerths -= 1;
        IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY))
            .setFleetStatus(fleetId, LastmoorKeys.STATUS_ACTIVE);

        emit FleetEvicted(fleetId, planetId, msg.sender);
    }

    function startMining(uint256 fleetId, uint256 planetId) external whenNotPaused {
        _requireFleetOwner(fleetId);
        _requireDockedAt(fleetId, planetId);
        if (_miningSessions[fleetId].active) revert AlreadyWorking();

        uint16 lockedTax = _planets[planetId].miningTaxBps;
        _miningSessions[fleetId] = WorkSession({
            planetId: planetId,
            startedAt: worldCore.gameTime(),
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
            startedAt: worldCore.gameTime(),
            lockedTaxBps: lockedTax,
            recipeId: recipeId,
            active: true
        });
        emit RefiningStarted(fleetId, planetId, recipeId, lockedTax);
    }

    function settleMining(uint256 fleetId) external whenNotPaused returns (uint256 netYield, uint256 taxPaid) {
        _requireFleetOwner(fleetId);
        if (!_miningSessions[fleetId].active) revert NotWorking();
        return _settleMiningInternal(fleetId, worldCore.gameTime());
    }

    function upgradeBuilding(uint256 planetId, uint8 line) external whenNotPaused {
        _requirePlanetOwner(planetId);
        if (line > LastmoorKeys.LINE_REFINING) revert InvalidBuildingLine();

        Planet storage p = _planets[planetId];
        uint8 prevLevel = p.buildingLevels[line];
        uint8 nextLevel = prevLevel + 1;
        p.buildingLevels[line] = nextLevel;
        p.lastActiveAt = worldCore.gameTime();

        if (line == LastmoorKeys.LINE_COMM && prevLevel < 2 && nextLevel >= 2) {
            sectorCommRelayCount[p.sectorId] += 1;
        }
        emit BuildingUpgraded(planetId, line, nextLevel);
    }

    function joinPortRepair(uint256 fleetId) external whenNotPaused {
        (IFleetRegistry fleets,) = _requireFleetOwner(fleetId);

        uint64 gt = worldCore.gameTime();
        uint64 epoch = gt / 3600;
        if (epochPlayerWeight[epoch][msg.sender] != 0) revert AlreadyJoinedEpoch();

        uint64 firstSeen = fleets.firstSeenAt(msg.sender);
        uint64 age = gt > firstSeen ? gt - firstSeen : 0;
        uint256 weight = age < 7 days ? 100 : (age < 14 days ? 50 : 20);

        epochPlayerWeight[epoch][msg.sender] = weight;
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
        claimablePortRepair[msg.sender] += reward;

        emit PortRepairClaimed(epoch, msg.sender, reward);
    }

    function getPlanetMarketSnapshot(uint256 planetId) external view returns (PlanetMarketSnapshot memory snap) {
        Planet storage p = _planets[planetId];
        uint64 gt = worldCore.gameTime();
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
        return (p.coordHash, p.sectorId, p.isPublic);
    }

    /// @dev Instant accounting split on Planet NFT transfer: already-settled tax stays in `claimableTax[from]`;
    ///      in-flight unsettled sessions continue unbroken and credit `ownerOf(planetId)` (`to`) on settlement.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        return super._update(to, tokenId, auth);
    }

    function _requirePlanetOwner(uint256 planetId) internal view {
        if (ownerOf(planetId) != msg.sender) revert NotPlanetOwner();
    }

    function _requireFleetOwner(uint256 fleetId)
        internal
        view
        returns (IFleetRegistry fleets, IFleetRegistry.Fleet memory f)
    {
        fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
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
