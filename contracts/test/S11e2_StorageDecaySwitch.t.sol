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
        assertFalse(ledger.storageDecayEnabled());
        vm.warp(block.timestamp + 30 days);
        assertEq(ledger.pendingStorageDecay(1, 1), 0);
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setStorageDecayParams(true, 500);
    }
}
