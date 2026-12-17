// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";

contract S11e2_StorageDecaySwitchTest is Test {
    FleetStateMachine fsm;
    DirectionTokens tokens;
    CargoLedger ledger;

    address alice = makeAddr("alice");
    address stranger = makeAddr("stranger");

    function setUp() public {
        vm.warp(1_700_000_000);
        fsm = new FleetStateMachine();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        ledger.setAuthorizedModule(address(this), true);
        tokens.setOperator(address(ledger), true);
    }

    function test_S11e2_StorageDecayDefaultOffAndParameterizedOn() public {
        // Default OFF
        assertFalse(ledger.storageDecayEnabled());
        assertEq(ledger.storageDecayBpsPerDay(), 100);

        uint256 fId = fsm.createFleet(alice, 1, keccak256("s11e2_decay"));
        ledger.creditFleetCargo(fId, 1, 100);
        ledger.touchStorageDecayTimestamp(fId, 1);

        // Even after 30 days while OFF -> 0 decay
        vm.warp(block.timestamp + 30 days);
        assertEq(ledger.pendingStorageDecay(fId, 1), 0);
        assertEq(ledger.settleStorageDecay(fId, 1), 0);
        assertEq(ledger.getFleetCargo(fId, 1), 100);

        // Adversarial: non-owner cannot toggle switch
        vm.prank(stranger);
        vm.expectRevert();
        ledger.setStorageDecayParams(true, 500);

        // Owner enables storage decay at 5% / day (500 bps)
        ledger.setStorageDecayParams(true, 500);
        ledger.touchStorageDecayTimestamp(fId, 1);
        vm.warp(block.timestamp + 2 days); // 10% of 100 = 10 units
        assertEq(ledger.pendingStorageDecay(fId, 1), 10);

        uint256 decayed = ledger.settleStorageDecay(fId, 1);
        assertEq(decayed, 10);
        assertEq(ledger.getFleetCargo(fId, 1), 90);
    }
}
