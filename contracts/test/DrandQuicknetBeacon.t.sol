// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, console2} from "forge-std/Test.sol";
import {DrandQuicknetBeacon} from "../src/beacon/DrandQuicknetBeacon.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {IRandomnessBeacon} from "../src/interfaces/IRandomnessBeacon.sol";

contract DrandQuicknetBeaconTest is Test {
    DrandQuicknetBeacon public drandBeacon;
    LocalBlockhashBeacon public localBeacon;

    // Authentic drand Quicknet Round 1000 signature (128-byte EIP-2537 G1 format)
    bytes constant SIG_ROUND_1000 =
        hex"00000000000000000000000000000000144679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39"
        hex"0000000000000000000000000000000011f92e4521ef54f047b64b85fa98db2d46f0f44add1f60b93f8a0dbddd63b34f238657c2d93aed18b90bddd60a01b6d2";

    // Official drand Quicknet Round 1000 randomness = sha256(compressed_48_byte_sig)
    bytes32 constant EXPECTED_ROUND_1000_RANDOMNESS =
        0xfe290beca10872ef2fb164d2aa4442de4566183ec51c56ff3cd603d930e54fdd;

    function setUp() public {
        vm.warp(1700000000);
        // Empty bytes selects built-in authentic Quicknet G2 pubkey
        drandBeacon = new DrandQuicknetBeacon("");
        localBeacon = new LocalBlockhashBeacon();
    }

    function test_RealDrandQuicknetRound1000_ExactRandomnessAndCache() public {
        uint256 g1 = gasleft();
        bytes32 r1 = drandBeacon.fulfillOrGet(1000, SIG_ROUND_1000);
        uint256 firstGas = g1 - gasleft();

        assertEq(r1, EXPECTED_ROUND_1000_RANDOMNESS);

        uint256 g2 = gasleft();
        bytes32 r2 = drandBeacon.fulfillOrGet(1000, SIG_ROUND_1000);
        uint256 secondGas = g2 - gasleft();

        assertEq(r1, r2);
        console2.log("Real Quicknet Round 1000 first verify gas:", firstGas);
        console2.log("Real Quicknet Round 1000 storage hit gas:", secondGas);
        assertLt(secondGas, 30_000);
    }

    function test_Round1000SigFailsForRound1001() public {
        vm.expectRevert();
        drandBeacon.fulfillOrGet(1001, SIG_ROUND_1000);
    }

    function test_InvalidBlsProofTotalGasStrictlyCapped() public {
        uint64 r = drandBeacon.currentRound();
        bytes memory badProof = new bytes(128);
        badProof[0] = 0x12;

        uint256 gasBefore = gasleft();
        vm.expectRevert();
        drandBeacon.fulfillOrGet(r, badProof);
        uint256 gasUsed = gasBefore - gasleft();
        console2.log("Invalid BLS proof total gas used (unified cap):", gasUsed);
        assertLt(gasUsed, 300_000);
    }

    function test_FutureRoundReverts() public {
        uint64 futureRound = drandBeacon.targetRoundAfter(5);
        bytes memory proof = new bytes(128);
        vm.expectRevert(abi.encodeWithSelector(IRandomnessBeacon.RoundInFuture.selector, futureRound));
        drandBeacon.fulfillOrGet(futureRound, proof);
    }

    function test_LazyRelayStorageHitGas_LocalBeacon() public {
        uint64 r = localBeacon.currentRound();
        bytes32 rand1 = localBeacon.fulfillOrGet(r, "");
        bytes32 rand2 = localBeacon.fulfillOrGet(r, "");
        assertEq(rand1, rand2);
    }
}
