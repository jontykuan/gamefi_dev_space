// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "../interfaces/IFleetState.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {FleetStateMachine} from "../core/FleetStateMachine.sol";
import {FleetRoster} from "../core/FleetRoster.sol";
import {CargoLedger} from "../core/CargoLedger.sol";
import {ShipModuleManager} from "../core/ShipModuleManager.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetNFT} from "../world/PlanetNFT.sol";
import {PlanetInfra} from "../world/PlanetInfra.sol";
import {PlanetDocking} from "../world/PlanetDocking.sol";
import {FacilityRegistry} from "../world/FacilityRegistry.sol";
import {PlanetVaultAndRepairBay} from "../world/PlanetVaultAndRepairBay.sol";
import {OrderbookMarket} from "../world/OrderbookMarket.sol";
import {PlanetDeedMarket} from "../world/PlanetDeedMarket.sol";
import {MainPlanetPool} from "../world/MainPlanetPool.sol";
import {PlanetMarket} from "../world/PlanetMarket.sol";

/// @title GameLens
/// @notice S-07 read-only batch aggregator for Project Aether frontend (no off-chain indexer required).
///         Frontend scans `PlanetMintedWithDeed` / `OrderPlaced` / `FleetSectorExposed` via `eth_getLogs`
///         to collect known IDs, then calls `GameLens` in a single `staticcall`.
contract GameLens {
    uint16 public constant MAX_RESOURCE_ID = 8;

    struct LensConfig {
        address fleetState;
        address fleetRoster;
        address cargoLedger;
        address shipModuleManager;
        address planets;
        address planetInfra;
        address planetDocking;
        address facilityRegistry;
        address planetVaultAndRepairBay;
        address market;
        address fuel;
        address resourceTokens;
        address deedMarket;
        address mainPlanetPool;
    }

    struct AccountBalances {
        address account;
        uint256[9] boundBalances; // index 0 = FUEL, 1..8 = resource IDs 1..8
        uint256[9] tradableBalances; // index 0 = FUEL, 1..8 = resource IDs 1..8
    }

    struct FleetOverview {
        uint256 fleetId;
        address owner;
        IFleetState.FleetState state;
        uint32 sectorId;
        uint256 dockedPlanetId;
        uint64 immuneUntil;
        uint64 lastActionAt;
        // Roster
        CombatMath.ShipUnit[] units;
        uint16[] hullModels;
        bool combatLocked;
        bool hasCrippled;
        // Cargo
        uint256 usedWeight;
        uint256 maxCapacity;
        uint256 usedSlots;
        uint256 maxSlots;
        bool lootLocked;
        uint16[] resourceIds;
        uint256[] resourceAmounts;
        // Modules & Tow
        bool hasTow;
        bool hasRadar;
        bool towCharged;
        bool towImpounded;
        // Docking
        bool isDocked;
        uint64 paidUntilTimestamp;
        bool isOrbitalSafeZone;
        // Owner bound balances (0=FUEL, 1..8=resources)
        uint256[9] ownerBoundBalances;
    }

    struct PlanetPanel {
        uint256 planetId;
        address owner;
        address renter;
        uint32 zoneId;
        uint16 primaryResourceId;
        uint256 totalReserves;
        uint8 maxScale;
        // Coordinates
        int32 x;
        int32 y;
        int32 z;
        uint32 sectorId;
        bool hasCoord;
        // Infra & fees
        uint8 infraLevel;
        uint16 taxBps;
        uint256 dockingFeePerHour;
        uint256 commRadius;
        uint8 effectiveCommTier;
        uint8 repairBayLevel;
        // Berths & slots
        uint256 berthCap;
        uint256 dockedCount;
        uint256[] dockedFleetIds;
        uint8 commUsed;
        uint8 commCap;
        uint8 extractUsed;
        uint8 extractCap;
        uint8 auxUsed;
        uint8 auxCap;
        // Veins & facilities
        uint256 primaryVeinRemaining;
        uint256[8] veinRemainingByResource; // index i => resourceId (i + 1)
        uint256[] extractorInstanceIds;
        uint256 activeExtractorCount;
    }

    struct OrderView {
        uint256 orderId;
        address seller;
        uint256 planetId;
        uint16 resourceId;
        uint256 remainingAmount;
        uint256 pricePerUnitFuel;
        uint64 expiryBlock;
        uint16 snapshotSellerTaxBps;
        uint256 placedDay;
        uint256 unitWeight;
        bool active;
        bool isExpired;
    }

    struct DeedValuationView {
        uint256 totalSalesCount;
        uint256 lastSalePrice;
        uint256 averageSalePrice;
        uint256 tradeTaxBps;
    }

    struct PendingYieldEstimate {
        uint256 fleetId;
        uint256 pendingOuterHarvest;
        uint16 outerResourceId;
        uint256 pendingMainFuel;
        uint256 pendingMainSilicon;
        uint256 pendingMainCrystal;
        uint256 pendingHoverFuel;
    }

    struct FacilityMaintenanceView {
        uint256 instanceId;
        uint256 planetId;
        uint16 resourceId;
        bool active;
        bool delinquent;
        uint64 paidUntil;
        uint256 pendingOutput;
        uint256 claimSiliconFee;
        uint256 claimFuelFee;
    }


    struct FleetDurabilityOverview {
        uint256 fleetId;
        uint256 totalDurability;
        uint256 totalMaxDurability;
        uint256 crippledCount;
        FleetRoster.ShipDurabilityStatus[] ships;
    }

    FleetStateMachine public immutable fleetState;
    FleetRoster public immutable fleetRoster;
    CargoLedger public immutable cargoLedger;
    ShipModuleManager public immutable shipModuleManager;
    PlanetNFT public immutable planets;
    PlanetInfra public immutable planetInfra;
    PlanetDocking public immutable planetDocking;
    FacilityRegistry public immutable facilityRegistry;
    PlanetVaultAndRepairBay public immutable planetVaultAndRepairBay;
    OrderbookMarket public immutable market;
    FuelToken public immutable fuel;
    DirectionTokens public immutable resourceTokens;
    PlanetDeedMarket public immutable deedMarket;
    MainPlanetPool public immutable mainPlanetPool;
    address public immutable deployer;
    PlanetMarket public planetMarket;

    struct PlanetListingView {
        uint256 listingId;
        uint256 planetId;
        address seller;
        uint256 priceFuel;
        uint64 listedAt;
        uint8 shipyardLevel;
        uint256 activeFacilityCount;
    }

    constructor(LensConfig memory cfg) {
        fleetState = FleetStateMachine(cfg.fleetState);
        fleetRoster = FleetRoster(cfg.fleetRoster);
        cargoLedger = CargoLedger(cfg.cargoLedger);
        shipModuleManager = ShipModuleManager(cfg.shipModuleManager);
        planets = PlanetNFT(cfg.planets);
        planetInfra = PlanetInfra(cfg.planetInfra);
        planetDocking = PlanetDocking(cfg.planetDocking);
        facilityRegistry = FacilityRegistry(cfg.facilityRegistry);
        planetVaultAndRepairBay = PlanetVaultAndRepairBay(cfg.planetVaultAndRepairBay);
        market = OrderbookMarket(cfg.market);
        fuel = FuelToken(cfg.fuel);
        resourceTokens = DirectionTokens(cfg.resourceTokens);
        deedMarket = PlanetDeedMarket(cfg.deedMarket);
        mainPlanetPool = MainPlanetPool(cfg.mainPlanetPool);
        deployer = msg.sender;
    }

    /// @notice Returns bound and tradable balances for FUEL (0) and resources 1..8.
    function getAccountBalances(address account) public view returns (AccountBalances memory res) {
        res.account = account;
        if (account == address(0)) return res;

        res.boundBalances[0] = cargoLedger.getBoundBalance(account, 0);
        res.tradableBalances[0] = fuel.balanceOf(account);

        for (uint16 id = 1; id <= MAX_RESOURCE_ID; id++) {
            res.boundBalances[id] = cargoLedger.getBoundBalance(account, id);
            res.tradableBalances[id] = resourceTokens.balanceOf(account, uint256(id));
        }
    }

    /// @notice Batch-reads fleet overview (FSM, roster, cargo, modules, docking, and owner bound balances).
    function getFleetOverviews(uint256[] calldata fleetIds) external view returns (FleetOverview[] memory out) {
        uint256 n = fleetIds.length;
        out = new FleetOverview[](n);
        for (uint256 i = 0; i < n; i++) {
            out[i] = _readFleetOverview(fleetIds[i]);
        }
    }

    /// @notice Batch-reads planet dashboards (coords, infra, berths, veins, facilities, repair bay).
    function getPlanetPanels(uint256[] calldata planetIds) external view returns (PlanetPanel[] memory out) {
        uint256 n = planetIds.length;
        out = new PlanetPanel[](n);
        for (uint256 i = 0; i < n; i++) {
            out[i] = _readPlanetPanel(planetIds[i]);
        }
    }

    /// @notice S-12g/S-12r3: Returns panels ONLY for public planets (`isPlanetCoordsPublic == true`), omitting private stealth bases.
    function getPublicPlanetPanels(uint256[] calldata planetIds) external view returns (PlanetPanel[] memory out) {
        uint256 n = planetIds.length;
        uint256 count;
        for (uint256 i = 0; i < n; i++) {
            if (planetInfra.isPlanetCoordsPublic(planetIds[i])) {
                count++;
            }
        }
        out = new PlanetPanel[](count);
        uint256 idx;
        for (uint256 i = 0; i < n; i++) {
            if (planetInfra.isPlanetCoordsPublic(planetIds[i])) {
                out[idx++] = _readPlanetPanel(planetIds[i]);
            }
        }
    }

    /// @notice Batch-reads orderbook market orders by known order IDs.
    function getOrders(uint256[] calldata orderIds) external view returns (OrderView[] memory out) {
        uint256 n = orderIds.length;
        out = new OrderView[](n);
        for (uint256 i = 0; i < n; i++) {
            out[i] = _readOrderView(orderIds[i]);
        }
    }

    /// @notice Single-staticcall combined dashboard bundle for frontend state hydration without an indexer.
    function getDashboardBundle(
        address account,
        uint256[] calldata fleetIds,
        uint256[] calldata planetIds,
        uint256[] calldata orderIds
    )
        external
        view
        returns (
            AccountBalances memory balances,
            FleetOverview[] memory fleets,
            PlanetPanel[] memory planetPanels,
            OrderView[] memory orders
        )
    {
        balances = getAccountBalances(account);

        uint256 fn = fleetIds.length;
        fleets = new FleetOverview[](fn);
        for (uint256 i = 0; i < fn; i++) {
            fleets[i] = _readFleetOverview(fleetIds[i]);
        }

        uint256 pn = planetIds.length;
        planetPanels = new PlanetPanel[](pn);
        for (uint256 i = 0; i < pn; i++) {
            planetPanels[i] = _readPlanetPanel(planetIds[i]);
        }

        uint256 on = orderIds.length;
        orders = new OrderView[](on);
        for (uint256 i = 0; i < on; i++) {
            orders[i] = _readOrderView(orderIds[i]);
        }
    }

    /// @notice S-09i: Returns PlanetDeed secondary market valuation statistics & trade tax.
    function getDeedValuation() external view returns (DeedValuationView memory dv) {
        if (address(deedMarket) == address(0)) return dv;
        (dv.lastSalePrice, dv.averageSalePrice, dv.totalSalesCount, dv.tradeTaxBps) =
            deedMarket.getDeedValuationStats();
    }

    /// @notice S-09i: Batch pending yield estimates (outer MasterChef harvest + MainPlanetPool + hover fuel burn).
    function getPendingYieldEstimates(uint256[] calldata fleetIds)
        external
        view
        returns (PendingYieldEstimate[] memory out)
    {
        uint256 n = fleetIds.length;
        out = new PendingYieldEstimate[](n);
        for (uint256 i = 0; i < n; i++) {
            uint256 fid = fleetIds[i];
            out[i].fleetId = fid;
            try fleetState.getFleetInfo(fid) returns (IFleetState.FleetInfo memory fi) {
                if (fi.owner == address(0)) continue;
                (out[i].pendingOuterHarvest, out[i].outerResourceId) = planetDocking.pendingDockedHarvest(fid);
                out[i].pendingHoverFuel = fleetState.pendingHoverFuel(fid);
                if (address(mainPlanetPool) != address(0)) {
                    (out[i].pendingMainFuel, out[i].pendingMainSilicon, out[i].pendingMainCrystal,) =
                        mainPlanetPool.pendingTriSplitReward(fi.owner);
                }
            } catch {}
        }
    }

    /// @notice S-09i: Batch facility maintenance status, pending output & claim fee estimates.
    function getFacilityMaintenanceViews(uint256[] calldata instanceIds)
        external
        view
        returns (FacilityMaintenanceView[] memory out)
    {
        uint256 n = instanceIds.length;
        out = new FacilityMaintenanceView[](n);
        for (uint256 i = 0; i < n; i++) {
            uint256 id = instanceIds[i];
            out[i].instanceId = id;
            FacilityRegistry.ExtractorInstance memory inst = facilityRegistry.getExtractorInstance(id);
            out[i].planetId = inst.planetId;
            out[i].resourceId = inst.resourceId;
            (out[i].active, out[i].delinquent, out[i].paidUntil,,) = facilityRegistry.getMaintenanceStatus(id);
            if (out[i].active) {
                uint256 pend = facilityRegistry.pendingOutput(id);
                out[i].pendingOutput = pend;
                (out[i].claimSiliconFee, out[i].claimFuelFee) = facilityRegistry.computeClaimMaintenanceFee(pend);
            }
        }
    }

    /// @notice S-09i: Batch unified fleet durability status (including Pioneer exemption & crippled counts).
    function getFleetDurabilityOverviews(uint256[] calldata fleetIds)
        external
        view
        returns (FleetDurabilityOverview[] memory out)
    {
        uint256 n = fleetIds.length;
        out = new FleetDurabilityOverview[](n);
        for (uint256 i = 0; i < n; i++) {
            uint256 fid = fleetIds[i];
            out[i].fleetId = fid;
            (out[i].ships, out[i].totalDurability, out[i].totalMaxDurability, out[i].crippledCount) =
                fleetRoster.getFleetDurabilityStatus(fid);
        }
    }

    function _readFleetOverview(uint256 fleetId) internal view returns (FleetOverview memory fv) {
        fv.fleetId = fleetId;
        IFleetState.FleetInfo memory info;
        try fleetState.getFleetInfo(fleetId) returns (IFleetState.FleetInfo memory fi) {
            info = fi;
        } catch {
            return fv;
        }
        fv.owner = info.owner;
        fv.state = info.state;
        fv.sectorId = info.sectorId;
        fv.dockedPlanetId = info.dockedPlanetId;
        fv.immuneUntil = info.immuneUntil;
        fv.lastActionAt = info.lastActionAt;

        if (info.owner == address(0)) {
            return fv;
        }

        _fillFleetRosterAndCargo(fleetId, fv);
        _fillFleetModulesAndDocking(fleetId, info.owner, fv);
    }

    function _fillFleetRosterAndCargo(uint256 fleetId, FleetOverview memory fv) internal view {
        if (fleetRoster.getRosterLength(fleetId) > 0) {
            fv.units = fleetRoster.getFleetRoster(fleetId);
            fv.hullModels = fleetRoster.getFleetHullModels(fleetId);
            fv.hasCrippled = fleetRoster.hasCrippledShip(fleetId);
        }
        fv.combatLocked = fleetRoster.isCombatLocked(fleetId);

        (fv.usedSlots, fv.maxSlots, fv.usedWeight, fv.maxCapacity) = cargoLedger.getCargoUsage(fleetId);
        fv.lootLocked = cargoLedger.isLootLocked(fleetId);

        uint16[] memory rids = cargoLedger.getFleetResourceIds(fleetId);
        uint256 rn = rids.length;
        uint256[] memory ramts = new uint256[](rn);
        for (uint256 j = 0; j < rn; j++) {
            ramts[j] = cargoLedger.getFleetCargo(fleetId, rids[j]);
        }
        fv.resourceIds = rids;
        fv.resourceAmounts = ramts;
    }

    function _fillFleetModulesAndDocking(uint256 fleetId, address owner, FleetOverview memory fv) internal view {
        fv.hasTow = shipModuleManager.hasTowModule(fleetId);
        fv.hasRadar = shipModuleManager.hasRadarModule(fleetId);
        fv.towCharged = shipModuleManager.towCharged(fleetId);
        fv.towImpounded = shipModuleManager.isTowImpounded(fleetId);

        PlanetDocking.DockingStatus memory ds = planetDocking.getDockingStatus(fleetId);
        fv.isDocked = ds.isDocked;
        fv.paidUntilTimestamp = ds.paidUntilTimestamp;
        fv.isOrbitalSafeZone = ds.inOrbitalSafeZone;

        for (uint16 id = 0; id <= MAX_RESOURCE_ID; id++) {
            fv.ownerBoundBalances[id] = cargoLedger.getBoundBalance(owner, id);
        }
    }

    function _readPlanetPanel(uint256 planetId) internal view returns (PlanetPanel memory pv) {
        pv.planetId = planetId;
        if (!planetInfra.isPlanetCoordsPublic(planetId)) {
            return pv;
        }
        try planets.ownerOf(planetId) returns (address o) {
            pv.owner = o;
        } catch {
            return pv;
        }

        pv.renter = planets.userOf(planetId);
        (pv.zoneId, pv.primaryResourceId, pv.totalReserves, pv.maxScale) = planets.planetData(planetId);
        (pv.x, pv.y, pv.z, pv.sectorId, pv.hasCoord) = planets.planetCoord(planetId);

        _fillPlanetInfraAndBerths(planetId, pv);
        _fillPlanetVeinsAndFacilities(planetId, pv);
    }

    function _fillPlanetInfraAndBerths(uint256 planetId, PlanetPanel memory pv) internal view {
        pv.infraLevel = planetInfra.infraLevel(planetId);
        pv.taxBps = planetInfra.planetTaxBps(planetId);
        pv.dockingFeePerHour = planetInfra.planetDockingFeePerHour(planetId);
        pv.commRadius = planetInfra.getCommRadius(planetId);
        pv.effectiveCommTier = planetInfra.effectiveCommTier(planetId);
        pv.repairBayLevel = planetVaultAndRepairBay.getRepairBayLevel(planetId);

        pv.berthCap = planetInfra.getBerthCap(planetId);
        uint256[] memory docked = planetDocking.getDockedFleets(planetId);
        pv.dockedFleetIds = docked;
        pv.dockedCount = docked.length;

        (pv.berthCap, pv.commUsed, pv.commCap, pv.extractUsed, pv.extractCap) = facilityRegistry.getPlanetSlotUsage(planetId);
        pv.auxUsed = planetVaultAndRepairBay.activeAuxCount(planetId);
        pv.auxCap = planetInfra.getAuxSlotCap(planetId);
    }

    function _fillPlanetVeinsAndFacilities(uint256 planetId, PlanetPanel memory pv) internal view {
        if (pv.primaryResourceId != 0) {
            pv.primaryVeinRemaining = facilityRegistry.getVeinRemaining(planetId, pv.primaryResourceId);
        }
        for (uint16 id = 1; id <= MAX_RESOURCE_ID; id++) {
            pv.veinRemainingByResource[id - 1] = facilityRegistry.getVeinRemaining(planetId, id);
        }

        uint256[] memory instIds = facilityRegistry.getPlanetInstanceIds(planetId);
        pv.extractorInstanceIds = instIds;
        uint256 activeCount;
        for (uint256 i = 0; i < instIds.length; i++) {
            if (facilityRegistry.getExtractorInstance(instIds[i]).active) {
                activeCount++;
            }
        }
        pv.activeExtractorCount = activeCount;
    }

    function _readOrderView(uint256 orderId) internal view returns (OrderView memory ov) {
        ov.orderId = orderId;
        (bool ok, bytes memory raw) = address(market).staticcall(abi.encodeWithSignature("orders(uint256)", orderId));
        if (!ok || raw.length == 0) {
            ov.isExpired = true;
            return ov;
        }
        OrderbookMarket.Order memory o = abi.decode(raw, (OrderbookMarket.Order));
        ov.seller = o.seller;
        ov.planetId = o.planetId;
        ov.resourceId = o.resourceId;
        ov.remainingAmount = o.remainingAmount;
        ov.pricePerUnitFuel = o.pricePerUnitFuel;
        ov.expiryBlock = o.expiryBlock;
        ov.snapshotSellerTaxBps = o.snapshotSellerTaxBps;
        ov.placedDay = o.placedDay;
        ov.unitWeight = o.unitWeight;
        ov.active = o.active;
        ov.isExpired = !o.active || block.number > o.expiryBlock;
    }

    /// @notice S-12h: Exposes total minted planet supply only; active-player ratio & alerts are computed off-chain by simulation.
    function getTotalPlanetSupply() external view returns (uint256) {
        uint256 nextId = planets.nextPlanetId();
        return nextId > 1 ? nextId - 1 : 0;
    }

    /// @notice S-13a: Wires PlanetMarket address for read-only live listing filtering.
    function setPlanetMarket(address _planetMarket) external {
        require(msg.sender == deployer, "GameLens: only deployer");
        planetMarket = PlanetMarket(_planetMarket);
    }

    /// @notice S-13a: Live-filters PlanetMarket listings (active && owner == seller && approved && planet public).
    function getPlanetListings(uint256[] calldata listingIds) external view returns (PlanetListingView[] memory out) {
        if (address(planetMarket) == address(0)) return new PlanetListingView[](0);
        uint256 n = listingIds.length;
        uint256 validCount;
        for (uint256 i = 0; i < n; i++) {
            if (planetMarket.isListingValid(listingIds[i])) {
                validCount++;
            }
        }
        out = new PlanetListingView[](validCount);
        uint256 idx;
        for (uint256 i = 0; i < n; i++) {
            uint256 id = listingIds[i];
            if (!planetMarket.isListingValid(id)) continue;
            (uint256 lid, uint256 pid, address seller, uint256 price, uint64 listedAt,) = planetMarket.listings(id);
            out[idx++] = PlanetListingView({
                listingId: lid,
                planetId: pid,
                seller: seller,
                priceFuel: price,
                listedAt: listedAt,
                shipyardLevel: planetMarket.getPlanetShipyardLevel(pid),
                activeFacilityCount: planetMarket.getPlanetActiveFacilityCount(pid)
            });
        }
    }
}
