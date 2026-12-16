// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FuelToken} from "../src/core/FuelToken.sol";

contract FleetStateMachineTest is Test {
    FleetStateMachine public fsm;
    FuelToken public fuel;
    address public alice = address(0xA11CE);

    function setUp() public {
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        fsm.setFuelToken(address(fuel));
    }

    function test_AllIllegalTransitionsRevert() public {
        uint256 id = fsm.createFleet(alice, 1, keccak256("coord1"));
        assertEq(uint256(fsm.getFleetState(id)), uint256(IFleetState.FleetState.IdleExposed));

        // IdleExposed -> SignalLost is illegal
        vm.expectRevert(
            abi.encodeWithSelector(
                IFleetState.InvalidStateTransition.selector,
                id,
                IFleetState.FleetState.IdleExposed,
                IFleetState.FleetState.SignalLost
            )
        );
        fsm.transitionState(id, IFleetState.FleetState.SignalLost);

        // Move to Stealth -> SignalLost
        fsm.transitionState(id, IFleetState.FleetState.Stealth);
        fsm.transitionState(id, IFleetState.FleetState.SignalLost);

        // SignalLost -> InTransit is illegal
        vm.expectRevert(
            abi.encodeWithSelector(
                IFleetState.InvalidStateTransition.selector,
                id,
                IFleetState.FleetState.SignalLost,
                IFleetState.FleetState.InTransit
            )
        );
        fsm.transitionState(id, IFleetState.FleetState.InTransit);

        // SignalLost -> CombatLocked / InBattle is illegal (mutually exclusive)
        vm.expectRevert();
        fsm.transitionState(id, IFleetState.FleetState.CombatLocked);
        vm.expectRevert();
        fsm.transitionState(id, IFleetState.FleetState.InBattle);

        // SignalLost is NOT targetable by radar
        assertFalse(fsm.isTargetableByRadar(id));

        // Recover SignalLost -> Stealth -> InTransit
        fsm.transitionState(id, IFleetState.FleetState.Stealth);
        assertTrue(fsm.isTargetableByRadar(id));

        fsm.transitionState(id, IFleetState.FleetState.InTransit);
        assertFalse(fsm.isTargetableByRadar(id));

        // InTransit -> CombatLocked is illegal
        vm.expectRevert();
        fsm.transitionState(id, IFleetState.FleetState.CombatLocked);

        // Derelict is terminal
        fsm.transitionState(id, IFleetState.FleetState.Derelict);
        vm.expectRevert();
        fsm.transitionState(id, IFleetState.FleetState.IdleExposed);
    }

    function test_PlayerCreateFleetForSelfDeductsFuelAndAllowsMultipleFleets() public {
        uint256 cost = fsm.fleetBuildFuelCost();
        fuel.mint(alice, cost * 3);

        vm.startPrank(alice);
        fuel.approve(address(fsm), cost * 3);
        uint256 id1 = fsm.createFleetForSelf(7, keccak256("alice-coord-1"));
        uint256 id2 = fsm.createFleetForSelf(7, keccak256("alice-coord-2"));
        uint256 id3 = fsm.createFleetForSelf(8, keccak256("alice-coord-3"));
        vm.stopPrank();

        assertEq(fsm.getFleetInfo(id1).owner, alice);
        assertEq(fsm.getFleetInfo(id2).owner, alice);
        assertEq(fsm.getFleetInfo(id3).owner, alice);
        assertEq(fsm.getFleetInfo(id3).sectorId, 8);
        assertEq(fuel.balanceOf(alice), 0);
    }

    function test_PlayerCreateFleetForSelfInsufficientFuelReverts() public {
        fuel.mint(alice, fsm.fleetBuildFuelCost() - 1);
        vm.startPrank(alice);
        fuel.approve(address(fsm), type(uint256).max);
        vm.expectRevert();
        fsm.createFleetForSelf(1, keccak256("alice-no-fuel"));
        vm.stopPrank();
    }

    function test_PlayerCannotCreateFleetForOthers() public {
        address bob = address(0xB0B);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IFleetState.UnauthorizedFleetCaller.selector, alice));
        fsm.createFleet(bob, 1, keccak256("for-bob"));
    }
}
