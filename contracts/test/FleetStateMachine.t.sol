// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {GameConfig} from "../src/core/GameConfig.sol";

contract FleetStateMachineTest is Test {
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    GameConfig public cfg;
    address public alice = address(0xA11CE);

    function setUp() public {
        vm.warp(1_700_000_000);
        fsm = new FleetStateMachine();
        fsm.setMoveVerifier(address(new MockNonTrivialMoveVerifier()));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        cfg = new GameConfig();
        fsm.setFuelToken(address(fuel));
        fsm.setDirectionTokens(address(tokens));
        fsm.setGameConfig(address(cfg));
        tokens.setOperator(address(fsm), true);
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

        // S-21: InTransit -> Derelict is illegal
        vm.expectRevert(
            abi.encodeWithSelector(
                IFleetState.InvalidStateTransition.selector,
                id,
                IFleetState.FleetState.InTransit,
                IFleetState.FleetState.Derelict
            )
        );
        fsm.transitionState(id, IFleetState.FleetState.Derelict);

        // Derelict is terminal (via IdleExposed -> Derelict)
        fsm.transitionState(id, IFleetState.FleetState.IdleExposed);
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

    function test_G03b_ZeroDistanceMoveAndSectorExposureEvents() public {
        uint256 id = fsm.createFleet(alice, 3, keccak256("c0"));
        (
            uint256 distSq,
            uint256 distance,
            uint256 travelTime,
            uint256 fuelCost,
            uint256 ax,
            uint256 ay,
            uint256 az
        ) = fsm.estimateMove(0, 0, 0);
        assertEq(distSq, 0);
        assertEq(distance, 0);
        assertEq(travelTime, 0);
        assertEq(fuelCost, 0);
        assertEq(ax + ay + az, 0);

        // Departure emits FleetSectorExposed(id, 3)
        vm.expectEmit(true, true, false, false, address(fsm));
        emit IFleetState.FleetSectorExposed(id, 3);
        vm.prank(alice);
        (uint64 arrivalTs, uint256 spentFuel) = fsm.initiateMove(id, 3, keccak256("c0"), 0, 0, 0, hex"01");
        assertEq(arrivalTs, uint64(block.timestamp));
        assertEq(spentFuel, 0);
        assertEq(uint256(fsm.getFleetState(id)), uint256(IFleetState.FleetState.InTransit));

        // Arrival emits FleetSectorExposed(id, 3) and restores IdleExposed
        vm.expectEmit(true, true, false, false, address(fsm));
        emit IFleetState.FleetSectorExposed(id, 3);
        vm.prank(alice);
        fsm.completeMove(id);

        IFleetState.FleetInfo memory info = fsm.getFleetInfo(id);
        assertEq(uint256(info.state), uint256(IFleetState.FleetState.IdleExposed));
        assertEq(info.coordHash, keccak256("c0"));
        assertEq(info.moveNonce, 1);
    }

    function test_G03b_FloatingCurveSqrtTimeLinearFuelAndTransitGuards() public {
        // Set GameConfig.timeFactor = 3 to verify dynamic GameConfig binding
        GameConfig.Config memory c = cfg.getConfig();
        c.timeFactor = 3;
        cfg.setConfig(c);

        // 3-4-12 Pythagorean quadruple: distSq = 9 + 16 + 144 = 169, sqrt = 13
        (
            uint256 distSq,
            uint256 distance,
            uint256 travelTime,
            uint256 fuelCost,
            uint256 ax,
            uint256 ay,
            uint256 az
        ) = fsm.estimateMove(3, 4, 12);
        assertEq(distSq, 169);
        assertEq(distance, 13);
        assertEq(travelTime, 39); // 13 * 3
        assertEq(fuelCost, 13 * 1e17);
        assertEq(ax, 3 * 1e16);
        assertEq(ay, 4 * 1e16);
        assertEq(az, 12 * 1e16);

        uint256 id = fsm.createFleet(alice, 1, keccak256("origin"));
        fuel.mint(alice, fuelCost);
        tokens.mintAxis(alice, tokens.AXIS_X(), ax);
        tokens.mintAxis(alice, tokens.AXIS_Y(), ay);
        tokens.mintAxis(alice, tokens.AXIS_Z(), az);

        vm.startPrank(alice);
        fuel.approve(address(fsm), fuelCost);

        // Departure exposes sector 1
        vm.expectEmit(true, true, false, false, address(fsm));
        emit IFleetState.FleetSectorExposed(id, 1);
        (uint64 arrivalTs,) = fsm.initiateMove(id, 9, keccak256("dest"), 3, 4, 12, hex"01");
        assertEq(arrivalTs, uint64(block.timestamp + 39));
        assertEq(fuel.balanceOf(alice), 0);
        assertEq(tokens.balanceOf(alice, tokens.AXIS_X()), 0);
        assertEq(tokens.balanceOf(alice, tokens.AXIS_Y()), 0);
        assertEq(tokens.balanceOf(alice, tokens.AXIS_Z()), 0);

        // Completing early must revert
        vm.warp(block.timestamp + 38);
        vm.expectRevert(
            abi.encodeWithSelector(
                IFleetState.TransitNotArrived.selector, id, arrivalTs, uint64(block.timestamp)
            )
        );
        fsm.completeMove(id);

        // Warp to arrival: arrival exposes target sector 9
        vm.warp(arrivalTs);
        vm.expectEmit(true, true, false, false, address(fsm));
        emit IFleetState.FleetSectorExposed(id, 9);
        fsm.completeMove(id);
        vm.stopPrank();

        assertEq(fsm.getFleetInfo(id).sectorId, 9);
        assertEq(uint256(fsm.getFleetState(id)), uint256(IFleetState.FleetState.IdleExposed));
    }

    function test_G03b_ExtremeDistanceBoundaryNoOverflow() public {
        // Extreme 3-axis displacement: 1,000,000 per axis
        uint64 far = 1_000_000;
        (uint256 distSq, uint256 distance, uint256 travelTime, uint256 fuelCost,,,) =
            fsm.estimateMove(far, far, far);
        assertEq(distSq, 3_000_000_000_000);
        assertEq(distance, 1_732_050); // floor(sqrt(3e12))
        assertEq(travelTime, 1_732_050 * 6); // finalized GameConfig.timeFactor = 6

        {
            // Verify finalized 100-unit calibration: 600s (10 min), 5 FUEL, 1 axis token
            (, uint256 d100, uint256 t100, uint256 f100, uint256 ax100,,) = fsm.estimateMove(100, 0, 0);
            assertEq(d100, 100);
            assertEq(t100, 600);
            assertEq(f100, 10e18);
            assertEq(ax100, 1e18);
        }
        assertEq(fuelCost, 1_732_050 * 1e17);

        uint256 id = fsm.createFleet(alice, 1, keccak256("far-start"));
        fuel.mint(alice, fuelCost);
        tokens.mintAxis(alice, tokens.AXIS_X(), uint256(far) * 1e16);
        tokens.mintAxis(alice, tokens.AXIS_Y(), uint256(far) * 1e16);
        tokens.mintAxis(alice, tokens.AXIS_Z(), uint256(far) * 1e16);

        vm.startPrank(alice);
        fuel.approve(address(fsm), fuelCost);
        (uint64 arrivalTs,) = fsm.initiateMove(id, 42, keccak256("far-end"), far, far, far, hex"01");
        vm.warp(arrivalTs);
        fsm.completeMove(id);
        vm.stopPrank();

        assertEq(fsm.getFleetInfo(id).sectorId, 42);
        assertEq(fsm.getFleetInfo(id).moveNonce, 1);
    }
}


contract MockNonTrivialMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}
