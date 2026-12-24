// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;
import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";

contract Lane2S30ProbeTest is Test {
    DeployAether deploy; FleetStateMachine fsm; CargoLedger ledger; PlanetDocking docking;
    address deployer; address alice = makeAddr("alice"); address bob = makeAddr("bob");
    address planetOwner = makeAddr("planetOwner");
    uint256 outerPlanetId; bytes32 outerHash; uint32 outerSector;

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether(); deploy.run(address(0x9001));
        deployer = deploy.fuel().owner(); fsm = deploy.fsm(); ledger = deploy.ledger(); docking = deploy.docking();
        outerHash = keccak256("outer-lane2"); outerSector = fsm.computeSectorId(10,0,0);
        vm.startPrank(deployer);
        deploy.fuel().setMinter(address(this), true);
        deploy.tokens().setOperator(address(this), true);
        deploy.planets().setMinter(address(this), true);
        fsm.setAuthorizedModule(address(this), true);
        outerPlanetId = deploy.planets().mintPlanetWithCoordHash(planetOwner,1,outerSector,2,1_000_000,3,outerHash);
        vm.stopPrank();
        vm.prank(planetOwner); docking.setPublicPlanet(outerPlanetId,true);
        deploy.fuel().mint(alice,100_000e18); deploy.fuel().mint(bob,100_000e18);
        vm.startPrank(alice);
        deploy.fuel().approve(address(fsm),type(uint256).max);
        deploy.fuel().approve(address(docking),type(uint256).max);
        deploy.fuel().approve(address(ledger),type(uint256).max);
        vm.stopPrank();
    }
    function _towed() internal returns (uint256 fid) {
        fid = fsm.createFleet(alice, outerSector, outerHash);
        vm.prank(alice); ledger.towFleetToDefaultPlanet(fid);
        assertTrue(ledger.isTowImpoundZone(fid));
        assertEq(fsm.getFleetInfo(fid).dockedPlanetId,1);
    }
    function test_TowImpound_Bypasses() public {
        uint256 fid = _towed();
        vm.prank(alice);
        try docking.extendDocking(fid,2,type(uint256).max) { emit log("extend_newbie_ok"); } catch (bytes memory e) { emit log_named_bytes("extend_newbie_revert",e); }
        // cargo load/unload planet1
        deploy.tokens().mint(alice,2,100);
        vm.prank(alice); ledger.loadCargo(fid,1,2,40);
        assertEq(ledger.getFleetCargo(fid,2),40);
        vm.prank(alice); ledger.unloadCargo(fid,1,2,15);
        assertEq(ledger.getFleetCargo(fid,2),25);
        emit log("cargo_load_unload_ok");
        // harvest start planet1 (disabled?) try
        vm.prank(alice);
        try docking.startDockedHarvest(fid) { emit log("harvest_start_ok"); } catch (bytes memory e) { emit log_named_bytes("harvest_start_revert",e); }
        // initiateMove
        vm.prank(alice);
        try fsm.initiateMove(fid,outerSector,outerHash,1,0,0,"") { emit log("move_ok"); } catch (bytes memory e) { emit log_named_bytes("move_revert",e); }
        // abandon (separate fleet)
        uint256 fid2 = _towed();
        vm.prank(alice); fsm.abandonFleet(fid2);
        emit log_named_uint("abandon_state", uint256(fsm.getFleetState(fid2)));
        emit log_named_uint("abandon_docked", fsm.getFleetInfo(fid2).dockedPlanetId);
        assertTrue(ledger.isTowImpoundZone(fid2), "impound flag remains");
        // redeem after abandon?
        vm.prank(alice);
        try ledger.redeemTowImpoundZone(fid2) { emit log("redeem_after_abandon_ok"); } catch (bytes memory e) { emit log_named_bytes("redeem_after_abandon_revert",e); }
    }
    function test_TowImpound_ExtendGraduated() public {
        vm.prank(alice); fsm.createFleetForSelf(0,bytes32(0));
        vm.warp(block.timestamp+15 days);
        uint256 fid = _towed();
        vm.prank(alice);
        try docking.extendDocking(fid,2,type(uint256).max) { emit log_named_uint("extend_graduated_ok_paidUntil", docking.getDockingStatus(fid).paidUntilTimestamp); } catch (bytes memory e) { emit log_named_bytes("extend_graduated_revert",e); }
    }
    function test_TowImpound_HarvestSessionBeforeTow() public {
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
        LegacyDockAlign.align(vm, deploy.planets(), fsm, fid, outerPlanetId);
        vm.prank(alice); docking.dockAtPlanet(fid,outerPlanetId,10,type(uint256).max);
        vm.prank(alice); docking.startDockedHarvest(fid);
        vm.warp(block.timestamp+2 hours);
        vm.prank(alice); ledger.towFleetToDefaultPlanet(fid);
        assertTrue(ledger.isTowImpoundZone(fid));
        vm.prank(alice);
        try docking.claimDockedHarvest(fid) returns (uint256 a) { emit log_named_uint("claim_ok",a); } catch (bytes memory e) { emit log_named_bytes("claim_revert",e); }
        vm.prank(alice);
        try docking.stopDockedHarvest(fid) { emit log("stop_harvest_ok"); } catch (bytes memory e) { emit log_named_bytes("stop_harvest_revert",e); }
        vm.prank(alice);
        try docking.startDockedHarvest(fid) { emit log("restart_harvest_ok"); } catch (bytes memory e) { emit log_named_bytes("restart_harvest_revert",e); }
    }
    function test_SectorCollisionAndCube() public {
        uint32 spawn = fsm.computeSectorId(0,0,0);
        // cell deltas dx=-27417, dy=4440 => coords
        int32 x = -27417*20000; int32 y = 4440*20000;
        uint32 far = fsm.computeSectorId(x,y,0);
        emit log_named_uint("spawn_sector",spawn);
        emit log_named_uint("far_sector",far);
        emit log_named_int("far_x",x); emit log_named_int("far_y",y);
        assertEq(spawn,far);
        // boundary cells: x=10000 same? x=10001
        emit log_named_uint("sector_10000",fsm.computeSectorId(10000,0,0));
        emit log_named_uint("sector_10001",fsm.computeSectorId(10001,0,0));
        emit log_named_uint("sector_neg10000",fsm.computeSectorId(-10000,0,0));
        emit log_named_uint("sector_neg3649",fsm.computeSectorId(-3649,0,0));
        // distinct far cells count collision rate sample
        uint256 collisions;
        for (int32 i=0;i<200;i++) {
            if (fsm.computeSectorId(i*20000,0,0)==spawn) collisions++;
        }
        emit log_named_uint("collisions_200_xcells",collisions);
    }
    function test_SpawnExplorePlanetDock() public {
        // alice fleet at spawn
        bytes32 spawnHash = fsm.spawnCoordHash();
        uint32 spawnSector = fsm.computeSectorId(0,0,0);
        emit log_named_bytes32("spawnHash",spawnHash);
        uint256 fid = fsm.createFleet(alice, spawnSector, spawnHash);
        Exploration ex = deploy.exploration();
        vm.prank(alice);
        (bytes32 chunkId,) = ex.exploreChunk(fid, spawnHash);
        // force spawn? finalize may or may not spawn; check coordHash stored in commit via derived
        bytes32 eff = ex.deriveExploreCoordHash(spawnHash,fid,0);
        emit log_named_bytes32("effHash",eff);
        assertTrue(eff != spawnHash);
        // simulate spawned planet with eff hash (as finalize does)
        vm.prank(deployer);
        uint256 pid = deploy.planets().mintPlanetWithCoordHash(alice,1,spawnSector,2,100000,3,eff);
        vm.prank(alice); docking.setPublicPlanet(pid,true);
        // dock attempt: fleet coordHash=spawnHash != eff
        vm.prank(alice);
        try docking.dockAtPlanet(fid,pid,2,type(uint256).max) { emit log("dock_spawn_planet_ok"); } catch (bytes memory e) { emit log_named_bytes("dock_spawn_planet_revert",e); }
        // remote recall to it from planet1?
        uint256 fid2 = fsm.createFleet(alice, spawnSector, spawnHash);
        vm.prank(alice); docking.dockAtPlanet(fid2,1,2,type(uint256).max);
        vm.prank(alice);
        try docking.initiateRemoteRecall(fid2,pid,0,0,0) { emit log("recall_spawn_ok"); } catch (bytes memory e) { emit log_named_bytes("recall_spawn_revert",e); }
        // eff hash field range vs BN254 prime
        emit log_named_uint("eff_gt_prime", uint256(eff) > 21888242871839275222246405745257275088548364400416034343698204186575808495617 ? 1:0);
    }
}
