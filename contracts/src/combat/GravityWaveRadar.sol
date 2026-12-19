// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IRandomnessBeacon} from "../interfaces/IRandomnessBeacon.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {IMoveVerifier} from "../interfaces/IMoveVerifier.sol";
import {FuelToken} from "../core/FuelToken.sol";

interface IShipModuleRadarCheck {
    function hasRadarEquipped(address user) external view returns (bool);
}

/// @title GravityWaveRadar
/// @notice ZK-assisted gravity wave detection with sector heat surcharge (T-301).
///         - Fixes audit findings #1 & #2:
///           * Constructs ALL 10 on-chain-locked MoveCircuit public inputs so prover cannot forge bounds/speed/time
///           * Enforces Stealth + matching sectorId on registerStealth & respondToPing
///           * Enforces SignalLost state on recoverFromSignalLost
contract GravityWaveRadar is Ownable {
    uint256 public constant BASE_PING_COST = 10e18;
    uint256 public constant MAX_PINGS_PER_WINDOW = 5;
    uint256 public constant HEAT_WINDOW = 10 minutes;
    uint256 public constant RESPONSE_WINDOW = 5 minutes;
    uint256 public constant IMMUNITY_DURATION = 8 hours;
    uint256 public constant SIGNAL_LOST_RECOVERY_FUEL = 25e18;

    // On-chain locked MoveCircuit constraint parameters (2^31 offset space)
    uint64 public constant OFFSET_2_31 = 2147483648;
    uint64 public constant SECTOR_HALF_SPAN = 10_000;
    uint64 public constant DEFAULT_MAX_MANHATTAN = 100;
    uint64 public constant DEFAULT_FLEET_SPEED = 5;

    IRandomnessBeacon public immutable beacon;
    IFleetState public immutable fleetState;
    ICargoLedger public immutable cargoLedger;
    FuelToken public immutable fuel;
    IMoveVerifier public immutable verifier;

    struct SectorHeat {
        uint64 windowStart;
        uint8 pingCount;
    }

    struct RadarPing {
        address pinger;
        uint32 sectorId;
        uint256 targetFleetId;
        uint64 deadline;
        bool resolved;
    }

    mapping(address => bool) public authorizedModules;
    mapping(uint32 => uint256[]) private _stealthFleets;
    mapping(uint256 => uint256) private _stealthIndexPlusOne;
    mapping(uint256 => uint32) private _stealthSectorOf;
    error StealthSectorMismatch(uint256 fleetId, uint32 providedSector, uint32 actualSector);
    mapping(uint32 => SectorHeat) public sectorHeat;

    uint256 public nextPingId = 1;
    mapping(uint256 => RadarPing) public pings;
    address public rewardPool;
    IShipModuleRadarCheck public shipModuleManager;

    error SectorRadarCooldown(uint32 sectorId);
    error PastBeaconRoundNotAllowed(uint64 suppliedRound, uint64 currentRound);
    error NoTargetableStealthFleets(uint32 sectorId);
    error PingAlreadyResolved(uint256 pingId);
    error ResponseWindowExpired(uint256 pingId);
    error ResponseWindowStillOpen(uint256 pingId);
    error UnauthorizedResponder();
    error UnauthorizedStealthCaller(address caller);
    error InvalidFleetStateForAction(uint256 fleetId, IFleetState.FleetState current, IFleetState.FleetState expected);
    error SectorMismatch(uint32 expectedSector, uint32 actualSector);
    error InvalidSafetyProof();
    error FleetInTransitImmune(uint256 fleetId);
    error RadarModuleRequired(address pinger);

    event StealthRegistered(uint32 indexed sectorId, uint256 indexed fleetId);
    event StealthRemoved(uint32 indexed sectorId, uint256 indexed fleetId);
    event RadarPingInitiated(uint256 indexed pingId, uint32 indexed sectorId, uint256 indexed targetFleetId, uint64 deadline);
    event RadarPingResponded(uint256 indexed pingId, uint256 indexed fleetId, uint64 immuneUntil);
    event FleetEnteredSignalLost(uint256 indexed pingId, uint256 indexed fleetId);
    event SignalLostRecovered(uint256 indexed fleetId);

    constructor(
        address _beacon,
        address _fleetState,
        address _cargoLedger,
        address _fuel,
        address _rewardPool,
        address _verifier
    ) Ownable(msg.sender) {
        beacon = IRandomnessBeacon(_beacon);
        fleetState = IFleetState(_fleetState);
        cargoLedger = ICargoLedger(_cargoLedger);
        fuel = FuelToken(_fuel);
        rewardPool = _rewardPool;
        verifier = IMoveVerifier(_verifier);
    }

    function setAuthorizedModule(address module, bool allowed) external onlyOwner {
        authorizedModules[module] = allowed;
    }

    function setShipModuleManager(address _shipModuleManager) external onlyOwner {
        shipModuleManager = IShipModuleRadarCheck(_shipModuleManager);
    }

    function getStealthFleets(uint32 sectorId) external view returns (uint256[] memory) {
        return _stealthFleets[sectorId];
    }

    function isFleetPingable(uint256 fleetId) external view returns (bool) {
        return _stealthIndexPlusOne[fleetId] != 0 && fleetState.isTargetableByRadar(fleetId);
    }

    function registerStealth(uint32 sectorId, uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner && msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedStealthCaller(msg.sender);
        }
        if (info.sectorId != sectorId) {
            revert SectorMismatch(info.sectorId, sectorId);
        }
        if (info.state == IFleetState.FleetState.InTransit) {
            revert FleetInTransitImmune(fleetId);
        }
        if (info.state != IFleetState.FleetState.Stealth) {
            if (info.state != IFleetState.FleetState.IdleExposed) {
                revert InvalidFleetStateForAction(fleetId, info.state, IFleetState.FleetState.IdleExposed);
            }
            fleetState.transitionState(fleetId, IFleetState.FleetState.Stealth);
        }
        if (_stealthIndexPlusOne[fleetId] != 0) return;
        _stealthFleets[sectorId].push(fleetId);
        _stealthIndexPlusOne[fleetId] = _stealthFleets[sectorId].length;
        _stealthSectorOf[fleetId] = sectorId;
        emit StealthRegistered(sectorId, fleetId);
    }

    function removeStealth(uint32 sectorId, uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner && msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedStealthCaller(msg.sender);
        }
        if (info.sectorId != sectorId || _stealthSectorOf[fleetId] != sectorId) {
            revert StealthSectorMismatch(fleetId, sectorId, info.sectorId);
        }
        if (info.state != IFleetState.FleetState.Stealth) {
            revert InvalidFleetStateForAction(fleetId, info.state, IFleetState.FleetState.Stealth);
        }
        fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        _removeStealthInternal(sectorId, fleetId);
    }

    function onFleetExitStealth(uint32 sectorId, uint256 fleetId) external {
        if (msg.sender != address(fleetState) && msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedStealthCaller(msg.sender);
        }
        _removeStealthInternal(sectorId, fleetId);
    }

    function _removeStealthInternal(uint32 sectorId, uint256 fleetId) internal {
        uint256 idxPlusOne = _stealthIndexPlusOne[fleetId];
        if (idxPlusOne == 0) return;
        uint32 actualSector = _stealthSectorOf[fleetId];
        uint32 targetSector = actualSector != 0 ? actualSector : sectorId;
        uint256 idx = idxPlusOne - 1;
        uint256[] storage arr = _stealthFleets[targetSector];
        if (idx >= arr.length || arr[idx] != fleetId) {
            delete _stealthIndexPlusOne[fleetId];
            delete _stealthSectorOf[fleetId];
            return;
        }
        uint256 lastIdx = arr.length - 1;
        if (idx != lastIdx) {
            uint256 moved = arr[lastIdx];
            arr[idx] = moved;
            _stealthIndexPlusOne[moved] = idx + 1;
        }
        arr.pop();
        delete _stealthIndexPlusOne[fleetId];
        delete _stealthSectorOf[fleetId];
        emit StealthRemoved(targetSector, fleetId);
    }

    function initiatePing(uint32 sectorId, uint64 beaconRound, bytes calldata beaconProof)
        external
        returns (uint256 pingId, uint256 targetFleetId)
    {
        if (address(shipModuleManager) != address(0) && !shipModuleManager.hasRadarEquipped(msg.sender)) {
            revert RadarModuleRequired(msg.sender);
        }
        SectorHeat storage h = sectorHeat[sectorId];
        if (block.timestamp >= h.windowStart + HEAT_WINDOW) {
            h.windowStart = uint64(block.timestamp);
            h.pingCount = 0;
        }
        if (h.pingCount >= MAX_PINGS_PER_WINDOW) {
            revert SectorRadarCooldown(sectorId);
        }

        uint256 cost = BASE_PING_COST * (1 << h.pingCount);
        h.pingCount += 1;

        uint256 burnAmt = (cost * 80) / 100;
        uint256 poolAmt = cost - burnAmt;
        fuel.burnFrom(msg.sender, burnAmt);
        fuel.transferFrom(msg.sender, rewardPool, poolAmt);

        uint64 curRound = beacon.currentRound();
        if (beaconRound < curRound) {
            revert PastBeaconRoundNotAllowed(beaconRound, curRound);
        }
        bytes32 rand = beacon.fulfillOrGet(beaconRound, beaconProof);
        targetFleetId = _pickTargetFleet(sectorId, rand);

        pingId = nextPingId++;
        uint64 deadline = uint64(block.timestamp + RESPONSE_WINDOW);
        pings[pingId] = RadarPing({
            pinger: msg.sender,
            sectorId: sectorId,
            targetFleetId: targetFleetId,
            deadline: deadline,
            resolved: false
        });

        emit RadarPingInitiated(pingId, sectorId, targetFleetId, deadline);
    }

    function respondToPing(uint256 pingId, bytes calldata zkProof, bytes32 newCoordHash) external {
        _respondToPing(pingId, zkProof, newCoordHash, 0, 0, 0);
    }

    function respondToPing(
        uint256 pingId,
        bytes calldata zkProof,
        bytes32 newCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz
    ) external {
        _respondToPing(pingId, zkProof, newCoordHash, dx, dy, dz);
    }

    function _respondToPing(
        uint256 pingId,
        bytes calldata zkProof,
        bytes32 newCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz
    ) internal {
        RadarPing storage p = pings[pingId];
        if (p.resolved) revert PingAlreadyResolved(pingId);
        if (block.timestamp > p.deadline) revert ResponseWindowExpired(pingId);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(p.targetFleetId);
        if (msg.sender != info.owner) revert UnauthorizedResponder();
        if (info.state != IFleetState.FleetState.Stealth) {
            revert InvalidFleetStateForAction(p.targetFleetId, info.state, IFleetState.FleetState.Stealth);
        }
        if (info.sectorId != p.sectorId) {
            revert SectorMismatch(p.sectorId, info.sectorId);
        }

        _verifyMoveZk11(info, p.sectorId, newCoordHash, dx, dy, dz, zkProof);

        p.resolved = true;
        uint64 immuneUntil = uint64(block.timestamp + IMMUNITY_DURATION);
        fleetState.setStealthCoord(p.targetFleetId, p.sectorId, newCoordHash, info.moveNonce + 1);
        fleetState.setImmunity(p.targetFleetId, immuneUntil);
        fleetState.touchAction(p.targetFleetId);
        emit RadarPingResponded(pingId, p.targetFleetId, immuneUntil);
    }

    function markSignalLost(uint256 pingId) external {
        RadarPing storage p = pings[pingId];
        if (p.resolved) revert PingAlreadyResolved(pingId);
        if (block.timestamp <= p.deadline) revert ResponseWindowStillOpen(pingId);

        p.resolved = true;
        fleetState.transitionState(p.targetFleetId, IFleetState.FleetState.SignalLost);
        _removeStealthInternal(p.sectorId, p.targetFleetId);
        emit FleetEnteredSignalLost(pingId, p.targetFleetId);
    }

    /// @notice Unfreezes SignalLost fleet via verified 11-input 3-axis ZK proof WITHOUT revealing coordinates.
    function recoverFromSignalLost(uint256 fleetId, bytes calldata zkProof, bytes32 newCoordHash) external {
        _recoverFromSignalLost(fleetId, zkProof, newCoordHash, 0, 0, 0);
    }

    function recoverFromSignalLost(
        uint256 fleetId,
        bytes calldata zkProof,
        bytes32 newCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz
    ) external {
        _recoverFromSignalLost(fleetId, zkProof, newCoordHash, dx, dy, dz);
    }

    function _recoverFromSignalLost(
        uint256 fleetId,
        bytes calldata zkProof,
        bytes32 newCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz
    ) internal {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedResponder();
        if (info.state != IFleetState.FleetState.SignalLost) {
            revert InvalidFleetStateForAction(fleetId, info.state, IFleetState.FleetState.SignalLost);
        }

        _verifyMoveZk11(info, info.sectorId, newCoordHash, dx, dy, dz, zkProof);

        fuel.burnFrom(msg.sender, SIGNAL_LOST_RECOVERY_FUEL);
        fleetState.setStealthCoord(fleetId, info.sectorId, newCoordHash, info.moveNonce + 1);
        fleetState.transitionState(fleetId, IFleetState.FleetState.Stealth);
        fleetState.setImmunity(fleetId, 0);
        emit SignalLostRecovered(fleetId);
    }

    /// @notice Builds all 11 on-chain-locked 3-axis MoveCircuit public inputs matching `circuits/move_circuit/src/main.nr`.
    function buildMovePublicInputs(
        IFleetState.FleetInfo memory info,
        uint32 sectorId,
        bytes32 newCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz
    ) public pure returns (bytes32[] memory pubInputs) {
        uint64 sectorMin = OFFSET_2_31 - SECTOR_HALF_SPAN;
        uint64 sectorMax = OFFSET_2_31 + SECTOR_HALF_SPAN;
        uint256 distSq = uint256(dx) * uint256(dx) + uint256(dy) * uint256(dy) + uint256(dz) * uint256(dz);

        pubInputs = new bytes32[](11);
        pubInputs[0] = info.coordHash;
        pubInputs[1] = newCoordHash;
        pubInputs[2] = bytes32(uint256(sectorId));
        pubInputs[3] = bytes32(uint256(sectorMin));
        pubInputs[4] = bytes32(uint256(sectorMax));
        pubInputs[5] = bytes32(uint256(dx));
        pubInputs[6] = bytes32(uint256(dy));
        pubInputs[7] = bytes32(uint256(dz));
        pubInputs[8] = bytes32(distSq);
        pubInputs[9] = bytes32(uint256(info.moveNonce));
        pubInputs[10] = bytes32(uint256(info.moveNonce + 1));
    }

    function buildMovePublicInputs(
        IFleetState.FleetInfo memory info,
        uint32 sectorId,
        bytes32 newCoordHash
    ) public pure returns (bytes32[] memory pubInputs) {
        return buildMovePublicInputs(info, sectorId, newCoordHash, 0, 0, 0);
    }

    function _verifyMoveZk11(
        IFleetState.FleetInfo memory info,
        uint32 sectorId,
        bytes32 newCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz,
        bytes calldata zkProof
    ) internal view {
        if (newCoordHash == bytes32(0) || zkProof.length == 0) revert InvalidSafetyProof();
        if (uint256(dx) + uint256(dy) + uint256(dz) > DEFAULT_MAX_MANHATTAN) revert InvalidSafetyProof();
        uint256 distSq = uint256(dx) * uint256(dx) + uint256(dy) * uint256(dy) + uint256(dz) * uint256(dz);
        uint256 elapsedSec = block.timestamp > info.lastActionAt ? block.timestamp - info.lastActionAt : 0;
        uint256 maxDist = uint256(DEFAULT_FLEET_SPEED) * elapsedSec;
        if (distSq > maxDist * maxDist) revert InvalidSafetyProof();

        bytes32[] memory pubInputs = buildMovePublicInputs(info, sectorId, newCoordHash, dx, dy, dz);
        if (!verifier.verify(zkProof, pubInputs)) revert InvalidSafetyProof();
    }

    function _pickTargetFleet(uint32 sectorId, bytes32 rand) internal view returns (uint256) {
        uint256[] storage candidates = _stealthFleets[sectorId];
        uint256 len = candidates.length;
        if (len == 0) revert NoTargetableStealthFleets(sectorId);
        uint256 startIdx = uint256(rand) % len;
        for (uint256 i = 0; i < len; ++i) {
            uint256 candId = candidates[(startIdx + i) % len];
            if (fleetState.isTargetableByRadar(candId)) {
                return candId;
            }
        }
        revert NoTargetableStealthFleets(sectorId);
    }
}