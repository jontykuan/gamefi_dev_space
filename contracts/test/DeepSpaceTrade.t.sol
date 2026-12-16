// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {DeepSpaceTrade} from "../src/world/DeepSpaceTrade.sol";

contract DeepSpaceTradeTest is Test {
    GameConfig public config;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    DeepSpaceTrade public trade;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        trade = new DeepSpaceTrade(address(fsm), address(ledger), address(fuel), address(config));

        fsm.setAuthorizedModule(address(trade), true);
        ledger.setAuthorizedModule(address(trade), true);
        ledger.setGameConfig(address(config));

        fuel.mint(alice, 1_000e18);
        fuel.mint(bob, 1_000e18);
    }

    function test_G06b_SameSectorLiveTradeSettlementSucceeds() public {
        uint256 fAlice = fsm.createFleet(alice, 42, keccak256("a"));
        uint256 fBob = fsm.createFleet(bob, 42, keccak256("b"));
        ledger.creditFleetCargo(fAlice, 2, 300);

        vm.prank(alice);
        uint256 offerId = trade.createTradeOffer(fAlice, fBob, 2, 120, 50e18, uint64(block.timestamp + 1 hours));

        uint256 aliceFuelBefore = fuel.balanceOf(alice);
        vm.startPrank(bob);
        fuel.approve(address(trade), 50e18);
        trade.settleTradeOffer(offerId);
        vm.stopPrank();

        assertEq(ledger.getFleetCargo(fAlice, 2), 180);
        assertEq(ledger.getFleetCargo(fBob, 2), 120);
        assertEq(fuel.balanceOf(alice) - aliceFuelBefore, 50e18);
    }

    function test_G06b_DifferentSectorOrInTransitReverts() public {
        uint256 fAlice = fsm.createFleet(alice, 42, keccak256("a"));
        uint256 fBob = fsm.createFleet(bob, 99, keccak256("b"));
        ledger.creditFleetCargo(fAlice, 2, 300);

        // Different sector -> createTradeOffer reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(DeepSpaceTrade.SectorMismatchForTrade.selector, 42, 99));
        trade.createTradeOffer(fAlice, fBob, 2, 100, 10e18, uint64(block.timestamp + 1 hours));

        // Move Bob to same sector 42 -> offer created
        fsm.setStealthCoord(fBob, 42, keccak256("b2"), 1);
        vm.prank(alice);
        uint256 offerId = trade.createTradeOffer(fAlice, fBob, 2, 100, 10e18, uint64(block.timestamp + 1 hours));

        // Bob enters InTransit before settlement -> live Storage check reverts FleetInTransitCannotTrade
        fsm.transitionState(fBob, IFleetState.FleetState.InTransit);
        vm.startPrank(bob);
        fuel.approve(address(trade), 10e18);
        vm.expectRevert(abi.encodeWithSelector(DeepSpaceTrade.FleetInTransitCannotTrade.selector, fBob));
        trade.settleTradeOffer(offerId);
        vm.stopPrank();

        // Bob completes transit into another sector 77 -> live Storage check reverts SectorMismatchForTrade
        fsm.transitionState(fBob, IFleetState.FleetState.IdleExposed);
        fsm.setStealthCoord(fBob, 77, keccak256("b3"), 2);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(DeepSpaceTrade.SectorMismatchForTrade.selector, 42, 77));
        trade.settleTradeOffer(offerId);
    }

    function test_G06b_FakeTradeBurns10FuelSetsPublicFlagAndEmitsEvent() public {
        uint256 fAlice = fsm.createFleet(alice, 42, keccak256("a"));
        assertFalse(trade.isFakeTrader(alice));
        assertEq(trade.fakeTradeCount(alice), 0);

        uint256 fuelBefore = fuel.balanceOf(alice);
        vm.startPrank(alice);
        fuel.approve(address(trade), 10e18);

        vm.expectEmit(true, true, true, true, address(trade));
        emit DeepSpaceTrade.FakeTradeExecuted(alice, fAlice, 42, 10e18);
        trade.executeFakeTrade(fAlice);
        vm.stopPrank();

        assertEq(fuelBefore - fuel.balanceOf(alice), 10e18);
        assertTrue(trade.isFakeTrader(alice));
        assertEq(trade.fakeTradeCount(alice), 1);
    }
}
