// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";

contract S11g_ShipTradeTaxFirstBoundAndProShipyardTest is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    ShipHullRegistry hulls;
    FleetRoster roster;
    Shipyard shipyard;
    PlanetNFT planets;
    PlanetDocking docking;

    address seller = makeAddr("seller");
    address buyer = makeAddr("buyer");
    address factory = makeAddr("factory");
    uint256 mainPlanetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        hulls = new ShipHullRegistry();
        roster = new FleetRoster(address(fsm));
        shipyard = new Shipyard(address(fsm), address(hulls), address(roster), address(ledger), address(config));
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 8);

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(shipyard), true);
        roster.setShipHullRegistry(address(hulls));
        roster.setCargoLedger(address(ledger));
        roster.setAuthorizedModule(address(shipyard), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(shipyard), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(this), true);
        shipyard.setFuelToken(address(fuel));

        mainPlanetId = planets.mintPlanet(makeAddr("treasury"), 1, 1, 1_000_000, 3);
        shipyard.setMainPlanetId(mainPlanetId);

        address[3] memory users = [seller, buyer, factory];
        for (uint256 i = 0; i < 3; ++i) {
            fuel.mint(users[i], 50_000e18);
            tokens.mint(users[i], 1, 10_000);
            tokens.mint(users[i], 2, 10_000);
            tokens.mint(users[i], 4, 10_000);
            vm.startPrank(users[i]);
            fuel.approve(address(ledger), type(uint256).max);
            fuel.approve(address(shipyard), type(uint256).max);
            vm.stopPrank();
        }
    }

    /// @notice Adversarial: Main planet ship trade uses 2%-5% low tax (NEVER 70%);
    ///         Buyer's 1st purchased ship is permanently bound and blocks both resale & split-fleet arbitrage.
    function test_S11g_AdversarialFirstPurchaseBoundBlocksResaleAndSplitAndLowTaxOnMainPlanet() public {
        // Tax bounds guard [2%, 5%]
        vm.expectRevert(abi.encodeWithSelector(Shipyard.InvalidShipTradeTaxBps.selector, 199));
        shipyard.setShipTradeTaxBps(199);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.InvalidShipTradeTaxBps.selector, 501));
        shipyard.setShipTradeTaxBps(501);
        assertEq(shipyard.shipTradeTaxBps(), 300); // 3% default

        uint256 fSeller = fsm.createFleet(seller, 1, keccak256("seller_f"));
        uint256 fBuyer1 = fsm.createFleet(buyer, 1, keccak256("buyer_f1"));
        uint256 fBuyer2 = fsm.createFleet(buyer, 1, keccak256("buyer_f2"));

        vm.startPrank(seller);
        docking.dockAtPlanet(fSeller, mainPlanetId, 168, type(uint256).max);
        shipyard.buildShip(fSeller, 101); // shipIndex 0
        shipyard.buildShip(fSeller, 201); // shipIndex 1
        uint256 listing1 = shipyard.listShipForSale(fSeller, 0, 1_000e18);
        vm.stopPrank();

        vm.prank(buyer);
        docking.dockAtPlanet(fBuyer1, mainPlanetId, 168, type(uint256).max);
        vm.prank(buyer);
        docking.dockAtPlanet(fBuyer2, mainPlanetId, 168, type(uint256).max);

        // Buyer purchases 1st ship at MAIN PLANET -> only 3% tax (30 FUEL), NOT 70% (700 FUEL)!
        uint256 sellerBefore = fuel.balanceOf(seller);
        uint256 supplyBefore = fuel.totalSupply();
        vm.prank(buyer);
        (uint256 taxBurned, bool boundFirst) = shipyard.buyListedShip(listing1, fBuyer1);
        assertEq(taxBurned, 30e18);
        assertTrue(boundFirst);
        assertEq(fuel.balanceOf(seller), sellerBefore + 970e18);
        assertEq(fuel.totalSupply(), supplyBefore - 30e18);
        assertTrue(roster.isFirstPurchaseBoundShip(fBuyer1, 0));

        // Adversarial 1: Buyer tries to resell their first-purchase bound ship -> REVERT!
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.FirstPurchaseShipNonTransferable.selector, fBuyer1, 0));
        shipyard.listShipForSale(fBuyer1, 0, 1_200e18);

        // Adversarial 2: Buyer adds a 2nd ship then tries to split the 1st bound ship to fBuyer2 -> REVERT!
        vm.prank(seller);
        uint256 listing2 = shipyard.listShipForSale(fSeller, 0, 1_000e18);
        vm.prank(buyer);
        (, bool boundSecond) = shipyard.buyListedShip(listing2, fBuyer1);
        assertFalse(boundSecond); // 2nd purchased ship is NOT bound!
        assertFalse(roster.isFirstPurchaseBoundShip(fBuyer1, 1));

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(FleetRoster.CannotTransferBoundFirstPurchaseShip.selector, fBuyer1, 0));
        roster.splitShipFromFleet(fBuyer1, 0, fBuyer2);

        // Non-bound 2nd ship (index 1) CAN be listed for resale normally
        vm.prank(buyer);
        uint256 resaleListing = shipyard.listShipForSale(fBuyer1, 1, 900e18);
        assertGt(resaleListing, 0);
    }

    /// @notice Adversarial: Pro Shipyard cost boundary — 30%-40% discount (default 35%),
    ///         high sunk cost breaks even only at mass production, and lapses when maintenance expires.
    function test_S11g_AdversarialProShipyardCostBoundaryAndMaintenanceLapse() public {
        // Discount bounds guard [30%, 40%]
        vm.expectRevert(abi.encodeWithSelector(Shipyard.InvalidProDiscountBps.selector, 2_999));
        shipyard.setProShipyardDiscountBps(2_999);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.InvalidProDiscountBps.selector, 4_001));
        shipyard.setProShipyardDiscountBps(4_001);

        // Before Pro Shipyard: retail quote for Assault (101) = 150 FUEL, 60 Sil, 30 Hex, 15 Cry
        (uint256 rFuel, uint256 rSil, uint256 rHex, uint256 rCry, bool rPro) =
            shipyard.quoteEffectiveBuildCost(mainPlanetId, 101);
        assertEq(rFuel, 150e18);
        assertEq(rSil, 60);
        assertEq(rHex, 30);
        assertEq(rCry, 15);
        assertFalse(rPro);

        // Build Pro Shipyard (high sunk cost: 2,000 FUEL + 500 Sil + 250 Hex + 100 Cry)
        uint256 fuelBefore = fuel.balanceOf(factory);
        vm.prank(factory);
        shipyard.buildProShipyard(mainPlanetId);
        assertEq(fuelBefore - fuel.balanceOf(factory), 2_000e18);
        assertTrue(shipyard.isProShipyardActive(mainPlanetId));

        // Active Pro Shipyard gives 35% discount (65% of retail)
        (uint256 pFuel, uint256 pSil, uint256 pHex, uint256 pCry, bool pPro) =
            shipyard.quoteEffectiveBuildCost(mainPlanetId, 101);
        assertEq(pFuel, 97.5e18); // exact 35% below 150 FUEL
        assertEq(pSil, 39);       // exact 35% below 60 Sil
        assertEq(pHex, 19);       // floor(30 * 65%)
        assertEq(pCry, 9);        // floor(15 * 65%)
        assertTrue(pPro);

        // Cost boundary invariant: 1 ship at Pro Shipyard costs MORE total FUEL (2,097.5 > 150),
        // while 40 ships mass-produced costs LESS total FUEL (2,000 + 40*97.5 = 5,900 < 6,000)!
        assertGt(shipyard.proBuildFuelCost() + pFuel, rFuel);
        assertLt(shipyard.proBuildFuelCost() + 40 * pFuel, 40 * rFuel);

        // Actual build at Pro Shipyard consumes exact discounted cost
        uint256 fFactory = fsm.createFleet(factory, 1, keccak256("factory_f"));
        vm.prank(factory);
        docking.dockAtPlanet(fFactory, mainPlanetId, 168, type(uint256).max);
        uint256 facFuelBefore = fuel.balanceOf(factory);
        vm.prank(factory);
        shipyard.buildShip(fFactory, 101);
        assertEq(facFuelBefore - fuel.balanceOf(factory), 97.5e18);

        // Adversarial maintenance lapse: warp past 1 day -> Pro Shipyard loses discount until maintenance paid!
        vm.warp(block.timestamp + 1 days + 1);
        assertFalse(shipyard.isProShipyardActive(mainPlanetId));
        (uint256 lapsedFuel,,,, bool lapsedPro) = shipyard.quoteEffectiveBuildCost(mainPlanetId, 101);
        assertEq(lapsedFuel, 150e18);
        assertFalse(lapsedPro);

        // Paying 2 days maintenance restores 35% discount immediately
        vm.prank(factory);
        shipyard.payProShipyardMaintenance(mainPlanetId, 2);
        assertTrue(shipyard.isProShipyardActive(mainPlanetId));
        (uint256 resumedFuel,,,, bool resumedPro) = shipyard.quoteEffectiveBuildCost(mainPlanetId, 101);
        assertEq(resumedFuel, 97.5e18);
        assertTrue(resumedPro);
    }
}
