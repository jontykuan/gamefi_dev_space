// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {Extractor} from "../src/world/Extractor.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {GameConfig} from "../src/core/GameConfig.sol";

/// @notice R-04 FacilityRegistry dual-slot & shared vein reserve unit & adversarial tests.
contract FacilityRegistryTest is Test {
    PlanetNFT public planets;
    PlanetInfra public infra;
    PlanetDocking public docking;
    Extractor public legacyExtractor;
    FacilityRegistry public facilities;
    FleetStateMachine public fsm;
    CargoLedger public ledger;
    DirectionTokens public tokens;
    FuelToken public fuel;
    GameConfig public config;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        vm.warp(10_000);
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        fsm = new FleetStateMachine();
        tokens = new DirectionTokens();
        fuel = new FuelToken();
        config = new GameConfig();
        ledger = new CargoLedger(address(fsm), address(tokens));
        docking = new PlanetDocking(address(fsm), 8);
        legacyExtractor = new Extractor(address(planets), address(fsm), address(ledger));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));

        infra.setGameConfig(address(config));
        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setPlanetInfra(address(infra));
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(legacyExtractor), true);

        facilities.setGameConfig(address(config));
        facilities.setAuthorizedVeinConsumer(address(legacyExtractor), true);
        legacyExtractor.setGameConfig(address(config));
        legacyExtractor.setResourceTokens(address(tokens));
        legacyExtractor.setFacilityRegistry(address(facilities));

        tokens.setOperator(address(facilities), true);
        tokens.setOperator(address(legacyExtractor), true);

        // Give alice FUEL & Hex Steel (ID 4) for CommRelay #1 build and demolish fees
        fuel.mint(alice, 500e18);
        tokens.mint(alice, 4, 20);
        vm.prank(alice);
        fuel.approve(address(facilities), type(uint256).max);
    }

    function testInfraDualSlotsBerthsAndNamedExtractors() public {
        // Verify Infra Lv.0..3 tables: berths [2,5,15,40], comm [0,1,2,3], extract [0,1,3,5]
        assertEq(infra.berthCapForLevel(0), 2);
        assertEq(infra.berthCapForLevel(1), 5);
        assertEq(infra.berthCapForLevel(2), 15);
        assertEq(infra.berthCapForLevel(3), 40);

        assertEq(infra.commSlotCapForLevel(0), 0);
        assertEq(infra.commSlotCapForLevel(1), 1);
        assertEq(infra.commSlotCapForLevel(2), 2);
        assertEq(infra.commSlotCapForLevel(3), 3);

        assertEq(infra.extractSlotCapForLevel(0), 0);
        assertEq(infra.extractSlotCapForLevel(1), 1);
        assertEq(infra.extractSlotCapForLevel(2), 3);
        assertEq(infra.extractSlotCapForLevel(3), 5);

        // Verify 4 named extractors map to finalized resource IDs (1, 2, 3, 5)
        assertEq(facilities.getFacilityDef(facilities.EXT_SILICON()).resourceId, 1);
        assertEq(facilities.getFacilityDef(facilities.EXT_CRYSTAL()).resourceId, 2);
        assertEq(facilities.getFacilityDef(facilities.EXT_SUBSPACE()).resourceId, 3);
        assertEq(facilities.getFacilityDef(facilities.EXT_BARYON()).resourceId, 5);

        // Verify PlanetDocking enforces Lv.0 berth cap = 2
        planets.mintPlanet(alice, 1, 1, 10_000, 2); // dummy Silent Harbor #1
        uint256 p1 = planets.mintPlanet(alice, 1, 1, 10_000, 2);
        uint256 f1 = fsm.createFleet(alice, 1, bytes32(uint256(1)));
        uint256 f2 = fsm.createFleet(alice, 1, bytes32(uint256(2)));
        uint256 f3 = fsm.createFleet(alice, 1, bytes32(uint256(3)));

        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, f1, p1);
        docking.dockAtPlanet(f1, p1, 168, type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, f2, p1);
        docking.dockAtPlanet(f2, p1, 168, type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, f3, p1);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BerthsFullCandidateRequired.selector, p1));
        docking.dockAtPlanet(f3, p1, 168, type(uint256).max);

        // Upgrading Infra to Lv.1 raises berth cap to 5 -> 3rd fleet docks immediately
        infra.setInfraLevel(p1, 1);
        LegacyDockAlign.align(vm, planets, fsm, f3, p1);
        docking.dockAtPlanet(f3, p1, 168, type(uint256).max);
        vm.stopPrank();
        assertEq(docking.getDockedFleets(p1).length, 3);
    }

    function testOverScaleAndBuildCooldownRevert() public {
        // Planet maxScale = 1, Infra Lv.2 (extractCap = 3)
        uint256 p1 = planets.mintPlanet(alice, 1, 1, 50_000, 1);
        vm.startPrank(alice);
        infra.setInfraLevel(p1, 2);

        uint8 extSilicon = facilities.EXT_SILICON();
        // Over-scale: level 2 > maxScale 1 reverts
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.ExceedsPlanetMaxScale.selector, p1, 2, 1));
        facilities.buildExtractor(p1, extSilicon, 2);

        // Valid Lv.1 build succeeds
        facilities.buildExtractor(p1, extSilicon, 1);

        // Cooldown not elapsed (30m < 1h) reverts BuildCooldownActive
        uint64 expectedAllowed = uint64(block.timestamp + facilities.buildCooldownSeconds());
        vm.warp(block.timestamp + 30 minutes);
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.BuildCooldownActive.selector, p1, expectedAllowed));
        facilities.buildExtractor(p1, extSilicon, 1);

        // After cooldown elapses, 2nd build succeeds
        vm.warp(expectedAllowed);
        uint256 inst2 = facilities.buildExtractor(p1, facilities.EXT_SILICON(), 1);
        assertEq(inst2, 2);
        vm.stopPrank();
    }

    function testNoVeinPlanetBuildReverts() public {
        // Planet with zero reserves (no vein)
        uint256 barrenPlanet = planets.mintPlanet(alice, 1, 1, 0, 2);
        // Planet with Silicon Iron (ID 1) vein only
        uint256 siliconPlanet = planets.mintPlanet(alice, 1, 1, 10_000, 2);

        vm.startPrank(alice);
        infra.setInfraLevel(barrenPlanet, 1);
        infra.setInfraLevel(siliconPlanet, 1);

        uint8 extSilicon = facilities.EXT_SILICON();
        uint8 extCrystal = facilities.EXT_CRYSTAL();
        // Building on barren planet reverts NoMatchingVeinOnPlanet
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.NoMatchingVeinOnPlanet.selector, barrenPlanet, 1));
        facilities.buildExtractor(barrenPlanet, extSilicon, 1);

        // Building Crystal extractor (ID 2) on Silicon-only planet reverts NoMatchingVeinOnPlanet
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.NoMatchingVeinOnPlanet.selector, siliconPlanet, 2));
        facilities.buildExtractor(siliconPlanet, extCrystal, 1);
        vm.stopPrank();
    }

    function testDemolishExtractorCannotSwapForCommSlot() public {
        // Planet at Infra Lv.1: commCap = 1, extractCap = 1 (strictly isolated)
        uint256 p1 = planets.mintPlanet(alice, 1, 1, 10_000, 2);
        vm.startPrank(alice);
        infra.setInfraLevel(p1, 1);

        // Fill comm slot (1/1) and extract slot (1/1)
        facilities.buildCommFacility(p1);
        uint256 inst1 = facilities.buildExtractor(p1, facilities.EXT_SILICON(), 1);

        // Demolish the extractor -> extract slot frees (0/1), burns 20 FUEL
        uint256 fuelBefore = fuel.balanceOf(alice);
        facilities.demolishExtractor(inst1);
        assertEq(fuelBefore - fuel.balanceOf(alice), facilities.DEMOLISH_FUEL_COST());
        assertEq(facilities.activeExtractCount(p1), 0);
        assertEq(facilities.activeCommCount(p1), 1);

        // Attempt to build a 2nd comm facility using the freed extract slot -> MUST revert CommSlotsFull
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.CommSlotsFull.selector, p1, 1, 1));
        facilities.buildCommFacility(p1);
        vm.stopPrank();
    }

    function testThreeStackedExtractorsLowVeinInterleavedClaimAndDemolishZeroOvermint() public {
        // Planet at Infra Lv.2 (extractCap = 3), maxScale = 2, Silicon Iron vein with only 50 remaining (R-08 10x rate)
        uint256 initialVein = 50;
        uint256 p1 = planets.mintPlanet(alice, 1, 1, initialVein, 2);

        vm.startPrank(alice);
        infra.setInfraLevel(p1, 2);

        // Build 3 stacked EXT_SILICON Lv.1 extractors (rate = 100 * 1 * 2 = 200/hr each), spacing by 1h cooldown
        uint256 inst1 = facilities.buildExtractor(p1, facilities.EXT_SILICON(), 1);
        vm.warp(block.timestamp + 1 hours);
        uint256 inst2 = facilities.buildExtractor(p1, facilities.EXT_SILICON(), 1);
        vm.warp(block.timestamp + 1 hours);
        uint256 inst3 = facilities.buildExtractor(p1, facilities.EXT_SILICON(), 1);

        // 4th extractor exceeds Lv.2 extractCap = 3 -> reverts
        uint8 extSilicon = facilities.EXT_SILICON();
        vm.warp(block.timestamp + 1 hours);
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.ExtractSlotsFull.selector, p1, 3, 3));
        facilities.buildExtractor(p1, extSilicon, 1);

        // At this timestamp (t + 3h):
        // inst1 ran 3h => computed 600 (> 500 remaining)
        // inst2 ran 2h => computed 400
        // inst3 ran 1h => computed 200
        // Let's instead claim inst3 first (200), then demolish inst2 (computed 400, capped to remaining 300),
        // then claim inst1 (computed 600, capped to remaining 0), then demolish inst1 (0, burns 20 FUEL).
        vm.stopPrank();
        tokens.setOperator(address(this), true);
        tokens.mint(alice, 1, 3);
        fuel.mint(alice, 10e18);
        vm.startPrank(alice);
        uint256 fuelBefore = fuel.balanceOf(alice);

        uint256 y3 = facilities.claimExtractorOutput(inst3);
        assertEq(y3, 10);
        assertEq(facilities.getVeinRemaining(p1, 1), 40);

        // Demolish inst2 settles unclaimed yield FIRST (20) and burns 20 FUEL
        uint256 y2 = facilities.demolishExtractor(inst2);
        assertEq(y2, 20);
        assertEq(facilities.getVeinRemaining(p1, 1), 20);

        // Claim inst1 capped at remaining 20
        uint256 y1 = facilities.claimExtractorOutput(inst1);
        assertEq(y1, 20);

        // Demolish inst1 => settledYield == 0, still burns 20 FUEL, no refund
        uint256 y1Demo = facilities.demolishExtractor(inst1);
        assertEq(y1Demo, 0);

        // S-23: Verify legacy Extractor is permanently deprecated
        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        legacyExtractor.installExtractor(p1, 1);
        vm.stopPrank();

        uint256 totalMinted = tokens.balanceOf(alice, 1);
        assertEq(totalMinted, initialVein);
        assertLe(totalMinted, initialVein);
        assertEq(facilities.getVeinRemaining(p1, 1), 0);
        assertEq(fuelBefore - fuel.balanceOf(alice), 2 * facilities.DEMOLISH_FUEL_COST() + 3e18);
    }

    function testERC4907RenterCanMaintainCannotDemolish() public {
        uint256 p1 = planets.mintPlanet(alice, 1, 1, 10_000, 2);
        vm.startPrank(alice);
        infra.setInfraLevel(p1, 1);
        uint256 inst1 = facilities.buildExtractor(p1, facilities.EXT_SILICON(), 1);
        planets.setUser(p1, bob, uint64(block.timestamp + 7 days));
        vm.stopPrank();

        // Advance 3 hours: ERC-4907 renter (bob) CAN maintain to reset duty cycle
        vm.warp(block.timestamp + 3 hours);
        vm.prank(bob);
        facilities.maintainExtractor(inst1);
        assertEq(facilities.getExtractorInstance(inst1).lastMaintainAt, uint64(block.timestamp));

        // ERC-4907 renter (bob) CANNOT demolish -> reverts OnlyPlanetOwnerCanDemolish
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.OnlyPlanetOwnerCanDemolish.selector, bob, p1));
        facilities.demolishExtractor(inst1);

        // Planet owner (alice) CAN demolish, settling accrued 3h output (60) + S-21 claim maintenance fee (ceil(60*2%)=2 sil, ceil(60*0.5%)=1 FUEL) and burning 20 FUEL
        tokens.setOperator(address(this), true);
        tokens.mint(alice, 1, 1);
        uint256 fuelBefore = fuel.balanceOf(alice);
        vm.prank(alice);
        uint256 settled = facilities.demolishExtractor(inst1);
        assertEq(settled, 30);
        assertEq(tokens.balanceOf(alice, 1), 30);
        assertEq(fuelBefore - fuel.balanceOf(alice), facilities.DEMOLISH_FUEL_COST() + 1e18);
        assertFalse(facilities.getExtractorInstance(inst1).active);
    }
}
