// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";

contract S28c_EvictPendingAndAccountingTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal ownerAddr = address(0x0A0A);
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    uint256 internal outerPlanet;

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.fuel().owner();

        vm.startPrank(deployer);
        outerPlanet = deploy.planets().mintPlanet(ownerAddr, 2, 1, 500_000, 3);
        deploy.fuel().mint(alice, 5_000e18);
        deploy.fuel().mint(bob, 5_000e18);
        vm.stopPrank();

        PlanetInfra infra = deploy.infra();
        vm.prank(ownerAddr);
        infra.setPlanetCoordsPublic(outerPlanet, true);
    }

    /// @notice S-28c #1: 3rd-party evict when cargo is full retains uncredited harvest in claimEvictedHarvestPending
    ///         and charges 0 owner tax on uncredited remainder until actually credited.
    function test_S28c_1_EvictFullCargoRetainsClaimablePendingAndZeroUncreditedTax() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fAlice) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.fuel().approve(address(docking), type(uint256).max);
        vm.stopPrank();

        // Align Alice to outerPlanet, dock for 2 hours, start harvest
        LegacyDockAlign.align(vm, deploy.planets(), fsm, fAlice, outerPlanet);
        vm.startPrank(alice);
        docking.dockAtPlanet(fAlice, outerPlanet, 2, 10e18);
        docking.startDockedHarvest(fAlice);
        vm.stopPrank();

        // Fill Alice's cargo to 100% weight (Pioneer cap 400 -> 400 Crystal weight 1)
        vm.prank(deployer);
        ledger.creditFleetCargo(fAlice, 2, 400);

        uint256 ownerBalBefore = deploy.tokens().balanceOf(ownerAddr, 1);

        // Warp 5 hours (past 2h prepaid) -> Bob evicts Alice while cargo is full
        vm.warp(block.timestamp + 5 hours);
        vm.prank(bob);
        docking.evictExpiredFleet(outerPlanet, fAlice);

        // Owner tax must NOT have been charged on uncredited yield
        assertEq(deploy.tokens().balanceOf(ownerAddr, 1), ownerBalBefore, "No owner tax on uncredited yield");

        // Uncredited harvest MUST be retained in evictedHarvestPending
        (uint256 retained, uint16 rid) = docking.getEvictedHarvestPending(fAlice, outerPlanet);
        assertGt(retained, 0, "Evict with full cargo must retain uncredited harvest pending");
        assertEq(rid, 1, "Retained resourceId must be Silicon (1)");

        // Clear cargo and claim retained pending -> Alice receives net yield & owner receives tax
        vm.prank(deployer);
        ledger.clearFleetCargo(fAlice);

        vm.prank(alice);
        uint256 claimed = docking.claimEvictedHarvestPending(fAlice, outerPlanet);
        assertGt(claimed, 0, "Alice must be able to claim retained evicted harvest");
        (uint256 remAfter,) = docking.getEvictedHarvestPending(fAlice, outerPlanet);
        assertEq(remAfter, 0, "Retained pending cleared after full claim");
        assertGt(deploy.tokens().balanceOf(ownerAddr, 1), ownerBalBefore, "Owner tax paid on actual credited yield");
    }

    /// @notice S-28c #2a: extendDocking piecewise repricing invariant (old period at old fee, new period at new fee).
    function test_S28c_2_ExtendDockingPiecewiseFeeInvariant() public {
        PlanetDocking docking = deploy.docking();
        PlanetInfra infra = deploy.infra();
        FleetStateMachine fsm = deploy.fsm();

        vm.prank(ownerAddr);
        infra.setPlanetDockingFeePerHour(outerPlanet, 1e18);

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fAlice) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.fuel().approve(address(docking), type(uint256).max);
        vm.stopPrank();

        LegacyDockAlign.align(vm, deploy.planets(), fsm, fAlice, outerPlanet);

        uint256 aliceStart = deploy.fuel().balanceOf(alice);
        uint256 ownerStart = deploy.fuel().balanceOf(ownerAddr);

        // t=0: Dock 10h at 1 FUEL/hr -> pays 10 FUEL
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, outerPlanet, 10, 1e18);

        // t=5h: Owner raises fee to 5 FUEL/hr; Alice extends 10h at 5 FUEL/hr -> pays 50 FUEL
        vm.warp(block.timestamp + 5 hours);
        vm.prank(ownerAddr);
        infra.setPlanetDockingFeePerHour(outerPlanet, 5e18);

        vm.prank(alice);
        docking.extendDocking(fAlice, 10, 5e18);

        // t=10h (end of OLD 10h period, 0h of NEW 10h period used): Alice undocks
        vm.warp(block.timestamp + 5 hours);
        vm.prank(alice);
        docking.undock(fAlice);

        // Exact piecewise invariant: Owner earned EXACTLY 10 FUEL (10h * 1 FUEL/hr), Alice refunded EXACTLY 50 FUEL!
        assertEq(deploy.fuel().balanceOf(ownerAddr) - ownerStart, 10e18, "Owner must earn exact old-rate 10 FUEL");
        assertEq(aliceStart - deploy.fuel().balanceOf(alice), 10e18, "Alice must net pay exact old-rate 10 FUEL");
    }

    /// @notice S-28c #2b: Civilian saved efficiency must NOT be deducted a second time across partial claims.
    function test_S28c_3_CivilianSavedEfficiencyNoDoubleDeduction() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fAlice) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.fuel().approve(address(docking), type(uint256).max);
        vm.stopPrank();

        LegacyDockAlign.align(vm, deploy.planets(), fsm, fAlice, outerPlanet);
        vm.startPrank(alice);
        docking.dockAtPlanet(fAlice, outerPlanet, 48, 10e18);
        docking.startDockedHarvest(fAlice);
        vm.stopPrank();

        // Warp 10 hours -> check exact pending for civilian Pioneer (70% efficiency)
        vm.warp(block.timestamp + 10 hours);
        (uint256 pendFull,) = docking.pendingDockedHarvest(fAlice);
        assertGt(pendFull, 100, "Need substantial pending yield");

        // Fill cargo leaving room for only ~10 Silicon (weight 20 -> load 380 weight of Crystal)
        vm.prank(deployer);
        ledger.creditFleetCargo(fAlice, 2, 380);

        // Partial claim #1 at same timestamp
        vm.prank(alice);
        docking.claimDockedHarvest(fAlice);
        (uint256 pendAfter1,) = docking.pendingDockedHarvest(fAlice);

        // Partial claim #2 with cargo still full (0 space left) at SAME timestamp -> pendAfter2 MUST equal pendAfter1 (no 0.7x decay!)
        vm.prank(alice);
        docking.claimDockedHarvest(fAlice);
        (uint256 pendAfter2,) = docking.pendingDockedHarvest(fAlice);

        assertEq(pendAfter2, pendAfter1, "Saved pending for civilian fleet must NOT be discounted a second time");
    }
}
