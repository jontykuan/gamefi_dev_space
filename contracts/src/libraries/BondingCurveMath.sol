// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {UD60x18, ud} from "@prb/math/src/UD60x18.sol";

/// @title BondingCurveMath
/// @notice Pure PRBMath UD60x18 integral bonding curve math (T-102).
///         Parameters: alpha = 1.2, R_target = 2000, R_min = 100, single-trade cap = 10%.
///         Uses exact antiderivative F(R) so buy(a+b) == buy(a) + buy(b) (zero split-order arbitrage).
library BondingCurveMath {
    uint256 public constant R_TARGET = 2000e18;
    uint256 public constant R_MIN = 100e18;
    uint256 public constant MAX_TRADE_BPS = 1000; // 10%
    uint256 public constant BPS_DENOM = 10_000;

    // alpha = 1.2 => alpha + 1 = 2.2 = 2.2e18
    uint256 public constant ALPHA_PLUS_ONE_WAD = 22e17;

    error ReserveBelowMinimum(uint256 reserve);
    error TradeExceedsTenPercentCap(uint256 amount, uint256 maxAllowed);
    error ZeroTradeAmount();

    /// @notice Computes antiderivative F(R) = (R^(2.2)) / (2.2 * R_TARGET^1.2) in WAD (1e18).
    ///         At R = R_TARGET, marginal price P(R) = F'(R) = (R / R_TARGET)^1.2 = 1e18 (1.0 $FUEL/unit).
    function antiderivative(uint256 reserveWad) public pure returns (uint256) {
        if (reserveWad == 0) return 0;
        UD60x18 r = ud(reserveWad);
        UD60x18 rTarget = ud(R_TARGET);
        // F(R) = R_TARGET * (R / R_TARGET)^2.2 / 2.2
        // Wait: when R < R_TARGET, (R / R_TARGET) < 1e18, which is valid in PRBMath UD60x18!
        UD60x18 ratio = r.div(rTarget);
        UD60x18 powered = ratio.pow(ud(ALPHA_PLUS_ONE_WAD));
        UD60x18 result = rTarget.mul(powered).div(ud(ALPHA_PLUS_ONE_WAD));
        return result.unwrap();
    }

    /// @notice Validates single-trade 10% cap against current reserve.
    function validateTradeCap(uint256 reserveWad, uint256 deltaWad) public pure {
        if (deltaWad == 0) revert ZeroTradeAmount();
        if (reserveWad < R_MIN) revert ReserveBelowMinimum(reserveWad);
        uint256 maxAllowed = (reserveWad * MAX_TRADE_BPS) / BPS_DENOM;
        if (deltaWad > maxAllowed) revert TradeExceedsTenPercentCap(deltaWad, maxAllowed);
    }

    /// @notice Cost in $FUEL (WAD) to buy `deltaWad` when current reserve is `reserveWad` (moving reserve to reserveWad + deltaWad).
    function getBuyCost(uint256 reserveWad, uint256 deltaWad) external pure returns (uint256) {
        validateTradeCap(reserveWad, deltaWad);
        return antiderivative(reserveWad + deltaWad) - antiderivative(reserveWad);
    }

    /// @notice Refund in $FUEL (WAD) when selling `deltaWad` from `reserveWad` (moving reserve to reserveWad - deltaWad >= R_MIN).
    function getSellRefund(uint256 reserveWad, uint256 deltaWad) external pure returns (uint256) {
        validateTradeCap(reserveWad, deltaWad);
        if (reserveWad - deltaWad < R_MIN) revert ReserveBelowMinimum(reserveWad - deltaWad);
        return antiderivative(reserveWad) - antiderivative(reserveWad - deltaWad);
    }

    /// @notice Spot marginal price P(R) = (R / R_TARGET)^1.2 in WAD.
    function spotPrice(uint256 reserveWad) external pure returns (uint256) {
        if (reserveWad < R_MIN) revert ReserveBelowMinimum(reserveWad);
        UD60x18 ratio = ud(reserveWad).div(ud(R_TARGET));
        return ratio.pow(ud(12e17)).unwrap();
    }
}
