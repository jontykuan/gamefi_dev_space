// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {
    IWorldCore,
    IResourceVault,
    IFleetRegistry,
    IPlanetManager,
    ICombatRadar,
    IFuelEconomy,
    IMiningStakeManager,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title PlanetManager
/// @notice Hardened v2.3.1 Planet NFT manager (< 16,384 B via_ir=false): 20% burn dock sink, strict paidUntil
///         shipyard/refining/mining checks, duplicate coordHash & public-coord lock, derelict berth release,
///         active-berth/staker transfer guard, and MiningStakeManager tax checkpoint hook.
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
        uint8[5] buildingLevels;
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
        uint8 lockedLevel;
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

    uint256 public constant BASE_MINING_RATE_PER_SEC = 1e15;
    uint16 internal constant MAX_TAX_BPS = 2500;
    uint256 internal constant DOCK_FEE_PER_HOUR = 1e18;
    uint8 internal constant MAX_BUILDING_LEVEL = 10;

    uint256 public nextPlanetId = 1;
    mapping(uint256 => Planet) private _planets;
    mapping(uint64 => uint256) public sectorCommRelayCount;
    mapping(bytes32 => bool) private _planetCoordExists;

    mapping(uint256 => DockSession) private _dockSessions;
    mapping(uint256 => WorkSession) private _miningSessions;
    mapping(uint256 => WorkSession) private _refiningSessions;
    mapping(uint256 => uint256[]) private _planetActiveMiners;
    mapping(uint256 => uint256) private _minerIndexPlusOne;

    // Preserved test-referenced errors + consolidated errors (G6-C02)
    error FleetSpatiallyLocked();
    error FuelExtractorRequired();
    error InvalidRecipe();
    error NotWorking();
    error Unauthorized();
    error InvalidParam();
    error InvalidState();

    event PlanetDiscovered(uint256 indexed planetId, address indexed owner, bytes32 coordHash, uint64 sectorId);
    event FleetDocked(uint256 indexed fleetId, uint256 indexed planetId, uint64 paidUntil);
    event FleetUndocked(uint256 indexed fleetId, uint256 indexed planetId);
    event FleetEvicted(uint256 indexed fleetId, uint256 indexed planetId, address indexed executor);
    event MiningStarted(uint256 indexed fleetId, uint256 indexed planetId, uint16 lockedTaxBps);
    event RefiningStarted(uint256 indexed fleetId, uint256 indexed planetId, uint256 recipeId, uint16 lockedTaxBps);
    event MiningSettled(uint256 indexed fleetId, uint256 indexed planetId, uint256 netYield, uint256 taxPaid);
    event RefiningSettled(uint256 indexed fleetId, uint256 indexed planetId, uint256 outputAmount, uint256 taxPaid);
    event BuildingUpgraded(uint256 indexed planetId, uint8 line, uint8 newLevel);

    modifier whenNotPaused() {
        _checkNotPaused();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert InvalidState();
    }

    function _mod(bytes32 key) internal view returns (address) {
        return worldCore.modules(key);
    }

    function _requireModule(bytes32 key) internal view {
        if (msg.sender != _mod(key)) revert Unauthorized();
    }

    function _gt() internal view returns (uint64) {
        return worldCore.gameTime();
    }

    function _baseURI() internal pure override returns (string memory) {
        return "https://lastmoor.gg/meta/planets/";
    }

    constructor(address worldCore_) ERC721("Lastmoor Planet", "LMPLN") {
        worldCore = IWorldCore(worldCore_);
    }

    function discoverPlanet(address finder, bytes32 coordHash, uint64 sectorId) external returns (uint256 planetId) {
        _requireModule(LastmoorKeys.NAVIGATION_ENGINE);
        if (coordHash == bytes32(0) || _planetCoordExists[coordHash]) revert InvalidParam();
        planetId = nextPlanetId++;
        Planet storage p = _planets[planetId];
        p.coordHash = coordHash;
        p.sectorId = sectorId;
        p.lastActiveAt = _gt();
        p.veinRemaining = 100_000e18;
        p.miningTaxBps = 1000;
        p.refineTaxBps = 500;
        p.buildingLevels[LastmoorKeys.LINE_MINING] = 1;
        p.buildingLevels[LastmoorKeys.LINE_BERTH] = 1;
        _planetCoordExists[coordHash] = true;
        address fuelMod = _mod(LastmoorKeys.FUEL_ECONOMY);
        if (fuelMod != address(0)) IFuelEconomy(fuelMod).registerPlanet(planetId, coordHash);
        _mint(finder, planetId);
        emit PlanetDiscovered(planetId, finder, coordHash, sectorId);
    }

    function setPlanetTaxes(uint256 planetId, uint16 miningTaxBps, uint16 refineTaxBps) external whenNotPaused {
        _requirePlanetOwner(planetId);
        if (miningTaxBps > MAX_TAX_BPS || refineTaxBps > MAX_TAX_BPS) revert InvalidParam();
        address stakeMod = _mod(LastmoorKeys.MINING_STAKE_MANAGER);
        if (stakeMod != address(0)) IMiningStakeManager(stakeMod).checkpointPlanet(planetId);
        Planet storage p = _planets[planetId];
        p.miningTaxBps = miningTaxBps;
        p.refineTaxBps = refineTaxBps;
    }

    function setPlanetPublic(uint256 planetId, bool isPublic, bytes32 zeroSaltCoordHash) external whenNotPaused {
        _requirePlanetOwner(planetId);
        Planet storage p = _planets[planetId];
        if (isPublic) {
            if (zeroSaltCoordHash == bytes32(0) || zeroSaltCoordHash == LastmoorKeys.SILENTPORT_SALT_ZERO_HASH) {
                revert InvalidParam();
            }
            // Once bound to a public zeroSaltCoordHash, lock it permanently to prevent fake-coord swapping
            if (p.zeroSaltCoordHash != bytes32(0) && zeroSaltCoordHash != p.zeroSaltCoordHash) {
                revert InvalidParam();
            }
            if (zeroSaltCoordHash != p.zeroSaltCoordHash && zeroSaltCoordHash != p.coordHash && _planetCoordExists[zeroSaltCoordHash]) {
                revert InvalidParam();
            }
            p.zeroSaltCoordHash = zeroSaltCoordHash;
            _planetCoordExists[zeroSaltCoordHash] = true;
        }
        p.isPublic = isPublic;
    }

    function dock(uint256 fleetId, uint256 planetId, uint32 hoursToBuy) external whenNotPaused {
        if (hoursToBuy == 0 || hoursToBuy > 720) revert InvalidParam();
        (IFleetRegistry fleets, IFleetRegistry.Fleet memory f) = _requireFleetOwner(fleetId);
        if (f.status != LastmoorKeys.STATUS_ACTIVE) revert InvalidState();

        address radar = _mod(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fleetId)) revert FleetSpatiallyLocked();

        Planet storage p = _planets[planetId];
        if (f.coordHash != _planetHash(p)) revert InvalidParam();
        if (p.activeBerths >= _maxBerths(p)) revert InvalidState();

        // 20% unconditional protocol FUEL burn sink (even on own planet) + 80% to planet owner
        uint256 totalFee = uint256(hoursToBuy) * DOCK_FEE_PER_HOUR;
        uint256 burnAmt = (totalFee * 2_000 + 9_999) / 10_000;
        address vault = _mod(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_FUEL, burnAmt);
            address pOwner = _ownerOf(planetId);
            if (pOwner != msg.sender) {
                IResourceVault(vault).transferResource(msg.sender, pOwner, LastmoorKeys.ID_FUEL, totalFee - burnAmt);
            }
        }

        uint64 gt = _gt();
        uint64 paidUntil = gt + uint64(hoursToBuy) * 3600;
        p.activeBerths += 1;
        p.lastActiveAt = gt;
        _dockSessions[fleetId] = DockSession({planetId: planetId, paidUntil: paidUntil, docked: true});
        fleets.setFleetStatus(fleetId, LastmoorKeys.STATUS_DOCKED);

        emit FleetDocked(fleetId, planetId, paidUntil);
    }

    function undock(uint256 fleetId) external whenNotPaused {
        (IFleetRegistry fleets, IFleetRegistry.Fleet memory f) = _requireFleetOwner(fleetId);
        if (!_dockSessions[fleetId].docked) revert InvalidState();

        uint256 planetId = _releaseBerthAndWork(fleetId, _gt());
        fleets.setFleetStatus(fleetId, _nextFleetStatus(f.durabilityBps));
        emit FleetUndocked(fleetId, planetId);
    }

    function evict(uint256 fleetId) external whenNotPaused {
        DockSession storage ds = _dockSessions[fleetId];
        if (!ds.docked) revert InvalidState();

        IFleetRegistry fleets = IFleetRegistry(_mod(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(fleetId);
        bool isDerelictOrGone = (f.owner == address(0) || f.status == LastmoorKeys.STATUS_DERELICT);

        uint64 gt = _gt();
        if (!isDerelictOrGone && gt <= ds.paidUntil) revert InvalidState();

        uint256 planetId = _releaseBerthAndWork(fleetId, gt);
        if (!isDerelictOrGone) {
            fleets.setFleetStatus(fleetId, _nextFleetStatus(f.durabilityBps));
        }
        emit FleetEvicted(fleetId, planetId, msg.sender);
    }

    /// @notice Called by FleetRegistry.markDerelict to cleanly release expired docked berth & work sessions.
    function releaseDerelictBerth(uint256 fleetId) external {
        _requireModule(LastmoorKeys.FLEET_REGISTRY);
        if (!_dockSessions[fleetId].docked) return;
        uint256 planetId = _releaseBerthAndWork(fleetId, _gt());
        emit FleetEvicted(fleetId, planetId, msg.sender);
    }

    function startMining(uint256 fleetId, uint256 planetId) external whenNotPaused {
        _requireFleetOwner(fleetId);
        uint64 gt = _requireDockedAt(fleetId, planetId, true);
        if (_miningSessions[fleetId].active) revert InvalidState();

        Planet storage p = _planets[planetId];
        uint16 lockedTax = p.miningTaxBps;
        _openWork(_miningSessions[fleetId], planetId, gt, lockedTax, 0, p.buildingLevels[LastmoorKeys.LINE_MINING]);
        _addActiveMiner(planetId, fleetId);
        emit MiningStarted(fleetId, planetId, lockedTax);
    }

    function startRefining(uint256 fleetId, uint256 planetId, uint256 recipeId) external whenNotPaused {
        _requireFleetOwner(fleetId);
        uint64 gt = _requireDockedAt(fleetId, planetId, true);
        if (_refiningSessions[fleetId].active) revert InvalidState();

        Planet storage p = _planets[planetId];
        uint8 refLv = p.buildingLevels[LastmoorKeys.LINE_REFINING];
        if (recipeId != 1 || refLv == 0) revert InvalidRecipe();
        uint16 lockedTax = p.refineTaxBps;
        _openWork(_refiningSessions[fleetId], planetId, gt, lockedTax, recipeId, refLv);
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
        ws.active = false;

        uint8 refLv = ws.lockedLevel;
        uint256 lossBps = refLv >= 5 ? 500 : 1500 - uint256(refLv) * 200;
        uint256 grossOut = (inputAmount * (10_000 - lossBps)) / 10_000;
        taxPaid = (grossOut * ws.lockedTaxBps) / 10_000;
        netOut = grossOut - taxPaid;

        IResourceVault vault = IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT));
        vault.debitFleetCargo(fleetId, LastmoorKeys.ID_SILICON_IRON, inputAmount);
        vault.creditFleetCargo(fleetId, LastmoorKeys.ID_HEX_STEEL, netOut);
        if (taxPaid > 0) {
            vault.mintResource(_ownerOf(ws.planetId), LastmoorKeys.ID_HEX_STEEL, taxPaid);
        }
        emit RefiningSettled(fleetId, ws.planetId, netOut, taxPaid);
    }

    function upgradeBuilding(uint256 planetId, uint8 line) external whenNotPaused {
        _requirePlanetOwner(planetId);
        if (line > LastmoorKeys.LINE_REFINING) revert InvalidParam();

        address fuelMod = _mod(LastmoorKeys.FUEL_ECONOMY);
        if (fuelMod == address(0) || IFuelEconomy(fuelMod).fuelExtractorLevel(planetId) == 0) {
            revert FuelExtractorRequired();
        }
        Planet storage p = _planets[planetId];
        uint8 prevLevel = p.buildingLevels[line];
        if (prevLevel >= MAX_BUILDING_LEVEL) revert InvalidState();
        uint8 nextLevel = prevLevel + 1;

        if (line == LastmoorKeys.LINE_MINING) {
            address stakeMod = _mod(LastmoorKeys.MINING_STAKE_MANAGER);
            if (stakeMod != address(0)) IMiningStakeManager(stakeMod).checkpointPlanet(planetId);
        }

        IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT))
            .burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, uint256(nextLevel) * 500e18);

        p.buildingLevels[line] = nextLevel;
        p.lastActiveAt = _gt();

        if (line == LastmoorKeys.LINE_COMM && prevLevel < 2 && nextLevel >= 2) {
            sectorCommRelayCount[p.sectorId] += 1;
        }
        emit BuildingUpgraded(planetId, line, nextLevel);
    }

    function getPlanetMarketSnapshot(uint256 planetId) external view returns (PlanetMarketSnapshot memory snap) {
        Planet storage p = _planets[planetId];
        uint64 gt = _gt();
        uint256 pendingTax = 0;
        uint256 vein = p.veinRemaining;
        uint256 simVein = vein;
        uint256[] storage miners = _planetActiveMiners[planetId];
        for (uint256 i = 0; i < miners.length; ++i) {
            WorkSession storage ws = _miningSessions[miners[i]];
            if (!ws.active || ws.planetId != planetId) continue;
            uint256 gross = _computeGrossMining(miners[i], ws, gt);
            if (gross > simVein) gross = simVein;
            simVein -= gross;
            pendingTax += (gross * ws.lockedTaxBps) / 10_000;
        }

        snap = PlanetMarketSnapshot({
            planetId: planetId,
            sectorId: p.sectorId,
            veinRemaining: vein,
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

    function ownerOf(uint256 tokenId) public view override(ERC721, IPlanetManager) returns (address) {
        return super.ownerOf(tokenId);
    }

    function isPlanetCoord(bytes32 coordHash) external view returns (bool) {
        return _planetCoordExists[coordHash];
    }

    function getDockSession(uint256 fleetId) external view returns (uint256 planetId, uint64 paidUntil, bool docked) {
        DockSession storage ds = _dockSessions[fleetId];
        return (ds.planetId, ds.paidUntil, ds.docked);
    }

    function getPlanetVein(uint256 planetId) external view returns (uint256) {
        return _planets[planetId].veinRemaining;
    }

    function getPlanetActiveBerths(uint256 planetId) external view returns (uint16) {
        return _planets[planetId].activeBerths;
    }

    function getPlanetMiningTaxBps(uint256 planetId) external view returns (uint16) {
        return _planets[planetId].miningTaxBps;
    }

    function getPlanetCoordHash(uint256 planetId) external view returns (bytes32) {
        return _planetHash(_planets[planetId]);
    }

    function consumeVein(uint256 planetId, uint256 maxAmount) external returns (uint256 taken) {
        _requireModule(LastmoorKeys.MINING_STAKE_MANAGER);
        Planet storage p = _planets[planetId];
        taken = maxAmount > p.veinRemaining ? p.veinRemaining : maxAmount;
        p.veinRemaining -= taken;
    }

    function getPlanetBuildingLevel(uint256 planetId, uint8 line) external view returns (uint8) {
        if (line > LastmoorKeys.LINE_REFINING) return 0;
        return _planets[planetId].buildingLevels[line];
    }

    /// @notice Strict shipyard check: fleet MUST be actively docked with unexpired paidUntil (G6-B10).
    function isFleetAtShipyard(uint256 fleetId, uint256 planetId, bytes32) external view returns (bool) {
        if (_planets[planetId].buildingLevels[LastmoorKeys.LINE_SHIPYARD] == 0) return false;
        DockSession storage ds = _dockSessions[fleetId];
        return ds.docked && ds.planetId == planetId && _gt() < ds.paidUntil;
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        address cur = _ownerOf(tokenId);
        if (cur != address(0) && to != address(0)) {
            if (_planets[tokenId].activeBerths > 0) revert InvalidState();
            address stakeMod = _mod(LastmoorKeys.MINING_STAKE_MANAGER);
            if (stakeMod != address(0) && IMiningStakeManager(stakeMod).planetStakedShipCount(tokenId) > 0) {
                revert InvalidState();
            }
        }
        return super._update(to, tokenId, auth);
    }

    function _openWork(WorkSession storage ws, uint256 planetId, uint64 gt, uint16 taxBps, uint256 recipeId, uint8 lv)
        internal
    {
        ws.planetId = planetId;
        ws.startedAt = gt;
        ws.lockedTaxBps = taxBps;
        ws.recipeId = recipeId;
        ws.lockedLevel = lv;
        ws.active = true;
    }

    function _nextFleetStatus(uint16 durBps) internal pure returns (uint8) {
        return durBps < 2000 ? LastmoorKeys.STATUS_DISABLED : LastmoorKeys.STATUS_ACTIVE;
    }

    function _releaseBerthAndWork(uint256 fleetId, uint64 gt) internal returns (uint256 planetId) {
        DockSession storage ds = _dockSessions[fleetId];
        planetId = ds.planetId;
        if (_miningSessions[fleetId].active) {
            _settleMiningInternal(fleetId, gt);
            _miningSessions[fleetId].active = false;
            _removeActiveMiner(planetId, fleetId);
        }
        if (_refiningSessions[fleetId].active) {
            _refiningSessions[fleetId].active = false;
        }
        ds.docked = false;
        Planet storage p = _planets[planetId];
        if (p.activeBerths > 0) p.activeBerths -= 1;
    }

    function _requirePlanetOwner(uint256 planetId) internal view {
        if (_ownerOf(planetId) != msg.sender) revert Unauthorized();
    }

    function _requireFleetOwner(uint256 fleetId)
        internal
        view
        returns (IFleetRegistry fleets, IFleetRegistry.Fleet memory f)
    {
        fleets = IFleetRegistry(_mod(LastmoorKeys.FLEET_REGISTRY));
        f = fleets.getFleet(fleetId);
        if (f.owner != msg.sender) revert Unauthorized();
    }

    function _requireDockedAt(uint256 fleetId, uint256 planetId, bool checkExpiry) internal view returns (uint64 gt) {
        DockSession storage ds = _dockSessions[fleetId];
        gt = _gt();
        if (!ds.docked || ds.planetId != planetId || (checkExpiry && gt >= ds.paidUntil)) revert InvalidState();
    }

    function _settleMiningInternal(uint256 fleetId, uint64 gt) internal returns (uint256 netYield, uint256 taxPaid) {
        WorkSession storage ws = _miningSessions[fleetId];
        Planet storage p = _planets[ws.planetId];
        uint256 gross = _computeGrossMining(fleetId, ws, gt);
        if (gross > p.veinRemaining) gross = p.veinRemaining;
        p.veinRemaining -= gross;
        ws.startedAt = gt;

        taxPaid = (gross * ws.lockedTaxBps) / 10_000;
        netYield = gross - taxPaid;

        address fuelMod = _mod(LastmoorKeys.FUEL_ECONOMY);
        uint256 rid = fuelMod != address(0) ? IFuelEconomy(fuelMod).planetResourceType(ws.planetId) : LastmoorKeys.ID_SILICON_IRON;
        if (rid == 0) rid = LastmoorKeys.ID_SILICON_IRON;

        IResourceVault vault = IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT));
        if (netYield > 0) vault.creditFleetCargo(fleetId, rid, netYield);
        if (taxPaid > 0) vault.mintResource(_ownerOf(ws.planetId), rid, taxPaid);

        emit MiningSettled(fleetId, ws.planetId, netYield, taxPaid);
    }

    function _computeGrossMining(uint256 fleetId, WorkSession storage ws, uint64 gt) internal view returns (uint256) {
        DockSession storage ds = _dockSessions[fleetId];
        uint64 endGt = ds.docked && gt > ds.paidUntil ? ds.paidUntil : gt;
        if (endGt <= ws.startedAt) return 0;
        uint8 lv = ws.lockedLevel;
        return uint256(endGt - ws.startedAt) * BASE_MINING_RATE_PER_SEC * (lv == 0 ? 1 : uint256(lv));
    }

    function _addActiveMiner(uint256 planetId, uint256 fleetId) internal {
        if (_minerIndexPlusOne[fleetId] != 0) return;
        _planetActiveMiners[planetId].push(fleetId);
        _minerIndexPlusOne[fleetId] = _planetActiveMiners[planetId].length;
    }

    function _removeActiveMiner(uint256 planetId, uint256 fleetId) internal {
        uint256 idxPlusOne = _minerIndexPlusOne[fleetId];
        if (idxPlusOne == 0) return;
        uint256 idx = idxPlusOne - 1;
        uint256[] storage list = _planetActiveMiners[planetId];
        uint256 lastId = list[list.length - 1];
        if (idx != list.length - 1) {
            list[idx] = lastId;
            _minerIndexPlusOne[lastId] = idx + 1;
        }
        list.pop();
        _minerIndexPlusOne[fleetId] = 0;
    }

    function _planetHash(Planet storage p) internal view returns (bytes32) {
        return p.isPublic ? p.zeroSaltCoordHash : p.coordHash;
    }

    function _maxBerths(Planet storage p) internal view returns (uint16) {
        return uint16(p.buildingLevels[LastmoorKeys.LINE_BERTH]) * 4;
    }
}
