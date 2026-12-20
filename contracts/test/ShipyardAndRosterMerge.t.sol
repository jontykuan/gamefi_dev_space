// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {IRepairBayProvider} from "../src/interfaces/IRepairBayProvider.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract MockRepairBayProvider is IRepairBayProvider {
    mapping(uint256 => uint8) public bayLevel;

    function setRepairBay(uint256 planetId, uint8 level) external {
        bayLevel[planetId] = level;
    }

    function hasRepairBay(uint256 planetId) external view override returns (bool) {
        return bayLevel[planetId] > 0;
    }

    function getRepairBayLevel(uint256 planetId) external view override returns (uint8) {
        return bayLevel[planetId];
    }
}

contract ShipyardAndRosterMergeTest is Test {
    GameConfig public config;
    ResourceRegistry public resourceRegistry;
    ShipHullRegistry public hullRegistry;
    FleetStateMachine public fsm;
    FleetRoster public roster;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PioneerShipNFT public pioneer;
    ShipModuleManager public modules;
    Shipyard public shipyard;
    PlanetNFT public planets;
    PlanetDocking public docking;
    MockRepairBayProvider public repairBays;

    address public alice = address(0xA11CE);
    address public planetOwner = address(0xCAFE);

    uint256 public mainPlanetId;
    uint256 public outerWithBay;
    uint256 public outerNoBay;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        resourceRegistry = new ResourceRegistry();
        hullRegistry = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        modules = new ShipModuleManager(
            address(fsm), address(ledger), address(hullRegistry), address(fuel), address(tokens)
        );
        shipyard = new Shipyard(
            address(fsm), address(hullRegistry), address(roster), address(ledger), address(config)
        );
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 8);
        repairBays = new MockRepairBayProvider();

        ledger.setGameConfig(address(config));
        ledger.setResourceRegistry(address(resourceRegistry));
        ledger.setShipHullRegistry(address(hullRegistry));
        ledger.setFleetRoster(address(roster));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(pioneer), true);
        ledger.setAuthorizedModule(address(shipyard), true);
        ledger.setAuthorizedModule(address(modules), true);
        ledger.setAuthorizedModule(address(docking), true);

        roster.setGameConfig(address(config));
        roster.setShipHullRegistry(address(hullRegistry));
        roster.setCargoLedger(address(ledger));
        roster.setShipModuleManager(address(modules));
        roster.setAuthorizedModule(address(shipyard), true);

        pioneer.setShipHullRegistry(address(hullRegistry));
        pioneer.setCargoLedger(address(ledger));

        fsm.setAuthorizedModule(address(pioneer), true);
        fsm.setAuthorizedModule(address(shipyard), true);
        fsm.setAuthorizedModule(address(modules), true);
        fsm.setAuthorizedModule(address(docking), true);

        fuel.setMinter(address(pioneer), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(modules), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));

        shipyard.setRepairBayProvider(address(repairBays));

        mainPlanetId = planets.mintPlanet(planetOwner, 0, 1, 100_000, 3); // ID 1
        outerWithBay = planets.mintPlanet(planetOwner, 2, 1, 50_000, 2); // ID 2
        outerNoBay = planets.mintPlanet(planetOwner, 3, 2, 50_000, 1); // ID 3
        repairBays.setRepairBay(outerWithBay, 1);
    }

    function testS04a_BuildT1ModelsAtMainPlanetAndRepairBayWithBoundMaterialsAndDynamicCargo() public {
        assertEq(config.MAX_ROSTER_SIZE(), 10);
        assertEq(config.maxRosterSize(), 10);

        // Mint Pioneer fleet (hull 0, cap 1,000) and dock at main planet (ID 1)
        vm.startPrank(alice);
        pioneer.claimStarterPack(); // +100e18 bound FUEL
        (, uint256 fAlice) = pioneer.mintPioneerShip(0, keccak256("alice_pioneer")); // -20e18 bound FUEL -> 80e18 left
        LegacyDockAlign.align(vm, planets, fsm, fAlice, mainPlanetId);
        docking.dockAtPlanet(fAlice, mainPlanetId, 168, type(uint256).max);
        vm.stopPrank();

        // Pioneer alone has 400 cargo capacity (S-12e)
        (,,, uint256 initCap) = ledger.getCargoUsage(fAlice);
        assertEq(initCap, 400);

        // Fund Alice with mixed bound + unbound FUEL and Table 3 minerals for 101 + 201 + 301
        // Total needed: 450e18 FUEL (80e18 bound + 370e18 unbound), 190 Silicon (100 bound + 90 unbound), 95 Hex Steel, 50 Crystal
        fuel.mint(alice, 400e18);
        ledger.creditBound(alice, 1, 100); // bound Silicon
        tokens.mint(alice, 1, 90);
        tokens.mint(alice, 4, 95);
        tokens.mint(alice, 2, 50);

        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);

        // Building soulbound Pioneer (0) in Shipyard reverts
        vm.expectRevert(abi.encodeWithSelector(Shipyard.HullNotBuildableInShipyard.selector, 0));
        shipyard.buildShip(fAlice, 0);

        // 1. Build 101 Assault (+600 cap) -> auto-seeds Pioneer (0, 400) + Assault (101, 600) = 1,000
        (uint256 len1, uint256 cap1) = shipyard.buildShip(fAlice, 101);
        assertEq(len1, 2);
        assertEq(cap1, 1_000);
        assertEq(ledger.getBoundBalance(alice, 0), 0); // 80e18 bound FUEL consumed first
        assertEq(ledger.getBoundBalance(alice, 1), 40); // 60 of 100 bound Silicon consumed first

        // 2. Build 201 Shield (+1,600 cap) -> total 2,600
        (uint256 len2, uint256 cap2) = shipyard.buildShip(fAlice, 201);
        assertEq(len2, 3);
        assertEq(cap2, 2_600);

        // 3. Undock and dock at outer planet WITHOUT repair bay -> reverts PlanetLacksRepairBay
        docking.undock(fAlice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, outerNoBay);
        docking.dockAtPlanet(fAlice, outerNoBay, 168, type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.PlanetLacksRepairBay.selector, outerNoBay));
        shipyard.buildShip(fAlice, 301);

        // 4. Move to outer planet WITH repair bay -> Build 301 Disruptor (+800 cap) -> total 3,400
        docking.undock(fAlice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, outerWithBay);
        docking.dockAtPlanet(fAlice, outerWithBay, 168, type(uint256).max);
        (uint256 len3, uint256 cap3) = shipyard.buildShip(fAlice, 301);
        assertEq(len3, 4);
        assertEq(cap3, 3_400);
        vm.stopPrank();

        // Verify CargoLedger dynamic capacity reflects merged roster (3,400) and FleetRoster ShipUnit[] entries
        (,,, uint256 liveCap) = ledger.getCargoUsage(fAlice);
        assertEq(liveCap, 3_400);

        uint16[] memory models = roster.getFleetHullModels(fAlice);
        assertEq(models.length, 4);
        assertEq(models[0], 0);
        assertEq(models[1], 101);
        assertEq(models[2], 201);
        assertEq(models[3], 301);

        CombatMath.ShipUnit[] memory units = roster.getFleetRoster(fAlice);
        assertEq(units.length, 4);
        assertEq(uint8(units[1].shipClass), uint8(IFleetState.ShipClass.Assault));
        assertEq(uint8(units[2].shipClass), uint8(IFleetState.ShipClass.Shield));
        assertEq(uint8(units[3].shipClass), uint8(IFleetState.ShipClass.Disruptor));
    }

    function testS04a_AdversarialUndockedInsufficientMaterialsMaxRoster10And16SlotCapNoOOG() public {
        uint256 fAlice = fsm.createFleet(alice, 0, keccak256("warfleet"));

        // 1. Undocked reverts FleetMustBeDocked
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.FleetMustBeDocked.selector, fAlice));
        shipyard.buildShip(fAlice, 201);

        LegacyDockAlign.align(vm, planets, fsm, fAlice, mainPlanetId);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, mainPlanetId, 168, type(uint256).max);

        // 2. Insufficient materials reverts
        vm.prank(alice);
        vm.expectRevert();
        shipyard.buildShip(fAlice, 201);

        // 3. Fund for 11 Shield ships (201) -> build 10 succeeds (16,000 cap), 11th reverts RosterCapacityReached
        fuel.mint(alice, 1_650e18);
        tokens.mint(alice, 1, 880);
        tokens.mint(alice, 4, 440);
        tokens.mint(alice, 2, 110);

        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        for (uint256 i = 0; i < 10; ++i) {
            shipyard.buildShip(fAlice, 201);
        }
        vm.expectRevert(abi.encodeWithSelector(Shipyard.RosterCapacityReached.selector, fAlice, 10, 10));
        shipyard.buildShip(fAlice, 201);
        vm.stopPrank();

        // 4. Expanded 16,000 cargo capacity holds 16 lootable types cleanly without OOG, 17th still hard-locked!
        (,,, uint256 expandedCap) = ledger.getCargoUsage(fAlice);
        assertEq(expandedCap, 16_000);

        for (uint16 rid = 1; rid <= 16; ++rid) {
            ledger.creditFleetCargo(fAlice, rid, 50);
        }
        (uint256 usedSlots, uint256 maxSlots,,) = ledger.getCargoUsage(fAlice);
        assertEq(usedSlots, 16);
        assertEq(maxSlots, 16);

        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoSlotLimitExceeded.selector, fAlice, 17));
        ledger.creditFleetCargo(fAlice, 17, 1);
    }

    function testS04a_SplitInvariantsLength2CargoCheckChargedTowAndSoulbound() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fSrc) = pioneer.mintPioneerShip(0, keccak256("src_fleet"));
        LegacyDockAlign.align(vm, planets, fsm, fSrc, mainPlanetId);
        docking.dockAtPlanet(fSrc, mainPlanetId, 168, type(uint256).max);
        vm.stopPrank();

        uint256 fDst = fsm.createFleet(alice, 0, keccak256("dst_fleet"));

        // Single-ship fleet (length < 2) cannot split
        uint256 fSingle = fsm.createFleet(alice, 0, keccak256("single_fleet"));
        LegacyDockAlign.align(vm, planets, fsm, fSingle, mainPlanetId);
        vm.prank(alice);
        docking.dockAtPlanet(fSingle, mainPlanetId, 168, type(uint256).max);
        fuel.mint(alice, 500e18);
        tokens.mint(alice, 1, 200);
        tokens.mint(alice, 4, 100);
        tokens.mint(alice, 2, 50);

        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        shipyard.buildShip(fSingle, 101); // roster length = 1
        vm.expectRevert(abi.encodeWithSelector(FleetRoster.CannotSplitSingleShipFleet.selector, fSingle, 1));
        roster.splitShipFromFleet(fSingle, 0, fDst);

        // Build Shield (201, +1,600) into Pioneer fleet (0, 1,000) -> total 2,600, length 2
        shipyard.buildShip(fSrc, 201);
        assertEq(roster.getRosterLength(fSrc), 2);

        // Invariant: cannot split soulbound Pioneer (index 0)
        vm.expectRevert(abi.encodeWithSelector(FleetRoster.CannotSplitSoulboundShip.selector, fSrc, 0));
        roster.splitShipFromFleet(fSrc, 0, fDst);

        // Invariant: cannot split while fleet has charged tow module
        modules.installModule(fSrc, modules.MODULE_TOW());
        modules.refillTowModule(fSrc);
        assertTrue(modules.towCharged(fSrc));
        vm.expectRevert(abi.encodeWithSelector(FleetRoster.CannotSplitChargedTowShip.selector, fSrc));
        roster.splitShipFromFleet(fSrc, 1, fDst);
        vm.stopPrank();

        vm.prank(alice);
        docking.undock(fSingle);
        vm.warp(block.timestamp + 25 hours);
        // Test cargo-capacity split guard on a clean 2-ship fleet (2x Shield = 3,200 cap)
        uint256 fClean = fsm.createFleet(alice, 0, keccak256("clean_split"));
        fuel.mint(alice, 300e18);
        tokens.mint(alice, 1, 160);
        tokens.mint(alice, 4, 80);
        tokens.mint(alice, 2, 20);
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fClean, mainPlanetId);
        docking.dockAtPlanet(fClean, mainPlanetId, 168, type(uint256).max);
        shipyard.buildShip(fClean, 201);
        shipyard.buildShip(fClean, 201);
        vm.stopPrank();

        // Load 2,000 weight of Crystal (ID 2, w=1) -> remaining cap after removing 1 Shield is 1,600 < 2,000 -> reverts
        ledger.creditFleetCargo(fClean, 2, 2_000);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(FleetRoster.SplitExceedsRemainingCargoCapacity.selector, fClean, 2_000, 1_600)
        );
        roster.splitShipFromFleet(fClean, 1, fDst);

        // Debit 500 weight -> 1,500 <= 1,600 -> split succeeds cleanly!
        ledger.debitFleetCargoForCombat(fClean, 2, 500);
        vm.prank(alice);
        roster.splitShipFromFleet(fClean, 1, fDst);

        assertEq(roster.getRosterLength(fClean), 1);
        assertEq(roster.getRosterLength(fDst), 1);
        (,,, uint256 srcCapAfter) = ledger.getCargoUsage(fClean);
        (,,, uint256 dstCapAfter) = ledger.getCargoUsage(fDst);
        assertEq(srcCapAfter, 1_600);
        assertEq(dstCapAfter, 1_600);
    }
}
