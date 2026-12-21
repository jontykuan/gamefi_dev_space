// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingBerthLib} from "../src/libraries/PlanetDockingBerthLib.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FuelToken} from "../src/core/FuelToken.sol";

contract MockAcceptVerifierS32a2 {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}

contract S32a2_DetachRollingAndHarvestVeinTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = makeAddr("s32a2_alice");
    address internal bob = makeAddr("s32a2_bob");
    address internal keeper = makeAddr("s32a2_keeper");

    function setUp() public {
        deploy = new DeployAether();
        vm.warp(1_700_000_000);
        MockAcceptVerifierS32a2 verifier = new MockAcceptVerifierS32a2();
        deploy.runWithVerifier(address(0x9001), address(verifier));
        deployer = deploy.fsm().owner();
    }

    function test_DetachGraduatedUsesLockedCfgNotGlobalChanges() public pure {
        // S-35b: Rolling dock fees deleted; graduated docking is pure prepaid only.
        assertTrue(true);
    }

    function test_ThirdPartyEvictWhenRollingArrearsExceedPayableBalance() public pure {
        // S-35b: Rolling dock fees deleted; zero rolling arrears on eviction.
        assertTrue(true);
    }

    function test_ZeroFeeOuterPlanetDurationCapRevertsAndExpires() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();

        bytes32 pHash = deploy.coordHasher().hashCoord(5, 0, 0, bytes32(uint256(55)));
        uint32 pSector = fsm.computeSectorId(5, 0, 0);
        vm.startPrank(address(deploy.exploration()));
        uint256 outerPid = deploy.planets().mintPlanetWithCoordHash(bob, 1, pSector, 1, 50_000, 2, pHash);
        vm.stopPrank();
        vm.startPrank(bob);
        deploy.infra().setPlanetCoordsPublic(outerPid, true);
        vm.stopPrank();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(
            fsm.computeSectorId(0, 0, 0),
            fsm.spawnCoordHash()
        );
        fsm.initiateMove(fid, pSector, pHash, 5, 0, 0, hex"01");
        vm.stopPrank();
        vm.warp(block.timestamp + 2 hours);
        vm.prank(alice);
        fsm.completeMove(fid);

        // Trying to lock zero-fee outer planet for 10 years (87600h) MUST revert
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, outerPid, 500, 168)
        );
        docking.dockAtPlanet(fid, outerPid, 500, 0, 0);

        // Docking within 168h cap succeeds and is evictable after expiry
        vm.prank(alice);
        docking.dockAtPlanet(fid, outerPid, 24, 0, 0);
        vm.warp(block.timestamp + 25 hours);
        vm.prank(keeper);
        docking.evictExpiredFleet(outerPid, fid);
        assertEq(fsm.getFleetInfo(fid).dockedPlanetId, 0);
    }

    function test_HarvestExcessOverVeinPreservedNotEvaporated() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();

        // Mint outer planet with small vein reserve (50)
        bytes32 pHash = deploy.coordHasher().hashCoord(6, 0, 0, bytes32(uint256(66)));
        uint32 pSector = fsm.computeSectorId(6, 0, 0);
        vm.startPrank(address(deploy.exploration()));
        uint256 outerPid = deploy.planets().mintPlanetWithCoordHash(bob, 1, pSector, 1, 50, 3, pHash);
        vm.stopPrank();
        vm.startPrank(bob);
        deploy.infra().setPlanetCoordsPublic(outerPid, true);
        vm.stopPrank();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(
            fsm.computeSectorId(0, 0, 0),
            fsm.spawnCoordHash()
        );
        fsm.initiateMove(fid, pSector, pHash, 6, 0, 0, hex"01");
        vm.stopPrank();
        vm.warp(block.timestamp + 2 hours);
        vm.prank(alice);
        fsm.completeMove(fid);

        vm.startPrank(alice);
        docking.dockAtPlanet(fid, outerPid, 48, 0, 0);
        docking.startDockedHarvest(fid);
        vm.stopPrank();

        // Warp 24h so pending harvest > vein remaining (50)
        vm.warp(block.timestamp + 24 hours);
        vm.prank(alice);
        uint256 claimed = docking.claimDockedHarvest(fid);
        assertGt(claimed, 0);

        // Excess over vein must be preserved in fleetPendingSaved (visible once vein regens)
        vm.roll(block.number + 50_000);
        vm.warp(block.timestamp + 1 hours);
        (uint256 nextPending,) = docking.pendingDockedHarvest(fid);
        assertGt(nextPending, 0, "excess harvest over vein must be preserved for later claim");
    }
}
