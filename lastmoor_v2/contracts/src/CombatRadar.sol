// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IVerifier} from "./interfaces/IVerifier.sol";
import {IWorldCore, IFleetRegistry, IPlanetManager, LastmoorKeys} from "./interfaces/ILastmoorV2.sol";

/// @title CombatRadar
/// @notice Active sonar radar (1-sector / 7-sector) with minTier filter, `radar_evade.nr` spatial lock clearing
///         via owner or single-responsibility `radarDelegate`, timeout default-hit combat, and Tow Beacon return.
contract CombatRadar {
    struct RadarChallenge {
        uint256 scannerFleetId;
        uint256 targetFleetId;
        uint32[3] scanCenter;
        uint64 radiusSq;
        uint64 deadline; // WorldCore.gameTime()
        bool resolved;
        bool evaded;
    }

    struct TowSession {
        uint256 targetPlanetId;
        bytes32 targetCoordHash; // salt reset to 0 upon arrival
        uint64 targetSectorId;
        uint64 arrivalGameTime;
        bool active;
    }

    IWorldCore public immutable worldCore;

    uint64 public constant RESPONSE_WINDOW = 15 minutes;
    uint64 public constant RADAR_RADIUS_SQ = 4; // radius = 2 (calibrated for 8^3 sectors)
    uint8 public constant MAX_SAMPLE_COUNT = 5;
    uint16 public constant BASE_ATTACK_DAMAGE_BPS = 4_000;
    uint64 public constant TOW_DURATION = 1 hours; // 1/3 speed slow public return

    uint256 public nextChallengeId = 1;
    mapping(uint256 => RadarChallenge) public challenges;
    mapping(uint256 => TowSession) public towSessions;

    error GamePaused();
    error NotFleetOwner();
    error UnauthorizedResponder();
    error CannotScanMainSector();
    error InvalidRangeMode();
    error FleetCannotScan();
    error ChallengeNotFound();
    error ChallengeAlreadyResolved();
    error ResponseWindowClosed();
    error ResponseWindowStillOpen();
    error InvalidEvadeProof();
    error FleetNotDisabled();
    error TargetPlanetNotPublic();
    error TowNotActive();
    error TowNotArrived();

    event RadarChallengeCreated(
        uint256 indexed challengeId,
        uint256 indexed scannerFleetId,
        uint256 indexed targetFleetId,
        uint32[3] scanCenter,
        uint64 radiusSq,
        uint64 deadline
    );
    event RadarPingEvaded(uint256 indexed challengeId, uint256 indexed targetFleetId, address indexed responder);
    event AttackExecuted(
        uint256 indexed challengeId,
        uint256 indexed attackerFleetId,
        uint256 indexed targetFleetId,
        uint16 damageBps,
        uint16 remainingDurabilityBps
    );
    event TowBeaconActivated(
        uint256 indexed fleetId, uint256 indexed targetPublicPlanetId, uint64 arrivalGameTime
    );
    event TowCompleted(uint256 indexed fleetId, bytes32 zeroSaltCoordHash, uint64 targetSectorId);

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
    }

    /// @notice Active sonar scan disclosing `scanCenter`, sampling up to N non-docked/non-derelict fleets >= `minTier`.
    /// @param rangeMode 0 = current sector only, 1 = 7 sectors (current + 6 Manhattan-adjacent sectors).
    function scanSector(uint256 scannerFleetId, uint32[3] calldata scanCenter, uint8 rangeMode, uint8 minTier)
        external
        whenNotPaused
        returns (uint256[] memory challengeIds)
    {
        if (rangeMode > 1) revert InvalidRangeMode();
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory scanner = fleets.getFleet(scannerFleetId);
        if (scanner.owner != msg.sender) revert NotFleetOwner();
        if (scanner.status != LastmoorKeys.STATUS_ACTIVE) revert FleetCannotScan();
        if (scanner.sectorId == LastmoorKeys.MAIN_SECTOR_ID) revert CannotScanMainSector();

        uint64[] memory sectors = _collectScanSectors(scanner.sectorId, rangeMode);
        uint256[] memory candidates = new uint256[](MAX_SAMPLE_COUNT);
        uint256 found = 0;

        for (uint256 s = 0; s < sectors.length && found < MAX_SAMPLE_COUNT; ++s) {
            if (sectors[s] == LastmoorKeys.MAIN_SECTOR_ID) continue;
            uint256[] memory inSector = fleets.getSectorFleets(sectors[s]);
            for (uint256 i = 0; i < inSector.length && found < MAX_SAMPLE_COUNT; ++i) {
                uint256 fid = inSector[i];
                if (fid == scannerFleetId) continue;
                IFleetRegistry.Fleet memory target = fleets.getFleet(fid);
                if (
                    target.tier >= minTier && target.status != LastmoorKeys.STATUS_DOCKED
                        && target.status != LastmoorKeys.STATUS_DERELICT
                ) {
                    candidates[found++] = fid;
                }
            }
        }

        challengeIds = new uint256[](found);
        uint64 deadline = worldCore.gameTime() + RESPONSE_WINDOW;
        for (uint256 i = 0; i < found; ++i) {
            uint256 cid = nextChallengeId++;
            challenges[cid] = RadarChallenge({
                scannerFleetId: scannerFleetId,
                targetFleetId: candidates[i],
                scanCenter: scanCenter,
                radiusSq: RADAR_RADIUS_SQ,
                deadline: deadline,
                resolved: false,
                evaded: false
            });
            challengeIds[i] = cid;
            emit RadarChallengeCreated(cid, scannerFleetId, candidates[i], scanCenter, RADAR_RADIUS_SQ, deadline);
        }
        fleets.touchActivity(scannerFleetId);
    }

    /// @notice Responds to an active radar challenge with a `radar_evade.nr` proof.
    ///         ONLY callable by the target fleet's `owner` or its single-responsibility `radarDelegate`.
    function respondRadarPing(uint256 challengeId, bytes calldata proof) external whenNotPaused {
        RadarChallenge storage ch = challenges[challengeId];
        if (ch.scannerFleetId == 0) revert ChallengeNotFound();
        if (ch.resolved) revert ChallengeAlreadyResolved();
        if (worldCore.gameTime() > ch.deadline) revert ResponseWindowClosed();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory target = fleets.getFleet(ch.targetFleetId);
        if (msg.sender != target.owner && (target.radarDelegate == address(0) || msg.sender != target.radarDelegate)) {
            revert UnauthorizedResponder();
        }

        address verifier = worldCore.modules(LastmoorKeys.RADAR_EVADE_VERIFIER);
        bytes32[] memory pubInputs = new bytes32[](5);
        pubInputs[0] = target.coordHash;
        pubInputs[1] = bytes32(uint256(ch.scanCenter[0]));
        pubInputs[2] = bytes32(uint256(ch.scanCenter[1]));
        pubInputs[3] = bytes32(uint256(ch.scanCenter[2]));
        pubInputs[4] = bytes32(uint256(ch.radiusSq));
        if (!IVerifier(verifier).verify(proof, pubInputs)) revert InvalidEvadeProof();

        ch.resolved = true;
        ch.evaded = true;
        emit RadarPingEvaded(challengeId, ch.targetFleetId, msg.sender);
    }

    /// @notice Executes spatial-lock attack if defender timed out without valid evade proof (default hit).
    function executeAttack(uint256 challengeId) external whenNotPaused {
        RadarChallenge storage ch = challenges[challengeId];
        if (ch.scannerFleetId == 0) revert ChallengeNotFound();
        if (ch.resolved) revert ChallengeAlreadyResolved();
        if (worldCore.gameTime() <= ch.deadline) revert ResponseWindowStillOpen();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory attacker = fleets.getFleet(ch.scannerFleetId);
        if (attacker.owner != msg.sender) revert NotFleetOwner();

        ch.resolved = true;
        uint16 remaining = fleets.applyCombatDamage(ch.targetFleetId, BASE_ATTACK_DAMAGE_BPS);
        fleets.touchActivity(ch.scannerFleetId);

        emit AttackExecuted(challengeId, ch.scannerFleetId, ch.targetFleetId, BASE_ATTACK_DAMAGE_BPS, remaining);
    }

    /// @notice Burns a Tow Beacon for a DISABLED fleet, initiating slow public return with `salt = 0` on arrival.
    function activateTowBeacon(uint256 fleetId, uint256 targetPublicPlanetId) external whenNotPaused {
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status != LastmoorKeys.STATUS_DISABLED) revert FleetNotDisabled();

        bytes32 targetHash;
        uint64 targetSector;
        if (targetPublicPlanetId == 0) {
            // Silentport fallback (salt = 0 anchor)
            targetHash = keccak256("SILENTPORT_SALT_ZERO");
            targetSector = LastmoorKeys.MAIN_SECTOR_ID;
        } else {
            bool isPub;
            (targetHash, targetSector, isPub) = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER))
                .getPublicPlanetCoord(targetPublicPlanetId);
            if (!isPub) revert TargetPlanetNotPublic();
        }

        uint64 arrival = worldCore.gameTime() + TOW_DURATION;
        towSessions[fleetId] = TowSession({
            targetPlanetId: targetPublicPlanetId,
            targetCoordHash: targetHash,
            targetSectorId: targetSector,
            arrivalGameTime: arrival,
            active: true
        });
        emit TowBeaconActivated(fleetId, targetPublicPlanetId, arrival);
    }

    /// @notice Completes a Tow Beacon return once `gameTime() >= arrivalGameTime`, resetting `salt` to `0`.
    function completeTow(uint256 fleetId) external whenNotPaused {
        TowSession storage ts = towSessions[fleetId];
        if (!ts.active) revert TowNotActive();
        if (worldCore.gameTime() < ts.arrivalGameTime) revert TowNotArrived();

        ts.active = false;
        IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY))
            .resetCoordAfterTow(fleetId, ts.targetCoordHash, ts.targetSectorId);
        emit TowCompleted(fleetId, ts.targetCoordHash, ts.targetSectorId);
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
        out = new uint64[](7);
        out[0] = center;
        out[1] = ((sx + 1) << 32) | (sy << 16) | sz;
        out[2] = ((sx > 0 ? sx - 1 : 0) << 32) | (sy << 16) | sz;
        out[3] = (sx << 32) | ((sy + 1) << 16) | sz;
        out[4] = (sx << 32) | ((sy > 0 ? sy - 1 : 0) << 16) | sz;
        out[5] = (sx << 32) | (sy << 16) | (sz + 1);
        out[6] = (sx << 32) | (sy << 16) | (sz > 0 ? sz - 1 : 0);
    }
}
