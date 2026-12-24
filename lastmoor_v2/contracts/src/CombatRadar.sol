// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IVerifier} from "./interfaces/IVerifier.sol";
import {
    IWorldCore,
    IResourceVault,
    IFleetRegistry,
    IPlanetManager,
    IShipRegistry,
    ICombatRadar,
    ICombatEngine,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title CombatRadar
/// @notice Active sonar radar (1-sector / 7-sector deduplicated scan + direct target challenge),
///         anti-stacking, pre-lock escape window, 6-input context-bound `radar_evade.nr` verification,
///         spatial-lock re-verification, and Tow Beacon with real BN254 Poseidon2 salt=0 hash reset.
contract CombatRadar is ICombatRadar {
    struct RadarChallenge {
        uint256 scannerFleetId;
        uint256 targetFleetId;
        bytes32 targetCoordHashSnapshot;
        uint32[3] scanCenter;
        uint64 radiusSq;
        uint64 lockAt;
        uint64 deadline;
        bool resolved;
        bool evaded;
    }

    struct TowSession {
        uint256 targetPlanetId;
        bytes32 targetCoordHash;
        uint64 targetSectorId;
        uint64 arrivalGameTime;
        bool active;
    }

    struct SectorScanWindow {
        uint64 windowStart;
        uint16 count;
    }

    IWorldCore public immutable worldCore;

    uint64 public constant PRE_LOCK_WINDOW = 2 minutes;
    uint64 public constant RESPONSE_WINDOW = 10 minutes;
    uint64 public constant SCAN_ESCALATION_WINDOW = 10 minutes;
    uint64 public constant SCAN_COOLDOWN = 5 minutes;
    uint64 public constant RADAR_RADIUS_SQ = 4;
    uint8 public constant MAX_SAMPLE_COUNT = 5;
    uint16 public constant BASE_ATTACK_DAMAGE_BPS = 4_000;
    uint16 public constant CARGO_LOOT_BPS = 3_000;
    uint64 public constant NORMAL_SECONDS_PER_UNIT = 10;
    uint256 public constant SCAN_COST_1_SECTOR = 10e18;
    uint256 public constant SCAN_COST_7_SECTOR = 50e18;

    uint256 public nextChallengeId = 1;
    mapping(uint256 => RadarChallenge) public challenges;
    mapping(uint256 => uint256) public activeChallengeForTarget;
    mapping(uint256 => TowSession) public towSessions;
    mapping(uint256 => uint64) public lastScanAt;
    mapping(uint64 => SectorScanWindow) public sectorScanWindows;

    error GamePaused();
    error NotFleetOwner();
    error UnauthorizedResponder();
    error UnauthorizedModule();
    error CannotScanMainSector();
    error InvalidRangeMode();
    error FleetCannotScan();
    error ScanOnCooldown();
    error ChallengeNotFound();
    error ChallengeAlreadyResolved();
    error ResponseWindowClosed();
    error ResponseWindowStillOpen();
    error SpatialLockBroken();
    error InvalidEvadeProof();
    error FleetNotDisabled();
    error FleetSpatiallyLocked();
    error TargetPlanetNotPublic();
    error TowNotActive();
    error TowNotArrived();
    error InvalidTarget();
    error TargetDidNotEscape();
    error UseCombatEngine();

    event RadarChallengeCreated(
        uint256 indexed challengeId,
        uint256 indexed scannerFleetId,
        uint256 indexed targetFleetId,
        uint32[3] scanCenter,
        uint64 radiusSq,
        uint64 deadline
    );
    event RadarPingEvaded(uint256 indexed challengeId, uint256 indexed targetFleetId, address indexed responder);
    event ChallengeEscaped(uint256 indexed challengeId, uint256 indexed targetFleetId);
    event AttackExecuted(
        uint256 indexed challengeId,
        uint256 indexed attackerFleetId,
        uint256 indexed targetFleetId,
        uint16 damageBps,
        uint16 remainingDurabilityBps,
        uint256 cargoLooted
    );
    event TowBeaconActivated(
        uint256 indexed fleetId, uint256 indexed targetPublicPlanetId, uint64 arrivalGameTime
    );
    event TowCompleted(uint256 indexed fleetId, bytes32 zeroSaltCoordHash, uint64 targetSectorId);

    modifier whenNotPaused() {
        _checkNotPaused();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert GamePaused();
    }

    function _fleets() internal view returns (IFleetRegistry) {
        return IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
    }

    function _getFleet(uint256 fleetId) internal view returns (IFleetRegistry.Fleet memory) {
        return _fleets().getFleet(fleetId);
    }

    function _isEscaped(IFleetRegistry.Fleet memory t, bytes32 snap) internal pure returns (bool) {
        return t.owner == address(0) || t.status == LastmoorKeys.STATUS_DOCKED
            || t.status == LastmoorKeys.STATUS_MOVING || t.status == LastmoorKeys.STATUS_DERELICT
            || t.coordHash != snap;
    }

    function _isChallengeActive(uint256 fleetId, bool requireLocked) internal view returns (bool) {
        uint256 cid = activeChallengeForTarget[fleetId];
        if (cid == 0) return false;
        RadarChallenge storage ch = challenges[cid];
        if (ch.resolved) return false;
        if (requireLocked && worldCore.gameTime() < ch.lockAt) return false;
        return !_isEscaped(_getFleet(fleetId), ch.targetCoordHashSnapshot);
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
    }

    function hasActiveSpatialLock(uint256 fleetId) public view returns (bool) {
        return _isChallengeActive(fleetId, true);
    }

    function scanSector(uint256 scannerFleetId, uint32[3] calldata scanCenter, uint8 rangeMode, uint8 minTier)
        external
        whenNotPaused
        returns (uint256[] memory challengeIds)
    {
        if (rangeMode > 1) revert InvalidRangeMode();
        IFleetRegistry fleets = _fleets();
        uint64 scannerSector = _validateAndChargeScanner(fleets, scannerFleetId, rangeMode);

        (uint256[] memory candidates, bytes32[] memory snapshots, uint256 found) =
            _sampleScanTargets(fleets, scannerFleetId, scannerSector, rangeMode, minTier);

        challengeIds = new uint256[](found);
        uint64 gt = worldCore.gameTime();
        for (uint256 i = 0; i < found; ++i) {
            challengeIds[i] = _createChallenge(scannerFleetId, candidates[i], snapshots[i], scanCenter, gt);
        }
        fleets.touchActivity(scannerFleetId);
    }

    /// @notice Direct combat initiation against a specific target address + coordinate (or radar scan pick).
    function challengeTarget(uint256 scannerFleetId, address targetAddr, uint32[3] calldata targetCoord)
        external
        whenNotPaused
        returns (uint256 challengeId)
    {
        IFleetRegistry fleets = _fleets();
        uint64 scannerSector = _validateAndChargeScanner(fleets, scannerFleetId, 0);
        uint256 targetFleetId = fleets.ownerFleetId(targetAddr);
        if (targetFleetId == 0 || targetFleetId == scannerFleetId || _isChallengeActive(targetFleetId, false)) {
            revert InvalidTarget();
        }
        IFleetRegistry.Fleet memory target = _getFleet(targetFleetId);
        if (
            target.sectorId == LastmoorKeys.MAIN_SECTOR_ID
                || LastmoorKeys.sectorManhattan(scannerSector, target.sectorId) > 1
                || target.status == LastmoorKeys.STATUS_DOCKED || target.status == LastmoorKeys.STATUS_MOVING
                || target.status == LastmoorKeys.STATUS_DERELICT
        ) {
            revert InvalidTarget();
        }
        challengeId = _createChallenge(scannerFleetId, targetFleetId, target.coordHash, targetCoord, worldCore.gameTime());
        fleets.touchActivity(scannerFleetId);
    }

    /// @notice Permissionless invalidation when defender escaped the challenged coordinate during pre-lock window.
    function escapeChallenge(uint256 challengeId) external whenNotPaused {
        RadarChallenge storage ch = challenges[challengeId];
        if (ch.scannerFleetId == 0) revert ChallengeNotFound();
        if (ch.resolved) revert ChallengeAlreadyResolved();
        if (!_isEscaped(_getFleet(ch.targetFleetId), ch.targetCoordHashSnapshot)) revert TargetDidNotEscape();
        _cancelChallenge(ch, challengeId);
        emit ChallengeEscaped(challengeId, ch.targetFleetId);
    }

    function respondRadarPing(uint256 challengeId, bytes calldata proof) external whenNotPaused {
        RadarChallenge storage ch = challenges[challengeId];
        if (ch.scannerFleetId == 0) revert ChallengeNotFound();
        if (ch.resolved) revert ChallengeAlreadyResolved();
        if (worldCore.gameTime() > ch.deadline) revert ResponseWindowClosed();

        IFleetRegistry.Fleet memory target = _getFleet(ch.targetFleetId);
        if (msg.sender != target.owner && (target.radarDelegate == address(0) || msg.sender != target.radarDelegate)) {
            revert UnauthorizedResponder();
        }

        bytes32[] memory pubInputs = new bytes32[](6);
        pubInputs[0] = target.coordHash;
        pubInputs[1] = bytes32(uint256(ch.scanCenter[0]));
        pubInputs[2] = bytes32(uint256(ch.scanCenter[1]));
        pubInputs[3] = bytes32(uint256(ch.scanCenter[2]));
        pubInputs[4] = bytes32(uint256(ch.radiusSq));
        pubInputs[5] = bytes32(challengeId);
        if (!IVerifier(worldCore.modules(LastmoorKeys.RADAR_EVADE_VERIFIER)).verify(proof, pubInputs)) {
            revert InvalidEvadeProof();
        }

        _cancelChallenge(ch, challengeId);
        emit RadarPingEvaded(challengeId, ch.targetFleetId, msg.sender);
    }

    function _cancelChallenge(RadarChallenge storage ch, uint256 challengeId) internal {
        ch.resolved = true;
        ch.evaded = true;
        if (activeChallengeForTarget[ch.targetFleetId] == challengeId) {
            activeChallengeForTarget[ch.targetFleetId] = 0;
        }
        address eng = worldCore.modules(LastmoorKeys.COMBAT_ENGINE);
        if (eng != address(0)) {
            ICombatEngine(eng).cancelByEvade(challengeId);
        }
    }

    function clearTowOnTransfer(uint256 fleetId) external {
        if (!worldCore.isModule(msg.sender)) revert UnauthorizedModule();
        towSessions[fleetId].active = false;
    }

    function clearChallengeOnSettlement(uint256 challengeId, uint256 targetFleetId) external {
        if (!worldCore.isModule(msg.sender)) revert UnauthorizedModule();
        challenges[challengeId].resolved = true;
        if (activeChallengeForTarget[targetFleetId] == challengeId) {
            activeChallengeForTarget[targetFleetId] = 0;
        }
    }

    function executeAttack(uint256 challengeId) external whenNotPaused {
        if (worldCore.modules(LastmoorKeys.COMBAT_ENGINE) != address(0)) revert UseCombatEngine();
        RadarChallenge storage ch = challenges[challengeId];
        if (ch.scannerFleetId == 0) revert ChallengeNotFound();
        if (ch.resolved) revert ChallengeAlreadyResolved();
        if (worldCore.gameTime() <= ch.deadline) revert ResponseWindowStillOpen();

        IFleetRegistry fleets = _fleets();
        if (_getFleet(ch.scannerFleetId).owner != msg.sender) revert NotFleetOwner();

        IFleetRegistry.Fleet memory target = _getFleet(ch.targetFleetId);
        if (target.sectorId == LastmoorKeys.MAIN_SECTOR_ID || _isEscaped(target, ch.targetCoordHashSnapshot)) {
            revert SpatialLockBroken();
        }

        ch.resolved = true;
        if (activeChallengeForTarget[ch.targetFleetId] == challengeId) {
            activeChallengeForTarget[ch.targetFleetId] = 0;
        }
        uint16 remaining = fleets.applyCombatDamage(ch.targetFleetId, BASE_ATTACK_DAMAGE_BPS);

        uint256 looted = 0;
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            looted = IResourceVault(vault).lootFleetCargo(ch.targetFleetId, ch.scannerFleetId, CARGO_LOOT_BPS);
        }
        fleets.touchActivity(ch.scannerFleetId);

        emit AttackExecuted(challengeId, ch.scannerFleetId, ch.targetFleetId, BASE_ATTACK_DAMAGE_BPS, remaining, looted);
    }

    function activateTowBeacon(uint256 fleetId, uint256 targetPublicPlanetId) external whenNotPaused {
        IFleetRegistry.Fleet memory f = _getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        address shipReg = worldCore.modules(LastmoorKeys.SHIP_REGISTRY);
        if (
            f.status != LastmoorKeys.STATUS_DISABLED
                && (shipReg == address(0) || !IShipRegistry(shipReg).hasDisabledActiveShip(msg.sender))
        ) revert FleetNotDisabled();
        if (hasActiveSpatialLock(fleetId)) revert FleetSpatiallyLocked();

        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_TOW_BEACON, 1);
        }

        bytes32 targetHash;
        uint64 targetSector;
        if (targetPublicPlanetId == 0) {
            targetHash = LastmoorKeys.SILENTPORT_SALT_ZERO_HASH;
            targetSector = LastmoorKeys.MAIN_SECTOR_ID;
        } else {
            bool isPub;
            (targetHash, targetSector, isPub) = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER))
                .getPublicPlanetCoord(targetPublicPlanetId);
            if (!isPub || targetHash == bytes32(0)) revert TargetPlanetNotPublic();
        }

        uint64 sectorDist = LastmoorKeys.sectorManhattan(f.sectorId, targetSector);
        uint64 estCells = (sectorDist == 0 ? 1 : sectorDist) * 8;
        uint64 arrival = worldCore.gameTime() + estCells * NORMAL_SECONDS_PER_UNIT;

        towSessions[fleetId] = TowSession({
            targetPlanetId: targetPublicPlanetId,
            targetCoordHash: targetHash,
            targetSectorId: targetSector,
            arrivalGameTime: arrival,
            active: true
        });
        emit TowBeaconActivated(fleetId, targetPublicPlanetId, arrival);
    }

    function completeTow(uint256 fleetId) external whenNotPaused {
        if (_getFleet(fleetId).owner != msg.sender) revert NotFleetOwner();
        TowSession storage ts = towSessions[fleetId];
        if (!ts.active) revert TowNotActive();
        if (worldCore.gameTime() < ts.arrivalGameTime) revert TowNotArrived();

        ts.active = false;
        _fleets().resetCoordAfterTow(fleetId, ts.targetCoordHash, ts.targetSectorId);
        emit TowCompleted(fleetId, ts.targetCoordHash, ts.targetSectorId);
    }

    function _validateAndChargeScanner(IFleetRegistry, uint256 scannerFleetId, uint8 rangeMode)
        internal
        returns (uint64 scannerSector)
    {
        IFleetRegistry.Fleet memory scanner = _getFleet(scannerFleetId);
        if (scanner.owner != msg.sender) revert NotFleetOwner();
        if (scanner.status != LastmoorKeys.STATUS_ACTIVE) revert FleetCannotScan();
        if (scanner.sectorId == LastmoorKeys.MAIN_SECTOR_ID) revert CannotScanMainSector();

        uint64 gt = worldCore.gameTime();
        if (lastScanAt[scannerFleetId] != 0 && gt < lastScanAt[scannerFleetId] + SCAN_COOLDOWN) {
            revert ScanOnCooldown();
        }
        lastScanAt[scannerFleetId] = gt;

        address shipReg = worldCore.modules(LastmoorKeys.SHIP_REGISTRY);
        if (shipReg != address(0) && IShipRegistry(shipReg).hasDisabledActiveShip(msg.sender)) {
            revert FleetCannotScan();
        }
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            SectorScanWindow storage sw = sectorScanWindows[scanner.sectorId];
            if (sw.windowStart == 0 || gt >= sw.windowStart + SCAN_ESCALATION_WINDOW) {
                sw.windowStart = gt;
                sw.count = 0;
            }
            uint256 shift = sw.count > 4 ? 4 : sw.count;
            uint256 baseCost = rangeMode == 0 ? SCAN_COST_1_SECTOR : SCAN_COST_7_SECTOR;
            uint256 cost = baseCost << shift;
            sw.count += 1;
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_FUEL, cost);
        }
        return scanner.sectorId;
    }

    function _sampleScanTargets(
        IFleetRegistry fleets,
        uint256 scannerFleetId,
        uint64 scannerSector,
        uint8 rangeMode,
        uint8 minTier
    ) internal view returns (uint256[] memory candidates, bytes32[] memory snapshots, uint256 found) {
        uint64[] memory sectors = _collectScanSectors(scannerSector, rangeMode);
        candidates = new uint256[](MAX_SAMPLE_COUNT);
        snapshots = new bytes32[](MAX_SAMPLE_COUNT);

        for (uint256 s = 0; s < sectors.length && found < MAX_SAMPLE_COUNT; ++s) {
            if (sectors[s] == LastmoorKeys.MAIN_SECTOR_ID) continue;
            uint256[] memory inSector = fleets.getSectorFleets(sectors[s]);
            for (uint256 i = 0; i < inSector.length && found < MAX_SAMPLE_COUNT; ++i) {
                uint256 fid = inSector[i];
                if (fid == scannerFleetId || _isChallengeActive(fid, false)) continue;
                IFleetRegistry.Fleet memory target = _getFleet(fid);
                if (
                    target.tier >= minTier && target.status != LastmoorKeys.STATUS_DOCKED
                        && target.status != LastmoorKeys.STATUS_MOVING && target.status != LastmoorKeys.STATUS_DERELICT
                ) {
                    candidates[found] = fid;
                    snapshots[found] = target.coordHash;
                    found++;
                }
            }
        }
    }

    function _createChallenge(
        uint256 scannerFleetId,
        uint256 targetFleetId,
        bytes32 snap,
        uint32[3] calldata scanCenter,
        uint64 gt
    ) internal returns (uint256 cid) {
        uint64 deadline = gt + RESPONSE_WINDOW;
        cid = nextChallengeId++;
        challenges[cid] = RadarChallenge({
            scannerFleetId: scannerFleetId,
            targetFleetId: targetFleetId,
            targetCoordHashSnapshot: snap,
            scanCenter: scanCenter,
            radiusSq: RADAR_RADIUS_SQ,
            lockAt: gt + PRE_LOCK_WINDOW,
            deadline: deadline,
            resolved: false,
            evaded: false
        });
        activeChallengeForTarget[targetFleetId] = cid;
        address eng = worldCore.modules(LastmoorKeys.COMBAT_ENGINE);
        if (eng != address(0)) {
            address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
            if (vault != address(0)) IResourceVault(vault).lockLootSnapshot(cid, targetFleetId);
            ICombatEngine(eng).registerChallenge(
                cid, scannerFleetId, targetFleetId, _getFleet(scannerFleetId).owner, _getFleet(targetFleetId).owner, deadline
            );
        }
        emit RadarChallengeCreated(cid, scannerFleetId, targetFleetId, scanCenter, RADAR_RADIUS_SQ, deadline);
    }

    function _collectScanSectors(uint64 center, uint8 rangeMode) internal pure returns (uint64[] memory out) {
        if (rangeMode == 0) {
            out = new uint64[](1);
            out[0] = center;
            return out;
        }
        uint64 sx = (center >> 32) & 0xFFFF;
        uint64 sy = (center >> 16) & 0xFFFF;
        uint64 sz = center & 0xFFFF;

        uint64[7] memory tmp;
        uint256 n = 0;
        tmp[n++] = center;
        if (sx < LastmoorKeys.MAX_SECTOR_AXIS) tmp[n++] = ((sx + 1) << 32) | (sy << 16) | sz;
        if (sx > 0) tmp[n++] = ((sx - 1) << 32) | (sy << 16) | sz;
        if (sy < LastmoorKeys.MAX_SECTOR_AXIS) tmp[n++] = (sx << 32) | ((sy + 1) << 16) | sz;
        if (sy > 0) tmp[n++] = (sx << 32) | ((sy - 1) << 16) | sz;
        if (sz < LastmoorKeys.MAX_SECTOR_AXIS) tmp[n++] = (sx << 32) | (sy << 16) | (sz + 1);
        if (sz > 0) tmp[n++] = (sx << 32) | (sy << 16) | (sz - 1);

        out = new uint64[](n);
        for (uint256 i = 0; i < n; ++i) {
            out[i] = tmp[i];
        }
    }
}
