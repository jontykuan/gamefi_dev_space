// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {DirectionTokens} from "./DirectionTokens.sol";

/// @title CargoLedger
/// @notice Separates internal deep-space `fleetCargo` ledger from external ERC-1155/ERC-20 wallet balances (T-103).
///         - Max 16 distinct normal resource types per fleet.
///         - `LootLocked` blocks outbound `unloadCargo`, while still allowing inbound `creditFleetCargo`.
contract CargoLedger is ICargoLedger, Ownable {
    uint256 public constant override MAX_RESOURCE_SLOTS = 16;

    IFleetState public immutable fleetState;
    DirectionTokens public immutable resourceTokens;

    mapping(address => bool) public authorizedModules;
    mapping(uint256 => bool) private _lootLocked;

    // fleetId => resourceId => balance
    mapping(uint256 => mapping(uint16 => uint256)) private _fleetCargo;
    // fleetId => active resourceId list (max 16)
    mapping(uint256 => uint16[]) private _fleetResourceIds;

    constructor(address _fleetState, address _resourceTokens) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        resourceTokens = DirectionTokens(_resourceTokens);
    }

    modifier onlyAuthorized() {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedLedgerCaller(msg.sender);
        }
        _;
    }

    function setAuthorizedModule(address module, bool allowed) external onlyOwner {
        authorizedModules[module] = allowed;
    }

    /// @notice Loads cargo from external wallet into `fleetCargo[fleetId]`.
    ///         Requires the fleet to be docked within planet communication radius (`dockedPlanetId == planetId`).
    function loadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedLedgerCaller(msg.sender);
        if (planetId == 0 || info.dockedPlanetId != planetId) {
            revert OutOfPlanetCommRadius(fleetId, planetId);
        }

        resourceTokens.burn(msg.sender, uint256(resourceId), amount);
        _credit(fleetId, resourceId, amount);
        emit CargoLoaded(fleetId, planetId, resourceId, amount);
    }

    /// @notice Unloads cargo from `fleetCargo[fleetId]` to external wallet.
    ///         Reverts if `LootLocked` is active or fleet is outside planet communication radius.
    function unloadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (_lootLocked[fleetId]) revert CargoLootLocked(fleetId);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedLedgerCaller(msg.sender);
        if (planetId == 0 || info.dockedPlanetId != planetId) {
            revert OutOfPlanetCommRadius(fleetId, planetId);
        }

        _debit(fleetId, resourceId, amount);
        resourceTokens.mint(msg.sender, uint256(resourceId), amount);
        emit CargoUnloaded(fleetId, planetId, resourceId, amount);
    }

    /// @notice Credits internal fleet cargo (e.g., mining/combat loot). Allowed even when `LootLocked` is true.
    function creditFleetCargo(uint256 fleetId, uint16 resourceId, uint256 amount) external override onlyAuthorized {
        if (amount == 0) revert ZeroAmount();
        _credit(fleetId, resourceId, amount);
        emit FleetCargoCredited(fleetId, resourceId, amount);
    }

    /// @notice Debits internal fleet cargo for combat loot settlement.
    function debitFleetCargoForCombat(uint256 fleetId, uint16 resourceId, uint256 amount)
        external
        override
        onlyAuthorized
    {
        if (amount == 0) revert ZeroAmount();
        _debit(fleetId, resourceId, amount);
        emit FleetCargoDebited(fleetId, resourceId, amount);
    }

    function setLootLocked(uint256 fleetId, bool locked) external override onlyAuthorized {
        _lootLocked[fleetId] = locked;
        emit LootLockUpdated(fleetId, locked);
    }

    function isLootLocked(uint256 fleetId) external view override returns (bool) {
        return _lootLocked[fleetId];
    }

    function getFleetCargo(uint256 fleetId, uint16 resourceId) external view override returns (uint256) {
        return _fleetCargo[fleetId][resourceId];
    }

    function getFleetResourceIds(uint256 fleetId) external view override returns (uint16[] memory) {
        return _fleetResourceIds[fleetId];
    }

    function getFleetCargoSnapshot(uint256 fleetId)
        external
        view
        override
        returns (uint16[] memory resourceIds, uint256[] memory amounts)
    {
        uint16[] storage ids = _fleetResourceIds[fleetId];
        uint256 len = ids.length;
        resourceIds = new uint16[](len);
        amounts = new uint256[](len);
        for (uint256 i = 0; i < len; ++i) {
            uint16 rid = ids[i];
            resourceIds[i] = rid;
            amounts[i] = _fleetCargo[fleetId][rid];
        }
    }

    function _credit(uint256 fleetId, uint16 resourceId, uint256 amount) internal {
        uint256 prev = _fleetCargo[fleetId][resourceId];
        if (prev == 0) {
            uint16[] storage ids = _fleetResourceIds[fleetId];
            if (ids.length >= MAX_RESOURCE_SLOTS) {
                revert CargoSlotLimitExceeded(fleetId, resourceId);
            }
            ids.push(resourceId);
        }
        _fleetCargo[fleetId][resourceId] = prev + amount;
    }

    function _debit(uint256 fleetId, uint16 resourceId, uint256 amount) internal {
        uint256 prev = _fleetCargo[fleetId][resourceId];
        if (prev < amount) {
            revert InsufficientFleetCargo(fleetId, resourceId, prev, amount);
        }
        uint256 next = prev - amount;
        _fleetCargo[fleetId][resourceId] = next;
        if (next == 0) {
            uint16[] storage ids = _fleetResourceIds[fleetId];
            uint256 len = ids.length;
            for (uint256 i = 0; i < len; ++i) {
                if (ids[i] == resourceId) {
                    ids[i] = ids[len - 1];
                    ids.pop();
                    break;
                }
            }
        }
    }
}
