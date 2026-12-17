// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {PaymentEscrow} from "../src/world/PaymentEscrow.sol";

contract S09hPaymentEscrowTest is Test {
    FleetStateMachine fsm;
    FuelToken fuel;
    PaymentEscrow escrow;

    address alice = address(0xA11CE); // payer
    address bob = address(0xB0B);     // payee
    address carol = address(0xCA701); // attacker

    function setUp() public {
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        escrow = new PaymentEscrow(address(fsm), address(fuel));

        fuel.mint(alice, 500e18);
        vm.prank(alice);
        fuel.approve(address(escrow), type(uint256).max);
    }

    function test_S09h_ReleaseWhenPayeeDockedAtTargetPlanetNoFulfillmentCheck() public {
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob_f"));
        uint256 carolFleet = fsm.createFleet(carol, 1, keccak256("carol_f"));
        uint64 deadline = uint64(block.timestamp + 2 hours);

        vm.prank(alice);
        uint256 id = escrow.createEscrow(bob, 5, 100e18, deadline);
        assertEq(fuel.balanceOf(address(escrow)), 100e18);

        // Adversarial: bob undocked -> reverts
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PaymentEscrow.PayeeFleetNotDockedAtTarget.selector, bobFleet, 0, 5));
        escrow.releaseEscrow(id, bobFleet);

        // Adversarial: bob docked at wrong planet (2 != 5) -> reverts
        fsm.setDockedPlanet(bobFleet, 2);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PaymentEscrow.PayeeFleetNotDockedAtTarget.selector, bobFleet, 2, 5));
        escrow.releaseEscrow(id, bobFleet);

        // Adversarial: carol docked at planet 5 cannot release bob's escrow with carol's fleet
        fsm.setDockedPlanet(carolFleet, 5);
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(PaymentEscrow.UnauthorizedEscrowCaller.selector, carol));
        escrow.releaseEscrow(id, carolFleet);

        // Bob docks at target planet 5 -> release succeeds immediately (no fulfillment verification)
        fsm.setDockedPlanet(bobFleet, 5);
        vm.prank(bob);
        escrow.releaseEscrow(id, bobFleet);
        assertEq(fuel.balanceOf(bob), 100e18);
        assertEq(uint8(escrow.getEscrow(id).status), uint8(PaymentEscrow.EscrowStatus.Released));

        // Adversarial: double release reverts
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PaymentEscrow.EscrowNotOpen.selector, id));
        escrow.releaseEscrow(id, bobFleet);
    }

    function test_S09h_RefundPastDeadlineAndAdversarialEarlyOrNonPayerRefund() public {
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob_f2"));
        uint64 deadline = uint64(block.timestamp + 1 hours);

        vm.prank(alice);
        uint256 id = escrow.createEscrow(bob, 9, 80e18, deadline);

        // Adversarial: early refund before deadline reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PaymentEscrow.DeadlineNotPassed.selector, deadline, uint64(block.timestamp)));
        escrow.refundEscrow(id);

        // Warp past deadline
        vm.warp(deadline + 1);

        // Adversarial: release after deadline reverts
        fsm.setDockedPlanet(bobFleet, 9);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PaymentEscrow.DeadlineAlreadyPassed.selector, deadline, uint64(block.timestamp)));
        escrow.releaseEscrow(id, bobFleet);

        // Adversarial: non-payer refund reverts
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(PaymentEscrow.UnauthorizedEscrowCaller.selector, carol));
        escrow.refundEscrow(id);

        // Payer refunds cleanly
        uint256 aliceBefore = fuel.balanceOf(alice);
        vm.prank(alice);
        escrow.refundEscrow(id);
        assertEq(fuel.balanceOf(alice) - aliceBefore, 80e18);
        assertEq(uint8(escrow.getEscrow(id).status), uint8(PaymentEscrow.EscrowStatus.Refunded));
    }
}
