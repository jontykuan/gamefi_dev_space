// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IVerifier
/// @notice Common UltraHonk verifier interface shared by SpawnVerifier, MoveAbsVerifier, and RadarEvadeVerifier.
interface IVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external view returns (bool);
}
