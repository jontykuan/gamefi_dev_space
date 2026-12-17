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
import {FuelToken} from "./FuelToken.sol";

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

    struct ShipListing {
        address seller;
        uint256 sellerFleetId;
        uint256 shipIndex;
        uint16 hullModelId;
        uint256 planetId;
        uint256 priceFuel;
        bool active;
    }

    struct ProShipyard {
        bool built;
        address operator;
        uint64 paidUntil;
    }

    IFleetState public immutable fleetState;
    ShipHullRegistry public immutable shipHullRegistry;
    FleetRoster public immutable fleetRoster;
    CargoLedger public immutable cargoLedger;
    GameConfig public immutable gameConfig;

    IRepairBayProvider public repairBayProvider;
    uint256 public mainPlanetId = 1;

    mapping(uint16 => ShipBuildCost) private _buildCosts;

    // S-11g: Universal low ship-trade tax (2%-5%, default 3%; main planet NEVER charged 70%)
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant MIN_SHIP_TRADE_TAX_BPS = 200; // 2%
    uint256 public constant MAX_SHIP_TRADE_TAX_BPS = 500; // 5%
    uint256 public shipTradeTaxBps = 300; // 3% default
    FuelToken public fuelToken;
    uint256 public nextShipListingId = 1;
    mapping(uint256 => ShipListing) public shipListings;
    mapping(address => bool) public hasPurchasedShip;

    // S-11g: Pro Shipyard Facility (high sunk cost + daily maintenance -> 30%-40% mass-production discount, default 35%)
    uint256 public constant MIN_PRO_DISCOUNT_BPS = 3_000; // 30%
    uint256 public constant MAX_PRO_DISCOUNT_BPS = 4_000; // 40%
    uint256 public proShipyardDiscountBps = 3_500; // 35% cheaper than retail
    uint256 public proBuildFuelCost = 2_000e18;
    uint256 public proBuildSiliconCost = 500;
    uint256 public proBuildHexSteelCost = 250;
    uint256 public proBuildCrystalCost = 100;
    uint256 public proMaintFuelPerDay = 100e18;
    uint256 public proMaintSiliconPerDay = 50;
    mapping(uint256 => ProShipyard) public proShipyards;

    error UnauthorizedFleetOwner(uint256 fleetId);
    error FleetMustBeDocked(uint256 fleetId);
    error PlanetLacksRepairBay(uint256 planetId);
    error HullNotBuildableInShipyard(uint16 hullModelId);
    error HullModelDisabled(uint16 hullModelId);
    error RosterCapacityReached(uint256 fleetId, uint256 currentLength, uint256 maxRosterSize);
    error InvalidShipTradeTaxBps(uint256 bps);
    error InvalidProDiscountBps(uint256 bps);
    error FuelTokenNotConfigured();
    error InvalidListingPrice();
    error ListingNotActive(uint256 listingId);
    error NotListingSeller(uint256 listingId);
    error BuyerNotAtListingPlanet(uint256 expectedPlanetId, uint256 actualPlanetId);
    error FirstPurchaseShipNonTransferable(uint256 fleetId, uint256 shipIndex);
    error ProShipyardAlreadyBuilt(uint256 planetId);
    error ProShipyardNotBuilt(uint256 planetId);
    error InvalidMaintenanceDays();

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
    event ShipTradeTaxUpdated(uint256 newTaxBps);
    event ProShipyardDiscountUpdated(uint256 newDiscountBps);
    event ProShipyardBuilt(uint256 indexed planetId, address indexed operator, uint64 paidUntil);
    event ProShipyardMaintained(uint256 indexed planetId, address indexed payer, uint256 numDays, uint64 newPaidUntil);
    event ShipListedForSale(
        uint256 indexed listingId,
        address indexed seller,
        uint256 indexed planetId,
        uint256 sellerFleetId,
        uint256 shipIndex,
        uint16 hullModelId,
        uint256 priceFuel
    );
    event ShipListingCancelled(uint256 indexed listingId);
    event ShipSold(
        uint256 indexed listingId,
        address indexed seller,
        address indexed buyer,
        uint256 planetId,
        uint16 hullModelId,
        uint256 priceFuel,
        uint256 taxBurned,
        bool boundAsFirstPurchase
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
        _consumeEffectiveBuildCost(msg.sender, planetId, hullModelId);
        _appendBuiltShips(fleetId, hullModelId, hull, shouldSeedExisting);

        fleetState.touchAction(fleetId);

        newRosterLength = fleetRoster.getRosterLength(fleetId);
        newTotalCargoCapacity = fleetRoster.getTotalCargoCapacity(fleetId);

        emit ShipBuiltAndMerged(fleetId, msg.sender, planetId, hullModelId, newRosterLength, newTotalCargoCapacity);
    }

    function setFuelToken(address _fuelToken) external onlyOwner {
        fuelToken = FuelToken(_fuelToken);
    }

    function setShipTradeTaxBps(uint256 newTaxBps) external onlyOwner {
        if (newTaxBps < MIN_SHIP_TRADE_TAX_BPS || newTaxBps > MAX_SHIP_TRADE_TAX_BPS) {
            revert InvalidShipTradeTaxBps(newTaxBps);
        }
        shipTradeTaxBps = newTaxBps;
        emit ShipTradeTaxUpdated(newTaxBps);
    }

    function setProShipyardDiscountBps(uint256 newDiscountBps) external onlyOwner {
        if (newDiscountBps < MIN_PRO_DISCOUNT_BPS || newDiscountBps > MAX_PRO_DISCOUNT_BPS) {
            revert InvalidProDiscountBps(newDiscountBps);
        }
        proShipyardDiscountBps = newDiscountBps;
        emit ProShipyardDiscountUpdated(newDiscountBps);
    }

    /// @notice S-11g: Builds a Pro Shipyard Facility on `planetId` (high sunk cost + 1d initial maintenance).
    function buildProShipyard(uint256 planetId) external {
        if (proShipyards[planetId].built) revert ProShipyardAlreadyBuilt(planetId);
        if (proBuildFuelCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, proBuildFuelCost);
        if (proBuildSiliconCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SILICON, proBuildSiliconCost);
        if (proBuildHexSteelCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_HEX_STEEL, proBuildHexSteelCost);
        if (proBuildCrystalCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_CRYSTAL, proBuildCrystalCost);

        uint64 paidUntil = uint64(block.timestamp + 1 days);
        proShipyards[planetId] = ProShipyard({built: true, operator: msg.sender, paidUntil: paidUntil});
        emit ProShipyardBuilt(planetId, msg.sender, paidUntil);
    }

    /// @notice S-11g: Pays daily maintenance for a Pro Shipyard Facility so its 30%-40% mass-production discount stays active.
    function payProShipyardMaintenance(uint256 planetId, uint256 numDays) external {
        ProShipyard storage ps = proShipyards[planetId];
        if (!ps.built) revert ProShipyardNotBuilt(planetId);
        if (numDays == 0) revert InvalidMaintenanceDays();

        cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, proMaintFuelPerDay * numDays);
        cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SILICON, proMaintSiliconPerDay * numDays);

        uint64 baseTs = ps.paidUntil > uint64(block.timestamp) ? ps.paidUntil : uint64(block.timestamp);
        ps.paidUntil = uint64(uint256(baseTs) + numDays * 1 days);
        emit ProShipyardMaintained(planetId, msg.sender, numDays, ps.paidUntil);
    }

    function isProShipyardActive(uint256 planetId) public view returns (bool) {
        ProShipyard memory ps = proShipyards[planetId];
        return ps.built && block.timestamp <= ps.paidUntil;
    }

    /// @notice S-11g: Quotes effective build cost on `planetId` (30%-40% cheaper when Pro Shipyard is built & maintained).
    function quoteEffectiveBuildCost(uint256 planetId, uint16 hullModelId)
        public
        view
        returns (
            uint256 fuelCost,
            uint256 siliconCost,
            uint256 hexSteelCost,
            uint256 crystalCost,
            bool proDiscountApplied
        )
    {
        ShipBuildCost memory cost = _buildCosts[hullModelId];
        uint256 baseFuel = cost.fuelCost != 0 ? cost.fuelCost : gameConfig.getConfig().fleetBuildFuelCost;
        if (isProShipyardActive(planetId)) {
            uint256 mult = BPS_DENOMINATOR - proShipyardDiscountBps;
            fuelCost = (baseFuel * mult) / BPS_DENOMINATOR;
            siliconCost = (cost.siliconCost * mult) / BPS_DENOMINATOR;
            hexSteelCost = (cost.hexSteelCost * mult) / BPS_DENOMINATOR;
            crystalCost = (cost.crystalCost * mult) / BPS_DENOMINATOR;
            proDiscountApplied = true;
        } else {
            fuelCost = baseFuel;
            siliconCost = cost.siliconCost;
            hexSteelCost = cost.hexSteelCost;
            crystalCost = cost.crystalCost;
            proDiscountApplied = false;
        }
    }

    /// @notice S-11g: Lists a transferable ship unit for sale at its currently docked planet (2%-5% universal low tax).
    function listShipForSale(uint256 fleetId, uint256 shipIndex, uint256 priceFuel)
        external
        returns (uint256 listingId)
    {
        if (priceFuel == 0) revert InvalidListingPrice();
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.dockedPlanetId == 0) revert FleetMustBeDocked(fleetId);

        if (fleetRoster.isFirstPurchaseBoundShip(fleetId, shipIndex)) {
            revert FirstPurchaseShipNonTransferable(fleetId, shipIndex);
        }
        (, uint16 hullModelId) = fleetRoster.getShipUnitAndHull(fleetId, shipIndex);
        if (hullModelId == 0 || shipHullRegistry.getShipHull(hullModelId).isSoulbound) {
            revert HullNotBuildableInShipyard(hullModelId);
        }

        listingId = nextShipListingId++;
        shipListings[listingId] = ShipListing({
            seller: msg.sender,
            sellerFleetId: fleetId,
            shipIndex: shipIndex,
            hullModelId: hullModelId,
            planetId: info.dockedPlanetId,
            priceFuel: priceFuel,
            active: true
        });
        emit ShipListedForSale(listingId, msg.sender, info.dockedPlanetId, fleetId, shipIndex, hullModelId, priceFuel);
    }

    function cancelShipListing(uint256 listingId) external {
        ShipListing storage l = shipListings[listingId];
        if (!l.active) revert ListingNotActive(listingId);
        if (l.seller != msg.sender) revert NotListingSeller(listingId);
        l.active = false;
        emit ShipListingCancelled(listingId);
    }

    /// @notice S-11g: Buys a listed ship with universal low tax (2%-5%, NEVER 70% even on main planet).
    ///         Buyer's very first purchased ship is permanently bound (non-transferable).
    function buyListedShip(uint256 listingId, uint256 buyerFleetId)
        external
        returns (uint256 taxBurned, bool boundAsFirstPurchase)
    {
        if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();
        ShipListing storage l = shipListings[listingId];
        if (!l.active) revert ListingNotActive(listingId);

        IFleetState.FleetInfo memory buyerInfo = fleetState.getFleetInfo(buyerFleetId);
        if (buyerInfo.owner != msg.sender) revert UnauthorizedFleetOwner(buyerFleetId);
        if (buyerInfo.dockedPlanetId != l.planetId) {
            revert BuyerNotAtListingPlanet(l.planetId, buyerInfo.dockedPlanetId);
        }

        l.active = false;
        taxBurned = (l.priceFuel * shipTradeTaxBps) / BPS_DENOMINATOR;
        uint256 sellerProceeds = l.priceFuel - taxBurned;

        if (taxBurned > 0) fuelToken.burnFrom(msg.sender, taxBurned);
        if (sellerProceeds > 0) fuelToken.transferFrom(msg.sender, l.seller, sellerProceeds);

        boundAsFirstPurchase = !hasPurchasedShip[msg.sender];
        if (boundAsFirstPurchase) {
            hasPurchasedShip[msg.sender] = true;
        }
        fleetRoster.transferShipUnit(l.sellerFleetId, l.shipIndex, buyerFleetId, boundAsFirstPurchase);

        emit ShipSold(
            listingId, l.seller, msg.sender, l.planetId, l.hullModelId, l.priceFuel, taxBurned, boundAsFirstPurchase
        );
    }

    function _consumeEffectiveBuildCost(address payer, uint256 planetId, uint16 hullModelId) internal {
        (uint256 fuelNeeded, uint256 sil, uint256 hexS, uint256 cry,) = quoteEffectiveBuildCost(planetId, hullModelId);
        if (fuelNeeded > 0) cargoLedger.consumeAssetBoundFirst(payer, ASSET_FUEL, fuelNeeded);
        if (sil > 0) cargoLedger.consumeAssetBoundFirst(payer, RES_SILICON, sil);
        if (hexS > 0) cargoLedger.consumeAssetBoundFirst(payer, RES_HEX_STEEL, hexS);
        if (cry > 0) cargoLedger.consumeAssetBoundFirst(payer, RES_CRYSTAL, cry);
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
