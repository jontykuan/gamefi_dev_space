// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IVerifier} from "./interfaces/IVerifier.sol";
import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IFleetRegistry,
    INavigationEngine,
    IPlanetManager,
    ICombatRadar,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title FleetRegistry
/// @notice Hardened v2.3.1 Fleet NFT registry with scoped module RBAC, pending-move transfer lock,
///         derelict berth eviction hook, and compact bytecode (< 16,384 B under via_ir = false).
contract FleetRegistry is ERC721, IFleetRegistry {
    IWorldCore public immutable worldCore;

    uint16 internal constant MAX_DURABILITY_BPS = 10_000;
    uint16 internal constant MIN_MOVE_DURABILITY_BPS = 2_000;
    uint8 internal constant INITIAL_FREE_DEPARTURES = 10;
    uint64 internal constant DERELICT_INACTIVITY = 14 days;
    uint64 internal constant PURGE_INACTIVITY = 28 days;
    uint256 internal constant EMERGENCY_SELF_REPAIR_COST = 200e18;

    uint256 public nextFleetId = 1;
    mapping(uint256 => Fleet) private _fleets;
    mapping(address => bool) public hasMintedPioneer;
    mapping(address => uint256) public ownerFleetId;
    mapping(bytes32 => bool) private _usedSpawnCoordHash;
    mapping(address => uint64) public firstSeenAt;

    mapping(uint64 => uint256[]) private _sectorFleets;
    mapping(uint256 => uint256) private _sectorIndexPlusOne;

    uint256[] private _derelictQueue;
    uint256 public derelictHead;
    mapping(uint256 => bool) private _inDerelictPool;

    // Preserved test-referenced errors + consolidated errors for bytecode headroom (G6-C04)
    error AlreadyMintedPioneer();
    error DuplicateCoordHash();
    error FleetNotDisabled();
    error NotEligibleForDerelict();
    error CannotTransferWhileMoving();
    error DisabledShipInFleet();
    error RecipientAlreadyHasFleet();
    error Unauthorized();
    error InvalidState();

    event PioneerMinted(uint256 indexed fleetId, address indexed owner, bytes32 coordHash, uint64 sectorId);
    event TieredFleetMinted(uint256 indexed fleetId, address indexed owner, uint8 tier, uint64 sectorId);
    event RadarDelegateUpdated(uint256 indexed fleetId, address indexed delegate);
    event EmergencySelfRepaired(uint256 indexed fleetId, uint16 newDurabilityBps, uint256 materialBurned);
    event FleetMarkedDerelict(uint256 indexed fleetId, uint64 markedAt);
    event DerelictPurged(uint256 indexed fleetId, uint64 purgedAt);
    event FleetStatusChanged(uint256 indexed fleetId, uint8 oldStatus, uint8 newStatus);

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

    function _gt() internal view returns (uint64) {
        return worldCore.gameTime();
    }

    function _requireModule(bytes32 key) internal view {
        if (msg.sender != _mod(key)) revert Unauthorized();
    }

    function _requireModule2(bytes32 keyA, bytes32 keyB) internal view {
        if (msg.sender != _mod(keyA) && msg.sender != _mod(keyB)) revert Unauthorized();
    }

    function _requireFleetOwner(uint256 fleetId) internal view returns (Fleet storage f) {
        f = _fleets[fleetId];
        if (f.owner != msg.sender) revert Unauthorized();
    }

    function _requireLiveFleet(uint256 fleetId) internal view returns (Fleet storage f) {
        f = _fleets[fleetId];
        if (f.owner == address(0) || f.status == LastmoorKeys.STATUS_DERELICT) revert InvalidState();
    }

    function _setStatus(Fleet storage f, uint256 fleetId, uint8 nextStatus) internal {
        uint8 prev = f.status;
        f.status = nextStatus;
        emit FleetStatusChanged(fleetId, prev, nextStatus);
    }

    constructor(address worldCore_) ERC721("Lastmoor Fleet", "LMFLT") {
        worldCore = IWorldCore(worldCore_);
    }

    function mintPioneer(bytes calldata proof, bytes32 coordHash) external whenNotPaused returns (uint256 fleetId) {
        if (hasMintedPioneer[msg.sender]) revert AlreadyMintedPioneer();
        if (ownerFleetId[msg.sender] != 0) revert RecipientAlreadyHasFleet();
        if (_usedSpawnCoordHash[coordHash]) revert DuplicateCoordHash();

        bytes32[] memory pubInputs = new bytes32[](4);
        pubInputs[0] = coordHash;
        pubInputs[1] = bytes32(uint256(LastmoorKeys.MAIN_SECTOR_ID));
        pubInputs[2] = bytes32(uint256(uint160(msg.sender)));
        pubInputs[3] = bytes32(block.chainid);
        if (!IVerifier(_mod(LastmoorKeys.SPAWN_VERIFIER)).verify(proof, pubInputs)) revert InvalidState();

        hasMintedPioneer[msg.sender] = true;
        _usedSpawnCoordHash[coordHash] = true;
        fleetId = _mintInternal(msg.sender, coordHash, LastmoorKeys.MAIN_SECTOR_ID, 1, INITIAL_FREE_DEPARTURES);
        ownerFleetId[msg.sender] = fleetId;
        address shipReg = _mod(LastmoorKeys.SHIP_REGISTRY);
        if (shipReg != address(0)) IShipRegistry(shipReg).mintShip(msg.sender, LastmoorKeys.SHIP_PIONEER);
        emit PioneerMinted(fleetId, msg.sender, coordHash, LastmoorKeys.MAIN_SECTOR_ID);
    }

    function mintTieredFleet(address to, bytes32 coordHash, uint64 sectorId, uint8 tier)
        external
        returns (uint256 fleetId)
    {
        if (msg.sender != worldCore.owner() && msg.sender != _mod(LastmoorKeys.NAVIGATION_ENGINE)) {
            revert Unauthorized();
        }
        if (tier < 2 || tier > 3) revert InvalidState();
        if (ownerFleetId[to] != 0) revert RecipientAlreadyHasFleet();
        fleetId = _mintInternal(to, coordHash, sectorId, tier, 0);
        ownerFleetId[to] = fleetId;
        emit TieredFleetMinted(fleetId, to, tier, sectorId);
    }

    event GMFleetCoordReset(uint256 indexed fleetId, bytes32 newCoordHash, uint64 newSectorId);

    /// @notice GM rescue: resets a stuck fleet (e.g. lost salt/vault passphrase) to a known coordHash & sector and restores ACTIVE.
    function gmResetFleetCoord(uint256 fleetId, bytes32 newCoordHash, uint64 newSectorId) external {
        if (!worldCore.isGM(msg.sender)) revert Unauthorized();
        Fleet storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert InvalidState();
        _relocateFleet(f, fleetId, newCoordHash, newSectorId, f.status);
        emit GMFleetCoordReset(fleetId, newCoordHash, newSectorId);
    }

    function setRadarDelegate(uint256 fleetId, address delegate) external whenNotPaused {
        Fleet storage f = _requireFleetOwner(fleetId);
        f.radarDelegate = delegate;
        f.lastActiveAt = _gt();
        emit RadarDelegateUpdated(fleetId, delegate);
    }

    function emergencySelfRepair(uint256 fleetId) external whenNotPaused {
        // v2.3.4: When ShipRegistry is active (SSOT), fleet-only emergency repair is disabled; use ShipRegistry.emergencyRepairShip.
        if (_mod(LastmoorKeys.SHIP_REGISTRY) != address(0)) revert InvalidState();
        Fleet storage f = _requireFleetOwner(fleetId);
        uint8 prev = f.status;
        bool lowDur = f.durabilityBps < MIN_MOVE_DURABILITY_BPS && prev == LastmoorKeys.STATUS_ACTIVE;
        if (prev != LastmoorKeys.STATUS_DISABLED && !lowDur) revert FleetNotDisabled();

        address vault = _mod(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, EMERGENCY_SELF_REPAIR_COST);
        }
        f.durabilityBps = MIN_MOVE_DURABILITY_BPS;
        f.lastActiveAt = _gt();
        f.moveNonce += 1;
        emit EmergencySelfRepaired(fleetId, MIN_MOVE_DURABILITY_BPS, EMERGENCY_SELF_REPAIR_COST);
        _setStatus(f, fleetId, LastmoorKeys.STATUS_ACTIVE);
    }

    function markDerelict(uint256 fleetId) external whenNotPaused {
        Fleet storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert InvalidState();
        if (f.status == LastmoorKeys.STATUS_DERELICT || f.status == LastmoorKeys.STATUS_MOVING) {
            revert NotEligibleForDerelict();
        }
        uint64 gt = _gt();
        if (gt < f.lastActiveAt + DERELICT_INACTIVITY) revert NotEligibleForDerelict();
        uint8 prev = f.status;
        address pm = _mod(LastmoorKeys.PLANET_MANAGER);
        if (prev == LastmoorKeys.STATUS_DOCKED && pm != address(0)) {
            (, uint64 paidUntil, bool docked) = IPlanetManager(pm).getDockSession(fleetId);
            if (docked && gt <= paidUntil) revert NotEligibleForDerelict();
        }

        f.status = LastmoorKeys.STATUS_DERELICT;
        f.moveNonce += 1;
        f.radarDelegate = address(0);
        _removeFromSector(f.sectorId, fleetId);

        if (prev == LastmoorKeys.STATUS_DOCKED && pm != address(0)) {
            IPlanetManager(pm).releaseDerelictBerth(fleetId);
        }

        if (!_inDerelictPool[fleetId]) {
            _inDerelictPool[fleetId] = true;
            _derelictQueue.push(fleetId);
        }

        emit FleetStatusChanged(fleetId, prev, LastmoorKeys.STATUS_DERELICT);
        emit FleetMarkedDerelict(fleetId, gt);
    }

    function purgeExpired(uint256 limit) external whenNotPaused returns (uint256 purged) {
        (,, purged) = _processDerelictQueue(limit, false);
    }

    // ─── Scoped Module Hooks (H01 / G6-A02) ───

    function setFleetMoving(uint256 fleetId, bool consumeFreeDeparture) external {
        _requireModule(LastmoorKeys.NAVIGATION_ENGINE);
        Fleet storage f = _fleets[fleetId];
        if (f.status != LastmoorKeys.STATUS_ACTIVE) revert InvalidState();
        address shipReg = _mod(LastmoorKeys.SHIP_REGISTRY);
        if (shipReg != address(0) && IShipRegistry(shipReg).hasDisabledActiveShip(f.owner)) {
            revert DisabledShipInFleet();
        }
        address fuelEcon = _mod(LastmoorKeys.FUEL_ECONOMY);
        if (fuelEcon != address(0)) {
            (bool okDisp, bytes memory retDisp) = fuelEcon.staticcall(abi.encodeWithSignature("isFleetBlockedByPortDispatch(uint256)", fleetId));
            if (okDisp && retDisp.length >= 32 && abi.decode(retDisp, (bool))) revert InvalidState();
        }
        if (consumeFreeDeparture) {
            if (f.freeDepartures == 0) revert InvalidState();
            f.freeDepartures -= 1;
        }
        f.status = LastmoorKeys.STATUS_MOVING;
        f.lastActiveAt = _gt();
        emit FleetStatusChanged(fleetId, LastmoorKeys.STATUS_ACTIVE, LastmoorKeys.STATUS_MOVING);
    }

    function completeFleetMove(uint256 fleetId, bytes32 newCoordHash, uint64 newSectorId) external {
        _requireModule(LastmoorKeys.NAVIGATION_ENGINE);
        Fleet storage f = _fleets[fleetId];
        if (f.status != LastmoorKeys.STATUS_MOVING) revert InvalidState();
        _relocateFleet(f, fleetId, newCoordHash, newSectorId, LastmoorKeys.STATUS_MOVING);
    }

    function setFleetStatus(uint256 fleetId, uint8 newStatus) external {
        _requireModule2(LastmoorKeys.PLANET_MANAGER, LastmoorKeys.MARKET_EXCHANGE);
        Fleet storage f = _requireLiveFleet(fleetId);
        uint8 prev = f.status;
        uint8 target = newStatus;
        if (target == LastmoorKeys.STATUS_ACTIVE && f.durabilityBps < MIN_MOVE_DURABILITY_BPS) {
            target = LastmoorKeys.STATUS_DISABLED;
        }
        f.lastActiveAt = _gt();
        if (prev == LastmoorKeys.STATUS_P2P_LOCKED && target != LastmoorKeys.STATUS_P2P_LOCKED) {
            f.moveNonce += 1;
        }
        _setStatus(f, fleetId, target);
    }

    function touchActivity(uint256 fleetId) external {
        if (
            msg.sender != _mod(LastmoorKeys.COMBAT_RADAR) && msg.sender != _mod(LastmoorKeys.MARKET_EXCHANGE)
                && msg.sender != _mod(LastmoorKeys.FUEL_ECONOMY)
        ) revert Unauthorized();
        if (_fleets[fleetId].owner != address(0)) {
            _fleets[fleetId].lastActiveAt = _gt();
        }
    }

    /// @notice Unified SSOT sync from ShipRegistry (K Ruling v2.3.3).
    function syncFleetDurability(uint256 fleetId, uint16 newDurabilityBps, bool hasDisabledShip) external {
        _requireModule(LastmoorKeys.SHIP_REGISTRY);
        Fleet storage f = _fleets[fleetId];
        if (f.owner == address(0) || f.status == LastmoorKeys.STATUS_DERELICT) return;
        _applyDurability(f, fleetId, newDurabilityBps > MAX_DURABILITY_BPS ? MAX_DURABILITY_BPS : newDurabilityBps, hasDisabledShip);
    }

    function _applyDurability(Fleet storage f, uint256 fleetId, uint16 nextBps, bool hasDisabledShip) internal {
        f.durabilityBps = nextBps;
        hasDisabledShip;
        bool disabled = nextBps < MIN_MOVE_DURABILITY_BPS;
        if (disabled && f.status == LastmoorKeys.STATUS_ACTIVE) {
            f.moveNonce += 1;
            _setStatus(f, fleetId, LastmoorKeys.STATUS_DISABLED);
        } else if (!disabled && f.status == LastmoorKeys.STATUS_DISABLED) {
            _setStatus(f, fleetId, LastmoorKeys.STATUS_ACTIVE);
        }
    }

    function resetCoordAfterTow(uint256 fleetId, bytes32 zeroSaltCoordHash, uint64 targetSectorId) external {
        _requireModule(LastmoorKeys.COMBAT_RADAR);
        Fleet storage f = _requireLiveFleet(fleetId);
        _relocateFleet(f, fleetId, zeroSaltCoordHash, targetSectorId, f.status);
    }

    function popNextValidDerelict() external returns (uint256 fleetId, uint8 tier, uint256 purgedCount) {
        _requireModule(LastmoorKeys.NAVIGATION_ENGINE);
        return _processDerelictQueue(type(uint256).max, true);
    }

    function getFleet(uint256 fleetId) external view returns (Fleet memory) {
        return _fleets[fleetId];
    }

    function getSectorFleets(uint64 sectorId) external view returns (uint256[] memory) {
        return _sectorFleets[sectorId];
    }

    function _relocateFleet(Fleet storage f, uint256 fleetId, bytes32 newCoordHash, uint64 newSectorId, uint8 prev)
        internal
    {
        if (f.sectorId != newSectorId) {
            _removeFromSector(f.sectorId, fleetId);
            _addToSector(newSectorId, fleetId);
        }
        f.coordHash = newCoordHash;
        f.sectorId = newSectorId;
        f.status = f.durabilityBps < MIN_MOVE_DURABILITY_BPS ? LastmoorKeys.STATUS_DISABLED : LastmoorKeys.STATUS_ACTIVE;
        f.moveNonce += 1;
        f.lastActiveAt = _gt();
        emit FleetStatusChanged(fleetId, prev, f.status);
    }

    function _processDerelictQueue(uint256 limit, bool popFirstValid)
        internal
        returns (uint256 foundId, uint8 foundTier, uint256 purgedCount)
    {
        uint64 gt = _gt();
        uint256 processed = 0;
        while (derelictHead < _derelictQueue.length && processed < limit) {
            uint256 candidate = _derelictQueue[derelictHead];
            Fleet storage f = _fleets[candidate];
            if (f.owner == address(0) || f.status != LastmoorKeys.STATUS_DERELICT) {
                _inDerelictPool[candidate] = false;
                derelictHead++;
                processed++;
                continue;
            }
            if (gt >= f.lastActiveAt + PURGE_INACTIVITY) {
                _purgeFleet(candidate, gt);
                derelictHead++;
                purgedCount++;
                processed++;
                continue;
            }
            if (!popFirstValid) break;
            foundId = candidate;
            foundTier = f.tier;
            _purgeFleet(candidate, gt);
            derelictHead++;
            return (foundId, foundTier, purgedCount);
        }
    }

    function _mintInternal(address to, bytes32 coordHash, uint64 sectorId, uint8 tier, uint8 freeDeps)
        internal
        returns (uint256 fleetId)
    {
        uint64 gt = _gt();
        if (firstSeenAt[to] == 0) firstSeenAt[to] = gt;
        fleetId = nextFleetId++;
        _fleets[fleetId] = Fleet({
            owner: to,
            radarDelegate: address(0),
            coordHash: coordHash,
            sectorId: sectorId,
            firstSeenAt: gt,
            lastActiveAt: gt,
            moveNonce: 0,
            durabilityBps: MAX_DURABILITY_BPS,
            tier: tier,
            status: LastmoorKeys.STATUS_ACTIVE,
            freeDepartures: freeDeps
        });
        _mint(to, fleetId);
        _addToSector(sectorId, fleetId);
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        Fleet storage f = _fleets[tokenId];
        address curOwner = _ownerOf(tokenId);
        address radar = _mod(LastmoorKeys.COMBAT_RADAR);
        if (curOwner != address(0) && to != address(0)) {
            address nav = _mod(LastmoorKeys.NAVIGATION_ENGINE);
            if (
                f.status == LastmoorKeys.STATUS_MOVING || f.status == LastmoorKeys.STATUS_P2P_LOCKED
                    || (nav != address(0) && INavigationEngine(nav).hasPendingMove(tokenId))
                    || (radar != address(0) && (ICombatRadar(radar).hasActiveSpatialLock(tokenId) || ICombatRadar(radar).activeScannerChallengeCount(tokenId) > 0))
            ) revert CannotTransferWhileMoving();
            if (ownerFleetId[to] != 0) revert RecipientAlreadyHasFleet();
        }
        from = super._update(to, tokenId, auth);
        if (from != address(0) && to != address(0)) {
            if (ownerFleetId[from] == tokenId) ownerFleetId[from] = 0;
            ownerFleetId[to] = tokenId;
            f.owner = to;
            f.moveNonce += 1;
            f.radarDelegate = address(0);
            if (radar != address(0)) ICombatRadar(radar).clearTowOnTransfer(tokenId);
            if (firstSeenAt[to] == 0) firstSeenAt[to] = _gt();
        }
    }

    function _purgeFleet(uint256 fleetId, uint64 gt) internal {
        address prevOwner = _fleets[fleetId].owner;
        if (ownerFleetId[prevOwner] == fleetId) ownerFleetId[prevOwner] = 0;
        _inDerelictPool[fleetId] = false;
        delete _fleets[fleetId];
        _burn(fleetId);
        emit DerelictPurged(fleetId, gt);
    }

    function _addToSector(uint64 sectorId, uint256 fleetId) internal {
        if (_sectorIndexPlusOne[fleetId] != 0) return;
        _sectorFleets[sectorId].push(fleetId);
        _sectorIndexPlusOne[fleetId] = _sectorFleets[sectorId].length;
    }

    function _removeFromSector(uint64 sectorId, uint256 fleetId) internal {
        uint256 idxPlusOne = _sectorIndexPlusOne[fleetId];
        if (idxPlusOne == 0) return;
        uint256 idx = idxPlusOne - 1;
        uint256[] storage list = _sectorFleets[sectorId];
        uint256 lastId = list[list.length - 1];
        if (idx != list.length - 1) {
            list[idx] = lastId;
            _sectorIndexPlusOne[lastId] = idx + 1;
        }
        list.pop();
        _sectorIndexPlusOne[fleetId] = 0;
    }
}
