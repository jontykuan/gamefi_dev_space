// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {IVerifier} from "../src/interfaces/IVerifier.sol";
import {LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {SpawnGroth16Verifier} from "../src/verifier/SpawnGroth16Verifier.sol";
import {MoveAbsGroth16Verifier} from "../src/verifier/MoveAbsGroth16Verifier.sol";
import {RadarEvadeGroth16Verifier} from "../src/verifier/RadarEvadeGroth16Verifier.sol";
import {UpgradeVerifiersGroth16} from "../script/UpgradeVerifiersGroth16.s.sol";

contract Groth16VerifiersTest is Test {
    IVerifier spawnV;
    IVerifier moveV;
    IVerifier radarV;

    function setUp() external {
        spawnV = new SpawnGroth16Verifier();
        moveV = new MoveAbsGroth16Verifier();
        radarV = new RadarEvadeGroth16Verifier();
    }

    function test_spawn_groth16_verify_and_gas() external view {
        bytes memory proof = hex"1e6b76269e6e802cb18336ff93ca6691c5dfa4bec7922b8a169e54b81fe14dbd1f637733619559405114e9344ed22494d0c04e9403af3d1b7acff3f053262dbf155e54fbb1ac351e05d82a48c4c1084e80453480152d222ea8b1ab1d33d3afb901fc8299e4b7d1fe09cc116134e7f9a68118d75964a4f4eeb1d028575be1c6a3208eece05a293a52956ddbe87de11b000f0648a5c5c557c7d4ee201319a779b02c908ba8924229b879954d58833b966160f9eb23419a178dfec95a377cc09ce72d0c75cdfa02609befe8fd018354df686e61617ed86faebfc53a08c26370419b1dd433f202d51f9025159228f3cda150ba4545404cae30d5d77775e6963a2ed0";
        bytes32[] memory pubInputs = new bytes32[](4);
        pubInputs[0] = 0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4;
        pubInputs[1] = 0x0000000000000000000000000000000000000000000000000000100010001000;
        pubInputs[2] = 0x00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8;
        pubInputs[3] = 0x0000000000000000000000000000000000000000000000000000000000014a34;
        uint256 g0 = gasleft();
        bool ok = spawnV.verify(proof, pubInputs);
        uint256 used = g0 - gasleft();
        assertTrue(ok, "SpawnGroth16Verifier rejected valid proof");
        console2.log("SpawnGroth16Verifier.verify ONLY gas:", used);

        pubInputs[3] = bytes32(uint256(1));
        assertFalse(spawnV.verify(proof, pubInputs), "Must reject wrong chainId");
        assertFalse(spawnV.verify(hex"1234", pubInputs), "Must reject short proof");
    }

    function test_move_abs_groth16_verify_and_gas() external view {
        bytes memory proof = hex"03a41056e59a39a8f9138ab751431c50e651714bed80298c89cf0426f7cb5c0d173a69f5a676a96763cc9df9ce7a4a49219b5e892de3a7d07a90aed39e85bca32aeea9c2b8aa43cd823d2b42a36cd95d96a7e692bc9c7cb39040c9fe8bf511f3150b4e3ea8ab6bdf7c295d02a0d88fcf6f78836fb4c31ce6453eebf06cf12f8a09cf676075f8a4d287c527b6ded07477818c92dc9ee029b3c102433b9636f9830769d887448765a345109139224a0196c75494b8ef13418b604a28eff7b7c2e418cf92af6e02cbbff104b70561265c5a4cc4b1f32254115a5d0ec5eec70e133b2598173832bf4300d4af6d5cf1ebbf4482bb4d46acc2146678007d1952990dc5";
        bytes32[] memory pubInputs = new bytes32[](8);
        pubInputs[0] = 0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4;
        pubInputs[1] = 0x2e3e0ed02b8d14b248661f6f3019460df24c2467e475797e5c1842a1c5a7c6ad;
        pubInputs[2] = 0x000000000000000000000000000000000000000000000000000010010fff1001;
        pubInputs[3] = 0x000000000000000000000000000000000000000000000000000000000000000a;
        pubInputs[4] = 0x0000000000000000000000000000000000000000000000000000000000000005;
        pubInputs[5] = 0x0000000000000000000000000000000000000000000000000000000000000003;
        pubInputs[6] = 0x0000000000000000000000000000000000000000000000000000000000000001;
        pubInputs[7] = 0x0000000000000000000000000000000000000000000000000000000000000000;
        uint256 g0 = gasleft();
        bool ok = moveV.verify(proof, pubInputs);
        uint256 used = g0 - gasleft();
        assertTrue(ok, "MoveAbsGroth16Verifier rejected valid proof");
        console2.log("MoveAbsGroth16Verifier.verify ONLY gas:", used);

        proof[0] = bytes1(uint8(proof[0]) ^ 0x01);
        assertFalse(moveV.verify(proof, pubInputs), "Must reject tampered proof");
    }

    function test_radar_evade_groth16_verify_and_gas() external view {
        bytes memory proof = hex"21fd41954abc602f901b056fa68349db83a605b822f52ad5cb2a9421036273110dfe899156c79667a84417698a1487539e493042522f4ebeae9e33cd079688141540c971aae4c65299886230e1ec23815d978ba580902145f74d2a47bdf462430a31b971148447b49dfe1ef28968e229aa9267beac78d6937f6fc6bc2eab5b980681527b7ebb5ab16991545b97782a37766793cfc274f4736ea416595dfe708427692d110ca7ab832237dcdfcea190a2afae755d965d29d7198720e572c6b78d255b5bdc84b6d4025b1bfd5603db06ab8dd6b7e814fb9833d3ee7000ca818a6913538d91de163b79072ea00475dbb6f1ed2390e48d53e9ac0059f6f496067e44";
        bytes32[] memory pubInputs = new bytes32[](6);
        pubInputs[0] = 0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4;
        pubInputs[1] = 0x0000000000000000000000000000000000000000000000000000000000008000;
        pubInputs[2] = 0x0000000000000000000000000000000000000000000000000000000000008000;
        pubInputs[3] = 0x0000000000000000000000000000000000000000000000000000000000008000;
        pubInputs[4] = 0x0000000000000000000000000000000000000000000000000000000000000019;
        pubInputs[5] = 0x000000000000000000000000000000000000000000000000000000000000002a;
        uint256 g0 = gasleft();
        bool ok = radarV.verify(proof, pubInputs);
        uint256 used = g0 - gasleft();
        assertTrue(ok, "RadarEvadeGroth16Verifier rejected valid proof");
        console2.log("RadarEvadeGroth16Verifier.verify ONLY gas:", used);

        pubInputs[5] = bytes32(uint256(999));
        assertFalse(radarV.verify(proof, pubInputs), "Must reject wrong challengeId");
    }

    function test_upgrade_script_on_worldcore_pause_setModule_unpause() external {
        // Deploy real WorldCore owned by the UpgradeVerifiersGroth16 script contract
        UpgradeVerifiersGroth16 upgrader = new UpgradeVerifiersGroth16();
        WorldCore core = new WorldCore(address(upgrader));

        // 1. Confirm WorldCore enforces whenPaused on setModule (direct unpaused call reverts)
        vm.prank(address(upgrader));
        vm.expectRevert(WorldCore.MustBePaused.selector);
        core.setModule(LastmoorKeys.SPAWN_VERIFIER, address(spawnV));

        // 2. Run executeUpgrade: deploy -> pause -> setModule x3 -> verify -> unpause
        assertFalse(core.paused(), "WorldCore should start unpaused");
        UpgradeVerifiersGroth16.DeployedVerifiers memory dep = upgrader.executeUpgrade(core);

        assertFalse(core.paused(), "WorldCore must be unpaused after upgrade");
        assertEq(core.modules(LastmoorKeys.SPAWN_VERIFIER), dep.spawnVerifier);
        assertEq(core.modules(LastmoorKeys.MOVE_ABS_VERIFIER), dep.moveAbsVerifier);
        assertEq(core.modules(LastmoorKeys.RADAR_EVADE_VERIFIER), dep.radarEvadeVerifier);

        // 3. Verify the newly registered verifiers on WorldCore accept real proofs
        bytes memory spawnProof = hex"1e6b76269e6e802cb18336ff93ca6691c5dfa4bec7922b8a169e54b81fe14dbd1f637733619559405114e9344ed22494d0c04e9403af3d1b7acff3f053262dbf155e54fbb1ac351e05d82a48c4c1084e80453480152d222ea8b1ab1d33d3afb901fc8299e4b7d1fe09cc116134e7f9a68118d75964a4f4eeb1d028575be1c6a3208eece05a293a52956ddbe87de11b000f0648a5c5c557c7d4ee201319a779b02c908ba8924229b879954d58833b966160f9eb23419a178dfec95a377cc09ce72d0c75cdfa02609befe8fd018354df686e61617ed86faebfc53a08c26370419b1dd433f202d51f9025159228f3cda150ba4545404cae30d5d77775e6963a2ed0";
        bytes32[] memory spawnPub = new bytes32[](4);
        spawnPub[0] = 0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4;
        spawnPub[1] = 0x0000000000000000000000000000000000000000000000000000100010001000;
        spawnPub[2] = 0x00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8;
        spawnPub[3] = 0x0000000000000000000000000000000000000000000000000000000000014a34;
        assertTrue(IVerifier(core.modules(LastmoorKeys.SPAWN_VERIFIER)).verify(spawnProof, spawnPub));
    }
}
