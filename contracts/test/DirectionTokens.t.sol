// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";

contract DirectionTokensTest is Test {
    DirectionTokens public tokens;
    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        tokens = new DirectionTokens();
    }

    function test_ThreeAxisConstantsAndBurnAxes() public {
        assertEq(tokens.AXIS_ID_BASE(), 10_001);
        assertEq(tokens.AXIS_X(), 10_001);
        assertEq(tokens.AXIS_Y(), 10_002);
        assertEq(tokens.AXIS_Z(), 10_003);
        assertEq(tokens.AXIS_COUNT(), 3);

        tokens.mintAxis(alice, tokens.AXIS_X(), 100);
        tokens.mintAxis(alice, tokens.AXIS_Y(), 50);
        tokens.mintAxis(alice, tokens.AXIS_Z(), 25);

        vm.prank(alice);
        tokens.burnAxes(alice, 30, 20, 10);

        assertEq(tokens.balanceOf(alice, tokens.AXIS_X()), 70);
        assertEq(tokens.balanceOf(alice, tokens.AXIS_Y()), 30);
        assertEq(tokens.balanceOf(alice, tokens.AXIS_Z()), 15);
    }

    function test_BurnAxesDoesNotAffectResourceBalances() public {
        // Resource IDs 1..16 live in separate namespace from axis IDs 10001..10003
        tokens.mint(alice, 1, 500);
        tokens.mint(alice, 2, 300);
        tokens.mintAxis(alice, tokens.AXIS_X(), 40);
        tokens.mintAxis(alice, tokens.AXIS_Y(), 40);
        tokens.mintAxis(alice, tokens.AXIS_Z(), 40);

        vm.prank(alice);
        tokens.burnAxes(alice, 10, 20, 30);

        // Resource balances completely unaffected by axis burns
        assertEq(tokens.balanceOf(alice, 1), 500);
        assertEq(tokens.balanceOf(alice, 2), 300);
        // Axis balances decremented accurately
        assertEq(tokens.balanceOf(alice, tokens.AXIS_X()), 30);
        assertEq(tokens.balanceOf(alice, tokens.AXIS_Y()), 20);
        assertEq(tokens.balanceOf(alice, tokens.AXIS_Z()), 10);
    }

    function test_BurnAxesInsufficientBalanceReverts() public {
        tokens.mintAxis(alice, tokens.AXIS_X(), 10);
        tokens.mintAxis(alice, tokens.AXIS_Y(), 10);
        // Even with plenty of resource IDs 1 & 2, burning AXIS_Z must revert
        tokens.mint(alice, 1, 1000);
        tokens.mint(alice, 2, 1000);

        vm.prank(alice);
        vm.expectRevert();
        tokens.burnAxes(alice, 10, 10, 1);
    }

    function test_InvalidAxisIdAndUnauthorizedCallerRevert() public {
        // Resource ID 1 is rejected by mintAxis
        vm.expectRevert(abi.encodeWithSelector(DirectionTokens.InvalidAxisId.selector, 1));
        tokens.mintAxis(alice, 1, 10);

        // Out-of-range axis ID 10004 is rejected
        vm.expectRevert(abi.encodeWithSelector(DirectionTokens.InvalidAxisId.selector, 10_004));
        tokens.mintAxis(alice, 10_004, 10);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(DirectionTokens.UnauthorizedOperator.selector, bob));
        tokens.burnAxes(alice, 1, 0, 0);
    }
}
