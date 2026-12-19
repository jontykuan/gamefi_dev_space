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

interface IFleetStateMutatorGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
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
    uint16 public constant HULL_PIONEER = 0;
    uint256 public constant CRIPPLED_THRESHOLD_PCT = 20;
    uint256 public constant BPS_DENOMINATOR = 10_000;

    enum WearSource {
        Transit,
        Mining,
        Combat,
        Explore
    }

    struct ShipDurabilityStatus {
        uint16 hullModelId;
        uint256 durability;
        uint256 maxDurability;
        bool crippled;
        bool pioneerExempt;
    }

    IFleetState public immutable fleetState;
    GameConfig public gameConfig;
    ShipHullRegistry public shipHullRegistry;
    ICargoLedger public cargoLedger;
    ITowChargeReader public shipModuleManager;

    mapping(uint256 => CombatMath.ShipUnit[]) private _rosters;
    mapping(uint256 => uint16[]) private _rosterHullModels;
    mapping(uint256 => uint256[]) private _rosterUnitIds;
    mapping(uint256 => bool) private _lockedForCombat;
    mapping(address => bool) public authorizedModules;

    // S-15a: Unique ship unitId, listing lock flag, and unitId-bound repairCount tracking
    uint256 public nextShipUnitId = 1;
    mapping(uint256 => bool) public isUnitListed;
    mapping(uint256 => uint256) public unitRepairCount;

    // S-10d: Parameterized durability wear rates (Transit: 1 / 1,000 units; Mining: 1 / hour)
    uint256 public transitWearUnitsPerPoint = 1_000;
    uint256 public miningWearSecondsPerPoint = 1 hours;

    // S-11d: Max durability depreciation (Transit/Mining/Explore) & forced scrap at max repair count (Pioneer exempt)
    uint256 public maxDurabilityDecayBps = 2_000; // 20% of wear points (min 1) deducted from maxHp
    uint256 public exploreWearPoints = 2;
    uint256 public maxRepairCount = 5;
    mapping(uint256 => mapping(uint256 => uint256)) public shipRepairCount;
    mapping(uint256 => mapping(uint256 => bool)) public shipScrapped;
    // S-11g: First-purchase ship bound to owner (non-transferable, blocks resale/split arbitrage)
    mapping(uint256 => mapping(uint256 => bool)) public isFirstPurchaseBoundShip;
    // S-19: Ships built using any bound (配給) resources are non-transferable & dismantle back to bound
    mapping(uint256 => bool) public isBoundShip;

    error CannotSplitSingleShipFleet(uint256 fleetId, uint256 currentLength);
    error InvalidShipIndex(uint256 fleetId, uint256 index, uint256 length);
    error CannotSplitChargedTowShip(uint256 fleetId);
    error SplitExceedsRemainingCargoCapacity(uint256 fleetId, uint256 usedCargoWeight, uint256 remainingCapacity);
    error CannotSplitSoulboundShip(uint256 fleetId, uint16 hullModelId);
    error ShipAlreadyScrapped(uint256 fleetId, uint256 shipIndex);
    error CannotTransferBoundFirstPurchaseShip(uint256 fleetId, uint256 shipIndex);
    error ShipUnitListedForSale(uint256 unitId);
    error FleetHasListedShip(uint256 fleetId);
    error ShipUnitNotFoundInFleet(uint256 fleetId, uint256 unitId);

    event ShipUnitAppended(uint256 indexed fleetId, uint16 indexed hullModelId, uint256 newRosterLength);
    event ShipUnitSplit(
        uint256 indexed sourceFleetId, uint256 indexed targetFleetId, uint16 indexed hullModelId, uint256 shipIndex
    );
    event DurabilityDeducted(
        uint256 indexed fleetId, WearSource indexed source, uint256 wearBps, uint256 shipsAffected
    );
    event DurabilityWearRatesUpdated(uint256 transitUnitsPerPoint, uint256 miningSecondsPerPoint);
    event DurabilityPointsDeducted(
        uint256 indexed fleetId, WearSource indexed source, uint256 points, uint256 shipsAffected
    );
    event MaxDurabilityDepreciationUpdated(uint256 maxDurabilityDecayBps, uint256 exploreWearPoints, uint256 maxRepairCount);
    event MaxDurabilityDepreciated(
        uint256 indexed fleetId, uint256 indexed shipIndex, WearSource indexed source, uint256 newMaxDurability
    );
    event ShipForceScrapped(uint256 indexed fleetId, uint256 indexed shipIndex, uint256 repairCount);
    event ShipUnitTransferred(uint256 indexed sourceFleetId, uint256 indexed targetFleetId, uint16 indexed hullModelId, bool boundAtTarget);
    event ShipUnitRemoved(uint256 indexed fleetId, uint16 indexed hullModelId, uint256 shipIndex);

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
        if (locked && hasListedShip(fleetId)) {
            revert FleetHasListedShip(fleetId);
        }
        _lockedForCombat[fleetId] = locked;
    }

    function setBoundShip(uint256 unitId, bool bound) external {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        isBoundShip[unitId] = bound;
    }

    function isShipBound(uint256 fleetId, uint256 shipIndex) external view returns (bool) {
        if (shipIndex >= _rosterUnitIds[fleetId].length) return false;
        return isBoundShip[_rosterUnitIds[fleetId][shipIndex]];
    }

    function getShipUnitId(uint256 fleetId, uint256 shipIndex) external view returns (uint256) {
        uint256 len = _rosterUnitIds[fleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(fleetId, shipIndex, len);
        return _rosterUnitIds[fleetId][shipIndex];
    }

    function findShipIndexByUnitId(uint256 fleetId, uint256 unitId) public view returns (bool found, uint256 shipIndex) {
        uint256[] storage ids = _rosterUnitIds[fleetId];
        uint256 len = ids.length;
        for (uint256 i = 0; i < len; ++i) {
            if (ids[i] == unitId) {
                return (true, i);
            }
        }
        return (false, 0);
    }

    function hasListedShip(uint256 fleetId) public view returns (bool) {
        uint256[] storage ids = _rosterUnitIds[fleetId];
        uint256 len = ids.length;
        for (uint256 i = 0; i < len; ++i) {
            if (isUnitListed[ids[i]]) return true;
        }
        return false;
    }

    function setShipUnitListed(uint256 fleetId, uint256 unitId, bool listed) external {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        if (listed) {
            if (_lockedForCombat[fleetId]) revert RosterLockedForCombat(fleetId);
            (bool found,) = findShipIndexByUnitId(fleetId, unitId);
            if (!found) revert ShipUnitNotFoundInFleet(fleetId, unitId);
            if (isUnitListed[unitId]) revert ShipUnitListedForSale(unitId);
        }
        isUnitListed[unitId] = listed;
    }

    function isCombatLocked(uint256 fleetId) external view override returns (bool) {
        return _lockedForCombat[fleetId];
    }

    function setFleetRoster(uint256 fleetId, CombatMath.ShipUnit[] calldata units) external override {
        if (_lockedForCombat[fleetId]) revert RosterLockedForCombat(fleetId);
        if (hasListedShip(fleetId)) revert FleetHasListedShip(fleetId);

        // S-15a: Strictly owner() or authorizedModules only — fleet owner cannot mint ships or overwrite bound flags.
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        if (units.length == 0) revert EmptyRoster(fleetId);
        if (units.length > maxRosterSize()) revert RosterTooLarge(units.length);

        uint256 oldLen = _rosters[fleetId].length;
        for (uint256 i = 0; i < oldLen; ++i) {
            delete isFirstPurchaseBoundShip[fleetId][i];
            delete shipRepairCount[fleetId][i];
            delete shipScrapped[fleetId][i];
        }
        delete _rosters[fleetId];
        delete _rosterHullModels[fleetId];
        delete _rosterUnitIds[fleetId];
        for (uint256 i = 0; i < units.length; ++i) {
            _rosters[fleetId].push(units[i]);
            _rosterHullModels[fleetId].push(_defaultHullForClass(units[i].shipClass));
            _rosterUnitIds[fleetId].push(nextShipUnitId++);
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
        _rosterUnitIds[fleetId].push(nextShipUnitId++);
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
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(sourceFleetId);
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(targetFleetId);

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

        if (isFirstPurchaseBoundShip[sourceFleetId][shipIndex]) {
            revert CannotTransferBoundFirstPurchaseShip(sourceFleetId, shipIndex);
        }
        uint256 movedUnitId = _rosterUnitIds[sourceFleetId][shipIndex];
        if (isUnitListed[movedUnitId]) revert ShipUnitListedForSale(movedUnitId);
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
        uint256 movedRepairCount = shipRepairCount[sourceFleetId][shipIndex];
        bool movedScrapped = shipScrapped[sourceFleetId][shipIndex];

        // Order-preserving shift removal (bounded by MAX_ROSTER_SIZE = 10)
        for (uint256 i = shipIndex; i + 1 < len; ++i) {
            _rosters[sourceFleetId][i] = _rosters[sourceFleetId][i + 1];
            _rosterHullModels[sourceFleetId][i] = _rosterHullModels[sourceFleetId][i + 1];
            _rosterUnitIds[sourceFleetId][i] = _rosterUnitIds[sourceFleetId][i + 1];
            isFirstPurchaseBoundShip[sourceFleetId][i] = isFirstPurchaseBoundShip[sourceFleetId][i + 1];
            shipRepairCount[sourceFleetId][i] = shipRepairCount[sourceFleetId][i + 1];
            shipScrapped[sourceFleetId][i] = shipScrapped[sourceFleetId][i + 1];
        }
        delete isFirstPurchaseBoundShip[sourceFleetId][len - 1];
        delete shipRepairCount[sourceFleetId][len - 1];
        delete shipScrapped[sourceFleetId][len - 1];
        _rosters[sourceFleetId].pop();
        _rosterHullModels[sourceFleetId].pop();
        _rosterUnitIds[sourceFleetId].pop();

        uint256 dstIdx = _rosters[targetFleetId].length;
        _rosters[targetFleetId].push(movedUnit);
        _rosterHullModels[targetFleetId].push(removedHull);
        _rosterUnitIds[targetFleetId].push(movedUnitId);
        shipRepairCount[targetFleetId][dstIdx] = movedRepairCount;
        shipScrapped[targetFleetId][dstIdx] = movedScrapped;

        emit ShipUnitSplit(sourceFleetId, targetFleetId, removedHull, shipIndex);
    }

    /// @notice S-11g: Transfers a non-soulbound, non-first-purchase-bound ship unit across fleets (Shipyard market).
    function transferShipUnit(
        uint256 sourceFleetId,
        uint256 shipIndex,
        uint256 targetFleetId,
        bool bindAtTarget
    ) external returns (uint256 targetIndex) {
        if (_lockedForCombat[sourceFleetId]) revert RosterLockedForCombat(sourceFleetId);
        if (_lockedForCombat[targetFleetId]) revert RosterLockedForCombat(targetFleetId);
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        uint256 len = _rosters[sourceFleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(sourceFleetId, shipIndex, len);
        if (isFirstPurchaseBoundShip[sourceFleetId][shipIndex] || isBoundShip[_rosterUnitIds[sourceFleetId][shipIndex]]) {
            revert CannotTransferBoundFirstPurchaseShip(sourceFleetId, shipIndex);
        }
        if (shipScrapped[sourceFleetId][shipIndex]) {
            revert ShipAlreadyScrapped(sourceFleetId, shipIndex);
        }
        uint256 movedUnitId = _rosterUnitIds[sourceFleetId][shipIndex];
        if (isUnitListed[movedUnitId]) revert ShipUnitListedForSale(movedUnitId);
        uint16 movedHull = _rosterHullModels[sourceFleetId][shipIndex];
        if (movedHull == HULL_PIONEER) revert CannotSplitSoulboundShip(sourceFleetId, movedHull);
        if (address(shipHullRegistry) != address(0)) {
            if (shipHullRegistry.getShipHull(movedHull).isSoulbound) {
                revert CannotSplitSoulboundShip(sourceFleetId, movedHull);
            }
        }
        uint256 dstNextLen = _rosters[targetFleetId].length + 1;
        if (dstNextLen > maxRosterSize()) revert RosterTooLarge(dstNextLen);

        CombatMath.ShipUnit memory movedUnit = _rosters[sourceFleetId][shipIndex];
        uint256 movedRepairCount = shipRepairCount[sourceFleetId][shipIndex];
        for (uint256 i = shipIndex; i + 1 < len; ++i) {
            _rosters[sourceFleetId][i] = _rosters[sourceFleetId][i + 1];
            _rosterHullModels[sourceFleetId][i] = _rosterHullModels[sourceFleetId][i + 1];
            _rosterUnitIds[sourceFleetId][i] = _rosterUnitIds[sourceFleetId][i + 1];
            isFirstPurchaseBoundShip[sourceFleetId][i] = isFirstPurchaseBoundShip[sourceFleetId][i + 1];
            shipRepairCount[sourceFleetId][i] = shipRepairCount[sourceFleetId][i + 1];
            shipScrapped[sourceFleetId][i] = shipScrapped[sourceFleetId][i + 1];
        }
        delete isFirstPurchaseBoundShip[sourceFleetId][len - 1];
        delete shipRepairCount[sourceFleetId][len - 1];
        delete shipScrapped[sourceFleetId][len - 1];
        _rosters[sourceFleetId].pop();
        _rosterHullModels[sourceFleetId].pop();
        _rosterUnitIds[sourceFleetId].pop();

        targetIndex = _rosters[targetFleetId].length;
        _rosters[targetFleetId].push(movedUnit);
        _rosterHullModels[targetFleetId].push(movedHull);
        _rosterUnitIds[targetFleetId].push(movedUnitId);
        shipRepairCount[targetFleetId][targetIndex] = movedRepairCount;
        if (bindAtTarget) {
            isFirstPurchaseBoundShip[targetFleetId][targetIndex] = true;
        }
        emit ShipUnitTransferred(sourceFleetId, targetFleetId, movedHull, bindAtTarget);
    }

    /// @notice S-12d: Permanently removes a non-soulbound ship unit from `fleetId` (used by Shipyard dismantle).
    function removeShipUnit(uint256 fleetId, uint256 shipIndex) external returns (uint16 removedHull) {
        if (_lockedForCombat[fleetId]) revert RosterLockedForCombat(fleetId);
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        uint256 len = _rosters[fleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(fleetId, shipIndex, len);
        uint256 removedUnitId = _rosterUnitIds[fleetId][shipIndex];
        if (isUnitListed[removedUnitId]) revert ShipUnitListedForSale(removedUnitId);
        removedHull = _rosterHullModels[fleetId][shipIndex];
        if (removedHull == HULL_PIONEER) revert CannotSplitSoulboundShip(fleetId, removedHull);
        if (address(shipHullRegistry) != address(0)) {
            if (shipHullRegistry.getShipHull(removedHull).isSoulbound) {
                revert CannotSplitSoulboundShip(fleetId, removedHull);
            }
        }
        for (uint256 i = shipIndex; i + 1 < len; ++i) {
            _rosters[fleetId][i] = _rosters[fleetId][i + 1];
            _rosterHullModels[fleetId][i] = _rosterHullModels[fleetId][i + 1];
            _rosterUnitIds[fleetId][i] = _rosterUnitIds[fleetId][i + 1];
            isFirstPurchaseBoundShip[fleetId][i] = isFirstPurchaseBoundShip[fleetId][i + 1];
            shipRepairCount[fleetId][i] = shipRepairCount[fleetId][i + 1];
            shipScrapped[fleetId][i] = shipScrapped[fleetId][i + 1];
        }
        delete isFirstPurchaseBoundShip[fleetId][len - 1];
        delete shipRepairCount[fleetId][len - 1];
        delete shipScrapped[fleetId][len - 1];
        _rosters[fleetId].pop();
        _rosterHullModels[fleetId].pop();
        _rosterUnitIds[fleetId].pop();
        emit ShipUnitRemoved(fleetId, removedHull, shipIndex);
    }

    function getFleetRoster(uint256 fleetId) external view override returns (CombatMath.ShipUnit[] memory) {
        CombatMath.ShipUnit[] memory units = _rosters[fleetId];
        if (units.length == 0) revert EmptyRoster(fleetId);
        return units;
    }

    function getRosterLength(uint256 fleetId) external view returns (uint256) {
        return _rosters[fleetId].length;
    }

    /// @notice R-07: Updates a single ship's HP (e.g. after repair) when fleet is not combat-locked.
    function setShipHp(uint256 fleetId, uint256 shipIndex, uint256 newHp) external {
        if (_lockedForCombat[fleetId]) revert RosterLockedForCombat(fleetId);
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        uint256 len = _rosters[fleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(fleetId, shipIndex, len);
        uint256 maxHp = _rosters[fleetId][shipIndex].maxHp;
        _rosters[fleetId][shipIndex].hp = newHp > maxHp ? maxHp : newHp;
    }

    /// @notice S-06: Writes back post-battle residual HP for all ships in `fleetId` (callable by authorized combat module).
    function writeBackCombatHp(uint256 fleetId, uint256[] calldata newHps) external {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        uint256 len = _rosters[fleetId].length;
        if (newHps.length != len) revert InvalidShipIndex(fleetId, newHps.length, len);
        for (uint256 i = 0; i < len; ++i) {
            uint256 maxHp = _rosters[fleetId][i].maxHp;
            _rosters[fleetId][i].hp = newHps[i] > maxHp ? maxHp : newHps[i];
        }
    }

    /// @notice S-06/R-07: Returns true if the ship at `shipIndex` is crippled (HP <= 20% of maxHp).
    function isShipCrippled(uint256 fleetId, uint256 shipIndex) public view returns (bool) {
        uint256 len = _rosters[fleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(fleetId, shipIndex, len);
        if (shipScrapped[fleetId][shipIndex]) return true;
        CombatMath.ShipUnit storage u = _rosters[fleetId][shipIndex];
        if (u.maxHp == 0) return false;
        return u.hp * 100 <= u.maxHp * 20;
    }

    /// @notice S-06: Returns true if ANY ship in `fleetId`'s roster is crippled (HP <= 20% of maxHp).
    function hasCrippledShip(uint256 fleetId) external view returns (bool) {
        uint256 len = _rosters[fleetId].length;
        for (uint256 i = 0; i < len; ++i) {
            if (shipScrapped[fleetId][i]) return true;
            CombatMath.ShipUnit storage u = _rosters[fleetId][i];
            if (u.maxHp > 0 && u.hp * 100 <= u.maxHp * 20) {
                return true;
            }
        }
        return false;
    }

    /// @notice S-09g unified durability alias for `setShipHp`.
    function setShipDurability(uint256 fleetId, uint256 shipIndex, uint256 newDurability) external {
        if (_lockedForCombat[fleetId]) revert RosterLockedForCombat(fleetId);
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        uint256 len = _rosters[fleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(fleetId, shipIndex, len);
        uint256 maxDur = _rosters[fleetId][shipIndex].maxHp;
        _rosters[fleetId][shipIndex].hp = newDurability > maxDur ? maxDur : newDurability;
    }

    /// @notice S-09g unified durability wear for Transit, Mining, and Combat.
    ///         Deducts `ceil(maxDurability * wearBps / 10_000)` per ship; Pioneer hull (hullModelId == 0) is strictly exempt.
    function deductDurability(uint256 fleetId, uint256 wearBps, WearSource source)
        external
        returns (uint256 shipsAffected)
    {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        if (wearBps == 0) return 0;

        uint256 len = _rosters[fleetId].length;
        for (uint256 i = 0; i < len; ++i) {
            if (_rosterHullModels[fleetId][i] == HULL_PIONEER) {
                continue; // Pioneer exempt from durability wear
            }
            CombatMath.ShipUnit storage u = _rosters[fleetId][i];
            if (u.maxHp == 0) continue;
            uint256 loss = (u.maxHp * wearBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
            u.hp = u.hp > loss ? u.hp - loss : 0;
            shipsAffected += 1;
        }
        emit DurabilityDeducted(fleetId, source, wearBps, shipsAffected);
    }

    /// @notice S-10d: Owner updates parameterized transit & mining durability wear rates (0 disables wear).
    function setDurabilityWearRates(uint256 _transitUnitsPerPoint, uint256 _miningSecondsPerPoint) external onlyOwner {
        transitWearUnitsPerPoint = _transitUnitsPerPoint;
        miningWearSecondsPerPoint = _miningSecondsPerPoint;
        emit DurabilityWearRatesUpdated(_transitUnitsPerPoint, _miningSecondsPerPoint);
    }

    function computeTransitWearPoints(uint256 distance) public view returns (uint256) {
        if (transitWearUnitsPerPoint == 0) return 0;
        return distance / transitWearUnitsPerPoint;
    }

    function computeMiningWearPoints(uint256 elapsedSeconds) public view returns (uint256) {
        if (miningWearSecondsPerPoint == 0) return 0;
        return elapsedSeconds / miningWearSecondsPerPoint;
    }

    /// @notice S-10d: Deducts flat durability points from every non-Pioneer ship in `fleetId`.
    function deductDurabilityPoints(uint256 fleetId, uint256 points, WearSource source)
        public
        returns (uint256 shipsAffected)
    {
        if (msg.sender != owner() && msg.sender != address(fleetState) && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        if (points == 0) return 0;

        uint256 len = _rosters[fleetId].length;
        for (uint256 i = 0; i < len; ++i) {
            if (_rosterHullModels[fleetId][i] == HULL_PIONEER) {
                continue;
            }
            if (shipScrapped[fleetId][i]) continue;
            CombatMath.ShipUnit storage u = _rosters[fleetId][i];
            if (u.maxHp == 0) continue;
            u.hp = u.hp > points ? u.hp - points : 0;
            if (
                maxDurabilityDecayBps > 0 &&
                (source == WearSource.Transit || source == WearSource.Mining || source == WearSource.Explore) &&
                u.maxHp > 1
            ) {
                uint256 maxLoss = (points * maxDurabilityDecayBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
                u.maxHp = u.maxHp > maxLoss ? u.maxHp - maxLoss : 1;
                if (u.hp > u.maxHp) u.hp = u.maxHp;
                emit MaxDurabilityDepreciated(fleetId, i, source, u.maxHp);
            }
            shipsAffected += 1;
        }
        emit DurabilityPointsDeducted(fleetId, source, points, shipsAffected);
    }

    function applyTransitDurabilityWear(uint256 fleetId, uint256 distance)
        external
        returns (uint256 points, uint256 shipsAffected)
    {
        if (msg.sender != owner() && msg.sender != address(fleetState) && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        points = computeTransitWearPoints(distance);
        if (points > 0) {
            shipsAffected = deductDurabilityPoints(fleetId, points, WearSource.Transit);
        }
    }

    function applyMiningDurabilityWear(uint256 fleetId, uint256 elapsedSeconds)
        external
        returns (uint256 points, uint256 shipsAffected)
    {
        if (msg.sender != owner() && msg.sender != address(fleetState) && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        points = computeMiningWearPoints(elapsedSeconds);
        if (points > 0) {
            shipsAffected = deductDurabilityPoints(fleetId, points, WearSource.Mining);
        }
    }

    /// @notice S-11d: Owner updates max-durability depreciation rate, explore wear points, and forced-scrap repair cap.
    function setMaxDurabilityDepreciationParams(
        uint256 _maxDurabilityDecayBps,
        uint256 _exploreWearPoints,
        uint256 _maxRepairCount
    ) external onlyOwner {
        maxDurabilityDecayBps = _maxDurabilityDecayBps;
        exploreWearPoints = _exploreWearPoints;
        maxRepairCount = _maxRepairCount;
        emit MaxDurabilityDepreciationUpdated(_maxDurabilityDecayBps, _exploreWearPoints, _maxRepairCount);
    }

    /// @notice S-11d: Applies exploration durability wear & max-durability depreciation (Pioneer strictly exempt).
    function applyExploreDurabilityWear(uint256 fleetId)
        external
        returns (uint256 points, uint256 shipsAffected)
    {
        if (msg.sender != owner() && msg.sender != address(fleetState) && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        points = exploreWearPoints;
        if (points > 0) {
            shipsAffected = deductDurabilityPoints(fleetId, points, WearSource.Explore);
        }
    }

    /// @notice S-11d: Records a ship repair and force-scraps the ship when `shipRepairCount` reaches `maxRepairCount`.
    ///         Pioneer (`HULL_PIONEER`) is strictly exempt from repair count tracking and forced scrap.
    function recordShipRepair(uint256 fleetId, uint256 shipIndex)
        external
        returns (uint256 newCount, bool scrapped)
    {
        if (_lockedForCombat[fleetId]) revert RosterLockedForCombat(fleetId);
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedRosterCaller(msg.sender);
        }
        uint256 len = _rosters[fleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(fleetId, shipIndex, len);
        if (_rosterHullModels[fleetId][shipIndex] == HULL_PIONEER) {
            return (0, false);
        }
        if (shipScrapped[fleetId][shipIndex]) {
            revert ShipAlreadyScrapped(fleetId, shipIndex);
        }
        newCount = shipRepairCount[fleetId][shipIndex] + 1;
        shipRepairCount[fleetId][shipIndex] = newCount;
        unitRepairCount[_rosterUnitIds[fleetId][shipIndex]] = newCount;
        if (maxRepairCount > 0 && newCount >= maxRepairCount) {
            shipScrapped[fleetId][shipIndex] = true;
            _rosters[fleetId][shipIndex].hp = 0;
            _rosters[fleetId][shipIndex].maxHp = 0;
            scrapped = true;
            emit ShipForceScrapped(fleetId, shipIndex, newCount);
        }
    }

    /// @notice S-09g: Returns true if ship at `shipIndex` is crippled by durability (<=20%); Pioneer is exempt.
    function isDurabilityCrippled(uint256 fleetId, uint256 shipIndex) public view returns (bool) {
        uint256 len = _rosters[fleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(fleetId, shipIndex, len);
        if (_rosterHullModels[fleetId][shipIndex] == HULL_PIONEER) return false;
        CombatMath.ShipUnit storage u = _rosters[fleetId][shipIndex];
        if (u.maxHp == 0) return false;
        return u.hp * 100 <= u.maxHp * CRIPPLED_THRESHOLD_PCT;
    }

    /// @notice S-09g observable view for GameLens: unified durability snapshot across all ships in `fleetId`.
    function getFleetDurabilityStatus(uint256 fleetId)
        external
        view
        returns (
            ShipDurabilityStatus[] memory statuses,
            uint256 totalDurability,
            uint256 totalMaxDurability,
            uint256 crippledCount
        )
    {
        uint256 len = _rosters[fleetId].length;
        statuses = new ShipDurabilityStatus[](len);
        for (uint256 i = 0; i < len; ++i) {
            CombatMath.ShipUnit storage u = _rosters[fleetId][i];
            uint16 hullId = _rosterHullModels[fleetId][i];
            bool exempt = hullId == HULL_PIONEER;
            bool crippled = !exempt && u.maxHp > 0 && u.hp * 100 <= u.maxHp * CRIPPLED_THRESHOLD_PCT;
            statuses[i] = ShipDurabilityStatus({
                hullModelId: hullId,
                durability: u.hp,
                maxDurability: u.maxHp,
                crippled: crippled,
                pioneerExempt: exempt
            });
            totalDurability += u.hp;
            totalMaxDurability += u.maxHp;
            if (crippled) crippledCount += 1;
        }
    }

    function getShipUnitAndHull(uint256 fleetId, uint256 shipIndex)
        external
        view
        returns (CombatMath.ShipUnit memory unit, uint16 hullModelId)
    {
        uint256 len = _rosters[fleetId].length;
        if (shipIndex >= len) revert InvalidShipIndex(fleetId, shipIndex, len);
        unit = _rosters[fleetId][shipIndex];
        hullModelId = _rosterHullModels[fleetId][shipIndex];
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
