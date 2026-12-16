// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract FleetStateMachineTest is Test {
    FleetStateMachine public fsm;
    address public alice = address(0xA11CE);

    function setUp() public {
        fsm = new FleetStateMachine();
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
}
