// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

/// @notice S-03 unit & adversarial tests:
///         1. EXT_SUPERCOND (晶簇冷卻池): Lv.1 cost (100 FUEL + 35 Hex Steel + 10 Crystal), rates 5/9/12,
///            shared veinRemaining zero over-minting, no-vein revert.
///         2. CommRelay #1/#2/#3 tiered build costs, slot & Infra level guards, comm radius / daily quota /
///            inter-planet transfer threshold unlocks (2 -> ID1-5/7, 3 -> ID6/8).
///         3. v5.8 Table 3 hull capacities (Assault 600, Disruptor 800, Pioneer 1000, Shield 1600) and
///            reserved miningBonusBps / salvageRecoveryBps defaulting to 10000.
///         4. Hard-coded bound FUEL policy: docking fee to planet owner requires tradable FUEL (bound reverts);
///            pure Burn sinks (tow, demolish, maintain, build) consume bound FUEL first.
contract SupercondCommAndBoundFuelTest is Test {
    GameConfig public config;
    ResourceRegistry public resources;
    ShipHullRegistry public hulls;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetInfra public infra;
    PlanetDocking public docking;
    FacilityRegistry public facilities;
    OrderbookMarket public market;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        resources = new ResourceRegistry();
        hulls = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        docking = new PlanetDocking(address(fsm), 8);
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));

        ledger.setGameConfig(address(config));
        ledger.setFuelToken(address(fuel));
        ledger.setResourceRegistry(address(resources));
        ledger.setShipHullRegistry(address(hulls));
        ledger.setAuthorizedModule(address(this), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(facilities), true);

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(ledger), true);

        infra.setGameConfig(address(config));
        infra.setResourceRegistry(address(resources));
        infra.setFacilityRegistry(address(facilities));
        infra.setAuthorizedMarket(address(market), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setPlanetInfra(address(infra));
        docking.setFuelToken(address(fuel));
        docking.setResourceTokens(address(tokens));

        facilities.setGameConfig(address(config));
        facilities.setCargoLedger(address(ledger));

        market.setCargoLedger(address(ledger));
        ledger.setAuthorizedModule(address(market), true);

        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(facilities), true);
        tokens.setOperator(address(market), true);
        fuel.setMinter(address(market), true);
        fuel.setMinter(address(ledger), true);
    }

    function testS03_ExtSupercondBuildCostRates5_9_12SharedVeinAndNoVeinRevert() public {
        uint8 extSuper = facilities.EXT_SUPERCOND();
        FacilityRegistry.FacilityDef memory def = facilities.getFacilityDef(extSuper);
        assertEq(def.resourceId, 7);
        assertEq(def.code, "EXT_SUPERCOND");

        FacilityRegistry.ExtractorBuildCost memory lv1Cost = facilities.getExtractorBuildCost(extSuper, 1);
        assertEq(lv1Cost.fuelCost, 100e18);
        assertEq(lv1Cost.hexSteelCost, 35);
        assertEq(lv1Cost.crystalCost, 10);

        // Planet without ID 7 vein (only Silicon ID 1) MUST revert NoMatchingVeinOnPlanet(pNoSuper, 7)
        uint256 pNoSuper = planets.mintPlanet(alice, 1, 1, 10_000, 3);
        // Planet WITH ID 7 vein (small reserve = 30 to test shared vein zero over-minting)
        uint256 pSuper = planets.mintPlanet(alice, 2, 7, 30, 3);

        fuel.mint(alice, 1_000e18);
        tokens.mint(alice, 4, 500); // Hex Steel
        tokens.mint(alice, 2, 200); // Resonance Crystal

        vm.startPrank(alice);
        fuel.approve(address(facilities), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        infra.setInfraLevel(pNoSuper, 3);
        infra.setInfraLevel(pSuper, 3);

        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.NoMatchingVeinOnPlanet.selector, pNoSuper, 7));
        facilities.buildExtractor(pNoSuper, extSuper, 1);

        // Build Lv.1 EXT_SUPERCOND on pSuper: burns 100 FUEL + 35 Hex Steel + 10 Crystal; rate = 5/hr
        uint256 fuelBefore = fuel.balanceOf(alice);
        uint256 hexBefore = tokens.balanceOf(alice, 4);
        uint256 crysBefore = tokens.balanceOf(alice, 2);

        uint256 id1 = facilities.buildExtractor(pSuper, extSuper, 1);
        assertEq(fuelBefore - fuel.balanceOf(alice), 100e18);
        assertEq(hexBefore - tokens.balanceOf(alice, 4), 35);
        assertEq(crysBefore - tokens.balanceOf(alice, 2), 10);
        assertEq(facilities.getExtractorInstance(id1).ratePerHour, 5);

        // Advance 1h cooldown -> build Lv.2 (rate = 9/hr)
        vm.warp(block.timestamp + 1 hours);
        uint256 id2 = facilities.buildExtractor(pSuper, extSuper, 2);
        assertEq(facilities.getExtractorInstance(id2).ratePerHour, 9);

        // Advance 1h cooldown -> build Lv.3 (rate = 12/hr)
        vm.warp(block.timestamp + 1 hours);
        uint256 id3 = facilities.buildExtractor(pSuper, extSuper, 3);
        assertEq(facilities.getExtractorInstance(id3).ratePerHour, 12);

        // Advance 2 hours:
        // id1 ran 4h (dutyCap 4h) -> computed 20
        // id2 ran 3h -> computed 27
        // id3 ran 2h -> computed 24
        // Total computed = 71, but shared veinRemaining[pSuper][7] == 30 -> strictly zero over-mint!
        vm.stopPrank();
        tokens.setOperator(address(this), true);
        tokens.mint(alice, 1, 10);
        fuel.mint(alice, 10e18);
        vm.startPrank(alice);
        vm.warp(block.timestamp + 2 hours);
        uint256 y1 = facilities.claimExtractorOutput(id1);
        assertEq(y1, 20);
        assertEq(facilities.getVeinRemaining(pSuper, 7), 10);

        uint256 y2 = facilities.claimExtractorOutput(id2);
        assertEq(y2, 10);
        assertEq(facilities.getVeinRemaining(pSuper, 7), 0);

        uint256 y3 = facilities.claimExtractorOutput(id3);
        assertEq(y3, 0);
        assertEq(tokens.balanceOf(alice, 7), 30);
        vm.stopPrank();
    }

    function testS03_CommRelayBuild123CostsSlotInfraCapsAndUnlockProgression() public {
        uint256 p1 = planets.mintPlanet(alice, 1, 7, 50_000, 3);

        fuel.mint(alice, 1_000e18);
        tokens.mint(alice, 4, 200); // Hex Steel
        tokens.mint(alice, 7, 100); // Superconducting Cluster
        fuel.mint(bob, 500e18);
        tokens.mint(bob, 1, 100);
        tokens.mint(bob, 6, 100);

        vm.prank(bob);
        fuel.approve(address(market), type(uint256).max);

        vm.startPrank(alice);
        fuel.approve(address(facilities), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);

        // Infra Lv.0: commSlotCap == 0 -> building #1 reverts CommSlotsFull; radius=50, quota=0
        assertEq(infra.getCommRadius(p1), 50);
        assertEq(infra.getRemainingDailyQuota(p1, bob), 0);
        assertFalse(infra.canInterPlanetTransfer(p1, 1));
        assertFalse(infra.canInterPlanetTransfer(p1, 7));
        assertFalse(infra.canInterPlanetTransfer(p1, 6));

        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.CommSlotsFull.selector, p1, 0, 0));
        facilities.buildCommFacility(p1);

        // Upgrade Infra to Lv.1 (commCap = 1) -> build CommRelay #1 (50 FUEL + 20 Hex Steel, 0 Supercond)
        infra.setInfraLevel(p1, 1);
        uint256 f0 = fuel.balanceOf(alice);
        uint256 h0 = tokens.balanceOf(alice, 4);
        uint256 s0 = tokens.balanceOf(alice, 7);
        facilities.buildCommFacility(p1);

        assertEq(f0 - fuel.balanceOf(alice), 50e18);
        assertEq(h0 - tokens.balanceOf(alice, 4), 20);
        assertEq(s0 - tokens.balanceOf(alice, 7), 0);
        assertEq(infra.getCommRadius(p1), 100);
        assertEq(infra.getRemainingDailyQuota(p1, bob), 1_000);
        assertFalse(infra.canInterPlanetTransfer(p1, 1));
        assertFalse(infra.canInterPlanetTransfer(p1, 7));
        assertFalse(infra.canInterPlanetTransfer(p1, 6));

        // Building #2 while Infra is still Lv.1 MUST revert CommSlotsFull(p1, 1, 1)
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.CommSlotsFull.selector, p1, 1, 1));
        facilities.buildCommFacility(p1);

        // Upgrade Infra to Lv.2 (commCap = 2) -> build CommRelay #2 (120 FUEL + 40 Hex Steel + 12 Supercond)
        infra.setInfraLevel(p1, 2);
        f0 = fuel.balanceOf(alice);
        h0 = tokens.balanceOf(alice, 4);
        s0 = tokens.balanceOf(alice, 7);
        facilities.buildCommFacility(p1);

        assertEq(f0 - fuel.balanceOf(alice), 120e18);
        assertEq(h0 - tokens.balanceOf(alice, 4), 40);
        assertEq(s0 - tokens.balanceOf(alice, 7), 12);
        assertEq(infra.getCommRadius(p1), 500);
        assertEq(infra.getRemainingDailyQuota(p1, bob), 5_000);
        // 2 CommRelays unlock ID1-5 & ID7, while ID6 & ID8 remain locked
        assertTrue(infra.canInterPlanetTransfer(p1, 1));
        assertTrue(infra.canInterPlanetTransfer(p1, 5));
        assertTrue(infra.canInterPlanetTransfer(p1, 7));
        assertFalse(infra.canInterPlanetTransfer(p1, 6));
        assertFalse(infra.canInterPlanetTransfer(p1, 8));

        // Building #3 while Infra is still Lv.2 MUST revert CommSlotsFull(p1, 2, 2)
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.CommSlotsFull.selector, p1, 2, 2));
        facilities.buildCommFacility(p1);
        vm.stopPrank();

        // At 2 CommRelays, OrderbookMarket still blocks ID 6 (requires 3)
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetInfra.InsufficientCommForResourceTransfer.selector, p1, 6, 2, 3)
        );
        market.placeOrder(p1, 6, 5, 1e18, uint64(block.number + 100));

        // Upgrade Infra to Lv.3 (commCap = 3) -> build CommRelay #3 (300 FUEL + 80 Hex Steel + 30 Supercond)
        vm.startPrank(alice);
        infra.setInfraLevel(p1, 3);
        f0 = fuel.balanceOf(alice);
        h0 = tokens.balanceOf(alice, 4);
        s0 = tokens.balanceOf(alice, 7);
        facilities.buildCommFacility(p1);

        assertEq(f0 - fuel.balanceOf(alice), 300e18);
        assertEq(h0 - tokens.balanceOf(alice, 4), 80);
        assertEq(s0 - tokens.balanceOf(alice, 7), 30);

        (uint8 commCount, uint256 commRadius, uint256 dailyQuota, bool stdUnlocked, bool rareUnlocked) =
            infra.getCommTierCapabilities(p1);
        assertEq(commCount, 3);
        assertEq(commRadius, 1_200);
        assertEq(dailyQuota, 25_000);
        assertTrue(stdUnlocked);
        assertTrue(rareUnlocked);
        assertTrue(infra.canInterPlanetTransfer(p1, 6));
        assertTrue(infra.canInterPlanetTransfer(p1, 8));

        // Building #4 reverts CommSlotsFull(p1, 3, 3)
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.CommSlotsFull.selector, p1, 3, 3));
        facilities.buildCommFacility(p1);
        vm.stopPrank();

        // At 3 CommRelays, OrderbookMarket now accepts ID 6 order (weight 5 * 10 = 50 out of 25,000)
        vm.prank(bob);
        market.placeOrder(p1, 6, 5, 1e18, uint64(block.number + 100));
        assertEq(infra.getRemainingDailyQuota(p1, bob), 25_000 - 50);
    }

    function testS03_HullCapacitiesV58AndBonusFields() public {
        // v5.8 Table 3: Pioneer 1,000, Assault 600, Shield 1,600, Disruptor 800; all bonus fields default 10,000
        assertEq(hulls.getCargoCapacity(0), 400); // S-12e
        assertEq(hulls.getCargoCapacity(101), 600);
        assertEq(hulls.getCargoCapacity(201), 1_600);
        assertEq(hulls.getCargoCapacity(301), 800);

        uint16[4] memory ids = [uint16(0), uint16(101), uint16(201), uint16(301)];
        for (uint256 i = 0; i < ids.length; ++i) {
            ShipHullRegistry.ShipHull memory h = hulls.getShipHull(ids[i]);
            assertEq(h.miningBonusBps, ids[i] == 0 ? 5_000 : 10_000); // S-12e
            assertEq(h.salvageRecoveryBps, 10_000);
        }

        // Verify CargoLedger enforces Assault 600 and Disruptor 800
        uint256 fAssault = fsm.createFleet(alice, 1, bytes32(uint256(101)));
        uint256 fDisruptor = fsm.createFleet(alice, 1, bytes32(uint256(301)));
        ledger.setFleetHullModel(fAssault, 101);
        ledger.setFleetHullModel(fDisruptor, 301);

        (,,, uint256 capAssault) = ledger.getCargoUsage(fAssault);
        (,,, uint256 capDisruptor) = ledger.getCargoUsage(fDisruptor);
        assertEq(capAssault, 600);
        assertEq(capDisruptor, 800);
    }

    function testS03_BoundFuelPolicyDockingFeeRevertsPureBurnPriorityBound() public {
        // Planet owned by Alice with docking fee = 5 FUEL/hr
        uint256 p1 = planets.mintPlanet(alice, 1, 1, 10_000, 2);
        vm.startPrank(alice);
        infra.setInfraLevel(p1, 2);
        infra.setPlanetDockingFeePerHour(p1, 5e18);
        vm.stopPrank();

        // Bob has 100 bound FUEL, 0 unbound FUEL
        ledger.creditBound(bob, 0, 100e18);
        uint256 fBob = fsm.createFleet(bob, 1, bytes32(uint256(77)));

        // 1. Docking fee paid to planet owner MUST use tradable FUEL -> bound-only reverts BoundFuelForbiddenForDockingFee
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDocking.BoundFuelForbiddenForDockingFee.selector, bob, 10e18, 0, 100e18)
        );
        docking.dockAtPlanet(fBob, p1, 2, 5e18);

        // Once Bob has tradable FUEL, docking succeeds and bound FUEL remains untouched (100e18)
        fuel.mint(bob, 10e18);
        vm.startPrank(bob);
        fuel.approve(address(docking), 10e18);
        docking.dockAtPlanet(fBob, p1, 2, 5e18);
        vm.stopPrank();
        assertEq(fuel.balanceOf(alice), 10e18);
        assertEq(ledger.getBoundBalance(bob, 0), 100e18);

        // 2. Pure Burn: Tow rescue consumes bound FUEL FIRST (50e18 from bound, 0 from unbound)
        vm.prank(bob);
        docking.undock(fBob);
        vm.prank(bob);
        ledger.towFleetToDefaultPlanet(fBob);
        assertEq(ledger.getBoundBalance(bob, 0), 50e18);

        // 3. Pure Burn: Demolish & Maintain in FacilityRegistry consume bound FUEL FIRST, then unbound remainder
        // Give Alice 15 bound FUEL + 20 unbound FUEL (total 35)
        ledger.creditBound(alice, 0, 15e18);
        // Alice currently has 10e18 unbound from Bob's docking fee; mint 10 more -> 20e18 unbound
        fuel.mint(alice, 10e18);
        facilities.setMaintainFuelCost(5e18);

        vm.startPrank(alice);
        fuel.approve(address(facilities), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        uint256 inst = facilities.buildExtractor(p1, facilities.EXT_SILICON(), 1);

        // Maintain costs 5 FUEL -> takes 5 from bound (15 -> 10), 0 from unbound (still 20)
        facilities.maintainExtractor(inst);
        assertEq(ledger.getBoundBalance(alice, 0), 10e18);
        assertEq(fuel.balanceOf(alice), 20e18);

        // Demolish costs 20 FUEL -> takes remaining 10 from bound (10 -> 0) + 10 from unbound (20 -> 10)
        facilities.demolishExtractor(inst);
        assertEq(ledger.getBoundBalance(alice, 0), 0);
        assertEq(fuel.balanceOf(alice), 10e18);
        vm.stopPrank();
    }
}
