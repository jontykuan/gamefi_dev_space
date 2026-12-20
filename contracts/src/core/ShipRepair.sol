// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IFleetStateLockGuard} from "../interfaces/IPlanetDockingTypes.sol";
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

    // S-10c: Parameterized per-durability-point repair pricing (2 Silicon + 5 FUEL / point; 80% / 8折 at outer repair bay)
    uint256 public repairSiliconPerDurability = 2;
    uint256 public repairFuelPerDurability = 5e18;
    uint16 public repairBayDiscountBps = 8_000; // 80% (8折)

    // S-12g: Deep-space emergency repair (3x cost, max 25% missing durability restored) & Refuel Station tax (5%)
    uint256 public constant DEEP_SPACE_COST_MULTIPLIER_BPS = 30_000; // 3x cost
    uint256 public constant DEEP_SPACE_RECOVERY_BPS = 2_500; // only 25% of missing durability restored
    uint16 public refuelStationTaxBps = 500; // 5% service tax to planet owner

    // S-15d: Real fuel accounting for refuelAtStation (1:1 backed by FuelToken held in ShipRepair)
    mapping(uint256 => uint256) public fleetFuelTank;
    mapping(uint256 => uint256) public stationFuelReserve;
    mapping(uint256 => address) public stationFuelDepositor;
    error StationReserveOwnedByOther(uint256 planetId, address currentDepositor);

    error UnauthorizedFleetOwner(uint256 fleetId);
    error FleetInTransitCannotRepair(uint256 fleetId);
    error FleetMustBeDocked(uint256 fleetId);
    error NoRepairBayOnPlanet(uint256 planetId);
    error ShipAlreadyFullHp(uint256 fleetId, uint256 shipIndex);
    error InvalidRepairBayLevel(uint8 level);
    error InvalidRepairDiscountBps(uint16 discountBps);
    error ShipForcedScrapped(uint256 fleetId, uint256 shipIndex, uint256 repairCount, uint256 maxRepairs);
    error FleetMustBeUndockedForDeepSpaceRepair(uint256 fleetId);
    error ZeroRefuelAmount();
    error InsufficientFleetFuelTank(uint256 fleetId, uint256 available, uint256 requested);

    event RepairBayProviderUpdated(address indexed provider);
    event RepairUnitCostsUpdated(uint256 siliconPerDurability, uint256 fuelPerDurability, uint16 bayDiscountBps);
    event DeepSpaceEmergencyRepaired(
        uint256 indexed fleetId, uint256 indexed shipIndex, uint256 restoredPoints, uint256 fuelBurned, uint256 siliconUsed
    );
    event StationRefueled(
        uint256 indexed planetId, uint256 indexed fleetId, address indexed payer, uint256 fuelAmount, uint256 ownerTaxFuel
    );
    event StationFuelDeposited(uint256 indexed planetId, address indexed depositor, uint256 amount);
    event FleetFuelWithdrawn(uint256 indexed fleetId, address indexed recipient, uint256 amount);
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
        require(_mainPlanetId != 0, "invalid mainPlanetId");
        mainPlanetId = _mainPlanetId;
    }

    function setRepairUnitCosts(
        uint256 siliconPerDurability,
        uint256 fuelPerDurability,
        uint16 bayDiscountBps
    ) external onlyOwner {
        if (bayDiscountBps == 0 || bayDiscountBps > BPS_DENOMINATOR) {
            revert InvalidRepairDiscountBps(bayDiscountBps);
        }
        repairSiliconPerDurability = siliconPerDurability;
        repairFuelPerDurability = fuelPerDurability;
        repairBayDiscountBps = bayDiscountBps;
        emit RepairUnitCostsUpdated(siliconPerDurability, fuelPerDurability, bayDiscountBps);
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

        if (fleetRoster.shipScrapped(fleetId, shipIndex)) {
            revert ShipForcedScrapped(
                fleetId, shipIndex, fleetRoster.shipRepairCount(fleetId, shipIndex), fleetRoster.maxRepairCount()
            );
        }
        (CombatMath.ShipUnit memory unit,) = fleetRoster.getShipUnitAndHull(fleetId, shipIndex);
        if (unit.hp >= unit.maxHp) revert ShipAlreadyFullHp(fleetId, shipIndex);

        (uint16 tierFeeBps,) = getTierParams(bayLevel);
        uint16 effCostBps = isMainFree ? uint16(BPS_DENOMINATOR) : repairBayDiscountBps;
        q.bayLevel = bayLevel;
        q.materialCostBps = effCostBps;
        q.isCrippled = unit.hp * 100 <= unit.maxHp * 20;

        uint256 missingDurability = unit.maxHp - unit.hp;
        uint256 rawFuel = missingDurability * repairFuelPerDurability;
        uint256 rawSilicon = missingDurability * repairSiliconPerDurability;
        q.fuelBurn = _ceilDiv(rawFuel * effCostBps, BPS_DENOMINATOR);
        q.siliconCost = _ceilDiv(rawSilicon * effCostBps, BPS_DENOMINATOR);
        q.hexSteelCost = 0;
        q.aetheriumCost = 0;

        bool ownerOwnShip = !isMainFree && planets.ownerOf(planetId) == info.owner;
        q.bayFeeBps = (isMainFree || ownerOwnShip) ? 0 : tierFeeBps;
        q.bayFeeFuel = (q.fuelBurn > 0 && q.bayFeeBps > 0) ? _ceilDiv(q.fuelBurn * q.bayFeeBps, BPS_DENOMINATOR) : 0;
    }

    /// @notice Repairs `shipIndex` of `fleetId` back to full `maxHp`.
    function repairShip(uint256 fleetId, uint256 shipIndex) external returns (RepairQuote memory q) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.state == IFleetState.FleetState.InTransit) revert FleetInTransitCannotRepair(fleetId);
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);

        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetMustBeDocked(fleetId);

        q = quoteRepair(fleetId, shipIndex);

        // Burn protocol FUEL + discounted materials (bound-first)
        if (q.fuelBurn > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, q.fuelBurn);
        if (q.siliconCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SILICON, q.siliconCost);
        if (q.hexSteelCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_HEX_STEEL, q.hexSteelCost);
        if (q.aetheriumCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_AETHERIUM, q.aetheriumCost);

        // S-19: Outer planet bay fee accepts bound FUEL first (burned, never transferred to owner), then unbound transfer
        if (q.bayFeeFuel > 0) {
            address planetOwner = planets.ownerOf(planetId);
            uint256 boundBal = cargoLedger.getBoundBalance(msg.sender, ASSET_FUEL);
            uint256 usedBound = boundBal < q.bayFeeFuel ? boundBal : q.bayFeeFuel;
            if (usedBound > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, usedBound);
            uint256 usedUnbound = q.bayFeeFuel - usedBound;
            if (usedUnbound > 0) {
                if (planets.isBoundPlanet(planetId)) {
                    fuelToken.burnFrom(msg.sender, usedUnbound);
                    cargoLedger.creditBound(planetOwner, ASSET_FUEL, usedUnbound);
                } else {
                    fuelToken.transferFrom(msg.sender, planetOwner, usedUnbound);
                }
            }
        }

        (CombatMath.ShipUnit memory unit,) = fleetRoster.getShipUnitAndHull(fleetId, shipIndex);
        (, bool scrapped) = fleetRoster.recordShipRepair(fleetId, shipIndex);
        if (!scrapped) {
            fleetRoster.setShipHp(fleetId, shipIndex, unit.maxHp);
        }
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

    /// @notice S-12g: Deep-space emergency repair — extremely poor efficiency (3x unit cost, max 25% missing durability restored).
    function deepSpaceEmergencyRepair(uint256 fleetId, uint256 shipIndex)
        external
        returns (uint256 restoredPoints, uint256 fuelBurned, uint256 siliconUsed)
    {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.state == IFleetState.FleetState.InTransit) revert FleetInTransitCannotRepair(fleetId);
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        if (info.dockedPlanetId != 0) revert FleetMustBeUndockedForDeepSpaceRepair(fleetId);

        if (fleetRoster.shipScrapped(fleetId, shipIndex)) {
            revert ShipForcedScrapped(
                fleetId, shipIndex, fleetRoster.shipRepairCount(fleetId, shipIndex), fleetRoster.maxRepairCount()
            );
        }
        (CombatMath.ShipUnit memory unit,) = fleetRoster.getShipUnitAndHull(fleetId, shipIndex);
        if (unit.hp >= unit.maxHp) revert ShipAlreadyFullHp(fleetId, shipIndex);

        uint256 missing = unit.maxHp - unit.hp;
        restoredPoints = (missing * DEEP_SPACE_RECOVERY_BPS) / BPS_DENOMINATOR;
        if (restoredPoints == 0) restoredPoints = 1;

        fuelBurned = (restoredPoints * repairFuelPerDurability * DEEP_SPACE_COST_MULTIPLIER_BPS) / BPS_DENOMINATOR;
        siliconUsed = (restoredPoints * repairSiliconPerDurability * DEEP_SPACE_COST_MULTIPLIER_BPS) / BPS_DENOMINATOR;

        if (fuelBurned > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, fuelBurned);
        if (siliconUsed > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SILICON, siliconUsed);

        (, bool scrapped) = fleetRoster.recordShipRepair(fleetId, shipIndex);
        if (!scrapped) {
            fleetRoster.setShipHp(fleetId, shipIndex, unit.hp + restoredPoints);
        }
        fleetState.touchAction(fleetId);
        emit DeepSpaceEmergencyRepaired(fleetId, shipIndex, restoredPoints, fuelBurned, siliconUsed);
    }

    /// @notice S-15d: Planet operators can pre-stock a planet's refuel station reserve with real FUEL.
    function depositStationFuel(uint256 planetId, uint256 amount) external {
        if (amount == 0) revert ZeroRefuelAmount();
        if (stationFuelReserve[planetId] > 0 && stationFuelDepositor[planetId] != msg.sender) {
            revert StationReserveOwnedByOther(planetId, stationFuelDepositor[planetId]);
        }
        stationFuelDepositor[planetId] = msg.sender;
        fuelToken.transferFrom(msg.sender, address(this), amount);
        stationFuelReserve[planetId] += amount;
        emit StationFuelDeposited(planetId, msg.sender, amount);
    }

    /// @notice S-12g / S-15d: Refuel Station service at a planet with a Repair Bay.
    ///         Actually delivers `fuelAmount` into `fleetFuelTank[fleetId]` (backed 1:1 by FuelToken in this contract):
    ///         - If `stationFuelReserve[planetId] >= fuelAmount`, dispenses from station reserve and pays principal + tax to `planetOwner`.
    ///         - Otherwise, escrows `fuelAmount` from caller into `fleetFuelTank[fleetId]` and pays service tax to `planetOwner`.
    function refuelAtStation(uint256 fleetId, uint256 fuelAmount) external returns (uint256 ownerTaxFuel) {
        if (fuelAmount == 0) revert ZeroRefuelAmount();
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetMustBeDocked(fleetId);

        (uint8 bayLevel, bool isMainFree) = _effectiveBayLevel(planetId);
        if (bayLevel == 0) revert NoRepairBayOnPlanet(planetId);

        address planetOwner = planets.ownerOf(planetId);
        if (!isMainFree && planetOwner != msg.sender) {
            ownerTaxFuel = refuelStationTaxBps > 0 ? _ceilDiv(fuelAmount * refuelStationTaxBps, BPS_DENOMINATOR) : 0;
        }

        if (stationFuelReserve[planetId] >= fuelAmount) {
            address depositor = stationFuelDepositor[planetId];
            stationFuelReserve[planetId] -= fuelAmount;
            if (stationFuelReserve[planetId] == 0) {
                delete stationFuelDepositor[planetId];
            }
            fleetFuelTank[fleetId] += fuelAmount;
            if (depositor != address(0) && depositor != msg.sender) {
                fuelToken.transferFrom(msg.sender, depositor, fuelAmount);
            }
            if (ownerTaxFuel > 0) {
                if (planets.isBoundPlanet(planetId)) {
                    fuelToken.burnFrom(msg.sender, ownerTaxFuel);
                    cargoLedger.creditBound(planetOwner, ASSET_FUEL, ownerTaxFuel);
                } else {
                    fuelToken.transferFrom(msg.sender, planetOwner, ownerTaxFuel);
                }
            }
        } else {
            fuelToken.transferFrom(msg.sender, address(this), fuelAmount);
            fleetFuelTank[fleetId] += fuelAmount;
            if (ownerTaxFuel > 0) {
                if (planets.isBoundPlanet(planetId)) {
                    fuelToken.burnFrom(msg.sender, ownerTaxFuel);
                    cargoLedger.creditBound(planetOwner, ASSET_FUEL, ownerTaxFuel);
                } else {
                    fuelToken.transferFrom(msg.sender, planetOwner, ownerTaxFuel);
                }
            }
        }

        fleetState.touchAction(fleetId);
        emit StationRefueled(planetId, fleetId, msg.sender, fuelAmount, ownerTaxFuel);
    }

    /// @notice S-15d: Fleet owner can withdraw unused fuel from `fleetFuelTank[fleetId]` back to their wallet while docked.
    function withdrawFleetFuel(uint256 fleetId, uint256 amount) external {
        if (amount == 0) revert ZeroRefuelAmount();
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.dockedPlanetId == 0) revert FleetMustBeDocked(fleetId);
        uint256 avail = fleetFuelTank[fleetId];
        if (avail < amount) revert InsufficientFleetFuelTank(fleetId, avail, amount);
        fleetFuelTank[fleetId] = avail - amount;
        fuelToken.transfer(msg.sender, amount);
        emit FleetFuelWithdrawn(fleetId, msg.sender, amount);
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
