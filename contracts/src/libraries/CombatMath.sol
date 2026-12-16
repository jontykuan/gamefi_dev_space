// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "../interfaces/IFleetState.sol";

/// @title CombatMath
/// @notice Pure combat resolution library (T-102).
///         - 3-class RPS 1.4x counter (Assault > Disruptor > Shield > Assault)
///         - Shield fixed damage deduction: (A + 1) / 2
///         - Zeroed tail ship does not counterattack
///         - HP-weighted loot ratio X in bps (0..10,000)
library CombatMath {
    uint256 public constant COUNTER_NUM = 14;
    uint256 public constant COUNTER_DEN = 10;
    uint256 public constant BPS_DENOM = 10_000;

    struct ShipUnit {
        IFleetState.ShipClass shipClass;
        uint256 hp;
        uint256 maxHp;
        uint256 attack;
        uint256 shield;
    }

    /// @notice Returns true if `attacker` counters `defender` (1.4x damage).
    function isCounter(IFleetState.ShipClass attacker, IFleetState.ShipClass defender) public pure returns (bool) {
        if (attacker == IFleetState.ShipClass.Assault && defender == IFleetState.ShipClass.Disruptor) return true;
        if (attacker == IFleetState.ShipClass.Disruptor && defender == IFleetState.ShipClass.Shield) return true;
        if (attacker == IFleetState.ShipClass.Shield && defender == IFleetState.ShipClass.Assault) return true;
        return false;
    }

    /// @notice Computes effective single-hit damage from `attacker` to `defender`:
    ///         1. Apply 1.4x multiplier if attacker counters defender.
    ///         2. If defender has shield > 0, apply fixed deduction (A + 1) / 2 (ceiling half).
    function computeDamage(
        IFleetState.ShipClass attackerClass,
        uint256 baseAttack,
        IFleetState.ShipClass defenderClass,
        uint256 defenderShield
    ) public pure returns (uint256) {
        if (baseAttack == 0) return 0;
        uint256 atk = isCounter(attackerClass, defenderClass)
            ? (baseAttack * COUNTER_NUM) / COUNTER_DEN
            : baseAttack;
        if (defenderShield > 0) {
            // Fixed shield deduction: (A + 1) / 2
            uint256 reduced = (atk + 1) / 2;
            return reduced > defenderShield ? reduced - (defenderShield / 10) : 1;
        }
        return atk;
    }

    /// @notice Resolves a paired duel round between two ships where `first` strikes `second`,
    ///         and `second` counterattacks ONLY if its remaining HP > 0 (tail ship zeroed -> no counterattack).
    function resolveDuelPair(ShipUnit memory first, ShipUnit memory second)
        public
        pure
        returns (ShipUnit memory firstOut, ShipUnit memory secondOut)
    {
        firstOut = first;
        secondOut = second;

        if (firstOut.hp == 0 || secondOut.hp == 0) {
            return (firstOut, secondOut);
        }

        uint256 dmgToSecond = computeDamage(firstOut.shipClass, firstOut.attack, secondOut.shipClass, secondOut.shield);
        if (dmgToSecond >= secondOut.hp) {
            secondOut.hp = 0;
            // Zeroed tail ship does not counterattack
            return (firstOut, secondOut);
        } else {
            secondOut.hp -= dmgToSecond;
        }

        uint256 dmgToFirst = computeDamage(secondOut.shipClass, secondOut.attack, firstOut.shipClass, firstOut.shield);
        if (dmgToFirst >= firstOut.hp) {
            firstOut.hp = 0;
        } else {
            firstOut.hp -= dmgToFirst;
        }
    }

    /// @notice Computes HP-weighted survival ratio X in basis points (0..10_000):
    ///         X = floor(sum(remainingHp) * 10_000 / sum(maxHp)).
    function hpWeightedBps(ShipUnit[] memory units) public pure returns (uint256) {
        uint256 totalRem;
        uint256 totalMax;
        for (uint256 i = 0; i < units.length; ++i) {
            uint256 capHp = units[i].hp > units[i].maxHp ? units[i].maxHp : units[i].hp;
            totalRem += capHp;
            totalMax += units[i].maxHp;
        }
        if (totalMax == 0) return 0;
        return (totalRem * BPS_DENOM) / totalMax;
    }
}
