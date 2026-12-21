// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract S09aFuelBurnHoverTest is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    ShipHullRegistry hulls;
    FuelToken fuel;
    DirectionTokens axes;
    GameConfig config;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        fsm = new FleetStateMachine();
        fsm.setMoveVerifier(address(new MockNonTrivialMoveVerifier()));
        roster = new FleetRoster(address(fsm));
        hulls = new ShipHullRegistry();
        fuel = new FuelToken();
        axes = new DirectionTokens();
        config = new GameConfig();

        fsm.setFuelToken(address(fuel));
        fsm.setDirectionTokens(address(axes));
        fsm.setGameConfig(address(config));
        fsm.setFuelBurnProviders(address(roster), address(hulls));
        roster.setShipHullRegistry(address(hulls));

        fuel.setMinter(address(fsm), true);
        axes.setOperator(address(fsm), true);

        fuel.mint(alice, 1_000e18);
        axes.mint(alice, axes.AXIS_X(), 1_000e18);
        axes.mint(alice, axes.AXIS_Y(), 1_000e18);
        axes.mint(alice, axes.AXIS_Z(), 1_000e18);
    }

    function test_S09a_MoveFuel01PerUnitAndFuelBurnBpsMultiplier() public {
        uint256 fleetId = fsm.createFleet(alice, 1, keccak256("start"));

        // Default 10_000 bps: distance 13 (3,4,12) => 13 * 0.1 = 1.3 FUEL
        (, uint256 dist, , uint256 baseFuel, , , ) = fsm.estimateMoveForFleet(fleetId, 3, 4, 12);
        assertEq(dist, 13);
        assertEq(baseFuel, 13 * 1e17);

        // Add Disruptor (hull 201, fuelBurnBps = 11_000 => 1.1x)
        roster.appendShipUnit(fleetId, 201, CombatMath.ShipUnit(IFleetState.ShipClass.Disruptor, 100, 100, 20, 20));
        assertEq(fsm.getFleetFuelBurnBps(fleetId), 11_000);
        (, , , uint256 scaledFuel, , , ) = fsm.estimateMoveForFleet(fleetId, 3, 4, 12);
        assertEq(scaledFuel, (13 * 1e17 * 11_000) / 10_000);

        uint256 balBefore = fuel.balanceOf(alice);
        vm.prank(alice);
        (, uint256 actualFuel) = fsm.initiateMove(fleetId, 2, keccak256("dest"), 3, 4, 12, hex"01");
        assertEq(actualFuel, scaledFuel);
        assertEq(balBefore - fuel.balanceOf(alice), scaledFuel);
    }

    function test_S09a_HoverLazySettlementAndOutOfFuelDrainsToZeroNoRevert() public {
        uint256 fleetId = fsm.createFleet(alice, 1, keccak256("hover"));
        // Add Assault (10_500 bps => 1.05 FUEL/hr)
        roster.appendShipUnit(fleetId, 101, CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 20, 20));

        // Hover 2 hours in deep space
        vm.warp(block.timestamp + 2 hours);
        uint256 expected = (6e18 * 10_500) / 10_000; // S-11e 3x hover: 6.3 FUEL
        assertEq(fsm.pendingHoverFuel(fleetId), expected);

        uint256 before = fuel.balanceOf(alice);
        (uint256 burned, uint256 shortfall) = fsm.settleHoverFuel(fleetId);
        assertEq(burned, expected);
        assertEq(shortfall, 0);
        assertEq(before - fuel.balanceOf(alice), expected);
        assertEq(fsm.pendingHoverFuel(fleetId), 0);

        // Adversarial: drain alice's fuel down to 0.5 FUEL, warp 5 hours => owes 5.25 FUEL, drains to 0, NO REVERT
        uint256 rem = fuel.balanceOf(alice);
        vm.prank(alice);
        fuel.transfer(bob, rem - 5e17);
        assertEq(fuel.balanceOf(alice), 5e17);

        vm.warp(block.timestamp + 5 hours);
        uint256 owed = (15e18 * 10_500) / 10_000;
        (burned, shortfall) = fsm.settleHoverFuel(fleetId);
        assertEq(burned, 5e17);
        assertEq(shortfall, owed - 5e17);
        assertEq(fuel.balanceOf(alice), 0);
        assertEq(fsm.pendingHoverFuel(fleetId), 0);
    }

    function test_S09a_ZeroHoverFeeWhileDockedAndInTransit() public {
        uint256 fleetId = fsm.createFleet(alice, 1, keccak256("docked"));

        // Dock at planet 1, warp 10 days => 0 hover fee
        fsm.setDockedPlanet(fleetId, 1);
        vm.warp(block.timestamp + 10 days);
        assertEq(fsm.pendingHoverFuel(fleetId), 0);
        (uint256 b1, uint256 s1) = fsm.settleHoverFuel(fleetId);
        assertEq(b1, 0);
        assertEq(s1, 0);

        // Initiate move (leaves planet -> InTransit for 100s)
        uint256 balBeforeMove = fuel.balanceOf(alice);
        vm.prank(alice);
        (uint64 arrival, uint256 moveCost) = fsm.initiateMove(fleetId, 2, keccak256("target"), 100, 0, 0, hex"01");
        assertEq(moveCost, 100 * 1e17);

        // Warp well past arrival while still InTransit => hover fee MUST stay 0 during transit
        vm.warp(uint256(arrival) + 48 hours);
        assertEq(fsm.pendingHoverFuel(fleetId), 0);

        // Complete move resets hover clock to arrival completion timestamp => 0 hover burned during transit
        vm.prank(alice);
        fsm.completeMove(fleetId);
        assertEq(fsm.pendingHoverFuel(fleetId), 0);
        assertEq(balBeforeMove - fuel.balanceOf(alice), moveCost);

        // After 1 hour idle in deep space post-arrival, burns exactly 1 FUEL
        vm.warp(block.timestamp + 1 hours);
        assertEq(fsm.pendingHoverFuel(fleetId), 3e18);
    }

    function test_S09a_AdversarialNonOwnerCannotMutateBurnRates() public {
        vm.prank(bob);
        vm.expectRevert();
        fsm.setMoveFuelPerUnit(0);

        vm.prank(bob);
        vm.expectRevert();
        fsm.setHoverFuelPerHour(0);
    }
}


contract MockNonTrivialMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}
