// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IRepairBayProvider} from "../interfaces/IRepairBayProvider.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {GameConfig} from "./GameConfig.sol";
import {ShipHullRegistry} from "./ShipHullRegistry.sol";
import {FleetRoster} from "./FleetRoster.sol";
import {CargoLedger} from "./CargoLedger.sol";

/// @title Shipyard
/// @notice S-04a T1 warship construction & fleet merging entry point (`hullModelId` 101/201/301).
///         - Requires the target fleet to be docked at the main planet OR an outer planet with a Repair Bay
///           (checked via decoupled `IRepairBayProvider` interface).
///         - Consumes 150 FUEL (`GameConfig.fleetBuildFuelCost`) + v5.8 Table 3 mineral materials
///           (bound assets accepted first via `CargoLedger.consumeAssetBoundFirst`).
///         - Appends the constructed `ShipUnit` to `FleetRoster` (enforcing `GameConfig.MAX_ROSTER_SIZE = 10`),
///           dynamically expanding fleet cargo weight capacity while keeping lootable resource types hard-locked at 16.
contract Shipyard is Ownable {
    uint16 public constant HULL_ASSAULT_T1 = 101;
    uint16 public constant HULL_SHIELD_T1 = 201;
    uint16 public constant HULL_DISRUPTOR_T1 = 301;

    uint16 public constant ASSET_FUEL = 0;
    uint16 public constant RES_SILICON = 1;
    uint16 public constant RES_CRYSTAL = 2;
    uint16 public constant RES_HEX_STEEL = 4;

    struct ShipBuildCost {
        uint256 fuelCost; // 0 => read GameConfig.fleetBuildFuelCost (default 150e18)
        uint256 siliconCost;
        uint256 hexSteelCost;
        uint256 crystalCost;
        bool buildable;
    }

    IFleetState public immutable fleetState;
    ShipHullRegistry public immutable shipHullRegistry;
    FleetRoster public immutable fleetRoster;
    CargoLedger public immutable cargoLedger;
    GameConfig public immutable gameConfig;

    IRepairBayProvider public repairBayProvider;
    uint256 public mainPlanetId = 1;

    mapping(uint16 => ShipBuildCost) private _buildCosts;

    error UnauthorizedFleetOwner(uint256 fleetId);
    error FleetMustBeDocked(uint256 fleetId);
    error PlanetLacksRepairBay(uint256 planetId);
    error HullNotBuildableInShipyard(uint16 hullModelId);
    error HullModelDisabled(uint16 hullModelId);
    error RosterCapacityReached(uint256 fleetId, uint256 currentLength, uint256 maxRosterSize);

    event RepairBayProviderUpdated(address indexed provider);
    event MainPlanetIdUpdated(uint256 indexed mainPlanetId);
    event ShipBuildCostUpdated(
        uint16 indexed hullModelId,
        uint256 fuelCost,
        uint256 siliconCost,
        uint256 hexSteelCost,
        uint256 crystalCost,
        bool buildable
    );
    event ShipBuiltAndMerged(
        uint256 indexed fleetId,
        address indexed owner,
        uint256 indexed planetId,
        uint16 hullModelId,
        uint256 newRosterLength,
        uint256 newTotalCargoCapacity
    );

    constructor(
        address _fleetState,
        address _shipHullRegistry,
        address _fleetRoster,
        address _cargoLedger,
        address _gameConfig
    ) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        shipHullRegistry = ShipHullRegistry(_shipHullRegistry);
        fleetRoster = FleetRoster(_fleetRoster);
        cargoLedger = CargoLedger(_cargoLedger);
        gameConfig = GameConfig(_gameConfig);

        // Finalized v5.8 Table 3 T1 warship build costs (150 FUEL + Table 3 minerals)
        _setBuildCost(HULL_ASSAULT_T1, 150e18, 60, 30, 15, true);
        _setBuildCost(HULL_SHIELD_T1, 150e18, 80, 40, 10, true);
        _setBuildCost(HULL_DISRUPTOR_T1, 150e18, 50, 25, 25, true);
    }

    function setRepairBayProvider(address _provider) external onlyOwner {
        repairBayProvider = IRepairBayProvider(_provider);
        emit RepairBayProviderUpdated(_provider);
    }

    function setMainPlanetId(uint256 _mainPlanetId) external onlyOwner {
        mainPlanetId = _mainPlanetId;
        emit MainPlanetIdUpdated(_mainPlanetId);
    }

    function setShipBuildCost(
        uint16 hullModelId,
        uint256 fuelCost,
        uint256 siliconCost,
        uint256 hexSteelCost,
        uint256 crystalCost,
        bool buildable
    ) external onlyOwner {
        _setBuildCost(hullModelId, fuelCost, siliconCost, hexSteelCost, crystalCost, buildable);
    }

    function getShipBuildCost(uint16 hullModelId) external view returns (ShipBuildCost memory) {
        return _buildCosts[hullModelId];
    }

    /// @notice Builds a T1 warship (`101`/`201`/`301`) and merges it into `fleetId`'s `FleetRoster`.
    ///         - Must be docked at `mainPlanetId` or an outer planet with `repairBayProvider.hasRepairBay(planetId)`.
    ///         - Consumes FUEL + Table 3 minerals (bound assets accepted first).
    ///         - If `fleetId` has an existing hull registered in `CargoLedger` and an empty roster (e.g. starter Pioneer),
    ///           seeds that existing hull first so the Pioneer + new warship both count toward roster & cargo capacity.
    function buildShip(uint256 fleetId, uint16 hullModelId)
        external
        returns (uint256 newRosterLength, uint256 newTotalCargoCapacity)
    {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetMustBeDocked(fleetId);

        if (planetId != mainPlanetId) {
            bool hasBay = address(repairBayProvider) != address(0) && repairBayProvider.hasRepairBay(planetId);
            if (!hasBay) revert PlanetLacksRepairBay(planetId);
        }

        ShipBuildCost memory cost = _buildCosts[hullModelId];
        if (!cost.buildable) revert HullNotBuildableInShipyard(hullModelId);

        ShipHullRegistry.ShipHull memory hull = shipHullRegistry.getShipHull(hullModelId);
        if (!hull.enabled) revert HullModelDisabled(hullModelId);
        if (hull.isSoulbound) revert HullNotBuildableInShipyard(hullModelId);

        bool shouldSeedExisting = _checkRosterCap(fleetId);
        _consumeBuildCost(msg.sender, cost);
        _appendBuiltShips(fleetId, hullModelId, hull, shouldSeedExisting);

        fleetState.touchAction(fleetId);

        newRosterLength = fleetRoster.getRosterLength(fleetId);
        newTotalCargoCapacity = fleetRoster.getTotalCargoCapacity(fleetId);

        emit ShipBuiltAndMerged(fleetId, msg.sender, planetId, hullModelId, newRosterLength, newTotalCargoCapacity);
    }

    function _checkRosterCap(uint256 fleetId) internal view returns (bool shouldSeedExisting) {
        uint256 curLen = fleetRoster.getRosterLength(fleetId);
        shouldSeedExisting = curLen == 0 && cargoLedger.hasFleetHullModel(fleetId);
        uint256 neededSlots = shouldSeedExisting ? 2 : 1;
        uint256 cap = fleetRoster.maxRosterSize();
        if (curLen + neededSlots > cap) {
            revert RosterCapacityReached(fleetId, curLen, cap);
        }
    }

    function _consumeBuildCost(address payer, ShipBuildCost memory cost) internal {
        uint256 fuelNeeded = cost.fuelCost != 0 ? cost.fuelCost : gameConfig.getConfig().fleetBuildFuelCost;
        if (fuelNeeded > 0) cargoLedger.consumeAssetBoundFirst(payer, ASSET_FUEL, fuelNeeded);
        if (cost.siliconCost > 0) cargoLedger.consumeAssetBoundFirst(payer, RES_SILICON, cost.siliconCost);
        if (cost.hexSteelCost > 0) cargoLedger.consumeAssetBoundFirst(payer, RES_HEX_STEEL, cost.hexSteelCost);
        if (cost.crystalCost > 0) cargoLedger.consumeAssetBoundFirst(payer, RES_CRYSTAL, cost.crystalCost);
    }

    function _appendBuiltShips(
        uint256 fleetId,
        uint16 hullModelId,
        ShipHullRegistry.ShipHull memory hull,
        bool shouldSeedExisting
    ) internal {
        if (shouldSeedExisting) {
            uint16 existingHullId = cargoLedger.fleetHullModel(fleetId);
            fleetRoster.appendShipUnit(fleetId, existingHullId, _toShipUnit(shipHullRegistry.getShipHull(existingHullId)));
        }
        fleetRoster.appendShipUnit(fleetId, hullModelId, _toShipUnit(hull));
    }

    function _toShipUnit(ShipHullRegistry.ShipHull memory h) internal pure returns (CombatMath.ShipUnit memory) {
        return CombatMath.ShipUnit({
            shipClass: h.shipClass,
            hp: h.hp,
            maxHp: h.hp,
            attack: h.attack,
            shield: h.shield
        });
    }

    function _setBuildCost(
        uint16 hullModelId,
        uint256 fuelCost,
        uint256 siliconCost,
        uint256 hexSteelCost,
        uint256 crystalCost,
        bool buildable
    ) internal {
        _buildCosts[hullModelId] = ShipBuildCost({
            fuelCost: fuelCost,
            siliconCost: siliconCost,
            hexSteelCost: hexSteelCost,
            crystalCost: crystalCost,
            buildable: buildable
        });
        emit ShipBuildCostUpdated(hullModelId, fuelCost, siliconCost, hexSteelCost, crystalCost, buildable);
    }
}
