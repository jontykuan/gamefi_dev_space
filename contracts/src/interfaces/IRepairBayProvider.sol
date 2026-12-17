// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IRepairBayProvider
/// @notice Decoupled interface for querying whether a planet has an active Repair Bay / Shipyard facility.
///         Consumed by S-04a (`Shipyard`) and R-07 (`ShipRepair`), implemented by S-05a.
interface IRepairBayProvider {
    function hasRepairBay(uint256 planetId) external view returns (bool);
    function getRepairBayLevel(uint256 planetId) external view returns (uint8);
}
