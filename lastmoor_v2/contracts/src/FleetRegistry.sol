// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IVerifier} from "./interfaces/IVerifier.sol";
import {IWorldCore, IResourceVault, IShipRegistry, IFleetRegistry, LastmoorKeys} from "./interfaces/ILastmoorV2.sol";

/// @title FleetRegistry
/// @notice Fleet NFT registry, durability, single-responsibility radarDelegate hot key,
///         strict state-machine invariants, 2x-material self-repair, and 14+14 derelict lifecycle.
contract FleetRegistry is ERC721, IFleetRegistry {
    IWorldCore public immutable worldCore;

    uint16 public constant MAX_DURABILITY_BPS = 10_000;
    uint16 public constant MIN_MOVE_DURABILITY_BPS = 2_000;
    uint8 public constant INITIAL_FREE_DEPARTURES = 3;
    uint64 public constant DERELICT_INACTIVITY = 14 days;
    uint64 public constant PURGE_INACTIVITY = 28 days;
    uint256 public constant EMERGENCY_SELF_REPAIR_COST = 200e18;

    uint256 public nextFleetId = 1;
    mapping(uint256 => Fleet) private _fleets;
    mapping(address => bool) public hasMintedPioneer;
    mapping(address => uint256) public ownerFleetId;
    mapping(bytes32 => bool) public usedSpawnCoordHash;
    mapping(address => uint64) public firstSeenAt;

    mapping(uint64 => uint256[]) private _sectorFleets;
    mapping(uint256 => uint256) private _sectorIndexPlusOne;

    uint256[] public derelictQueue;
    uint256 public derelictHead;
    mapping(uint256 => bool) public inDerelictPool;

    error GamePaused();
    error UnauthorizedModule();
    error NotFleetOwner();
    error AlreadyMintedPioneer();
    error DuplicateCoordHash();
    error InvalidSpawnProof();
    error FleetNotDisabled();
    error NotEligibleForDerelict();
    error InvalidFleet();
    error InvalidStateTransition();
    error CannotTransferWhileMoving();
    error NoFreeDepartures();
    error InvalidTier();
    error DisabledShipInFleet();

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

    constructor(address worldCore_) ERC721("Lastmoor Fleet", "LMFLT") {
        worldCore = IWorldCore(worldCore_);
    }

    /// @notice Mints 1 free T1 Pioneer per address, verifying context-bound `spawn.nr` (player, chainId).
    function mintPioneer(bytes calldata proof, bytes32 coordHash) external whenNotPaused returns (uint256 fleetId) {
        if (hasMintedPioneer[msg.sender]) revert AlreadyMintedPioneer();
        if (usedSpawnCoordHash[coordHash]) revert DuplicateCoordHash();

        address verifier = worldCore.modules(LastmoorKeys.SPAWN_VERIFIER);
        bytes32[] memory pubInputs = new bytes32[](4);
        pubInputs[0] = coordHash;
        pubInputs[1] = bytes32(uint256(LastmoorKeys.MAIN_SECTOR_ID));
        pubInputs[2] = bytes32(uint256(uint160(msg.sender)));
        pubInputs[3] = bytes32(block.chainid);
        if (!IVerifier(verifier).verify(proof, pubInputs)) revert InvalidSpawnProof();

        hasMintedPioneer[msg.sender] = true;
        usedSpawnCoordHash[coordHash] = true;
        fleetId = _mintInternal(msg.sender, coordHash, LastmoorKeys.MAIN_SECTOR_ID, 1, INITIAL_FREE_DEPARTURES);
        ownerFleetId[msg.sender] = fleetId;
        address shipReg = worldCore.modules(LastmoorKeys.SHIP_REGISTRY);
        if (shipReg != address(0)) {
            IShipRegistry(shipReg).mintShip(msg.sender, LastmoorKeys.SHIP_PIONEER);
        }
        emit PioneerMinted(fleetId, msg.sender, coordHash, LastmoorKeys.MAIN_SECTOR_ID);
    }

    function mintTieredFleet(address to, bytes32 coordHash, uint64 sectorId, uint8 tier)
        external
        onlyModule
        returns (uint256 fleetId)
    {
        if (tier < 2 || tier > 3) revert InvalidTier();
        fleetId = _mintInternal(to, coordHash, sectorId, tier, 0);
        if (ownerFleetId[to] == 0) ownerFleetId[to] = fleetId;
        emit TieredFleetMinted(fleetId, to, tier, sectorId);
    }

    function setRadarDelegate(uint256 fleetId, address delegate) external whenNotPaused {
        Fleet storage f = _fleets[fleetId];
        if (f.owner != msg.sender) revert NotFleetOwner();
        f.radarDelegate = delegate;
        f.lastActiveAt = worldCore.gameTime();
        emit RadarDelegateUpdated(fleetId, delegate);
    }

    /// @notice Strictly requires STATUS_DISABLED; cannot be abused to escape DOCKED/P2P_LOCKED/MOVING.
    function emergencySelfRepair(uint256 fleetId) external whenNotPaused {
        Fleet storage f = _fleets[fleetId];
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status != LastmoorKeys.STATUS_DISABLED) revert FleetNotDisabled();

        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, EMERGENCY_SELF_REPAIR_COST);
        }
        f.durabilityBps = MIN_MOVE_DURABILITY_BPS;
        f.status = LastmoorKeys.STATUS_ACTIVE;
        f.lastActiveAt = worldCore.gameTime();
        f.moveNonce += 1;
        emit EmergencySelfRepaired(fleetId, MIN_MOVE_DURABILITY_BPS, EMERGENCY_SELF_REPAIR_COST);
        emit FleetStatusChanged(fleetId, LastmoorKeys.STATUS_DISABLED, LastmoorKeys.STATUS_ACTIVE);
    }

    function markDerelict(uint256 fleetId) external whenNotPaused {
        Fleet storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert InvalidFleet();
        if (f.status == LastmoorKeys.STATUS_DERELICT || f.status == LastmoorKeys.STATUS_MOVING) {
            revert NotEligibleForDerelict();
        }
        uint64 gt = worldCore.gameTime();
        if (gt < f.lastActiveAt + DERELICT_INACTIVITY) revert NotEligibleForDerelict();

        uint8 prev = f.status;
        f.status = LastmoorKeys.STATUS_DERELICT;
        f.moveNonce += 1;
        f.radarDelegate = address(0);
        _removeFromSector(f.sectorId, fleetId);

        if (!inDerelictPool[fleetId]) {
            inDerelictPool[fleetId] = true;
            derelictQueue.push(fleetId);
        }

        emit FleetStatusChanged(fleetId, prev, LastmoorKeys.STATUS_DERELICT);
        emit FleetMarkedDerelict(fleetId, gt);
    }

    function purgeExpired(uint256 limit) external whenNotPaused returns (uint256 purged) {
        uint64 gt = worldCore.gameTime();
        uint256 processed = 0;
        while (derelictHead < derelictQueue.length && processed < limit) {
            uint256 fleetId = derelictQueue[derelictHead];
            Fleet storage f = _fleets[fleetId];
            if (f.owner == address(0) || f.status != LastmoorKeys.STATUS_DERELICT) {
                inDerelictPool[fleetId] = false;
                derelictHead++;
                processed++;
                continue;
            }
            if (gt >= f.lastActiveAt + PURGE_INACTIVITY) {
                _purgeFleet(fleetId, gt);
                derelictHead++;
                purged++;
                processed++;
            } else {
                break;
            }
        }
    }

    // ─── Module Hooks (Enforcing Domain State-Machine Invariants) ───

    function setFleetMoving(uint256 fleetId, bool consumeFreeDeparture) external onlyModule {
        Fleet storage f = _fleets[fleetId];
        if (f.status != LastmoorKeys.STATUS_ACTIVE) revert InvalidStateTransition();
        address shipReg = worldCore.modules(LastmoorKeys.SHIP_REGISTRY);
        if (shipReg != address(0) && IShipRegistry(shipReg).hasDisabledActiveShip(f.owner)) {
            revert DisabledShipInFleet();
        }
        if (consumeFreeDeparture) {
            if (f.freeDepartures == 0) revert NoFreeDepartures();
            f.freeDepartures -= 1;
        }
        f.status = LastmoorKeys.STATUS_MOVING;
        f.lastActiveAt = worldCore.gameTime();
        emit FleetStatusChanged(fleetId, LastmoorKeys.STATUS_ACTIVE, LastmoorKeys.STATUS_MOVING);
    }

    function completeFleetMove(uint256 fleetId, bytes32 newCoordHash, uint64 newSectorId) external onlyModule {
        Fleet storage f = _fleets[fleetId];
        if (f.status != LastmoorKeys.STATUS_MOVING) revert InvalidStateTransition();
        if (f.sectorId != newSectorId) {
            _removeFromSector(f.sectorId, fleetId);
            _addToSector(newSectorId, fleetId);
        }
        f.coordHash = newCoordHash;
        f.sectorId = newSectorId;
        f.status = f.durabilityBps < MIN_MOVE_DURABILITY_BPS ? LastmoorKeys.STATUS_DISABLED : LastmoorKeys.STATUS_ACTIVE;
        f.moveNonce += 1;
        f.lastActiveAt = worldCore.gameTime();
        emit FleetStatusChanged(fleetId, LastmoorKeys.STATUS_MOVING, f.status);
    }

    /// @notice Single source of truth for module status changes: never resurrects DERELICT or DISABLED.
    function setFleetStatus(uint256 fleetId, uint8 newStatus) external onlyModule {
        Fleet storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert InvalidFleet();
        uint8 prev = f.status;
        if (prev == LastmoorKeys.STATUS_DERELICT) revert InvalidStateTransition();

        uint8 target = newStatus;
        if (target == LastmoorKeys.STATUS_ACTIVE && f.durabilityBps < MIN_MOVE_DURABILITY_BPS) {
            target = LastmoorKeys.STATUS_DISABLED;
        }
        f.status = target;
        f.lastActiveAt = worldCore.gameTime();
        if (prev == LastmoorKeys.STATUS_P2P_LOCKED && target != LastmoorKeys.STATUS_P2P_LOCKED) {
            f.moveNonce += 1;
        }
        emit FleetStatusChanged(fleetId, prev, target);
    }

    function touchActivity(uint256 fleetId) external onlyModule {
        if (_fleets[fleetId].owner != address(0)) {
            _fleets[fleetId].lastActiveAt = worldCore.gameTime();
        }
    }

    function applyCombatDamage(uint256 fleetId, uint16 damageBps) external onlyModule returns (uint16 remainingBps) {
        Fleet storage f = _fleets[fleetId];
        if (f.owner == address(0) || f.status == LastmoorKeys.STATUS_DERELICT) revert InvalidStateTransition();
        if (damageBps >= f.durabilityBps) {
            f.durabilityBps = 0;
            uint8 prev = f.status;
            f.status = LastmoorKeys.STATUS_DISABLED;
            f.moveNonce += 1;
            emit FleetStatusChanged(fleetId, prev, LastmoorKeys.STATUS_DISABLED);
        } else {
            f.durabilityBps -= damageBps;
        }
        return f.durabilityBps;
    }

    function resetCoordAfterTow(uint256 fleetId, bytes32 zeroSaltCoordHash, uint64 targetSectorId) external onlyModule {
        Fleet storage f = _fleets[fleetId];
        if (f.owner == address(0) || f.status == LastmoorKeys.STATUS_DERELICT) revert InvalidStateTransition();
        if (f.sectorId != targetSectorId) {
            _removeFromSector(f.sectorId, fleetId);
            _addToSector(targetSectorId, fleetId);
        }
        uint8 prev = f.status;
        f.coordHash = zeroSaltCoordHash;
        f.sectorId = targetSectorId;
        // Restore to DISABLED if durability < 2000 (ready for repair/dock), never fake-DOCKED without berth
        f.status = f.durabilityBps < MIN_MOVE_DURABILITY_BPS ? LastmoorKeys.STATUS_DISABLED : LastmoorKeys.STATUS_ACTIVE;
        f.moveNonce += 1;
        f.lastActiveAt = worldCore.gameTime();
        emit FleetStatusChanged(fleetId, prev, f.status);
    }

    function popNextValidDerelict() external onlyModule returns (uint256 fleetId, uint8 tier, uint256 purgedCount) {
        uint64 gt = worldCore.gameTime();
        while (derelictHead < derelictQueue.length) {
            uint256 candidate = derelictQueue[derelictHead++];
            Fleet storage f = _fleets[candidate];
            if (f.owner == address(0) || f.status != LastmoorKeys.STATUS_DERELICT) {
                inDerelictPool[candidate] = false;
                continue;
            }
            if (gt >= f.lastActiveAt + PURGE_INACTIVITY) {
                _purgeFleet(candidate, gt);
                purgedCount++;
                continue;
            }
            uint8 foundTier = f.tier;
            _purgeFleet(candidate, gt);
            return (candidate, foundTier, purgedCount);
        }
        return (0, 0, purgedCount);
    }

    function getFleet(uint256 fleetId) external view returns (Fleet memory) {
        return _fleets[fleetId];
    }

    function getSectorFleets(uint64 sectorId) external view returns (uint256[] memory) {
        return _sectorFleets[sectorId];
    }

    function _mintInternal(address to, bytes32 coordHash, uint64 sectorId, uint8 tier, uint8 freeDeps)
        internal
        returns (uint256 fleetId)
    {
        uint64 gt = worldCore.gameTime();
        if (firstSeenAt[to] == 0) {
            firstSeenAt[to] = gt;
        }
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
        if (curOwner != address(0) && to != address(0)) {
            if (f.status == LastmoorKeys.STATUS_MOVING) revert CannotTransferWhileMoving();
        }
        from = super._update(to, tokenId, auth);
        if (from != address(0) && to != address(0)) {
            f.owner = to;
            f.moveNonce += 1;
            f.radarDelegate = address(0);
            if (firstSeenAt[to] == 0) {
                firstSeenAt[to] = worldCore.gameTime();
            }
        }
    }

    function _purgeFleet(uint256 fleetId, uint64 gt) internal {
        inDerelictPool[fleetId] = false;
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
