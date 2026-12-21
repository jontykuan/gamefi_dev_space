// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {IFleetRoster} from "../src/interfaces/IFleetRoster.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";

contract S10d_DurabilityWearAndRateInvariantsTest is Test {
    GameConfig config;
    FuelToken fuel;
    DirectionTokens tokens;
    FleetStateMachine fsm;
    FleetRoster roster;

    address alice = makeAddr("alice");
    address stranger = makeAddr("stranger");

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        fsm = new FleetStateMachine();
        fsm.setMoveVerifier(address(new MockNonTrivialMoveVerifier()));
        roster = new FleetRoster(address(fsm));

        fsm.setGameConfig(address(config));
        fsm.setFuelToken(address(fuel));
        fsm.setDirectionTokens(address(tokens));
        fsm.setFuelBurnProviders(address(roster), address(0));
        tokens.setOperator(address(fsm), true);
        roster.setAuthorizedModule(address(this), true);
    }

    function test_S10d_TransitWear1Per1000AndMiningWear1PerHourWithPioneerExempt() public {
        assertEq(roster.transitWearUnitsPerPoint(), 1_000);
        assertEq(roster.miningWearSecondsPerPoint(), 1 hours);

        uint256 fId = fsm.createFleet(alice, 0, keccak256("s10d_fleet"));
        CombatMath.ShipUnit memory pioneer = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Civilian, hp: 100, maxHp: 100, attack: 10, shield: 10
        });
        CombatMath.ShipUnit memory assault = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 40, shield: 20
        });
        roster.appendShipUnit(fId, 0, pioneer);
        roster.appendShipUnit(fId, 101, assault);

        // Real transit of 2,500 units via FleetStateMachine -> floor(2500/1000) = 2 durability points
        fuel.mint(alice, 1_000e18);
        tokens.mint(alice, tokens.AXIS_X(), 2_500 * fsm.AXIS_COST_PER_UNIT());
        vm.startPrank(alice);
        fuel.approve(address(fsm), type(uint256).max);
        (uint64 arrival,) = fsm.initiateMove(fId, 1, keccak256("s10d_dst1"), 2_500, 0, 0, hex"01");
        vm.warp(arrival);
        fsm.completeMove(fId);
        vm.stopPrank();

        (CombatMath.ShipUnit memory pAfterTransit,) = roster.getShipUnitAndHull(fId, 0);
        (CombatMath.ShipUnit memory aAfterTransit,) = roster.getShipUnitAndHull(fId, 1);
        assertEq(pAfterTransit.hp, 100); // Pioneer strictly exempt
        assertEq(aAfterTransit.hp, 98); // 100 - 2 = 98

        // Short hop < 1,000 units (999 units) -> 0 durability wear
        tokens.mint(alice, tokens.AXIS_X(), 999 * fsm.AXIS_COST_PER_UNIT());
        vm.startPrank(alice);
        (uint64 arrival2,) = fsm.initiateMove(fId, 2, keccak256("s10d_dst2"), 999, 0, 0, hex"01");
        vm.warp(arrival2);
        fsm.completeMove(fId);
        vm.stopPrank();
        (CombatMath.ShipUnit memory aAfterShort,) = roster.getShipUnitAndHull(fId, 1);
        assertEq(aAfterShort.hp, 98);

        // Mining durability wear: 3h 30m -> 3 durability points; Pioneer stays 100
        (uint256 mPts, uint256 mAff) = roster.applyMiningDurabilityWear(fId, 3 hours + 30 minutes);
        assertEq(mPts, 3);
        assertEq(mAff, 1);

        (CombatMath.ShipUnit memory pAfterMine,) = roster.getShipUnitAndHull(fId, 0);
        (CombatMath.ShipUnit memory aAfterMine,) = roster.getShipUnitAndHull(fId, 1);
        assertEq(pAfterMine.hp, 100);
        assertEq(aAfterMine.hp, 95); // 98 - 3 = 95

        // Parameterization: owner changes wear rates to 500 units/pt and 30 min/pt
        roster.setDurabilityWearRates(500, 30 minutes);
        assertEq(roster.computeTransitWearPoints(1_500), 3);
        assertEq(roster.computeMiningWearPoints(2 hours), 4);

        // Adversarial: non-owner / unauthorized callers revert
        vm.prank(stranger);
        vm.expectRevert();
        roster.setDurabilityWearRates(100, 1 minutes);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IFleetRoster.UnauthorizedRosterCaller.selector, stranger));
        roster.applyMiningDurabilityWear(fId, 1 hours);
    }

    function test_S10d_MaintenanceAndHoverRatesUnchanged() public {
        FacilityRegistry fr = new FacilityRegistry(address(0), address(0), address(0), address(0));
        // Requirement 4: Maintenance & hover fuel rates remain strictly at their S-09 values
        assertEq(fsm.hoverFuelPerHour(), 3e18);
        assertEq(fsm.moveFuelPerUnit(), 1e17);
        assertEq(fr.MAINT_SILICON_PER_DAY(), 5);
        assertEq(fr.MAINT_FUEL_PER_DAY(), 10e18);
        assertEq(fr.MAINT_PERIOD(), 24 hours);
        assertEq(fr.CLAIM_FEE_SILICON_BPS(), 200);
        assertEq(fr.CLAIM_FEE_FUEL_BPS(), 50);
    }
}


contract MockNonTrivialMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}
