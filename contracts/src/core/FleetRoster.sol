// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetRoster} from "../interfaces/IFleetRoster.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {CombatMath} from "../libraries/CombatMath.sol";

/// @title FleetRoster
/// @notice Authoritative on-chain ShipUnit[] registry (T-302).
///         - Fleet owners, authorized modules, or contract owner can update roster ONLY when not lockedForCombat.
///         - SnapshotCombat locks both fleets on initiateCombatLock and unlocks on settlement.
contract FleetRoster is IFleetRoster, Ownable {
    uint256 public constant MAX_SHIPS_PER_FLEET = 16;

    IFleetState public immutable fleetState;
    mapping(uint256 => CombatMath.ShipUnit[]) private _rosters;
    mapping(uint256 => bool) private _lockedForCombat;
    mapping(address => bool) public authorizedModules;

    constructor(address _fleetState) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
    }

    function setAuthorizedModule(address module, bool allowed) external onlyOwner {
        authorizedModules[module] = allowed;
    }

    function setCombatLock(uint256 fleetId, bool locked) external override {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        _lockedForCombat[fleetId] = locked;
    }

    function isCombatLocked(uint256 fleetId) external view override returns (bool) {
        return _lockedForCombat[fleetId];
    }

    function setFleetRoster(uint256 fleetId, CombatMath.ShipUnit[] calldata units) external override {
        if (_lockedForCombat[fleetId]) revert RosterLockedForCombat(fleetId);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner && msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        if (units.length == 0) revert EmptyRoster(fleetId);
        if (units.length > MAX_SHIPS_PER_FLEET) revert RosterTooLarge(units.length);

        delete _rosters[fleetId];
        for (uint256 i = 0; i < units.length; ++i) {
            _rosters[fleetId].push(units[i]);
        }
    }

    function getFleetRoster(uint256 fleetId) external view override returns (CombatMath.ShipUnit[] memory) {
        CombatMath.ShipUnit[] memory units = _rosters[fleetId];
        if (units.length == 0) revert EmptyRoster(fleetId);
        return units;
    }
}
