// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IVerifier} from "./interfaces/IVerifier.sol";
import {
    IWorldCore,
    IResourceVault,
    IFleetRegistry,
    IPlanetManager,
    IShipRegistry,
    IPoseidon2Hasher,
    ICombatRadar,
    ICombatEngine,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title CombatRadar
/// @notice Hardened v2.3.1 Active sonar radar: legacy executeAttack deleted, strict single-challenge invariant,
///         STATUS_ACTIVE target filter, sector-bound scanCenter/targetCoord verification, prevrandao rotating sampling,
///         bidirectional scanner/target challenge tracking, and Tow Beacon with scoped RBAC.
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

    struct ScanResult {
        uint32[3] scanCenter;
        uint64 expiresAt;
        uint8 count;
        uint256[5] targets;
    }

    IWorldCore public immutable worldCore;

    uint64 public constant PRE_LOCK_WINDOW = 2 minutes;
    uint64 public constant RESPONSE_WINDOW = 10 minutes;
    uint64 public constant SCAN_ESCALATION_WINDOW = 10 minutes;
    uint64 public constant SCAN_COOLDOWN = 5 minutes;
    uint64 public constant SCAN_RESULT_TTL = 5 minutes;
    uint64 public constant RADAR_RADIUS_SQ = 4;
    uint8 public constant MAX_SAMPLE_COUNT = 5;
    uint64 public constant NORMAL_SECONDS_PER_UNIT = 10;
    uint256 public constant SCAN_COST_1_SECTOR = 10e18;
    uint256 public constant SCAN_COST_7_SECTOR = 50e18;

    uint256 public nextChallengeId = 1;
    mapping(uint256 => RadarChallenge) public challenges;
    mapping(uint256 => uint256) public activeChallengeForTarget;
    mapping(uint256 => uint256) public activeScannerChallengeCount;
    mapping(uint256 => TowSession) public towSessions;
    mapping(uint256 => uint64) public lastScanAt;
    mapping(uint64 => SectorScanWindow) public sectorScanWindows;
    mapping(uint256 => ScanResult) private _lastScans;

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
    error InvalidEvadeProof();
    error FleetNotDisabled();
    error FleetSpatiallyLocked();
    error TargetPlanetNotPublic();
    error TowNotActive();
    error TowNotArrived();
    error InvalidTarget();
    error TargetDidNotEscape();
    error InvalidScanCenter();

    event RadarChallengeCreated(
        uint256 indexed challengeId,
        uint256 indexed scannerFleetId,
        uint256 indexed targetFleetId,
        uint32[3] scanCenter,
        uint64 radiusSq,
        uint64 deadline
    );
    event DirectChallengeIssued(
        uint256 indexed challengeId,
        uint256 indexed scannerFleetId,
        uint256 indexed targetFleetId,
        uint32[3] scannerCoord,
        uint32[3] targetCoord
    );
    event SpatialLockScheduled(
        uint256 indexed challengeId, uint256 indexed targetFleetId, uint64 lockAt, uint256 attackerShipCount
    );
    event RadarScanCompleted(
        uint256 indexed scannerFleetId, uint32[3] scanCenter, uint256[] targetFleetIds, uint64 expiresAt
    );
    event RadarPingEvaded(uint256 indexed challengeId, uint256 indexed targetFleetId, address indexed responder);
    event ChallengeEscaped(uint256 indexed challengeId, uint256 indexed targetFleetId);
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

    function _mod(bytes32 key) internal view returns (address) {
        return worldCore.modules(key);
    }

    function _gt() internal view returns (uint64) {
        return worldCore.gameTime();
    }

    function _fleets() internal view returns (IFleetRegistry) {
        return IFleetRegistry(_mod(LastmoorKeys.FLEET_REGISTRY));
    }

    function _getFleet(uint256 fleetId) internal view returns (IFleetRegistry.Fleet memory) {
        return _fleets().getFleet(fleetId);
    }

    function _isEscaped(IFleetRegistry.Fleet memory t, bytes32 snap) internal pure returns (bool) {
        return t.owner == address(0) || t.status == LastmoorKeys.STATUS_DOCKED
            || t.status == LastmoorKeys.STATUS_MOVING || t.status == LastmoorKeys.STATUS_DERELICT
            || t.coordHash != snap;
    }

    /// @dev Strictly treats any unresolved challenge as active until explicitly cancelled/escaped/settled (G6-A05).
    function _isChallengeActive(uint256 fleetId, bool requireLocked) internal view returns (bool) {
        uint256 cid = activeChallengeForTarget[fleetId];
        if (cid == 0) return false;
        RadarChallenge storage ch = challenges[cid];
        if (ch.resolved) return false;
        if (requireLocked && (ch.lockAt == 0 || _gt() < ch.lockAt)) return false;
        return true;
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
    }

    function hasActiveSpatialLock(uint256 fleetId) public view returns (bool) {
        return _isChallengeActive(fleetId, true);
    }

    /// @notice Phase 1 of two-phase radar scan (K Ruling v2.3.2): samples up to 5 targets without auto-challenging.
    function scanSector(uint256 scannerFleetId, uint32[3] calldata scanCenter, uint8 rangeMode, uint8 minTier)
        external
        whenNotPaused
        returns (uint256[] memory targetFleetIds)
    {
        if (rangeMode > 1) revert InvalidRangeMode();
        IFleetRegistry fleets = _fleets();
        uint64 scannerSector = _validateAndChargeScanner(scannerFleetId, rangeMode);

        // Verify scanCenter belongs to scanned sector set (prevents cross-map binary search)
        uint64 centerSector = LastmoorKeys.coordToSector(scanCenter);
        if (centerSector == LastmoorKeys.MAIN_SECTOR_ID) revert InvalidScanCenter();
        if (rangeMode == 0 ? centerSector != scannerSector : LastmoorKeys.sectorManhattan(scannerSector, centerSector) > 1) {
            revert InvalidScanCenter();
        }

        uint64 gt = _gt();
        (uint256[] memory candidates, uint256 found) =
            _sampleScanTargets(fleets, scannerFleetId, scannerSector, rangeMode, minTier, gt);

        targetFleetIds = new uint256[](found);
        ScanResult storage sr = _lastScans[scannerFleetId];
        uint64 expiresAt = gt + SCAN_RESULT_TTL;
        sr.scanCenter = scanCenter;
        sr.expiresAt = expiresAt;
        sr.count = uint8(found);
        for (uint256 i = 0; i < found; ++i) {
            targetFleetIds[i] = candidates[i];
            sr.targets[i] = candidates[i];
        }
        fleets.touchActivity(scannerFleetId);
        emit RadarScanCompleted(scannerFleetId, scanCenter, targetFleetIds, expiresAt);
    }

    function getLastScan(uint256 scannerFleetId)
        external
        view
        returns (uint32[3] memory scanCenter, uint64 expiresAt, uint8 count, uint256[5] memory targetFleetIds)
    {
        ScanResult storage sr = _lastScans[scannerFleetId];
        return (sr.scanCenter, sr.expiresAt, sr.count, sr.targets);
    }

    /// @notice Phase 2 of two-phase radar scan: challenge a specific target from the scanner's active scan list.
    function challengeScannedTarget(uint256 scannerFleetId, uint256 targetFleetId)
        external
        whenNotPaused
        returns (uint256 challengeId)
    {
        IFleetRegistry fleets = _fleets();
        IFleetRegistry.Fleet memory scanner = _getFleet(scannerFleetId);
        if (scanner.owner != msg.sender) revert NotFleetOwner();
        if (scanner.status != LastmoorKeys.STATUS_ACTIVE) revert FleetCannotScan();
        if (_isChallengeActive(scannerFleetId, false)) revert FleetSpatiallyLocked();

        uint64 gt = _gt();
        ScanResult storage sr = _lastScans[scannerFleetId];
        if (gt > sr.expiresAt) revert InvalidTarget();

        uint256 len = sr.count;
        uint256 matchIdx = 5;
        for (uint256 i = 0; i < len; ++i) {
            if (sr.targets[i] == targetFleetId) {
                matchIdx = i;
                break;
            }
        }
        if (matchIdx == 5 || _isChallengeActive(targetFleetId, false)) revert InvalidTarget();

        IFleetRegistry.Fleet memory target = _getFleet(targetFleetId);
        if (target.sectorId == LastmoorKeys.MAIN_SECTOR_ID || target.status != LastmoorKeys.STATUS_ACTIVE) {
            revert InvalidTarget();
        }
        // Consume target slot from scan list so it cannot be double-challenged from one scan
        sr.targets[matchIdx] = sr.targets[len - 1];
        sr.count = uint8(len - 1);

        challengeId = _createChallenge(scannerFleetId, targetFleetId, target.coordHash, sr.scanCenter, gt);
        fleets.touchActivity(scannerFleetId);
    }

    /// @notice Direct target challenge (K Ruling 1A + v2.3.4): attacker proves exact coordHash preimage via Poseidon2 and range to targetCoord.
    function challengeTarget(
        uint256 scannerFleetId,
        address targetAddr,
        uint32[3] calldata scannerCoord,
        bytes32 scannerSalt,
        uint32[3] calldata targetCoord
    ) external whenNotPaused returns (uint256 challengeId) {
        IFleetRegistry fleets = _fleets();
        uint64 scannerSector = _validateAndChargeScanner(scannerFleetId, 0);
        address hasher = _mod(LastmoorKeys.POSEIDON2_HASHER);
        if (
            hasher == address(0)
                || IPoseidon2Hasher(hasher).hashCoord(scannerCoord, scannerSalt) != _getFleet(scannerFleetId).coordHash
        ) {
            revert LastmoorKeys.InvalidCoord();
        }
        uint256 targetFleetId = fleets.ownerFleetId(targetAddr);
        if (targetFleetId == 0 || targetFleetId == scannerFleetId || _isChallengeActive(targetFleetId, false)) {
            revert InvalidTarget();
        }
        IFleetRegistry.Fleet memory target = _getFleet(targetFleetId);
        if (
            target.sectorId == LastmoorKeys.MAIN_SECTOR_ID
                || LastmoorKeys.sectorManhattan(scannerSector, target.sectorId) > 1
                || target.status != LastmoorKeys.STATUS_ACTIVE
                || LastmoorKeys.coordToSector(scannerCoord) != scannerSector
                || LastmoorKeys.coordToSector(targetCoord) != target.sectorId
                || LastmoorKeys.distSq(scannerCoord, targetCoord) > RADAR_RADIUS_SQ
        ) {
            revert InvalidTarget();
        }
        challengeId = _createChallenge(scannerFleetId, targetFleetId, target.coordHash, targetCoord, _gt());
        emit DirectChallengeIssued(challengeId, scannerFleetId, targetFleetId, scannerCoord, targetCoord);
        fleets.touchActivity(scannerFleetId);
    }

    /// @notice K Ruling 2C: Schedules spatial lock after attacker commits formation, scaled by committed ship count.
    function activateSpatialLock(uint256 challengeId, uint256 attackerShipCount) external {
        if (msg.sender != _mod(LastmoorKeys.COMBAT_ENGINE)) revert UnauthorizedModule();
        RadarChallenge storage ch = challenges[challengeId];
        if (ch.scannerFleetId == 0 || ch.resolved || ch.lockAt != 0) return;
        uint64 win = uint64(60 + (attackerShipCount > 1 ? (attackerShipCount - 1) * 20 : 0));
        if (win > 300) win = 300;
        ch.lockAt = _gt() + win;
        emit SpatialLockScheduled(challengeId, ch.targetFleetId, ch.lockAt, attackerShipCount);
    }

    /// @notice Permissionless invalidation when defender escaped the challenged coordinate during pre-lock window.
    function escapeChallenge(uint256 challengeId) external whenNotPaused {
        RadarChallenge storage ch = challenges[challengeId];
        if (ch.scannerFleetId == 0) revert ChallengeNotFound();
        if (ch.resolved) revert ChallengeAlreadyResolved();
        if (_gt() > ch.deadline) revert ResponseWindowClosed();
        if (!_isEscaped(_getFleet(ch.targetFleetId), ch.targetCoordHashSnapshot)) revert TargetDidNotEscape();
        _cancelChallenge(ch, challengeId);
        emit ChallengeEscaped(challengeId, ch.targetFleetId);
    }

    function respondRadarPing(uint256 challengeId, bytes calldata proof) external whenNotPaused {
        RadarChallenge storage ch = challenges[challengeId];
        if (ch.scannerFleetId == 0 || activeChallengeForTarget[ch.targetFleetId] != challengeId) {
            revert ChallengeNotFound();
        }
        if (ch.resolved) revert ChallengeAlreadyResolved();
        if (_gt() > ch.deadline) revert ResponseWindowClosed();

        IFleetRegistry.Fleet memory target = _getFleet(ch.targetFleetId);
        if (target.coordHash != ch.targetCoordHashSnapshot) revert ChallengeAlreadyResolved();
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
        if (!IVerifier(_mod(LastmoorKeys.RADAR_EVADE_VERIFIER)).verify(proof, pubInputs)) {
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
        if (activeScannerChallengeCount[ch.scannerFleetId] > 0) {
            activeScannerChallengeCount[ch.scannerFleetId] -= 1;
        }
        address eng = _mod(LastmoorKeys.COMBAT_ENGINE);
        if (eng != address(0)) {
            ICombatEngine(eng).cancelByEvade(challengeId);
        }
    }

    function clearTowOnTransfer(uint256 fleetId) external {
        if (msg.sender != _mod(LastmoorKeys.FLEET_REGISTRY)) revert UnauthorizedModule();
        towSessions[fleetId].active = false;
    }

    function clearChallengeOnSettlement(uint256 challengeId, uint256 targetFleetId) external {
        if (msg.sender != _mod(LastmoorKeys.COMBAT_ENGINE)) revert UnauthorizedModule();
        RadarChallenge storage ch = challenges[challengeId];
        if (!ch.resolved) {
            ch.resolved = true;
            if (activeScannerChallengeCount[ch.scannerFleetId] > 0) {
                activeScannerChallengeCount[ch.scannerFleetId] -= 1;
            }
        }
        if (activeChallengeForTarget[targetFleetId] == challengeId) {
            activeChallengeForTarget[targetFleetId] = 0;
        }
    }

    function activateTowBeacon(uint256 fleetId, uint256 targetPublicPlanetId) external whenNotPaused {
        IFleetRegistry.Fleet memory f = _getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        address shipReg = _mod(LastmoorKeys.SHIP_REGISTRY);
        if (
            f.status != LastmoorKeys.STATUS_DISABLED
                && (shipReg == address(0) || !IShipRegistry(shipReg).hasDisabledActiveShip(msg.sender))
        ) revert FleetNotDisabled();
        if (hasActiveSpatialLock(fleetId)) revert FleetSpatiallyLocked();

        address vault = _mod(LastmoorKeys.RESOURCE_VAULT);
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
            (targetHash, targetSector, isPub) = IPlanetManager(_mod(LastmoorKeys.PLANET_MANAGER))
                .getPublicPlanetCoord(targetPublicPlanetId);
            if (!isPub || targetHash == bytes32(0)) revert TargetPlanetNotPublic();
        }

        uint64 arrival = _gt();
        // K Ruling v2.4.3 #5: Tow beacon completes immediately on activation (no multi-step waiting)
        towSessions[fleetId] = TowSession({
            targetPlanetId: targetPublicPlanetId,
            targetCoordHash: targetHash,
            targetSectorId: targetSector,
            arrivalGameTime: arrival,
            active: false
        });
        _fleets().resetCoordAfterTow(fleetId, targetHash, targetSector);
        emit TowBeaconActivated(fleetId, targetPublicPlanetId, arrival);
        emit TowCompleted(fleetId, targetHash, targetSector);
    }

    /// @notice GM rescue: forcefully completes any legacy/stuck tow session.
    function gmForceCompleteTow(uint256 fleetId) external {
        if (!worldCore.isGM(msg.sender)) revert NotFleetOwner();
        TowSession storage ts = towSessions[fleetId];
        if (!ts.active) revert TowNotActive();
        ts.active = false;
        _fleets().resetCoordAfterTow(fleetId, ts.targetCoordHash, ts.targetSectorId);
        emit TowCompleted(fleetId, ts.targetCoordHash, ts.targetSectorId);
    }

    function completeTow(uint256 fleetId) external whenNotPaused {
        if (_getFleet(fleetId).owner != msg.sender) revert NotFleetOwner();
        TowSession storage ts = towSessions[fleetId];
        if (!ts.active) revert TowNotActive();
        if (_gt() < ts.arrivalGameTime) revert TowNotArrived();

        ts.active = false;
        _fleets().resetCoordAfterTow(fleetId, ts.targetCoordHash, ts.targetSectorId);
        emit TowCompleted(fleetId, ts.targetCoordHash, ts.targetSectorId);
    }

    function _validateAndChargeScanner(uint256 scannerFleetId, uint8 rangeMode)
        internal
        returns (uint64 scannerSector)
    {
        IFleetRegistry.Fleet memory scanner = _getFleet(scannerFleetId);
        if (scanner.owner != msg.sender) revert NotFleetOwner();
        if (scanner.status != LastmoorKeys.STATUS_ACTIVE) revert FleetCannotScan();
        if (scanner.sectorId == LastmoorKeys.MAIN_SECTOR_ID) revert CannotScanMainSector();

        uint64 gt = _gt();
        if (lastScanAt[scannerFleetId] != 0 && gt < lastScanAt[scannerFleetId] + SCAN_COOLDOWN) {
            revert ScanOnCooldown();
        }
        lastScanAt[scannerFleetId] = gt;

        address shipReg = _mod(LastmoorKeys.SHIP_REGISTRY);
        if (shipReg != address(0) && IShipRegistry(shipReg).hasDisabledActiveShip(msg.sender)) {
            revert FleetCannotScan();
        }
        address vault = _mod(LastmoorKeys.RESOURCE_VAULT);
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
        uint8 minTier,
        uint64 gt
    ) internal view returns (uint256[] memory candidates, uint256 found) {
        (uint64[7] memory sectors, uint256 sectorCount) = _collectScanSectors(scannerSector, rangeMode);
        candidates = new uint256[](MAX_SAMPLE_COUNT);

        for (uint256 s = 0; s < sectorCount && found < MAX_SAMPLE_COUNT; ++s) {
            if (sectors[s] == LastmoorKeys.MAIN_SECTOR_ID) continue;
            uint256[] memory inSector = fleets.getSectorFleets(sectors[s]);
            uint256 len = inSector.length;
            if (len == 0) continue;
            uint256 start = uint256(keccak256(abi.encode(block.prevrandao, gt, scannerFleetId, sectors[s]))) % len;
            for (uint256 i = 0; i < len && found < MAX_SAMPLE_COUNT; ++i) {
                uint256 fid = inSector[(start + i) % len];
                if (fid == scannerFleetId || _isChallengeActive(fid, false)) continue;
                IFleetRegistry.Fleet memory target = _getFleet(fid);
                if (target.tier >= minTier && target.status == LastmoorKeys.STATUS_ACTIVE) {
                    candidates[found] = fid;
                    found++;
                }
            }
        }
    }

    function _createChallenge(
        uint256 scannerFleetId,
        uint256 targetFleetId,
        bytes32 snap,
        uint32[3] memory scanCenter,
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
            lockAt: _mod(LastmoorKeys.COMBAT_ENGINE) == address(0) ? gt + PRE_LOCK_WINDOW : 0,
            deadline: deadline,
            resolved: false,
            evaded: false
        });
        activeChallengeForTarget[targetFleetId] = cid;
        activeScannerChallengeCount[scannerFleetId] += 1;
        address eng = _mod(LastmoorKeys.COMBAT_ENGINE);
        if (eng != address(0)) {
            address vault = _mod(LastmoorKeys.RESOURCE_VAULT);
            if (vault != address(0)) IResourceVault(vault).lockLootSnapshot(cid, targetFleetId);
            ICombatEngine(eng).registerChallenge(
                cid, scannerFleetId, targetFleetId, _getFleet(scannerFleetId).owner, _getFleet(targetFleetId).owner, deadline
            );
        }
        emit RadarChallengeCreated(cid, scannerFleetId, targetFleetId, scanCenter, RADAR_RADIUS_SQ, deadline);
    }

    function _collectScanSectors(uint64 center, uint8 rangeMode)
        internal
        pure
        returns (uint64[7] memory tmp, uint256 n)
    {
        tmp[n++] = center;
        if (rangeMode == 0) return (tmp, n);
        uint64 sx = (center >> 32) & 0xFFFF;
        uint64 sy = (center >> 16) & 0xFFFF;
        uint64 sz = center & 0xFFFF;
        if (sx < LastmoorKeys.MAX_SECTOR_AXIS) tmp[n++] = ((sx + 1) << 32) | (sy << 16) | sz;
        if (sx > 0) tmp[n++] = ((sx - 1) << 32) | (sy << 16) | sz;
        if (sy < LastmoorKeys.MAX_SECTOR_AXIS) tmp[n++] = (sx << 32) | ((sy + 1) << 16) | sz;
        if (sy > 0) tmp[n++] = (sx << 32) | ((sy - 1) << 16) | sz;
        if (sz < LastmoorKeys.MAX_SECTOR_AXIS) tmp[n++] = (sx << 32) | (sy << 16) | (sz + 1);
        if (sz > 0) tmp[n++] = (sx << 32) | (sy << 16) | (sz - 1);
    }
}
