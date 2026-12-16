// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, console2} from "forge-std/Test.sol";
import {DrandQuicknetBeacon} from "../src/beacon/DrandQuicknetBeacon.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {IRandomnessBeacon} from "../src/interfaces/IRandomnessBeacon.sol";

contract DrandQuicknetBeaconTest is Test {
    DrandQuicknetBeacon public drandBeacon;
    LocalBlockhashBeacon public localBeacon;

    function setUp() public {
        vm.warp(1700000000);
        bytes memory g2 = new bytes(256);
        drandBeacon = new DrandQuicknetBeacon(g2);
        localBeacon = new LocalBlockhashBeacon();
    }

    function test_InvalidBlsProofRevertsWithoutDrainingGas() public {
        uint64 r = drandBeacon.currentRound();
        bytes memory badProof = new bytes(256);
        badProof[0] = 0x12;
        badProof[128] = 0x34;

        uint256 gasBefore = gasleft();
        vm.expectRevert(abi.encodeWithSelector(IRandomnessBeacon.BeaconVerificationGasExceeded.selector, r));
        drandBeacon.fulfillOrGet(r, badProof);
        uint256 gasUsed = gasBefore - gasleft();
        console2.log("Invalid BLS proof gas used (capped):", gasUsed);
        assertLt(gasUsed, 350_000);
    }

    function test_FutureRoundReverts() public {
        uint64 futureRound = drandBeacon.targetRoundAfter(5);
        bytes memory proof = new bytes(256);
        vm.expectRevert(abi.encodeWithSelector(IRandomnessBeacon.RoundInFuture.selector, futureRound));
        drandBeacon.fulfillOrGet(futureRound, proof);
    }

    function test_LazyRelayStorageHitGas_LocalBeacon() public {
        uint64 r = localBeacon.currentRound();

        uint256 g1 = gasleft();
        bytes32 rand1 = localBeacon.fulfillOrGet(r, "");
        uint256 firstCallGas = g1 - gasleft();

        uint256 g2 = gasleft();
        bytes32 rand2 = localBeacon.fulfillOrGet(r, "");
        uint256 secondCallGas = g2 - gasleft();

        assertEq(rand1, rand2);
        assertTrue(rand1 != bytes32(0));
        console2.log("LocalBeacon first write gas:", firstCallGas);
        console2.log("LocalBeacon second storage-hit gas:", secondCallGas);
        assertLt(secondCallGas, firstCallGas);
    }

    function test_EIP2537_PairingPrecompileGasBenchmark() public view {
        bytes memory validIdentity2Pairs = new bytes(768);
        uint256 g0 = gasleft();
        (bool ok, bytes memory ret) = address(0x0f).staticcall{gas: 260_000}(validIdentity2Pairs);
        uint256 used = g0 - gasleft();
        console2.log("EIP-2537 (0x0f) 2-pair identity call ok:", ok);
        console2.log("EIP-2537 (0x0f) 2-pair gas:", used);
        if (ok && ret.length == 32) {
            console2.log("EIP-2537 return value:", abi.decode(ret, (uint256)));
        }
    }
}
