// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "../interfaces/IFleetState.sol";

/// @title PlanetDocking
/// @notice Planet berth capacity & lazy zombie-fleet eviction (T-202).
///         Idle threshold: block.timestamp - lastActionAt > 7 days.
contract PlanetDocking {
    uint256 public constant IDLE_EVICTION_AGE = 7 days;
    uint256 public immutable maxBerthsPerPlanet;
    IFleetState public immutable fleetState;

    // planetId => docked fleetIds
    mapping(uint256 => uint256[]) private _planetBerths;
    // fleetId => index+1 in _planetBerths[planetId]
    mapping(uint256 => uint256) private _berthIndexPlusOne;

    error UnauthorizedFleetOwner();
    error AlreadyDocked(uint256 fleetId, uint256 planetId);
    error BerthsFullCandidateRequired(uint256 planetId);
    error CandidateNotDockedHere(uint256 candidateId, uint256 planetId);
    error CandidateStillActive(uint256 candidateId, uint256 lastActionAt);

    event FleetDocked(uint256 indexed planetId, uint256 indexed fleetId);
    event FleetUndocked(uint256 indexed planetId, uint256 indexed fleetId);
    event ZombieFleetEvicted(uint256 indexed planetId, uint256 indexed evictedFleetId, address indexed by);

    constructor(address _fleetState, uint256 _maxBerthsPerPlanet) {
        fleetState = IFleetState(_fleetState);
        maxBerthsPerPlanet = _maxBerthsPerPlanet;
    }

    function getDockedFleets(uint256 planetId) external view returns (uint256[] memory) {
        return _planetBerths[planetId];
    }

    function dockAtPlanet(uint256 fleetId, uint256 planetId, uint256 evictCandidateId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (info.dockedPlanetId != 0) revert AlreadyDocked(fleetId, info.dockedPlanetId);

        if (info.state == IFleetState.FleetState.Stealth || info.state == IFleetState.FleetState.InTransit) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        } else if (info.state != IFleetState.FleetState.IdleExposed) {
            revert IFleetState.InvalidStateTransition(fleetId, info.state, IFleetState.FleetState.IdleExposed);
        }

        uint256[] storage berths = _planetBerths[planetId];
        if (berths.length >= maxBerthsPerPlanet) {
            if (evictCandidateId == 0) revert BerthsFullCandidateRequired(planetId);
            IFleetState.FleetInfo memory cand = fleetState.getFleetInfo(evictCandidateId);
            if (cand.dockedPlanetId != planetId) revert CandidateNotDockedHere(evictCandidateId, planetId);
            if (block.timestamp - cand.lastActionAt <= IDLE_EVICTION_AGE) {
                revert CandidateStillActive(evictCandidateId, cand.lastActionAt);
            }
            _removeFromBerth(planetId, evictCandidateId);
            fleetState.setDockedPlanet(evictCandidateId, 0);
            emit ZombieFleetEvicted(planetId, evictCandidateId, msg.sender);
        }

        berths.push(fleetId);
        _berthIndexPlusOne[fleetId] = berths.length;
        fleetState.setDockedPlanet(fleetId, planetId);
        fleetState.touchAction(fleetId);
        emit FleetDocked(planetId, fleetId);
    }

    /// @notice Hook called on initiateMove / abandonFleet.
    function undock(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        _undockInternal(fleetId, info.dockedPlanetId);
    }

    function _undockInternal(uint256 fleetId, uint256 planetId) internal {
        if (planetId == 0) return;
        _removeFromBerth(planetId, fleetId);
        fleetState.setDockedPlanet(fleetId, 0);
        emit FleetUndocked(planetId, fleetId);
    }

    function _removeFromBerth(uint256 planetId, uint256 fleetId) internal {
        uint256 idxPlusOne = _berthIndexPlusOne[fleetId];
        if (idxPlusOne == 0) return;
        uint256 idx = idxPlusOne - 1;
        uint256[] storage berths = _planetBerths[planetId];
        uint256 lastIdx = berths.length - 1;
        if (idx != lastIdx) {
            uint256 movedId = berths[lastIdx];
            berths[idx] = movedId;
            _berthIndexPlusOne[movedId] = idx + 1;
        }
        berths.pop();
        delete _berthIndexPlusOne[fleetId];
    }
}
