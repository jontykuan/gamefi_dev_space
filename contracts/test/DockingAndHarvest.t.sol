// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {Extractor} from "../src/world/Extractor.sol";

contract DockingAndHarvestTest is Test {
    GameConfig public config;
    FleetStateMachine public fsm;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetDocking public docking;
    Extractor public extractor;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public carol = address(0xCA201);

    uint256 public planetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fsm = new FleetStateMachine();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 1);
        extractor = new Extractor(address(planets), address(fsm), address(ledger));

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(extractor), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(extractor), true);
        ledger.setGameConfig(address(config));

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));

        extractor.setGameConfig(address(config));
        extractor.setResourceTokens(address(tokens));

        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(extractor), true);

        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        planetId = planets.mintPlanet(alice, 1, 3, 100_000, 2); // resourceId=3, maxScale=2
    }

    /// @notice A-02: Full berth lazy eviction protects active fleets and evicts >7d idle fleets (clearing stake).
    function test_G04a_A02_LazyEvictionFullBerthsActiveProtectedIdleEvicted() public {
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("f1"));
        uint256 f2 = fsm.createFleet(bob, 1, keccak256("f2"));

        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, f1, planetId);
        docking.dockAtPlanet(f1, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(f1);
        vm.stopPrank();

        // Bob cannot dock without candidate when berths full
        LegacyDockAlign.align(vm, planets, fsm, f2, planetId);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BerthsFullCandidateRequired.selector, planetId));
        docking.dockAtPlanet(f2, planetId, 168, type(uint256).max);

        // At 2h, Alice claims harvest -> touches lastActionAt, keeping fleet active
        vm.warp(block.timestamp + 2 hours);
        vm.prank(alice);
        uint256 harvested = docking.claimDockedHarvest(f1);
        assertEq(harvested, 26); // S-09e: 2h * 10 * scale(2) = 40 gross; 35% owner priority (14), 65% staker pool (26)

        // At exact 168h paidUntil boundary (2h + 166h = 7d from dockedAt) -> still protected
        vm.warp(block.timestamp + 166 hours);
        uint64 lastAction = fsm.getFleetInfo(f1).lastActionAt;
        LegacyDockAlign.align(vm, planets, fsm, f2, planetId);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.CandidateStillActive.selector, f1, lastAction));
        docking.dockAtPlanet(f2, planetId, 168, type(uint256).max, f1);

        // 1 second past 7 days since lastActionAt -> lazy eviction succeeds and clears Alice's harvest session
        vm.warp(block.timestamp + 1);
        LegacyDockAlign.align(vm, planets, fsm, f2, planetId);
        vm.prank(bob);
        docking.dockAtPlanet(f2, planetId, 168, type(uint256).max, f1);

        assertEq(fsm.getFleetInfo(f1).dockedPlanetId, 0);
        assertEq(fsm.getFleetInfo(f2).dockedPlanetId, planetId);
        (,,, bool active) = docking.harvestSessions(f1);
        assertFalse(active);
    }

    /// @notice Docked staking harvest credits fleet cargo (physical haul-back); planet infra auto-output credits address.
    function test_G04a_DockedHarvestIntoCargoVsInfraAutoOutputToAddress() public {
        uint256 f1 = fsm.createFleet(bob, 1, keccak256("bob_f1"));

        // 1. Bob docks and starts staking harvest -> goes into fleet cargo
        vm.startPrank(bob);
        LegacyDockAlign.align(vm, planets, fsm, f1, planetId);
        docking.dockAtPlanet(f1, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(f1);
        vm.stopPrank();

        // 2. S-23: Legacy Extractor install/claim are permanently deprecated
        vm.prank(alice);
        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        extractor.installExtractor(planetId, 1);

        vm.warp(block.timestamp + 3 hours);

        // Bob claims docked harvest -> credited to fleetCargo, NOT external wallet
        (uint256 pendingStake, uint16 rid) = docking.pendingDockedHarvest(f1);
        assertEq(rid, 3);
        assertEq(pendingStake, 39); // S-09e: 3h * 10 * scale(2) = 60 gross; 35% owner priority (21), 65% staker pool (39)
        vm.prank(bob);
        docking.claimDockedHarvest(f1);
        assertEq(ledger.getFleetCargo(f1, 3), 39);
        assertEq(tokens.balanceOf(bob, 3), 0);

        vm.prank(alice);
        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        extractor.claimInfraToAddress(planetId);
    }

    /// @notice Strict permission isolation across fleet owner, planet owner/renter, and stranger.
    function test_G04a_PermissionIsolationDockingHarvestAndInfra() public {
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("alice_f1"));

        // Stranger cannot dock Alice's fleet
        LegacyDockAlign.align(vm, planets, fsm, f1, planetId);
        vm.prank(carol);
        vm.expectRevert(PlanetDocking.UnauthorizedFleetOwner.selector);
        docking.dockAtPlanet(f1, planetId, 168, type(uint256).max);

        LegacyDockAlign.align(vm, planets, fsm, f1, planetId);
        vm.prank(alice);
        docking.dockAtPlanet(f1, planetId, 168, type(uint256).max);

        // Stranger cannot start/claim/undock Alice's fleet
        vm.prank(carol);
        vm.expectRevert(PlanetDocking.UnauthorizedFleetOwner.selector);
        docking.startDockedHarvest(f1);

        vm.prank(alice);
        docking.startDockedHarvest(f1);

        vm.prank(carol);
        vm.expectRevert(PlanetDocking.UnauthorizedFleetOwner.selector);
        docking.claimDockedHarvest(f1);

        vm.prank(carol);
        vm.expectRevert(PlanetDocking.UnauthorizedFleetOwner.selector);
        docking.undock(f1);

        // S-23: Legacy Extractor install & claim are permanently deprecated for all callers
        vm.prank(carol);
        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        extractor.installExtractor(planetId, 1);

        vm.prank(alice);
        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        extractor.installExtractor(planetId, 1);

        vm.prank(alice);
        planets.setUser(planetId, bob, uint64(block.timestamp + 1 days));
        vm.prank(bob);
        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        extractor.claimInfraToAddress(planetId);
        assertEq(tokens.balanceOf(bob, 3), 0);
    }

    /// @notice Comm-radius only (same sector, not physically docked) cannot load/unload cargo or start harvest.
    function test_G04a_UndockedInCommRadiusCannotLoadUnloadOrHarvest() public {
        uint256 f1 = fsm.createFleet(bob, 1, keccak256("bob_comm_only"));
        tokens.mint(bob, 3, 200);
        ledger.creditFleetCargo(f1, 3, 100);

        assertFalse(docking.isDockedAt(f1, planetId));

        vm.startPrank(bob);
        // Undocked fleet in same sector cannot loadCargo
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.OutOfPlanetCommRadius.selector, f1, planetId));
        ledger.loadCargo(f1, planetId, 3, 50);

        // Undocked fleet in same sector cannot unloadCargo
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.OutOfPlanetCommRadius.selector, f1, planetId));
        ledger.unloadCargo(f1, planetId, 3, 50);

        // Undocked fleet cannot startDockedHarvest
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.FleetNotDocked.selector, f1));
        docking.startDockedHarvest(f1);
        vm.stopPrank();
    }
}
