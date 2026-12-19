// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract S12g2_MothballHangarEvasionBoundaryTest is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    ShipHullRegistry hulls;
    PlanetDocking docking;

    address alice = makeAddr("alice");
    uint256 planetId = 2;

    function setUp() public {
        vm.warp(1_700_000_000);
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        hulls = new ShipHullRegistry();
        docking = new PlanetDocking(address(fsm), 8);

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(this), true);
        fsm.setFuelBurnProviders(address(roster), address(hulls));
    }

    /// @notice Adversarial: Mothball hangar maintenance evasion boundary:
    ///         1) Undocked fleet cannot mothball.
    ///         2) Docked 8-ship fleet (2.5x = 25000 bps progressive tier) drops to 0 maintenance while mothballed.
    ///         3) While mothballed, undocking/moving/state-transitioning REVERTS.
    ///         4) Rapid 1-block unmothball toggling REVERTS until 24h lock elapses.
    ///         5) After 24h unmothball, progressive 2.5x tier immediately resumes.
    function test_S12g2_AdversarialMothballHangarMaintenanceEvasionBoundary() public {
        uint256 fleetId = fsm.createFleet(alice, 2, keccak256("s12g2_f"));
        for (uint256 i = 0; i < 8; ++i) {
            roster.appendShipUnit(
                fleetId,
                101,
                CombatMath.ShipUnit({
                    shipClass: IFleetState.ShipClass.Assault,
                    hp: 100,
                    maxHp: 100,
                    attack: 20,
                    shield: 15
                })
            );
        }

        // 8-ship fleet is at 2.5x (25,000 bps) progressive maintenance tier
        assertEq(fsm.getFleetScaleMaintenanceBps(fleetId), 25_000);

        // Adversarial 1: Undocked fleet cannot mothball
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetMustBeDockedToMothball.selector, fleetId));
        fsm.mothballFleet(fleetId);

        // Dock fleet and mothball -> progressive maintenance drops to 0!
        vm.startPrank(alice);
        docking.dockAtPlanet(fleetId, planetId, 168, type(uint256).max);
        fsm.mothballFleet(fleetId);
        vm.stopPrank();

        assertTrue(fsm.isFleetMothballed(fleetId));
        assertEq(fsm.getFleetScaleMaintenanceBps(fleetId), 0);
        assertEq(fsm.pendingHoverFuel(fleetId), 0);

        // Adversarial 2: Cannot undock or transition state while mothballed
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fleetId));
        docking.undock(fleetId);

        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fleetId));
        fsm.transitionState(fleetId, IFleetState.FleetState.InTransit);

        // Adversarial 3: Rapid 1-block unmothball toggle reverts until 24h lock elapses
        vm.warp(block.timestamp + 24 hours - 1);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(FleetStateMachine.MothballLockActive.selector, fleetId, uint64(block.timestamp + 1))
        );
        fsm.unmothballFleet(fleetId);

        // After 24h lock: unmothball succeeds and 2.5x progressive maintenance immediately resumes
        vm.warp(block.timestamp + 1);
        vm.prank(alice);
        fsm.unmothballFleet(fleetId);
        assertFalse(fsm.isFleetMothballed(fleetId));
        assertEq(fsm.getFleetScaleMaintenanceBps(fleetId), 25_000);

        // Fleet can now undock cleanly
        vm.prank(alice);
        docking.undock(fleetId);
    }
}
