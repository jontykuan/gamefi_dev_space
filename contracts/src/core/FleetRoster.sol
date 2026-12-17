// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetRoster} from "../interfaces/IFleetRoster.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {GameConfig} from "./GameConfig.sol";
import {ShipHullRegistry} from "./ShipHullRegistry.sol";

interface ITowChargeReader {
    function towCharged(uint256 fleetId) external view returns (bool);
}

/// @title FleetRoster
/// @notice Authoritative on-chain ShipUnit[] registry with S-04a dynamic multi-ship cargo aggregation,
///         GameConfig MAX_ROSTER_SIZE=10 enforcement, ship appending, and split-fleet invariants (T-302, S-04a).
///         - Split invariants:
///           1. `roster.length >= 2` required to split a ship out.
///           2. Remaining cargo capacity after removal must still cover current `usedCapacity`.
///           3. Splitting from a fleet with a charged tow module (`towCharged == true`) is forbidden.
contract FleetRoster is IFleetRoster, Ownable {
    uint256 public constant MAX_SHIPS_PER_FLEET = 16;

    IFleetState public immutable fleetState;
    GameConfig public gameConfig;
    ShipHullRegistry public shipHullRegistry;
    ICargoLedger public cargoLedger;
    ITowChargeReader public shipModuleManager;

    mapping(uint256 => CombatMath.ShipUnit[]) private _rosters;
    mapping(uint256 => uint16[]) private _rosterHullModels;
    mapping(uint256 => bool) private _lockedForCombat;
    mapping(address => bool) public authorizedModules;

    error CannotSplitSingleShipFleet(uint256 fleetId, uint256 currentLength);
    error InvalidShipIndex(uint256 fleetId, uint256 index, uint256 length);
    error CannotSplitChargedTowShip(uint256 fleetId);
    error SplitExceedsRemainingCargoCapacity(uint256 fleetId, uint256 usedCargoWeight, uint256 remainingCapacity);
    error CannotSplitSoulboundShip(uint256 fleetId, uint16 hullModelId);

    event ShipUnitAppended(uint256 indexed fleetId, uint16 indexed hullModelId, uint256 newRosterLength);
    event ShipUnitSplit(
        uint256 indexed sourceFleetId, uint256 indexed targetFleetId, uint16 indexed hullModelId, uint256 shipIndex
    );

    constructor(address _fleetState) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
    }

    function setAuthorizedModule(address module, bool allowed) external onlyOwner {
        authorizedModules[module] = allowed;
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
    }

    function setShipHullRegistry(address _shipHullRegistry) external onlyOwner {
        shipHullRegistry = ShipHullRegistry(_shipHullRegistry);
    }

    function setCargoLedger(address _cargoLedger) external onlyOwner {
        cargoLedger = ICargoLedger(_cargoLedger);
    }

    function setShipModuleManager(address _shipModuleManager) external onlyOwner {
        shipModuleManager = ITowChargeReader(_shipModuleManager);
    }

    function maxRosterSize() public view returns (uint256) {
        return address(gameConfig) != address(0) ? gameConfig.maxRosterSize() : MAX_SHIPS_PER_FLEET;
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
        if (units.length > maxRosterSize()) revert RosterTooLarge(units.length);

        delete _rosters[fleetId];
        delete _rosterHullModels[fleetId];
        for (uint256 i = 0; i < units.length; ++i) {
            _rosters[fleetId].push(units[i]);
            _rosterHullModels[fleetId].push(_defaultHullForClass(units[i].shipClass));
        }
    }

    /// @notice S-04a: Appends a newly constructed or merged ship unit with its exact `hullModelId` to `fleetId`.
    function appendShipUnit(uint256 fleetId, uint16 hullModelId, CombatMath.ShipUnit calldata unit) external {
        if (_lockedForCombat[fleetId]) revert RosterLockedForCombat(fleetId);
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        uint256 nextLen = _rosters[fleetId].length + 1;
        if (nextLen > maxRosterSize()) revert RosterTooLarge(nextLen);

        _rosters[fleetId].push(unit);
        _rosterHullModels[fleetId].push(hullModelId);
        emit ShipUnitAppended(fleetId, hullModelId, nextLen);
    }

    /// @notice S-04a pre-embedded split-fleet invariant enforcement:
    ///         - Requires `roster.length >= 2`
    ///         - Forbids splitting when fleet has a charged tow module (`towCharged == true`)
    ///         - Forbids splitting soulbound hulls (Pioneer)
    ///         - Verifies remaining fleet cargo capacity still covers current onboard cargo weight
    function splitShipFromFleet(uint256 sourceFleetId, uint256 shipIndex, uint256 targetFleetId) external {
        if (_lockedForCombat[sourceFleetId]) revert RosterLockedForCombat(sourceFleetId);
        if (_lockedForCombat[targetFleetId]) revert RosterLockedForCombat(targetFleetId);

        IFleetState.FleetInfo memory srcInfo = fleetState.getFleetInfo(sourceFleetId);
        IFleetState.FleetInfo memory dstInfo = fleetState.getFleetInfo(targetFleetId);
        if (
            msg.sender != srcInfo.owner && msg.sender != owner() && !authorizedModules[msg.sender]
        ) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        if (dstInfo.owner != srcInfo.owner) {
            revert UnauthorizedRosterCaller(msg.sender);
        }

        uint256 len = _rosters[sourceFleetId].length;
        if (len < 2) revert CannotSplitSingleShipFleet(sourceFleetId, len);
        if (shipIndex >= len) revert InvalidShipIndex(sourceFleetId, shipIndex, len);

        if (address(shipModuleManager) != address(0) && shipModuleManager.towCharged(sourceFleetId)) {
            revert CannotSplitChargedTowShip(sourceFleetId);
        }

        uint16 removedHull = _rosterHullModels[sourceFleetId][shipIndex];
        if (address(shipHullRegistry) != address(0)) {
            ShipHullRegistry.ShipHull memory hull = shipHullRegistry.getShipHull(removedHull);
            if (hull.isSoulbound) revert CannotSplitSoulboundShip(sourceFleetId, removedHull);

            if (address(cargoLedger) != address(0)) {
                (,, uint256 usedWeight,) = cargoLedger.getCargoUsage(sourceFleetId);
                uint256 totalCap = getTotalCargoCapacity(sourceFleetId);
                uint256 remainingCap = totalCap > hull.cargoCapacity ? totalCap - hull.cargoCapacity : 0;
                if (usedWeight > remainingCap) {
                    revert SplitExceedsRemainingCargoCapacity(sourceFleetId, usedWeight, remainingCap);
                }
            }
        }

        uint256 dstNextLen = _rosters[targetFleetId].length + 1;
        if (dstNextLen > maxRosterSize()) revert RosterTooLarge(dstNextLen);

        CombatMath.ShipUnit memory movedUnit = _rosters[sourceFleetId][shipIndex];

        // Order-preserving shift removal (bounded by MAX_ROSTER_SIZE = 10)
        for (uint256 i = shipIndex; i + 1 < len; ++i) {
            _rosters[sourceFleetId][i] = _rosters[sourceFleetId][i + 1];
            _rosterHullModels[sourceFleetId][i] = _rosterHullModels[sourceFleetId][i + 1];
        }
        _rosters[sourceFleetId].pop();
        _rosterHullModels[sourceFleetId].pop();

        _rosters[targetFleetId].push(movedUnit);
        _rosterHullModels[targetFleetId].push(removedHull);

        emit ShipUnitSplit(sourceFleetId, targetFleetId, removedHull, shipIndex);
    }

    function getFleetRoster(uint256 fleetId) external view override returns (CombatMath.ShipUnit[] memory) {
        CombatMath.ShipUnit[] memory units = _rosters[fleetId];
        if (units.length == 0) revert EmptyRoster(fleetId);
        return units;
    }

    function getRosterLength(uint256 fleetId) external view returns (uint256) {
        return _rosters[fleetId].length;
    }

    function getFleetHullModels(uint256 fleetId) external view returns (uint16[] memory) {
        return _rosterHullModels[fleetId];
    }

    /// @notice S-04a dynamic cargo capacity: sums each hull's `cargoCapacity` across all ships in `fleetId`.
    ///         Returns 0 if roster is empty or `shipHullRegistry` is not configured.
    function getTotalCargoCapacity(uint256 fleetId) public view returns (uint256 totalCap) {
        if (address(shipHullRegistry) == address(0)) return 0;
        uint16[] storage hulls = _rosterHullModels[fleetId];
        uint256 len = hulls.length;
        for (uint256 i = 0; i < len; ++i) {
            totalCap += shipHullRegistry.getCargoCapacity(hulls[i]);
        }
    }

    function _defaultHullForClass(IFleetState.ShipClass shipClass) internal pure returns (uint16) {
        if (shipClass == IFleetState.ShipClass.Assault) return 101;
        if (shipClass == IFleetState.ShipClass.Shield) return 201;
        if (shipClass == IFleetState.ShipClass.Disruptor) return 301;
        return 0;
    }
}
