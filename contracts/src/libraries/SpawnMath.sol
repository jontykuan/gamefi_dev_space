// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title SpawnMath
/// @notice Pure gravity-crowding planet spawn probability math (T-102).
///         Formula: floor(2000 * 2^N / 3^N) in bps (10,000 = 100%, 2,000 = 20% base).
///         Returns 0 for N >= 15 and is strictly overflow-safe.
library SpawnMath {
    uint256 public constant BASE_PROB_BPS = 2000;
    uint256 public constant BPS_DENOM = 10_000;
    uint256 public constant CUTOFF_N = 15;

    /// @notice Computes spawn probability in basis points: floor(2000 * 2^N / 3^N).
    ///         For N >= 15, returns 0.
    function spawnProbabilityBps(uint256 existingPlanets) public pure returns (uint256) {
        if (existingPlanets >= CUTOFF_N) {
            return 0;
        }
        // Max N = 14: 2000 * 2^14 = 32,768,000 (well within uint256), 3^14 = 4,782,969.
        uint256 num = BASE_PROB_BPS * (1 << existingPlanets);
        uint256 den = 3 ** existingPlanets;
        return num / den;
    }

    /// @notice Evaluates whether a planet spawns given `randomness` and `existingPlanets`.
    function shouldSpawnPlanet(bytes32 randomness, uint256 existingPlanets) external pure returns (bool) {
        uint256 probBps = spawnProbabilityBps(existingPlanets);
        if (probBps == 0) return false;
        uint256 roll = uint256(randomness) % BPS_DENOM;
        return roll < probBps;
    }
}
