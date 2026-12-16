// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title ICargoLedger
/// @notice Separates internal deep-space `fleetCargo` ledger from external wallet ERC-20/ERC-1155 balances (T-103).
///         Enforces 16-slot normal resource limit and `LootLocked` (blocks outbound, allows inbound).
interface ICargoLedger {
    error CargoLootLocked(uint256 fleetId);
    error CargoSlotLimitExceeded(uint256 fleetId, uint16 resourceId);
    error InsufficientFleetCargo(uint256 fleetId, uint16 resourceId, uint256 available, uint256 required);
    error OutOfPlanetCommRadius(uint256 fleetId, uint256 planetId);
    error UnauthorizedLedgerCaller(address caller);
    error ZeroAmount();

    event CargoLoaded(uint256 indexed fleetId, uint256 indexed planetId, uint16 indexed resourceId, uint256 amount);
    event CargoUnloaded(uint256 indexed fleetId, uint256 indexed planetId, uint16 indexed resourceId, uint256 amount);
    event FleetCargoCredited(uint256 indexed fleetId, uint16 indexed resourceId, uint256 amount);
    event FleetCargoDebited(uint256 indexed fleetId, uint16 indexed resourceId, uint256 amount);
    event LootLockUpdated(uint256 indexed fleetId, bool locked);

    function MAX_RESOURCE_SLOTS() external pure returns (uint256);

    function loadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external;
    function unloadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external;

    function creditFleetCargo(uint256 fleetId, uint16 resourceId, uint256 amount) external;
    function debitFleetCargoForCombat(uint256 fleetId, uint16 resourceId, uint256 amount) external;
    function setLootLocked(uint256 fleetId, bool locked) external;

    function isLootLocked(uint256 fleetId) external view returns (bool);
    function getFleetCargo(uint256 fleetId, uint16 resourceId) external view returns (uint256);
    function getFleetResourceIds(uint256 fleetId) external view returns (uint16[] memory);
    function getFleetCargoSnapshot(uint256 fleetId)
        external
        view
        returns (uint16[] memory resourceIds, uint256[] memory amounts);
}
