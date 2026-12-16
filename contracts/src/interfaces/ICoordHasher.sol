// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title ICoordHasher
/// @notice Dependency-inverted coordinate commitment hasher (T-201 / T-002).
///         Allows wiring an on-chain Poseidon2 hasher matching Noir MoveCircuit's `poseidon2_permutation`
///         (using 2^31 offset coordinates) without changing Exploration logic.
interface ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external view returns (bytes32);
}
