// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {Exploration} from "../src/world/Exploration.sol";

contract MockAcceptVerifierS32a1 {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}

contract S32a1_GovernanceAndExploreRefundTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = makeAddr("s32a1_alice");

    function setUp() public {
        deploy = new DeployAether();
        vm.warp(1_700_000_000);
        MockAcceptVerifierS32a1 verifier = new MockAcceptVerifierS32a1();
        deploy.runWithVerifier(address(0x9001), address(verifier));
        deployer = deploy.fsm().owner();
    }

    function test_SetMoveVerifierZeroReverts() public {
        FleetStateMachine fsm = deploy.fsm();
        vm.prank(deployer);
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setMoveVerifier(address(0));
    }

    function test_MainPlanetIdZeroOrInvalidReverts() public {
        MainPlanetPool pool = deploy.mainPool();
        vm.startPrank(deployer);
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setMainPlanetId(0);

        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setMainPlanetId(999);

        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setMainPlanetId(1);
        assertEq(pool.mainPlanetId(), 1);
        vm.stopPrank();
    }

    function test_HoverMultiplierAndDecayCaps() public {
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();
        vm.startPrank(deployer);
        vm.expectRevert(FleetStateMachine.InvalidParam.selector);
        fsm.setFleetScaleMaintenanceBps(15_000, 100_000);

        fsm.setFleetScaleMaintenanceBps(15_000, 30_000);
        assertEq(fsm.fleetScaleHighBps(), 30_000);

        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setStorageDecayParams(true, 10_000);
        assertFalse(ledger.storageDecayEnabled(), "S-35a: storage decay permanently locked off");
        vm.stopPrank();
    }

    function test_HalfLifeIncreaseDoesNotRetroactivelyInflate() public {
        GameConfig cfg = deploy.gameConfig();
        uint64 t0 = uint64(block.timestamp);
        uint256 oldHL = cfg.getConfig().halfLifeBlocks;

        vm.warp(block.timestamp + 1 days);
        GameConfig.Config memory next = cfg.getConfig();
        next.halfLifeBlocks = oldHL * 5;
        vm.prank(deployer);
        cfg.setConfig(next);

        assertEq(cfg.effectiveHalfLifeBlocks(t0), oldHL);
    }

    function test_StopMiningEmitsForfeitedAmount() public {
        MainPlanetPool pool = deploy.mainPool();
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(deploy.fsm().computeSectorId(0, 0, 0), deploy.fsm().spawnCoordHash());
        pool.startMining(fid);
        vm.stopPrank();

        vm.warp(block.timestamp + 2 hours);
        uint256 expectedPending = pool.pendingMainPoolReward(alice);
        assertGt(expectedPending, 0);

        uint256 boundBeforeStop = deploy.ledger().boundBalance(alice, 0);
        vm.expectEmit(true, true, false, true, address(pool));
        emit MainPlanetPool.MainPoolMiningStopped(alice, fid, expectedPending);
        vm.prank(alice);
        pool.stopMining();
        assertGt(deploy.ledger().boundBalance(alice, 0), boundBeforeStop, "S-34a: stopMining must settle accrued pending, never confiscate");
    }

    function test_ExpiredExploreRefundCredits25BoundOnceAndRevertsOnSecondClaim() public {
        Exploration exploration = deploy.exploration();
        CargoLedger ledger = deploy.ledger();
        FuelToken fuel = deploy.fuel();
        FleetStateMachine fsm = deploy.fsm();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(deploy.fsm().computeSectorId(0, 0, 0), deploy.fsm().spawnCoordHash());
        vm.stopPrank();

        bytes32 deepHash = deploy.coordHasher().hashCoord(1, 0, 0, bytes32(uint256(777)));
        uint32 sector1 = fsm.computeSectorId(1, 0, 0);
        vm.prank(alice);
        fsm.initiateMove(fid, sector1, deepHash, 1, 0, 0, hex"01");
        vm.warp(block.timestamp + 2 hours);
        vm.prank(alice);
        fsm.completeMove(fid);

        vm.prank(alice);
        (bytes32 chunkId,) = exploration.exploreChunk(fid, deepHash);

        // Before expiry -> must revert
        vm.prank(alice);
        vm.expectRevert();
        exploration.claimExpiredExploreRefund(chunkId);

        // Warp past Drand Quicknet 300 rounds (~300 * 3s = 900s; warp 2000s to be safely expired)
        vm.warp(block.timestamp + 2000);

        uint256 boundBefore = ledger.boundBalance(alice, 0);
        uint256 tradBefore = fuel.balanceOf(alice);

        vm.prank(alice);
        uint256 refunded = exploration.claimExpiredExploreRefund(chunkId);

        assertEq(refunded, 25e18);
        assertEq(ledger.boundBalance(alice, 0), boundBefore + 25e18);
        assertEq(fuel.balanceOf(alice), tradBefore);
        assertTrue(exploration.commitRefunded(chunkId));

        // Second call MUST revert (anti-double-claim)
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Exploration.ExploreCommitAlreadyRefunded.selector, chunkId));
        exploration.claimExpiredExploreRefund(chunkId);
    }
}
