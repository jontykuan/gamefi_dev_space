// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {BondingCurveMath} from "../src/libraries/BondingCurveMath.sol";
import {SpawnMath} from "../src/libraries/SpawnMath.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract MathLibrariesTest is Test {
    // ========================
    // BondingCurveMath (T-102)
    // ========================

    function testFuzz_BondingCurve_NoSplitOrderArbitrage(uint256 reserve, uint256 a, uint256 b) public pure {
        reserve = bound(reserve, BondingCurveMath.R_MIN, 1_000_000e18);
        uint256 maxTrade = (reserve * BondingCurveMath.MAX_TRADE_BPS) / BondingCurveMath.BPS_DENOM;
        vm.assume(maxTrade >= 2);
        a = bound(a, 1, maxTrade / 2);
        b = bound(b, 1, maxTrade / 2);

        uint256 costSingle = BondingCurveMath.getBuyCost(reserve, a + b);
        uint256 costA = BondingCurveMath.getBuyCost(reserve, a);
        uint256 costB = BondingCurveMath.getBuyCost(reserve + a, b);

        // Exact integral antiderivative guarantees zero split-order arbitrage (<= 1 wei rounding)
        assertApproxEqAbs(costSingle, costA + costB, 1);
    }

    function testFuzz_BondingCurve_BuyThenSellRoundTrip(uint256 reserve, uint256 delta) public pure {
        reserve = bound(reserve, BondingCurveMath.R_MIN * 2, 500_000e18);
        uint256 maxTrade = (reserve * BondingCurveMath.MAX_TRADE_BPS) / BondingCurveMath.BPS_DENOM;
        vm.assume(maxTrade >= 1);
        delta = bound(delta, 1, maxTrade);

        uint256 cost = BondingCurveMath.getBuyCost(reserve, delta);
        uint256 newReserve = reserve + delta;
        // Note: delta <= 10% of reserve < 10% of newReserve
        uint256 refund = BondingCurveMath.getSellRefund(newReserve, delta);
        assertEq(cost, refund);
    }

    function test_BondingCurve_ExceedsTenPercentReverts() public {
        uint256 reserve = 2000e18;
        vm.expectRevert();
        BondingCurveMath.getBuyCost(reserve, 201e18);
    }

    function test_BondingCurve_BelowRMinReverts() public {
        vm.expectRevert();
        BondingCurveMath.getSellRefund(105e18, 10e18);
    }

    // ========================
    // SpawnMath (T-102)
    // ========================

    function testFuzz_SpawnMath_NoOverflowAndMonotonic(uint256 n) public pure {
        uint256 p = SpawnMath.spawnProbabilityBps(n);
        if (n >= 15) {
            assertEq(p, 0);
        } else {
            assertLe(p, SpawnMath.BASE_PROB_BPS);
            if (n > 0) {
                assertLe(p, SpawnMath.spawnProbabilityBps(n - 1));
            }
        }
    }

    function test_SpawnMath_ExactValues() public pure {
        assertEq(SpawnMath.spawnProbabilityBps(0), 2000);
        assertEq(SpawnMath.spawnProbabilityBps(1), 1333);
        assertEq(SpawnMath.spawnProbabilityBps(2), 888);
        assertEq(SpawnMath.spawnProbabilityBps(14), 6); // floor(2000 * 16384 / 4782969) = 6
        assertEq(SpawnMath.spawnProbabilityBps(15), 0);
        assertEq(SpawnMath.spawnProbabilityBps(type(uint256).max), 0);
    }

    // ========================
    // CombatMath (T-102)
    // ========================

    function testFuzz_CombatMath_CounterAndShield(uint256 attack, uint256 shield) public pure {
        attack = bound(attack, 1, 1_000_000);
        shield = bound(shield, 1, 1000);

        uint256 dmgNormal = CombatMath.computeDamage(
            IFleetState.ShipClass.Assault,
            attack,
            IFleetState.ShipClass.Assault,
            0
        );
        uint256 dmgCounter = CombatMath.computeDamage(
            IFleetState.ShipClass.Assault,
            attack,
            IFleetState.ShipClass.Disruptor,
            0
        );
        assertEq(dmgNormal, attack);
        assertEq(dmgCounter, (attack * 14) / 10);

        uint256 dmgShielded = CombatMath.computeDamage(
            IFleetState.ShipClass.Assault,
            attack,
            IFleetState.ShipClass.Assault,
            shield
        );
        assertLe(dmgShielded, (attack + 1) / 2);
        assertGe(dmgShielded, 1);
    }

    function test_CombatMath_ZeroedTailShipDoesNotCounterattack() public pure {
        CombatMath.ShipUnit memory attacker = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault,
            hp: 100,
            maxHp: 100,
            attack: 200,
            shield: 0
        });
        CombatMath.ShipUnit memory tailDefender = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Disruptor,
            hp: 50,
            maxHp: 100,
            attack: 500,
            shield: 0
        });

        (CombatMath.ShipUnit memory aOut, CombatMath.ShipUnit memory dOut) =
            CombatMath.resolveDuelPair(attacker, tailDefender);
        assertEq(dOut.hp, 0);
        assertEq(aOut.hp, 100); // Tail ship was zeroed, so no counterattack!
    }

    function testFuzz_CombatMath_HpWeightedBps(uint256 hp1, uint256 hp2, uint256 max1, uint256 max2) public pure {
        max1 = bound(max1, 1, 1_000_000);
        max2 = bound(max2, 1, 1_000_000);
        hp1 = bound(hp1, 0, max1);
        hp2 = bound(hp2, 0, max2);

        CombatMath.ShipUnit[] memory units = new CombatMath.ShipUnit[](2);
        units[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, hp1, max1, 10, 0);
        units[1] = CombatMath.ShipUnit(IFleetState.ShipClass.Shield, hp2, max2, 10, 5);

        uint256 x = CombatMath.hpWeightedBps(units);
        assertLe(x, 10_000);
        if (hp1 == max1 && hp2 == max2) assertEq(x, 10_000);
        if (hp1 == 0 && hp2 == 0) assertEq(x, 0);
    }
}
