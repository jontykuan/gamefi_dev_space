// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "./IFleetState.sol";

/// @title ICargoLedger
/// @notice Separates internal deep-space `fleetCargo` ledger from external wallet ERC-20/ERC-1155 balances (T-103 / G-03d).
///         Enforces 16-slot lootable resource limit, total hull cargo capacity, `LootLocked`, tow rescue, and distress signals.
interface ICargoLedger {
    struct DistressSignal {
        bool active;
        uint32 sectorId;
        int32 x;
        int32 y;
        int32 z;
        uint64 timestamp;
    }

    error CargoLootLocked(uint256 fleetId);
    error CargoSlotLimitExceeded(uint256 fleetId, uint16 resourceId);
    error CargoCapacityExceeded(uint256 fleetId, uint256 currentTotal, uint256 addedAmount, uint256 maxCapacity);
    error InsufficientFleetCargo(uint256 fleetId, uint16 resourceId, uint256 available, uint256 required);
    error OutOfPlanetCommRadius(uint256 fleetId, uint256 planetId);
    error UnauthorizedLedgerCaller(address caller);
    error ZeroAmount();
    error FuelTokenNotConfigured();
    error FleetCannotBeTowed(uint256 fleetId, IFleetState.FleetState currentState);
    error InvalidDistressCoordHash();

    event CargoLoaded(uint256 indexed fleetId, uint256 indexed planetId, uint16 indexed resourceId, uint256 amount);
    event CargoUnloaded(uint256 indexed fleetId, uint256 indexed planetId, uint16 indexed resourceId, uint256 amount);
    event FleetCargoCredited(uint256 indexed fleetId, uint16 indexed resourceId, uint256 amount);
    event FleetCargoDebited(uint256 indexed fleetId, uint16 indexed resourceId, uint256 amount);
    event LootLockUpdated(uint256 indexed fleetId, bool locked);
    event FleetTowedToHome(
        uint256 indexed fleetId,
        address indexed owner,
        uint256 indexed homePlanetId,
        uint32 homeSectorId,
        uint256 fuelBurned
    );
    event DistressSignalBroadcast(
        uint256 indexed fleetId, address indexed owner, uint32 indexed sectorId, int32 x, int32 y, int32 z
    );
    event DistressSignalCleared(uint256 indexed fleetId);

    function MAX_RESOURCE_SLOTS() external pure returns (uint256);

    function loadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external;
    function unloadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external;

    function creditFleetCargo(uint256 fleetId, uint16 resourceId, uint256 amount) external;
    function creditFleetCargoSafe(uint256 fleetId, uint16 resourceId, uint256 amount) external returns (uint256 credited);
    function debitFleetCargoForCombat(uint256 fleetId, uint16 resourceId, uint256 amount) external;
    function clearFleetCargo(uint256 fleetId) external;
    function setLootLocked(uint256 fleetId, bool locked) external;

    function isLootLocked(uint256 fleetId) external view returns (bool);
    function getFleetCargo(uint256 fleetId, uint16 resourceId) external view returns (uint256);
    function getFleetResourceIds(uint256 fleetId) external view returns (uint16[] memory);
    function getCargoUsage(uint256 fleetId)
        external
        view
        returns (uint256 usedSlots, uint256 maxSlots, uint256 usedCapacity, uint256 maxCapacity);
    function getDistressSignal(uint256 fleetId) external view returns (DistressSignal memory);
    function getFleetCargoSnapshot(uint256 fleetId)
        external
        view
        returns (uint16[] memory resourceIds, uint256[] memory amounts);
    function getBoundBalance(address user, uint16 assetId) external view returns (uint256);
    function creditBound(address user, uint16 assetId, uint256 amount) external;
    function hasFleetHullModel(uint256 fleetId) external view returns (bool);
    function consumeAssetBoundFirst(address user, uint16 assetId, uint256 amount)
        external
        returns (uint256 usedBound, uint256 usedUnbound);
}
