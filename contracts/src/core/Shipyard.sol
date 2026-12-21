// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IFleetStateLockGuard} from "../interfaces/IPlanetDockingTypes.sol";
import {IRepairBayProvider} from "../interfaces/IRepairBayProvider.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {GameConfig} from "./GameConfig.sol";
import {ShipHullRegistry} from "./ShipHullRegistry.sol";
import {FleetRoster} from "./FleetRoster.sol";
import {CargoLedger} from "./CargoLedger.sol";
import {FuelToken} from "./FuelToken.sol";
import {DirectionTokens} from "./DirectionTokens.sol";
import {PlanetNFT} from "../world/PlanetNFT.sol";

/// @title Shipyard
/// @notice S-04a T1 warship construction & fleet merging entry point (`hullModelId` 101/201/301).
///         - Requires the target fleet to be docked at the main planet OR an outer planet with a Repair Bay
///           (checked via decoupled `IRepairBayProvider` interface).
///         - Consumes 150 FUEL (`GameConfig.fleetBuildFuelCost`) + v5.8 Table 3 mineral materials
///           (bound assets accepted first via `CargoLedger.consumeAssetBoundFirst`).
///         - Appends the constructed `ShipUnit` to `FleetRoster` (enforcing `GameConfig.MAX_ROSTER_SIZE = 10`),
///           dynamically expanding fleet cargo weight capacity while keeping lootable resource types hard-locked at 16.
interface IFleetStateMutatorGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
}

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
        uint256 unitId;
        uint16 hullModelId;
        uint256 planetId;
        uint256 priceFuel;
        bool active;
    }

    struct ProShipyard {
        bool built;
        uint8 level;
        address operator;
        uint64 paidUntil;
    }

    struct ProShipyardTierSpec {
        uint256 totalFuelCost;
        uint256 totalSiliconCost;
        uint256 totalHexSteelCost;
        uint256 totalCrystalCost;
        uint256 maintFuelPerDay;
        uint256 maintSiliconPerDay;
        uint256 discountBps;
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
    PlanetNFT public planets;
    DirectionTokens public resourceTokens;

    // S-12d: Ship dismantle & strict <65% total recovery cap (anti-arbitrage invariant)
    uint256 public constant MAX_TOTAL_RECOVERY_BPS = 6_499; // strictly < 65% of original build cost
    uint256 public baseDismantleRecoveryBps = 1_500; // 15% general recovery
    uint256 public proLv1DismantleRecoveryBps = 3_500; // 35%
    uint256 public proLv2DismantleRecoveryBps = 4_500; // 45%
    uint256 public proLv3DismantleRecoveryBps = 5_500; // 55% (< 65% Lv.3 build cost => zero arbitrage)
    uint256 public dismantleOwnerTaxBps = 1_000; // 10% of recovered output to planet owner
    uint256 public nextShipListingId = 1;
    mapping(uint256 => ShipListing) public shipListings;
    mapping(address => bool) public hasPurchasedShip;

    // S-12c (supersedes S-11g flat 35%, NO stacking): Three-tier Pro Shipyard discounts 8% / 20% / 35%.
    // Tier 3 discount is strictly capped at 35% (min effective build cost 65%), preserving the
    // S-12d anti-arbitrage invariant: MAX_TOTAL_RECOVERY_BPS (6,499) < min build cost (6,500).
    uint256 public constant MIN_PRO_DISCOUNT_BPS = 3_000; // 30%
    uint256 public constant MAX_PRO_DISCOUNT_BPS = 3_500; // 35% hard ceiling (no stacking with S-11g)
    uint256 public proShipyardDiscountBps = 3_500; // Tier 3 discount (supersedes S-11g 35%, non-stacking)
    uint256 public proShipyardTier1DiscountBps = 800;  // Tier 1: 8% (within 5%-10%)
    uint256 public proShipyardTier2DiscountBps = 2_000; // Tier 2: 20%
    // S-13c: Parameterized Pro Shipyard Tier 1 build & maintenance thresholds (pending simulation tuning)
    uint256 public proLv1BuildFuelCost = 300e18;
    uint256 public proLv1BuildSiliconCost = 100;
    uint256 public proLv1BuildHexSteelCost = 40;
    uint256 public proLv1BuildCrystalCost = 15;
    uint256 public proLv1MaintFuelPerDay = 20e18;
    uint256 public proLv1MaintSiliconPerDay = 10;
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
    error ResourceTokensNotConfigured();
    error ShipyardNotFuelMinter();
    error ShipyardNotResourceOperator();
    error InvalidListingPrice();
    error ListingNotActive(uint256 listingId);
    error NotListingSeller(uint256 listingId);
    error BuyerNotAtListingPlanet(uint256 expectedPlanetId, uint256 actualPlanetId);
    error FirstPurchaseShipNonTransferable(uint256 fleetId, uint256 shipIndex);
    error CannotListScrappedShip(uint256 fleetId, uint256 shipIndex);
    error ShipAlreadyListed(uint256 unitId);
    error CannotDismantleBoundShip(uint256 fleetId, uint256 shipIndex);
    error ListedShipNotFound(uint256 fleetId, uint256 unitId);
    error SellerFleetNotAtListingPlanet(uint256 expectedPlanetId, uint256 actualPlanetId);
    error ShipListingStillValid(uint256 listingId);
    error ProShipyardAlreadyBuilt(uint256 planetId);
    error ProShipyardNotBuilt(uint256 planetId);
    error InvalidMaintenanceDays();
    error OnlyPlanetOwner(address caller, uint256 planetId);
    error InvalidProShipyardTargetLevel(uint8 currentLevel, uint8 targetLevel);
    error RecoveryCapExceeded(uint256 requestedBps, uint256 maxAllowedBps);
    error InvalidProShipyardTier1Costs();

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
    event ProShipyardTier1CostsUpdated(
        uint256 fuelCost,
        uint256 siliconCost,
        uint256 hexSteelCost,
        uint256 crystalCost,
        uint256 maintFuelPerDay,
        uint256 maintSiliconPerDay
    );
    event ProShipyardBuilt(uint256 indexed planetId, address indexed operator, uint64 paidUntil);
    event ProShipyardUpgraded(uint256 indexed planetId, address indexed operator, uint8 oldLevel, uint8 newLevel, uint64 paidUntil);
    event ShipDismantled(
        uint256 indexed fleetId,
        address indexed owner,
        uint256 indexed planetId,
        uint16 hullModelId,
        uint256 recoveryBps,
        uint256 playerFuel,
        uint256 ownerTaxFuel
    );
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
    event ShipListingPruned(uint256 indexed listingId, uint256 indexed unitId, address indexed pruner);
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
        require(_mainPlanetId == 1, "invalid mainPlanetId");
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
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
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
        bool usedAnyBound = _consumeEffectiveBuildCost(msg.sender, planetId, hullModelId);
        _appendBuiltShips(fleetId, hullModelId, hull, shouldSeedExisting, usedAnyBound);

        fleetState.touchAction(fleetId);

        newRosterLength = fleetRoster.getRosterLength(fleetId);
        newTotalCargoCapacity = fleetRoster.getTotalCargoCapacity(fleetId);

        emit ShipBuiltAndMerged(fleetId, msg.sender, planetId, hullModelId, newRosterLength, newTotalCargoCapacity);
    }

    function setFuelToken(address _fuelToken) external onlyOwner {
        fuelToken = FuelToken(_fuelToken);
    }

    function setPlanets(address _planets) external onlyOwner {
        planets = PlanetNFT(_planets);
    }

    function setResourceTokens(address _resourceTokens) external onlyOwner {
        resourceTokens = DirectionTokens(_resourceTokens);
    }

    function setDismantleRecoveryRates(uint256 baseBps, uint256 proLv3Bps, uint256 ownerTaxBps) external onlyOwner {
        if (baseBps > MAX_TOTAL_RECOVERY_BPS) revert RecoveryCapExceeded(baseBps, MAX_TOTAL_RECOVERY_BPS);
        if (proLv3Bps > MAX_TOTAL_RECOVERY_BPS) revert RecoveryCapExceeded(proLv3Bps, MAX_TOTAL_RECOVERY_BPS);
        if (ownerTaxBps > 3_000) revert RecoveryCapExceeded(ownerTaxBps, 3_000);
        baseDismantleRecoveryBps = baseBps;
        proLv3DismantleRecoveryBps = proLv3Bps;
        dismantleOwnerTaxBps = ownerTaxBps;
    }

    /// @notice S-12d: Quotes ship dismantle recovery at `planetId` (strictly < 65% total recovery cap).
    function quoteDismantle(uint256 planetId, uint16 hullModelId)
        public
        view
        returns (
            uint256 recoveryBps,
            uint256 playerFuel,
            uint256 ownerTaxFuel,
            uint256 playerSilicon,
            uint256 playerHexSteel,
            uint256 playerCrystal
        )
    {
        if (isProShipyardActive(planetId)) {
            uint8 lv = proShipyards[planetId].level;
            recoveryBps = lv == 3 ? proLv3DismantleRecoveryBps : (lv == 2 ? proLv2DismantleRecoveryBps : proLv1DismantleRecoveryBps);
        } else {
            recoveryBps = baseDismantleRecoveryBps;
        }
        if (recoveryBps > MAX_TOTAL_RECOVERY_BPS) {
            recoveryBps = MAX_TOTAL_RECOVERY_BPS;
        }

        ShipBuildCost memory cost = _buildCosts[hullModelId];
        uint256 baseFuel = cost.fuelCost != 0 ? cost.fuelCost : gameConfig.getConfig().fleetBuildFuelCost;
        uint256 grossFuel = (baseFuel * recoveryBps) / BPS_DENOMINATOR;
        uint256 grossSil = (cost.siliconCost * recoveryBps) / BPS_DENOMINATOR;
        uint256 grossHex = (cost.hexSteelCost * recoveryBps) / BPS_DENOMINATOR;
        uint256 grossCry = (cost.crystalCost * recoveryBps) / BPS_DENOMINATOR;

        bool hasOuterOwner = planetId != mainPlanetId && address(planets) != address(0);
        uint256 taxBps = hasOuterOwner ? dismantleOwnerTaxBps : 0;

        ownerTaxFuel = (grossFuel > 0 && taxBps > 0) ? (grossFuel * taxBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR : 0;
        playerFuel = grossFuel - ownerTaxFuel;
        playerSilicon = grossSil - (grossSil * taxBps) / BPS_DENOMINATOR;
        playerHexSteel = grossHex - (grossHex * taxBps) / BPS_DENOMINATOR;
        playerCrystal = grossCry - (grossCry * taxBps) / BPS_DENOMINATOR;
    }

    /// @notice S-12d/S-14: Dismantles a non-Pioneer ship unit, recovering materials strictly < 65% of retail cost.
    ///         Reverts immediately if fuelToken/resourceTokens wiring or minter/operator permissions are missing.
    ///         Outer planet 10% dismantle tax: FUEL tax goes to planet owner; mineral 10% tax remains burned (unminted).
    function dismantleShip(uint256 fleetId, uint256 shipIndex)
        external
        returns (uint256 playerFuel, uint256 ownerTaxFuel)
    {
        if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();
        if (!fuelToken.minters(address(this))) revert ShipyardNotFuelMinter();
        if (address(resourceTokens) == address(0)) revert ResourceTokensNotConfigured();
        if (!resourceTokens.operators(address(this))) revert ShipyardNotResourceOperator();

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetMustBeDocked(fleetId);
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);

        if (fleetRoster.isFirstPurchaseBoundShip(fleetId, shipIndex)) {
            revert CannotDismantleBoundShip(fleetId, shipIndex);
        }
        bool isBoundBuilt = fleetRoster.isShipBound(fleetId, shipIndex);
        uint16 hullModelId = fleetRoster.removeShipUnit(fleetId, shipIndex);
        uint256 recoveryBps;
        uint256 pSil;
        uint256 pHex;
        uint256 pCry;
        (recoveryBps, playerFuel, ownerTaxFuel, pSil, pHex, pCry) = quoteDismantle(planetId, hullModelId);

        if (isBoundBuilt) {
            // S-19 anti-sybil: bound-built ship dismantle refunds strictly to bound ledger; no unbound minting
            ownerTaxFuel = 0;
            if (playerFuel > 0) cargoLedger.creditBound(msg.sender, ASSET_FUEL, playerFuel);
            if (pSil > 0) cargoLedger.creditBound(msg.sender, RES_SILICON, pSil);
            if (pHex > 0) cargoLedger.creditBound(msg.sender, RES_HEX_STEEL, pHex);
            if (pCry > 0) cargoLedger.creditBound(msg.sender, RES_CRYSTAL, pCry);
        } else {
            if (playerFuel > 0) fuelToken.mint(msg.sender, playerFuel);
            if (ownerTaxFuel > 0) {
                address pOwner = planets.ownerOf(planetId);
                if (address(planets) != address(0) && planets.isBoundPlanet(planetId)) {
                    cargoLedger.creditBound(pOwner, ASSET_FUEL, ownerTaxFuel);
                } else {
                    fuelToken.mint(pOwner, ownerTaxFuel);
                }
            }
            if (pSil > 0) resourceTokens.mint(msg.sender, RES_SILICON, pSil);
            if (pHex > 0) resourceTokens.mint(msg.sender, RES_HEX_STEEL, pHex);
            if (pCry > 0) resourceTokens.mint(msg.sender, RES_CRYSTAL, pCry);
        }

        fleetState.touchAction(fleetId);
        emit ShipDismantled(fleetId, msg.sender, planetId, hullModelId, recoveryBps, playerFuel, ownerTaxFuel);
    }

    /// @notice S-12b: Dynamic owner of a planet's Pro Shipyard follows current PlanetNFT ownership (survives deed transfer).
    function getProShipyardOwner(uint256 planetId) external view returns (address) {
        if (!proShipyards[planetId].built) return address(0);
        if (address(planets) != address(0)) {
            return planets.ownerOf(planetId);
        }
        return proShipyards[planetId].operator;
    }

    uint64 public constant ADMIN_TAX_TIMELOCK = 24 hours;
    uint256 public pendingShipTradeTaxBps;
    uint64 public pendingShipTradeTaxEffectiveAt;
    bool public hasPendingShipTradeTax;

    error NoPendingTaxChange();
    error TaxTimelockNotElapsed(uint64 effectiveAt);

    event ShipTradeTaxScheduled(uint256 nextTaxBps, uint64 effectiveAt);

    /// @notice S-16: Admin ship trade tax change requires a 24h timelock before applyShipTradeTaxBps().
    function setShipTradeTaxBps(uint256 newTaxBps) external onlyOwner {
        if (newTaxBps < MIN_SHIP_TRADE_TAX_BPS || newTaxBps > MAX_SHIP_TRADE_TAX_BPS) {
            revert InvalidShipTradeTaxBps(newTaxBps);
        }
        uint64 effectiveAt = uint64(block.timestamp) + ADMIN_TAX_TIMELOCK;
        pendingShipTradeTaxBps = newTaxBps;
        pendingShipTradeTaxEffectiveAt = effectiveAt;
        hasPendingShipTradeTax = true;
        emit ShipTradeTaxScheduled(newTaxBps, effectiveAt);
    }

    function applyShipTradeTaxBps() external onlyOwner {
        if (!hasPendingShipTradeTax) revert NoPendingTaxChange();
        if (block.timestamp < pendingShipTradeTaxEffectiveAt) {
            revert TaxTimelockNotElapsed(pendingShipTradeTaxEffectiveAt);
        }
        shipTradeTaxBps = pendingShipTradeTaxBps;
        hasPendingShipTradeTax = false;
        emit ShipTradeTaxUpdated(shipTradeTaxBps);
    }

    function setProShipyardDiscountBps(uint256 newDiscountBps) external onlyOwner {
        if (newDiscountBps < MIN_PRO_DISCOUNT_BPS || newDiscountBps > MAX_PRO_DISCOUNT_BPS) {
            revert InvalidProDiscountBps(newDiscountBps);
        }
        proShipyardDiscountBps = newDiscountBps;
        emit ProShipyardDiscountUpdated(newDiscountBps);
    }

    /// @notice S-13c: Owner-parameterized Tier 1 Pro Shipyard build & maintenance thresholds (strictly <= Tier 2).
    function setProShipyardTier1Costs(
        uint256 fuelCost,
        uint256 siliconCost,
        uint256 hexSteelCost,
        uint256 crystalCost,
        uint256 maintFuel,
        uint256 maintSilicon
    ) external onlyOwner {
        if (
            fuelCost > 900e18 || siliconCost > 260 || hexSteelCost > 120 || crystalCost > 45
                || maintFuel > 50e18 || maintSilicon > 25
        ) {
            revert InvalidProShipyardTier1Costs();
        }
        proLv1BuildFuelCost = fuelCost;
        proLv1BuildSiliconCost = siliconCost;
        proLv1BuildHexSteelCost = hexSteelCost;
        proLv1BuildCrystalCost = crystalCost;
        proLv1MaintFuelPerDay = maintFuel;
        proLv1MaintSiliconPerDay = maintSilicon;
        emit ProShipyardTier1CostsUpdated(fuelCost, siliconCost, hexSteelCost, crystalCost, maintFuel, maintSilicon);
    }

    /// @notice S-12c: Returns cumulative cost, daily maintenance, and discount for Pro Shipyard tier 1..3.
    function getProShipyardTierSpec(uint8 level) public view returns (ProShipyardTierSpec memory spec) {
        if (level == 1) {
            return ProShipyardTierSpec({
                totalFuelCost: proLv1BuildFuelCost,
                totalSiliconCost: proLv1BuildSiliconCost,
                totalHexSteelCost: proLv1BuildHexSteelCost,
                totalCrystalCost: proLv1BuildCrystalCost,
                maintFuelPerDay: proLv1MaintFuelPerDay,
                maintSiliconPerDay: proLv1MaintSiliconPerDay,
                discountBps: proShipyardTier1DiscountBps
            });
        }
        if (level == 2) {
            return ProShipyardTierSpec({
                totalFuelCost: 900e18,
                totalSiliconCost: 260,
                totalHexSteelCost: 120,
                totalCrystalCost: 45,
                maintFuelPerDay: 50e18,
                maintSiliconPerDay: 25,
                discountBps: proShipyardTier2DiscountBps
            });
        }
        if (level == 3) {
            return ProShipyardTierSpec({
                totalFuelCost: proBuildFuelCost,
                totalSiliconCost: proBuildSiliconCost,
                totalHexSteelCost: proBuildHexSteelCost,
                totalCrystalCost: proBuildCrystalCost,
                maintFuelPerDay: proMaintFuelPerDay,
                maintSiliconPerDay: proMaintSiliconPerDay,
                discountBps: proShipyardDiscountBps
            });
        }
        revert InvalidProShipyardTargetLevel(0, level);
    }

    /// @notice S-12c: Quotes exact incremental upgrade cost from current tier to `targetLevel` (pays difference only).
    function quoteProShipyardUpgradeCost(uint256 planetId, uint8 targetLevel)
        public
        view
        returns (uint256 fuelDelta, uint256 siliconDelta, uint256 hexSteelDelta, uint256 crystalDelta)
    {
        uint8 curLevel = proShipyards[planetId].level;
        if (targetLevel == 0 || targetLevel > 3 || targetLevel <= curLevel) {
            revert InvalidProShipyardTargetLevel(curLevel, targetLevel);
        }
        ProShipyardTierSpec memory target = getProShipyardTierSpec(targetLevel);
        if (curLevel == 0) {
            return (target.totalFuelCost, target.totalSiliconCost, target.totalHexSteelCost, target.totalCrystalCost);
        }
        ProShipyardTierSpec memory cur = getProShipyardTierSpec(curLevel);
        fuelDelta = target.totalFuelCost - cur.totalFuelCost;
        siliconDelta = target.totalSiliconCost - cur.totalSiliconCost;
        hexSteelDelta = target.totalHexSteelCost - cur.totalHexSteelCost;
        crystalDelta = target.totalCrystalCost - cur.totalCrystalCost;
    }

    /// @notice S-12c: Builds or upgrades a Pro Shipyard to `targetLevel` (1..3), paying only the incremental difference.
    function buildOrUpgradeProShipyard(uint256 planetId, uint8 targetLevel) public {
        if (address(planets) != address(0) && planets.ownerOf(planetId) != msg.sender) {
            revert OnlyPlanetOwner(msg.sender, planetId);
        }
        ProShipyard storage ps = proShipyards[planetId];
        uint8 curLevel = ps.level;
        (uint256 fDelta, uint256 sDelta, uint256 hDelta, uint256 cDelta) =
            quoteProShipyardUpgradeCost(planetId, targetLevel);

        if (fDelta > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, fDelta);
        if (sDelta > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SILICON, sDelta);
        if (hDelta > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_HEX_STEEL, hDelta);
        if (cDelta > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_CRYSTAL, cDelta);

        uint64 minPaidUntil = uint64(block.timestamp + 1 days);
        uint64 newPaidUntil = ps.paidUntil > minPaidUntil ? ps.paidUntil : minPaidUntil;
        ps.built = true;
        ps.level = targetLevel;
        ps.operator = msg.sender;
        ps.paidUntil = newPaidUntil;

        if (curLevel == 0) {
            emit ProShipyardBuilt(planetId, msg.sender, newPaidUntil);
        }
        emit ProShipyardUpgraded(planetId, msg.sender, curLevel, targetLevel, newPaidUntil);
    }

    /// @notice S-11g/S-12c: Direct Lv.3 Pro Shipyard build entrypoint (backwards compatible with S-11g/S-12a/S-12b).
    function buildProShipyard(uint256 planetId) external {
        if (proShipyards[planetId].built) revert ProShipyardAlreadyBuilt(planetId);
        buildOrUpgradeProShipyard(planetId, 3);
    }

    /// @notice S-11g/S-12c: Pays tier-scaled daily maintenance so Pro Shipyard discount stays active.
    function payProShipyardMaintenance(uint256 planetId, uint256 numDays) external {
        ProShipyard storage ps = proShipyards[planetId];
        if (!ps.built) revert ProShipyardNotBuilt(planetId);
        if (numDays == 0) revert InvalidMaintenanceDays();

        ProShipyardTierSpec memory spec = getProShipyardTierSpec(ps.level);
        cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, spec.maintFuelPerDay * numDays);
        cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SILICON, spec.maintSiliconPerDay * numDays);

        uint64 baseTs = ps.paidUntil > uint64(block.timestamp) ? ps.paidUntil : uint64(block.timestamp);
        ps.paidUntil = uint64(uint256(baseTs) + numDays * 1 days);
        emit ProShipyardMaintained(planetId, msg.sender, numDays, ps.paidUntil);
    }

    function isProShipyardActive(uint256 planetId) public view returns (bool) {
        ProShipyard memory ps = proShipyards[planetId];
        return ps.built && ps.level > 0 && block.timestamp <= ps.paidUntil;
    }

    /// @notice S-12c: Quotes effective build cost on `planetId` applying single active tier discount (8%/20%/35%); supersedes S-11g 35% with zero stacking.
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
            uint256 disc = getProShipyardTierSpec(proShipyards[planetId].level).discountBps;
            uint256 mult = BPS_DENOMINATOR - disc;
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
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        if (info.dockedPlanetId == 0) revert FleetMustBeDocked(fleetId);

        if (fleetRoster.isFirstPurchaseBoundShip(fleetId, shipIndex)) {
            revert FirstPurchaseShipNonTransferable(fleetId, shipIndex);
        }
        if (fleetRoster.shipScrapped(fleetId, shipIndex)) {
            revert CannotListScrappedShip(fleetId, shipIndex);
        }
        uint256 unitId = fleetRoster.getShipUnitId(fleetId, shipIndex);
        if (fleetRoster.isBoundShip(unitId)) {
            revert FirstPurchaseShipNonTransferable(fleetId, shipIndex);
        }
        if (fleetRoster.isUnitListed(unitId)) {
            revert ShipAlreadyListed(unitId);
        }
        (, uint16 hullModelId) = fleetRoster.getShipUnitAndHull(fleetId, shipIndex);
        if (hullModelId == 0 || shipHullRegistry.getShipHull(hullModelId).isSoulbound) {
            revert HullNotBuildableInShipyard(hullModelId);
        }

        fleetRoster.setShipUnitListed(fleetId, unitId, true);

        listingId = nextShipListingId++;
        shipListings[listingId] = ShipListing({
            seller: msg.sender,
            sellerFleetId: fleetId,
            shipIndex: shipIndex,
            unitId: unitId,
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
        fleetRoster.setShipUnitListed(l.sellerFleetId, l.unitId, false);
        emit ShipListingCancelled(listingId);
    }

    /// @notice S-16 Zombie Listing Cleanup (廢棄單退回): permanently invalidates a stale ship listing
    ///         (seller changed, fleet undocked from listing planet, or unit removed) with zero resurrection path.
    function pruneShipListing(uint256 listingId) external {
        ShipListing storage l = shipListings[listingId];
        if (!l.active) revert ListingNotActive(listingId);

        IFleetState.FleetInfo memory sellerInfo = fleetState.getFleetInfo(l.sellerFleetId);
        (bool found,) = fleetRoster.findShipIndexByUnitId(l.sellerFleetId, l.unitId);
        bool stillValid = sellerInfo.owner == l.seller && sellerInfo.dockedPlanetId == l.planetId && found;
        if (stillValid) revert ShipListingStillValid(listingId);

        l.active = false;
        fleetRoster.setShipUnitListed(l.sellerFleetId, l.unitId, false);
        emit ShipListingPruned(listingId, l.unitId, msg.sender);
    }

    /// @notice S-11g/S-15a: Buys a listed ship with universal low tax (2%-5%, NEVER 70% even on main planet).
    ///         Resolves ship by unique `unitId`, unlocks listing flag, and transfers `repairCount` metadata with unit.
    function buyListedShip(uint256 listingId, uint256 buyerFleetId)
        external
        returns (uint256 taxBurned, bool boundAsFirstPurchase)
    {
        if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();
        ShipListing storage l = shipListings[listingId];
        if (!l.active) revert ListingNotActive(listingId);

        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(l.sellerFleetId);
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(buyerFleetId);
        IFleetState.FleetInfo memory sellerInfo = fleetState.getFleetInfo(l.sellerFleetId);
        if (sellerInfo.owner != l.seller) revert NotListingSeller(listingId);
        if (sellerInfo.dockedPlanetId != l.planetId) {
            revert SellerFleetNotAtListingPlanet(l.planetId, sellerInfo.dockedPlanetId);
        }

        IFleetState.FleetInfo memory buyerInfo = fleetState.getFleetInfo(buyerFleetId);
        if (buyerInfo.owner != msg.sender) revert UnauthorizedFleetOwner(buyerFleetId);
        if (buyerInfo.dockedPlanetId != l.planetId) {
            revert BuyerNotAtListingPlanet(l.planetId, buyerInfo.dockedPlanetId);
        }

        (bool found, uint256 currentShipIndex) = fleetRoster.findShipIndexByUnitId(l.sellerFleetId, l.unitId);
        if (!found) revert ListedShipNotFound(l.sellerFleetId, l.unitId);

        l.active = false;
        fleetRoster.setShipUnitListed(l.sellerFleetId, l.unitId, false);

        taxBurned = shipTradeTaxBps > 0 ? (l.priceFuel * shipTradeTaxBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR : 0;
        uint256 sellerProceeds = l.priceFuel - taxBurned;

        if (taxBurned > 0) fuelToken.burnFrom(msg.sender, taxBurned);
        if (sellerProceeds > 0) fuelToken.transferFrom(msg.sender, l.seller, sellerProceeds);

        boundAsFirstPurchase = !hasPurchasedShip[msg.sender];
        if (boundAsFirstPurchase) {
            hasPurchasedShip[msg.sender] = true;
        }
        fleetRoster.transferShipUnit(l.sellerFleetId, currentShipIndex, buyerFleetId, boundAsFirstPurchase);

        emit ShipSold(
            listingId, l.seller, msg.sender, l.planetId, l.hullModelId, l.priceFuel, taxBurned, boundAsFirstPurchase
        );
    }

    function _consumeEffectiveBuildCost(address payer, uint256 planetId, uint16 hullModelId) internal returns (bool usedAnyBound) {
        (uint256 fuelNeeded, uint256 sil, uint256 hexS, uint256 cry,) = quoteEffectiveBuildCost(planetId, hullModelId);
        uint256 ub;
        if (fuelNeeded > 0) { (ub,) = cargoLedger.consumeAssetBoundFirst(payer, ASSET_FUEL, fuelNeeded); if (ub > 0) usedAnyBound = true; }
        if (sil > 0) { (ub,) = cargoLedger.consumeAssetBoundFirst(payer, RES_SILICON, sil); if (ub > 0) usedAnyBound = true; }
        if (hexS > 0) { (ub,) = cargoLedger.consumeAssetBoundFirst(payer, RES_HEX_STEEL, hexS); if (ub > 0) usedAnyBound = true; }
        if (cry > 0) { (ub,) = cargoLedger.consumeAssetBoundFirst(payer, RES_CRYSTAL, cry); if (ub > 0) usedAnyBound = true; }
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
        bool shouldSeedExisting,
        bool usedAnyBound
    ) internal {
        if (shouldSeedExisting) {
            uint16 existingHullId = cargoLedger.fleetHullModel(fleetId);
            fleetRoster.appendShipUnit(fleetId, existingHullId, _toShipUnit(shipHullRegistry.getShipHull(existingHullId)));
        }
        fleetRoster.appendShipUnit(fleetId, hullModelId, _toShipUnit(hull));
        if (usedAnyBound) {
            uint256 newIdx = fleetRoster.getRosterLength(fleetId) - 1;
            uint256 newUnitId = fleetRoster.getShipUnitId(fleetId, newIdx);
            fleetRoster.setBoundShip(newUnitId, true);
        }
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
