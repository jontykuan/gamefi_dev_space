// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IRepairBayProvider} from "../interfaces/IRepairBayProvider.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {FleetRoster} from "./FleetRoster.sol";
import {CargoLedger} from "./CargoLedger.sol";
import {FuelToken} from "./FuelToken.sol";
import {PlanetNFT} from "../world/PlanetNFT.sol";

/// @title ShipRepair
/// @notice R-07 Ship repair sink decoupled via `IRepairBayProvider.getRepairBayLevel(planetId)`.
///         - Main planet (`mainPlanetId = 1`) provides a free Lv.1 repair bay (0% owner fee, 100% material cost).
///         - Outer planet Repair Bay Lv.1-3 uses PROTOCOL-FIXED bay fee & material discount tiers
///           (planet owners CANNOT set custom repair fee rates):
///           * Lv.1: 5% bay fee, 100% material cost
///           * Lv.2: 10% bay fee, 85% material cost
///           * Lv.3: 15% bay fee, 75% material cost
///         - Supports light damage repair (HP > 20%) and crippled rebuild (HP <= 20%);
///           Pioneer (`hullModelId == 0`) is strictly exempt from Aetherium Crystal (ID 6) on crippled rebuild.
contract ShipRepair is Ownable {
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint16 public constant HULL_PIONEER = 0;

    uint16 public constant ASSET_FUEL = 0;
    uint16 public constant RES_SILICON = 1;
    uint16 public constant RES_HEX_STEEL = 4;
    uint16 public constant RES_AETHERIUM = 6;

    // Protocol-fixed light damage base costs (scaled linearly by missing HP ratio)
    uint256 public constant LIGHT_BASE_FUEL = 30e18;
    uint256 public constant LIGHT_BASE_SILICON = 20;
    uint256 public constant LIGHT_BASE_HEX_STEEL = 10;

    // Protocol-fixed crippled rebuild base costs (HP <= 20%)
    uint256 public constant CRIPPLED_BASE_FUEL = 60e18;
    uint256 public constant CRIPPLED_BASE_SILICON = 40;
    uint256 public constant CRIPPLED_BASE_HEX_STEEL = 20;
    uint256 public constant CRIPPLED_BASE_AETHERIUM = 4;

    struct RepairQuote {
        uint8 bayLevel;
        bool isCrippled;
        uint16 bayFeeBps;
        uint16 materialCostBps;
        uint256 fuelBurn;
        uint256 bayFeeFuel;
        uint256 siliconCost;
        uint256 hexSteelCost;
        uint256 aetheriumCost;
    }

    IFleetState public immutable fleetState;
    FleetRoster public immutable fleetRoster;
    CargoLedger public immutable cargoLedger;
    FuelToken public immutable fuelToken;
    PlanetNFT public immutable planets;

    IRepairBayProvider public repairBayProvider;
    uint256 public mainPlanetId = 1;

    error UnauthorizedFleetOwner(uint256 fleetId);
    error FleetInTransitCannotRepair(uint256 fleetId);
    error FleetMustBeDocked(uint256 fleetId);
    error NoRepairBayOnPlanet(uint256 planetId);
    error ShipAlreadyFullHp(uint256 fleetId, uint256 shipIndex);
    error InvalidRepairBayLevel(uint8 level);

    event RepairBayProviderUpdated(address indexed provider);
    event ShipRepaired(
        uint256 indexed fleetId,
        uint256 indexed shipIndex,
        uint256 indexed planetId,
        uint8 bayLevel,
        bool wasCrippled,
        uint256 fuelBurned,
        uint256 bayFeePaid,
        uint256 siliconUsed,
        uint256 hexSteelUsed,
        uint256 aetheriumUsed
    );

    constructor(
        address _fleetState,
        address _fleetRoster,
        address _cargoLedger,
        address _fuelToken,
        address _planets
    ) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        fleetRoster = FleetRoster(_fleetRoster);
        cargoLedger = CargoLedger(_cargoLedger);
        fuelToken = FuelToken(_fuelToken);
        planets = PlanetNFT(_planets);
    }

    function setRepairBayProvider(address _provider) external onlyOwner {
        repairBayProvider = IRepairBayProvider(_provider);
        emit RepairBayProviderUpdated(_provider);
    }

    function setMainPlanetId(uint256 _mainPlanetId) external onlyOwner {
        mainPlanetId = _mainPlanetId;
    }

    /// @notice Protocol-fixed repair bay fee & material cost multiplier by level (no planet owner override).
    function getTierParams(uint8 bayLevel) public pure returns (uint16 feeBps, uint16 materialCostBps) {
        if (bayLevel == 1) return (500, 10_000); // 5% fee, 100% materials
        if (bayLevel == 2) return (1_000, 8_500); // 10% fee, 85% materials
        if (bayLevel == 3) return (1_500, 7_500); // 15% fee, 75% materials
        revert InvalidRepairBayLevel(bayLevel);
    }

    /// @notice Pure quote view for repairing `shipIndex` in `fleetId` at its currently docked planet.
    function quoteRepair(uint256 fleetId, uint256 shipIndex) public view returns (RepairQuote memory q) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.state == IFleetState.FleetState.InTransit) revert FleetInTransitCannotRepair(fleetId);
        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetMustBeDocked(fleetId);

        (uint8 bayLevel, bool isMainFree) = _effectiveBayLevel(planetId);
        if (bayLevel == 0) revert NoRepairBayOnPlanet(planetId);

        (CombatMath.ShipUnit memory unit, uint16 hullModelId) = fleetRoster.getShipUnitAndHull(fleetId, shipIndex);
        if (unit.hp >= unit.maxHp) revert ShipAlreadyFullHp(fleetId, shipIndex);

        (uint16 tierFeeBps, uint16 matBps) = getTierParams(bayLevel);
        q.bayLevel = bayLevel;
        q.materialCostBps = matBps;
        q.isCrippled = unit.hp * 100 <= unit.maxHp * 20;

        if (q.isCrippled) {
            q.fuelBurn = CRIPPLED_BASE_FUEL;
            q.siliconCost = _ceilDiv(CRIPPLED_BASE_SILICON * matBps, BPS_DENOMINATOR);
            q.hexSteelCost = _ceilDiv(CRIPPLED_BASE_HEX_STEEL * matBps, BPS_DENOMINATOR);
            q.aetheriumCost = hullModelId == HULL_PIONEER ? 0 : _ceilDiv(CRIPPLED_BASE_AETHERIUM * matBps, BPS_DENOMINATOR);
        } else {
            uint256 dmgBps = ((unit.maxHp - unit.hp) * BPS_DENOMINATOR) / unit.maxHp;
            q.fuelBurn = _ceilDiv(LIGHT_BASE_FUEL * dmgBps, BPS_DENOMINATOR);
            uint256 rawSil = _ceilDiv(LIGHT_BASE_SILICON * dmgBps, BPS_DENOMINATOR);
            uint256 rawHex = _ceilDiv(LIGHT_BASE_HEX_STEEL * dmgBps, BPS_DENOMINATOR);
            q.siliconCost = rawSil == 0 ? 0 : _ceilDiv(rawSil * matBps, BPS_DENOMINATOR);
            q.hexSteelCost = rawHex == 0 ? 0 : _ceilDiv(rawHex * matBps, BPS_DENOMINATOR);
            q.aetheriumCost = 0;
        }

        bool ownerOwnShip = !isMainFree && planets.ownerOf(planetId) == info.owner;
        q.bayFeeBps = (isMainFree || ownerOwnShip) ? 0 : tierFeeBps;
        q.bayFeeFuel = (q.fuelBurn * q.bayFeeBps) / BPS_DENOMINATOR;
    }

    /// @notice Repairs `shipIndex` of `fleetId` back to full `maxHp`.
    function repairShip(uint256 fleetId, uint256 shipIndex) external returns (RepairQuote memory q) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.state == IFleetState.FleetState.InTransit) revert FleetInTransitCannotRepair(fleetId);

        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetMustBeDocked(fleetId);

        q = quoteRepair(fleetId, shipIndex);

        // Burn protocol FUEL + discounted materials (bound-first)
        if (q.fuelBurn > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, q.fuelBurn);
        if (q.siliconCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SILICON, q.siliconCost);
        if (q.hexSteelCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_HEX_STEEL, q.hexSteelCost);
        if (q.aetheriumCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_AETHERIUM, q.aetheriumCost);

        // Outer planet fixed bay fee paid to planet owner in tradable FUEL
        if (q.bayFeeFuel > 0) {
            address planetOwner = planets.ownerOf(planetId);
            fuelToken.transferFrom(msg.sender, planetOwner, q.bayFeeFuel);
        }

        (CombatMath.ShipUnit memory unit,) = fleetRoster.getShipUnitAndHull(fleetId, shipIndex);
        fleetRoster.setShipHp(fleetId, shipIndex, unit.maxHp);
        fleetState.touchAction(fleetId);

        emit ShipRepaired(
            fleetId,
            shipIndex,
            planetId,
            q.bayLevel,
            q.isCrippled,
            q.fuelBurn,
            q.bayFeeFuel,
            q.siliconCost,
            q.hexSteelCost,
            q.aetheriumCost
        );
    }

    function _effectiveBayLevel(uint256 planetId) internal view returns (uint8 bayLevel, bool isMainFree) {
        if (planetId == mainPlanetId) {
            return (1, true);
        }
        if (address(repairBayProvider) == address(0)) {
            return (0, false);
        }
        bayLevel = repairBayProvider.getRepairBayLevel(planetId);
        isMainFree = false;
    }

    function _ceilDiv(uint256 a, uint256 b) internal pure returns (uint256) {
        return a == 0 ? 0 : (a - 1) / b + 1;
    }
}
