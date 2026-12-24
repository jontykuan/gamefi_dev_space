// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IVerifier} from "./interfaces/IVerifier.sol";
import {IWorldCore, IFleetRegistry, LastmoorKeys} from "./interfaces/ILastmoorV2.sol";

/// @title FleetRegistry
/// @notice Fleet NFT registry, durability, single-responsibility radarDelegate hot key,
///         and 14+14 day derelict escrow & lazy/permissionless purge lifecycle.
contract FleetRegistry is ERC721, IFleetRegistry {
    IWorldCore public immutable worldCore;

    uint16 public constant MAX_DURABILITY_BPS = 10_000;
    uint16 public constant MIN_MOVE_DURABILITY_BPS = 2_000;
    uint8 public constant INITIAL_FREE_DEPARTURES = 3;
    uint64 public constant DERELICT_INACTIVITY = 14 days;
    uint64 public constant PURGE_INACTIVITY = 28 days;

    uint256 public nextFleetId = 1;
    mapping(uint256 => Fleet) private _fleets;
    mapping(address => bool) public hasMintedPioneer;
    mapping(address => uint64) public firstSeenAt;

    // Sector membership tracking for active radar sampling (O(1) swap-and-pop)
    mapping(uint64 => uint256[]) private _sectorFleets;
    mapping(uint256 => uint256) private _sectorIndexPlusOne;

    // Derelict FIFO queue for 14+14 day escrow & lazy/permissionless purge
    uint256[] public derelictQueue;
    uint256 public derelictHead;
    mapping(uint256 => bool) public inDerelictPool;

    error GamePaused();
    error UnauthorizedModule();
    error NotFleetOwner();
    error AlreadyMintedPioneer();
    error InvalidSpawnProof();
    error FleetNotDisabled();
    error NotEligibleForDerelict();
    error InvalidFleet();
    error NoFreeDepartures();

    event PioneerMinted(uint256 indexed fleetId, address indexed owner, bytes32 coordHash, uint64 sectorId);
    event RadarDelegateUpdated(uint256 indexed fleetId, address indexed delegate);
    event EmergencySelfRepaired(uint256 indexed fleetId, uint16 newDurabilityBps);
    event FleetMarkedDerelict(uint256 indexed fleetId, uint64 markedAt);
    event DerelictPurged(uint256 indexed fleetId, uint64 purgedAt);
    event FleetStatusChanged(uint256 indexed fleetId, uint8 oldStatus, uint8 newStatus);

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    modifier onlyModule() {
        if (!worldCore.isModule(msg.sender)) revert UnauthorizedModule();
        _;
    }

    constructor(address worldCore_) ERC721("Lastmoor Fleet", "LMFLT") {
        worldCore = IWorldCore(worldCore_);
    }

    /// @notice Mints 1 free T1 Pioneer per address inside Silentport, verified by `spawn.nr`.
    function mintPioneer(bytes calldata proof, bytes32 coordHash) external whenNotPaused returns (uint256 fleetId) {
        if (hasMintedPioneer[msg.sender]) revert AlreadyMintedPioneer();

        address verifier = worldCore.modules(LastmoorKeys.SPAWN_VERIFIER);
        bytes32[] memory pubInputs = new bytes32[](2);
        pubInputs[0] = coordHash;
        pubInputs[1] = bytes32(uint256(LastmoorKeys.MAIN_SECTOR_ID));
        if (!IVerifier(verifier).verify(proof, pubInputs)) revert InvalidSpawnProof();

        hasMintedPioneer[msg.sender] = true;
        uint64 gt = worldCore.gameTime();
        if (firstSeenAt[msg.sender] == 0) {
            firstSeenAt[msg.sender] = gt;
        }

        fleetId = nextFleetId++;
        _fleets[fleetId] = Fleet({
            owner: msg.sender,
            radarDelegate: address(0),
            coordHash: coordHash,
            sectorId: LastmoorKeys.MAIN_SECTOR_ID,
            lastActiveAt: gt,
            moveNonce: 0,
            durabilityBps: MAX_DURABILITY_BPS,
            tier: 1,
            status: LastmoorKeys.STATUS_ACTIVE,
            freeDepartures: INITIAL_FREE_DEPARTURES
        });

        _safeMint(msg.sender, fleetId);
        _addToSector(LastmoorKeys.MAIN_SECTOR_ID, fleetId);

        emit PioneerMinted(fleetId, msg.sender, coordHash, LastmoorKeys.MAIN_SECTOR_ID);
    }

    /// @notice Configures the single-responsibility hot key allowed ONLY to call `CombatRadar.respondRadarPing`.
    function setRadarDelegate(uint256 fleetId, address delegate) external whenNotPaused {
        Fleet storage f = _fleets[fleetId];
        if (f.owner != msg.sender) revert NotFleetOwner();
        f.radarDelegate = delegate;
        f.lastActiveAt = worldCore.gameTime();
        emit RadarDelegateUpdated(fleetId, delegate);
    }

    /// @notice Deep-space 2x-cost self-repair from DISABLED up to 2000 bps to unlock movement back to a shipyard.
    function emergencySelfRepair(uint256 fleetId) external whenNotPaused {
        Fleet storage f = _fleets[fleetId];
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status != LastmoorKeys.STATUS_DISABLED && f.durabilityBps >= MIN_MOVE_DURABILITY_BPS) {
            revert FleetNotDisabled();
        }
        // Phase 1 skeleton: resource burn hook connects to CargoLedger in Phase 2 (2x material multiplier)
        uint8 prev = f.status;
        f.durabilityBps = MIN_MOVE_DURABILITY_BPS;
        f.status = LastmoorKeys.STATUS_ACTIVE;
        f.lastActiveAt = worldCore.gameTime();
        f.moveNonce += 1;
        emit EmergencySelfRepaired(fleetId, MIN_MOVE_DURABILITY_BPS);
        emit FleetStatusChanged(fleetId, prev, LastmoorKeys.STATUS_ACTIVE);
    }

    /// @notice Permissionlessly transitions a fleet inactive for >= 14 days (gameTime) into the derelict escrow pool.
    function markDerelict(uint256 fleetId) external whenNotPaused {
        Fleet storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert InvalidFleet();
        if (f.status == LastmoorKeys.STATUS_DERELICT) revert NotEligibleForDerelict();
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

    /// @notice Permissionlessly burns expired derelict fleets past 28 days (14+14) of inactivity.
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
                // FIFO by mark time; stop scanning once head is still within 28d window
                break;
            }
        }
    }

    // ─── Module Hooks (called by NavigationEngine / PlanetManager / CombatRadar / MarketExchange) ───

    function setFleetMoving(uint256 fleetId, bool consumeFreeDeparture) external onlyModule {
        Fleet storage f = _fleets[fleetId];
        if (consumeFreeDeparture) {
            if (f.freeDepartures == 0) revert NoFreeDepartures();
            f.freeDepartures -= 1;
        }
        uint8 prev = f.status;
        f.status = LastmoorKeys.STATUS_MOVING;
        f.lastActiveAt = worldCore.gameTime();
        emit FleetStatusChanged(fleetId, prev, LastmoorKeys.STATUS_MOVING);
    }

    function completeFleetMove(uint256 fleetId, bytes32 newCoordHash, uint64 newSectorId) external onlyModule {
        Fleet storage f = _fleets[fleetId];
        uint64 oldSector = f.sectorId;
        if (oldSector != newSectorId) {
            _removeFromSector(oldSector, fleetId);
            _addToSector(newSectorId, fleetId);
        }
        uint8 prev = f.status;
        f.coordHash = newCoordHash;
        f.sectorId = newSectorId;
        f.status = LastmoorKeys.STATUS_ACTIVE;
        f.moveNonce += 1;
        f.lastActiveAt = worldCore.gameTime();
        emit FleetStatusChanged(fleetId, prev, LastmoorKeys.STATUS_ACTIVE);
    }

    function setFleetStatus(uint256 fleetId, uint8 newStatus) external onlyModule {
        Fleet storage f = _fleets[fleetId];
        uint8 prev = f.status;
        f.status = newStatus;
        f.lastActiveAt = worldCore.gameTime();
        if (newStatus == LastmoorKeys.STATUS_ACTIVE && prev == LastmoorKeys.STATUS_P2P_LOCKED) {
            f.moveNonce += 1;
        }
        emit FleetStatusChanged(fleetId, prev, newStatus);
    }

    function touchActivity(uint256 fleetId) external onlyModule {
        _fleets[fleetId].lastActiveAt = worldCore.gameTime();
    }

    function applyCombatDamage(uint256 fleetId, uint16 damageBps) external onlyModule returns (uint16 remainingBps) {
        Fleet storage f = _fleets[fleetId];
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
        uint64 oldSector = f.sectorId;
        if (oldSector != targetSectorId) {
            _removeFromSector(oldSector, fleetId);
            _addToSector(targetSectorId, fleetId);
        }
        uint8 prev = f.status;
        f.coordHash = zeroSaltCoordHash;
        f.sectorId = targetSectorId;
        f.status = LastmoorKeys.STATUS_DOCKED;
        f.moveNonce += 1;
        f.lastActiveAt = worldCore.gameTime();
        emit FleetStatusChanged(fleetId, prev, LastmoorKeys.STATUS_DOCKED);
    }

    /// @notice Lazy cleanup + pop during exploration when derelict pool is rolled.
    function popNextValidDerelict() external onlyModule returns (uint256 fleetId, uint256 purgedCount) {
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
            inDerelictPool[candidate] = false;
            return (candidate, purgedCount);
        }
        return (0, purgedCount);
    }

    // ─── Views ───

    function getFleet(uint256 fleetId) external view returns (Fleet memory) {
        return _fleets[fleetId];
    }

    function getSectorFleets(uint64 sectorId) external view returns (uint256[] memory) {
        return _sectorFleets[sectorId];
    }

    // ─── Internal ERC721 & Sector Helpers ───

    /// @dev Any ownership transfer increments `moveNonce` (invalidating pending EIP-712 intents)
    ///      and clears `radarDelegate` so the prior owner's hot key loses access immediately.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = super._update(to, tokenId, auth);
        if (from != address(0) && to != address(0)) {
            Fleet storage f = _fleets[tokenId];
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
