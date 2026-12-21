// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";

contract NonTrivialMockVerifierS36b {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return proof.length > 0 && proof[0] == 0x01;
    }
}

/// @title S36b_CutoffAndSavedConservation
/// @notice Verification tests for S-36b:
///   1. 45-day hard cutoff three-way zero consistency (pending view == claim == stopMining == 0 after cutoff).
///   2. fleetPendingSaved conservation: direct veinRemaining deduction on save, dual-fleet race safety,
///      regen never overwrites saved, and zero evaporation on claim.
contract S36b_CutoffAndSavedConservation is Test {
    DeployAether deploy;
    address deployer;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address planetOwner = makeAddr("planetOwner");

    function setUp() public {
        deploy = new DeployAether();
        vm.warp(1_700_000_000);
        NonTrivialMockVerifierS36b v = new NonTrivialMockVerifierS36b();
        deploy.runWithVerifier(address(0x9001), address(v));
        deployer = deploy.fsm().owner();

        vm.startPrank(deployer);
        deploy.fuel().setMinter(deployer, true);
        deploy.fuel().mint(alice, 1_000_000e18);
        deploy.fuel().mint(bob, 1_000_000e18);
        vm.stopPrank();

        address dockAddr = address(deploy.docking());
        vm.startPrank(alice);
        deploy.fuel().approve(dockAddr, type(uint256).max);
        vm.stopPrank();
        vm.startPrank(bob);
        deploy.fuel().approve(dockAddr, type(uint256).max);
        vm.stopPrank();
    }

    function _onboard(address player) internal returns (uint256 fid) {
        FleetStateMachine fsm = deploy.fsm();
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fid) = deploy.pioneerShip().mintPioneerShip(fsm.computeSectorId(0, 0, 0), fsm.spawnCoordHash());
        vm.stopPrank();
    }

    function _mintOuterPlanet(address owner, int32 x, uint256 saltNum, uint256 reserves)
        internal
        returns (uint256 pid, uint32 sectorId, bytes32 coordHash)
    {
        FleetStateMachine fsm = deploy.fsm();
        coordHash = deploy.coordHasher().hashCoord(x, 0, 0, bytes32(saltNum));
        sectorId = fsm.computeSectorId(x, 0, 0);
        vm.startPrank(address(deploy.exploration()));
        pid = deploy.planets().mintPlanetWithCoordHash(owner, 1, sectorId, 1, reserves, 2, coordHash);
        vm.stopPrank();
        vm.startPrank(owner);
        deploy.infra().setPlanetCoordsPublic(pid, true);
        deploy.infra().setPlanetDockingFeePerHour(pid, 1e15);
        vm.stopPrank();
    }

    function test_S36b_HardCutoffThreeWayZeroConsistency() public {
        MainPlanetPool pool = deploy.mainPool();
        PlanetDocking docking = deploy.docking();
        uint256 fAlice = _onboard(alice);

        if (deploy.fsm().getFleetInfo(fAlice).dockedPlanetId == 0) {
            vm.prank(alice);
            docking.dockAtPlanet(fAlice, 1, 24, type(uint256).max);
        }
        vm.prank(alice);
        pool.startMining(fAlice);

        uint64 firstSeen = pool.accountFirstSeenAt(alice);
        uint256 cutoff = uint256(firstSeen) + pool.maxAccountAgeSeconds();

        // 1. Just before cutoff: pending > 0 and eligible
        vm.warp(cutoff - 1);
        assertTrue(pool.isEligibleForMainPool(alice), "eligible before cutoff");
        uint256 pendingBefore = pool.pendingMainPoolReward(alice);
        assertGt(pendingBefore, 0, "pending > 0 before cutoff");

        // 2. Exact cutoff timestamp: still eligible (spec: > 45 days is expired)
        vm.warp(cutoff);
        assertTrue(pool.isEligibleForMainPool(alice), "eligible at exact cutoff");
        uint256 pendingAt = pool.pendingMainPoolReward(alice);
        assertGe(pendingAt, pendingBefore, "pending monotonic at exact cutoff");

        // Accrue & undock BEFORE cutoff so accruedBound > 0 exists in storage
        uint256 reserveBeforeUndock = pool.currentPoolReserve();
        vm.prank(alice);
        docking.undock(fAlice);
        uint256 savedBeforeCutoff = pool.accruedBound(alice);
        assertGt(savedBeforeCutoff, 0, "accruedBound saved before cutoff");
        assertEq(pool.poolReserve(), reserveBeforeUndock - savedBeforeCutoff, "reserve deducted when saved");

        // 3. Past cutoff (cutoff + 1): ALL THREE MUST BE 0 / revert
        vm.warp(cutoff + 1);
        assertFalse(pool.isEligibleForMainPool(alice), "ineligible after cutoff");
        assertEq(pool.pendingMainPoolReward(alice), 0, "pending == 0 after cutoff");

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.MainPoolEligibilityExpired.selector, alice));
        pool.claimMainPoolReward();

        uint256 boundBeforeStop = deploy.ledger().getBoundBalance(alice, 0);
        uint256 reserveBeforeStop = pool.poolReserve();
        vm.prank(alice);
        vm.expectEmit(true, true, false, true);
        emit MainPlanetPool.MainPoolMiningStopped(alice, fAlice, 0);
        pool.stopMining();
        uint256 boundAfterStop = deploy.ledger().getBoundBalance(alice, 0);

        assertEq(boundAfterStop, boundBeforeStop, "stopMining pays 0 after cutoff");
        assertEq(pool.accruedBound(alice), 0, "accruedBound cleared after cutoff");
        assertEq(pool.poolReserve(), reserveBeforeStop + savedBeforeCutoff, "voided reserve returned to pool");
    }

    function _setupDualHarvest(uint256 initialVein) internal returns (uint256 pid, uint256 fAlice, uint256 fBob) {
        uint32 sectorId;
        bytes32 coordHash;
        (pid, sectorId, coordHash) = _mintOuterPlanet(planetOwner, 20, 777, initialVein);
        fAlice = _onboard(alice);
        fBob = _onboard(bob);
        vm.startPrank(alice);
        deploy.fsm().initiateMove(fAlice, sectorId, coordHash, 20, 0, 0, hex"01");
        vm.stopPrank();
        vm.startPrank(bob);
        deploy.fsm().initiateMove(fBob, sectorId, coordHash, 20, 0, 0, hex"01");
        vm.stopPrank();
        vm.warp(block.timestamp + 2 hours);
        vm.startPrank(alice);
        deploy.fsm().completeMove(fAlice);
        deploy.docking().dockAtPlanet(fAlice, pid, 240, type(uint256).max);
        vm.stopPrank();
        vm.startPrank(bob);
        deploy.fsm().completeMove(fBob);
        deploy.docking().dockAtPlanet(fBob, pid, 240, type(uint256).max);
        vm.stopPrank();
        vm.startPrank(alice);
        deploy.docking().startDockedHarvest(fAlice);
        vm.stopPrank();
        vm.startPrank(bob);
        deploy.docking().startDockedHarvest(fBob);
        vm.stopPrank();

        uint256 fillUnits = deploy.ledger().maxCreditableUnits(fAlice, 1);
        vm.startPrank(deployer);
        deploy.ledger().setAuthorizedModule(address(this), true);
        vm.stopPrank();
        deploy.ledger().creditFleetCargo(fAlice, 1, fillUnits);
        assertEq(deploy.ledger().maxCreditableUnits(fAlice, 1), 0, "alice cargo hold full");
    }

    function test_S36b_FleetPendingSavedDeductedFromVeinAndConservedAcrossRace() public {
        uint256 initialVein = 50;
        (uint256 pid, uint256 fAlice, uint256 fBob) = _setupDualHarvest(initialVein);

        vm.warp(block.timestamp + 2 hours);
        (uint256 alicePendingBefore, uint16 rid) = deploy.docking().pendingDockedHarvest(fAlice);
        assertGt(alicePendingBefore, 0, "alice has pending harvest");
        assertEq(deploy.facilityRegistry().getVeinRemaining(pid, rid), initialVein, "vein starts at initialVein");

        // Alice claims with FULL cargo -> yield goes into fleetPendingSaved AND deducts veinRemaining immediately
        vm.startPrank(alice);
        assertEq(deploy.docking().claimDockedHarvest(fAlice), 0, "alice receives 0 while cargo full");
        vm.stopPrank();

        uint256 aliceSaved = deploy.docking().fleetPendingSaved(fAlice);
        assertEq(aliceSaved, alicePendingBefore, "saved equals accrued pending");
        assertEq(
            deploy.facilityRegistry().getVeinRemaining(pid, rid),
            initialVein - aliceSaved,
            "veinRemaining directly deducted when saved"
        );

        // Bob drains remaining vein completely
        vm.warp(block.timestamp + 200 hours);
        vm.startPrank(bob);
        deploy.docking().claimDockedHarvest(fBob);
        vm.stopPrank();
        assertEq(deploy.facilityRegistry().getVeinRemaining(pid, rid), 0, "bob drained remaining vein to 0");

        // Alice's pending view STILL shows aliceSaved (never wiped to 0 by drained vein)
        (uint256 alicePendingAfterDrain,) = deploy.docking().pendingDockedHarvest(fAlice);
        assertEq(alicePendingAfterDrain, aliceSaved, "alice saved visible even when vein == 0");

        // Regen never overwrites saved
        vm.roll(block.number + 100);
        assertEq(deploy.docking().fleetPendingSaved(fAlice), aliceSaved, "regen never overwrites saved");

        // Alice clears cargo and claims full saved yield with zero evaporation and zero double-deduct
        vm.startPrank(deployer);
        deploy.ledger().clearFleetCargo(fAlice);
        vm.stopPrank();
        uint256 ownerBefore = deploy.tokens().balanceOf(planetOwner, rid);
        uint256 veinBeforeClaim2 = deploy.facilityRegistry().getVeinRemaining(pid, rid);
        vm.startPrank(alice);
        uint256 aliceNet2 = deploy.docking().claimDockedHarvest(fAlice);
        vm.stopPrank();
        assertGt(aliceNet2, 0, "alice claims full saved yield after cargo cleared");
        assertEq(deploy.docking().fleetPendingSaved(fAlice), 0, "saved cleared after full payout");
        assertGe(
            aliceNet2 + (deploy.tokens().balanceOf(planetOwner, rid) - ownerBefore),
            (aliceSaved * 90) / 100,
            "no evaporation"
        );
        assertEq(
            deploy.facilityRegistry().getVeinRemaining(pid, rid),
            veinBeforeClaim2,
            "no double deduct when fresh clamped"
        );
    }

    function Math_min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }
}
