// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {CombatMath} from "../libraries/CombatMath.sol";

/// @title IFleetRoster
/// @notice Authoritative on-chain ship composition & stats registry per fleet (T-302).
interface IFleetRoster {
    error EmptyRoster(uint256 fleetId);
    error RosterTooLarge(uint256 length);
    error RosterLockedForCombat(uint256 fleetId);
    error UnauthorizedRosterCaller(address caller);

    function setFleetRoster(uint256 fleetId, CombatMath.ShipUnit[] calldata units) external;
    function setCombatLock(uint256 fleetId, bool locked) external;
    function isCombatLocked(uint256 fleetId) external view returns (bool);
    function getFleetRoster(uint256 fleetId) external view returns (CombatMath.ShipUnit[] memory);
}
