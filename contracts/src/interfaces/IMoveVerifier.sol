// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IMoveVerifier
/// @notice Verifier interface for Noir MoveCircuit (Poseidon2 + 6 constraints) (T-002, T-301).
interface IMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external view returns (bool);
}
