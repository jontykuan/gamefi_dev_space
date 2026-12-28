// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";
import {SpawnGroth16Verifier} from "../src/verifier/SpawnGroth16Verifier.sol";
import {MoveAbsGroth16Verifier} from "../src/verifier/MoveAbsGroth16Verifier.sol";
import {RadarEvadeGroth16Verifier} from "../src/verifier/RadarEvadeGroth16Verifier.sol";

/// @notice Safely deploys the 3 v2.4.1 Groth16 IVerifier contracts (~222k-250k verify gas)
///         and atomically upgrades WorldCore modules with pause -> setModule x3 -> verify -> unpause.
///
/// Safe switch order:
///   1. Deploy all 3 new verifiers BEFORE pausing WorldCore (minimizes downtime).
///   2. Pause WorldCore (required by `setModule`'s `whenPaused` modifier) if not already paused.
///   3. Register SPAWN_VERIFIER, MOVE_ABS_VERIFIER, RADAR_EVADE_VERIFIER.
///   4. Assert on-chain module pointers match the newly deployed verifiers.
///   5. Unpause WorldCore (only if this script paused it).
///   6. Optionally sync deployment manifest JSON when MANIFEST_PATH env var is set.
///
/// Usage:
///   WORLD_CORE=0x0E2DFf1db6F461F8A16562229425A6c983Ee2f39 \
///   MANIFEST_PATH=../client_tauri/web/public/deployments/84532.json \
///   forge script script/UpgradeVerifiersGroth16.s.sol --rpc-url $RPC_URL --broadcast
contract UpgradeVerifiersGroth16 is Script {
    struct DeployedVerifiers {
        address spawnVerifier;
        address moveAbsVerifier;
        address radarEvadeVerifier;
    }

    function run() external returns (DeployedVerifiers memory deployed) {
        address worldCoreAddr = vm.envAddress("WORLD_CORE");
        WorldCore worldCore = WorldCore(worldCoreAddr);

        vm.startBroadcast();
        deployed = executeUpgrade(worldCore);
        vm.stopBroadcast();

        console2.log("SPAWN_VERIFIER (Groth16):", deployed.spawnVerifier);
        console2.log("MOVE_ABS_VERIFIER (Groth16):", deployed.moveAbsVerifier);
        console2.log("RADAR_EVADE_VERIFIER (Groth16):", deployed.radarEvadeVerifier);

        string memory manifestPath = vm.envOr("MANIFEST_PATH", string(""));
        if (bytes(manifestPath).length > 0) {
            vm.writeJson(vm.toString(deployed.spawnVerifier), manifestPath, ".modules.SPAWN_VERIFIER");
            vm.writeJson(vm.toString(deployed.moveAbsVerifier), manifestPath, ".modules.MOVE_ABS_VERIFIER");
            vm.writeJson(vm.toString(deployed.radarEvadeVerifier), manifestPath, ".modules.RADAR_EVADE_VERIFIER");
            console2.log("Manifest synced:", manifestPath);
        }
    }

    /// @notice Core atomic upgrade sequence (callable from both broadcast script and Foundry tests).
    function executeUpgrade(WorldCore worldCore) public returns (DeployedVerifiers memory deployed) {
        // Step 1: Deploy all 3 Groth16 verifiers before pausing WorldCore
        SpawnGroth16Verifier spawnV = new SpawnGroth16Verifier();
        MoveAbsGroth16Verifier moveV = new MoveAbsGroth16Verifier();
        RadarEvadeGroth16Verifier radarV = new RadarEvadeGroth16Verifier();

        deployed = DeployedVerifiers({
            spawnVerifier: address(spawnV),
            moveAbsVerifier: address(moveV),
            radarEvadeVerifier: address(radarV)
        });

        // Step 2: Pause WorldCore (setModule requires whenPaused)
        bool wasPaused = worldCore.paused();
        if (!wasPaused) {
            worldCore.pause();
        }

        // Step 3: Register all 3 verifiers
        worldCore.setModule(LastmoorKeys.SPAWN_VERIFIER, deployed.spawnVerifier);
        worldCore.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, deployed.moveAbsVerifier);
        worldCore.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, deployed.radarEvadeVerifier);

        // Step 4: Verify on-chain pointers before unpausing
        require(worldCore.modules(LastmoorKeys.SPAWN_VERIFIER) == deployed.spawnVerifier, "SPAWN_VERIFIER_MISMATCH");
        require(worldCore.modules(LastmoorKeys.MOVE_ABS_VERIFIER) == deployed.moveAbsVerifier, "MOVE_ABS_VERIFIER_MISMATCH");
        require(worldCore.modules(LastmoorKeys.RADAR_EVADE_VERIFIER) == deployed.radarEvadeVerifier, "RADAR_EVADE_VERIFIER_MISMATCH");

        // Step 5: Unpause WorldCore if this upgrade paused it
        if (!wasPaused) {
            worldCore.unpause();
        }
    }
}
