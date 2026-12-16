// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IRandomnessBeacon
/// @notice Dependency-inverted randomness beacon interface isolating drand Quicknet (BLS12-381)
///         and local PoA blockhash implementations behind a unified contract boundary (T-001).
interface IRandomnessBeacon {
    error RoundNotFulfilled(uint64 round);
    error InvalidBeaconProof(uint64 round);
    error BeaconVerificationGasExceeded(uint64 round);
    error RoundInFuture(uint64 round);

    event RoundFulfilled(uint64 indexed round, bytes32 randomness, address indexed relayer);

    /// @notice Returns the current beacon round based on block timestamp / genesis.
    function currentRound() external view returns (uint64);

    /// @notice Computes a future target round given a round delay.
    function targetRoundAfter(uint64 delayRounds) external view returns (uint64);

    /// @notice Returns stored randomness for `round` if already fulfilled.
    function getRandomness(uint64 round) external view returns (bytes32 randomness, bool fulfilled);

    /// @notice Lazy-relays a randomness proof for `round`.
    ///         If `round` is already stored, returns cached randomness immediately (no verification gas).
    ///         Otherwise verifies the proof (with a strict gas cap for BLS pairing) and stores it.
    function fulfillOrGet(uint64 round, bytes calldata proof) external returns (bytes32 randomness);
}
