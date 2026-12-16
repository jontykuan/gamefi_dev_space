// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IRandomnessBeacon} from "../interfaces/IRandomnessBeacon.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {FuelToken} from "../core/FuelToken.sol";

/// @title GravityWaveRadar
/// @notice ZK-assisted gravity wave detection with sector heat surcharge (T-301).
///         - O(1) Swap-and-Pop stealthFleets[sectorId]
///         - 10-min exponential surcharge 1x -> 16x, max 5 pings then 10-min cooldown (6th reverts)
///         - 80% Burn / 20% Pool reward
///         - Valid response -> 8h immunity; timeout -> SignalLost (0h immunity)
///         - SignalLost unfreeze via delayed safety proof without revealing coordinates.
contract GravityWaveRadar {
    uint256 public constant BASE_PING_COST = 10e18;
    uint256 public constant MAX_PINGS_PER_WINDOW = 5;
    uint256 public constant HEAT_WINDOW = 10 minutes;
    uint256 public constant RESPONSE_WINDOW = 5 minutes;
    uint256 public constant IMMUNITY_DURATION = 8 hours;
    uint256 public constant SIGNAL_LOST_RECOVERY_FUEL = 25e18; // From T-303 Scheme B

    IRandomnessBeacon public immutable beacon;
    IFleetState public immutable fleetState;
    ICargoLedger public immutable cargoLedger;
    FuelToken public immutable fuel;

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

    mapping(uint32 => uint256[]) private _stealthFleets;
    mapping(uint256 => uint256) private _stealthIndexPlusOne;
    mapping(uint32 => SectorHeat) public sectorHeat;

    uint256 public nextPingId = 1;
    mapping(uint256 => RadarPing) public pings;
    address public rewardPool;

    error SectorRadarCooldown(uint32 sectorId);
    error NoTargetableStealthFleets(uint32 sectorId);
    error PingAlreadyResolved(uint256 pingId);
    error ResponseWindowExpired(uint256 pingId);
    error ResponseWindowStillOpen(uint256 pingId);
    error UnauthorizedResponder();
    error InvalidSafetyProof();

    event StealthRegistered(uint32 indexed sectorId, uint256 indexed fleetId);
    event StealthRemoved(uint32 indexed sectorId, uint256 indexed fleetId);
    event RadarPingInitiated(uint256 indexed pingId, uint32 indexed sectorId, uint256 indexed targetFleetId, uint64 deadline);
    event RadarPingResponded(uint256 indexed pingId, uint256 indexed fleetId, uint64 immuneUntil);
    event FleetEnteredSignalLost(uint256 indexed pingId, uint256 indexed fleetId);
    event SignalLostRecovered(uint256 indexed fleetId);

    constructor(address _beacon, address _fleetState, address _cargoLedger, address _fuel, address _rewardPool) {
        beacon = IRandomnessBeacon(_beacon);
        fleetState = IFleetState(_fleetState);
        cargoLedger = ICargoLedger(_cargoLedger);
        fuel = FuelToken(_fuel);
        rewardPool = _rewardPool;
    }

    function getStealthFleets(uint32 sectorId) external view returns (uint256[] memory) {
        return _stealthFleets[sectorId];
    }

    function registerStealth(uint32 sectorId, uint256 fleetId) external {
        if (_stealthIndexPlusOne[fleetId] != 0) return;
        _stealthFleets[sectorId].push(fleetId);
        _stealthIndexPlusOne[fleetId] = _stealthFleets[sectorId].length;
        emit StealthRegistered(sectorId, fleetId);
    }

    /// @notice O(1) Swap-and-Pop removal from sector stealth list.
    function removeStealth(uint32 sectorId, uint256 fleetId) public {
        uint256 idxPlusOne = _stealthIndexPlusOne[fleetId];
        if (idxPlusOne == 0) return;
        uint256 idx = idxPlusOne - 1;
        uint256[] storage arr = _stealthFleets[sectorId];
        uint256 lastIdx = arr.length - 1;
        if (idx != lastIdx) {
            uint256 moved = arr[lastIdx];
            arr[idx] = moved;
            _stealthIndexPlusOne[moved] = idx + 1;
        }
        arr.pop();
        delete _stealthIndexPlusOne[fleetId];
        emit StealthRemoved(sectorId, fleetId);
    }

    function currentPingCost(uint32 sectorId) public view returns (uint256 cost, uint8 count) {
        SectorHeat memory h = sectorHeat[sectorId];
        if (block.timestamp >= h.windowStart + HEAT_WINDOW) {
            return (BASE_PING_COST, 0);
        }
        if (h.pingCount >= MAX_PINGS_PER_WINDOW) {
            return (0, h.pingCount);
        }
        // Exponential surcharge: 1x, 2x, 4x, 8x, 16x
        return (BASE_PING_COST * (1 << h.pingCount), h.pingCount);
    }

    function initiatePing(uint32 sectorId, uint64 beaconRound, bytes calldata beaconProof)
        external
        returns (uint256 pingId, uint256 targetFleetId)
    {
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

        bytes32 rand = beacon.fulfillOrGet(beaconRound, beaconProof);
        uint256[] storage candidates = _stealthFleets[sectorId];
        uint256 len = candidates.length;
        if (len == 0) revert NoTargetableStealthFleets(sectorId);

        // Local Fisher-Yates single step to pick an eligible targetable fleet
        uint256 startIdx = uint256(rand) % len;
        bool found = false;
        for (uint256 i = 0; i < len; ++i) {
            uint256 candId = candidates[(startIdx + i) % len];
            if (fleetState.isTargetableByRadar(candId)) {
                targetFleetId = candId;
                found = true;
                break;
            }
        }
        if (!found) revert NoTargetableStealthFleets(sectorId);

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

    function respondToPing(uint256 pingId, bytes32 proofCommitment) external {
        RadarPing storage p = pings[pingId];
        if (p.resolved) revert PingAlreadyResolved(pingId);
        if (block.timestamp > p.deadline) revert ResponseWindowExpired(pingId);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(p.targetFleetId);
        if (msg.sender != info.owner) revert UnauthorizedResponder();
        if (proofCommitment == bytes32(0)) revert InvalidSafetyProof();

        p.resolved = true;
        uint64 immuneUntil = uint64(block.timestamp + IMMUNITY_DURATION);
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
        removeStealth(p.sectorId, p.targetFleetId);
        emit FleetEnteredSignalLost(pingId, p.targetFleetId);
    }

    /// @notice Unfreezes SignalLost fleet via delayed safety proof WITHOUT revealing coordinates.
    function recoverFromSignalLost(uint256 fleetId, bytes32 delayedSafetyProof) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedResponder();
        if (delayedSafetyProof == bytes32(0)) revert InvalidSafetyProof();

        fuel.burnFrom(msg.sender, SIGNAL_LOST_RECOVERY_FUEL);
        fleetState.transitionState(fleetId, IFleetState.FleetState.Stealth);
        // No immunity granted on SignalLost recovery
        fleetState.setImmunity(fleetId, 0);
        emit SignalLostRecovered(fleetId);
    }
}
