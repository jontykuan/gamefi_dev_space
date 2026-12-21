// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {Poseidon2CoordHasher} from "../src/verifier/Poseidon2CoordHasher.sol";

contract DummyVerifierS35a {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return proof.length >= 1 && proof[0] == 0x01;
    }
}

contract S35a_GhostIOUStopMiningAndParamLockTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice;
    address internal bob;

    function setUp() public {
        deployer = address(0x9001);
        alice = makeAddr("s35a_alice");
        bob = makeAddr("s35a_bob");
        deploy = new DeployAether();
        DummyVerifierS35a v = new DummyVerifierS35a();
        deploy.runWithVerifier(deployer, address(v));
        deployer = deploy.fsm().owner();
    }

    /// @notice Invariant #1: Vein exhaustion never creates ghost/stranded IOU or phantom pending.
    function test_S35a_Inv1_ZeroGhostIOUAndClampedPendingOnVeinExhaustion() public {
        FleetStateMachine fsm = deploy.fsm();
        PlanetDocking docking = deploy.docking();
        PlanetNFT planets = deploy.planets();
        PlanetInfra infra = deploy.infra();
        FacilityRegistry fac = deploy.facilityRegistry();
        CargoLedger ledger = deploy.ledger();

        int32 px = 5;
        int32 py = 0;
        int32 pz = 0;
        bytes32 pHash = deploy.coordHasher().hashCoord(px, py, pz, bytes32(uint256(55)));
        uint32 pSector = fsm.computeSectorId(px, py, pz);

        vm.prank(address(deploy.exploration()));
        uint256 pid = planets.mintPlanetWithCoordHash(bob, 1, pSector, 1, 50, 3, pHash);
        vm.startPrank(deployer);
        planets.markBoundPlanet(pid);
        deploy.fuel().setMinter(deployer, true);
        deploy.tokens().setOperator(deployer, true);
        deploy.fuel().mint(alice, 200e18);
        deploy.tokens().mint(alice, 10_001, 20);
        vm.stopPrank();
        assertEq(fac.getVeinRemaining(pid, 1), 50, "vein remaining should be 50");

        vm.prank(bob);
        infra.setPlanetCoordsPublic(pid, true);

        // Alice mints pioneer fleet, moves to outer planet, docks, starts harvest
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        deploy.fuel().approve(address(deploy.pioneerShip()), type(uint256).max);
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(fsm.computeSectorId(0, 0, 0), fsm.spawnCoordHash());
        deploy.fuel().approve(address(fsm), type(uint256).max);
        deploy.tokens().setApprovalForAll(address(fsm), true);
        fsm.initiateMove(fid, pSector, pHash, 5, 0, 0, hex"01");
        vm.stopPrank();

        vm.warp(vm.getBlockTimestamp() + 2 hours);
        vm.startPrank(alice);
        fsm.completeMove(fid);
        docking.dockAtPlanet(fid, pid, 24, 0, 0);
        docking.startDockedHarvest(fid);
        vm.stopPrank();

        // Warp 10 hours -> raw yield >> 50 vein remaining
        vm.warp(vm.getBlockTimestamp() + 10 hours);

        // Pending view must be clamped to veinRemaining (50), never phantom > 50
        (uint256 pendingAmt, uint16 pendingRes) = docking.pendingDockedHarvest(fid);
        assertEq(pendingRes, 1);
        assertLe(pendingAmt, 50, "pendingDockedHarvest must be clamped to veinRemaining");

        // Claim & undock -> ZERO ghost/stranded IOU
        vm.startPrank(alice);
        docking.claimDockedHarvest(fid);
        docking.undock(fid);
        vm.stopPrank();

        (uint256 evictedAmt,) = docking.getEvictedHarvestPending(fid, pid);
        assertEq(evictedAmt, 0, "must have ZERO stranded evictedPending IOU after vein depletion");
        assertEq(fac.getVeinRemaining(pid, 1), 0, "vein must be fully depleted");
        assertEq(deploy.tokens().balanceOf(alice, 1), 0, "bound planet must produce 0 tradable");
        assertGt(ledger.boundBalance(alice, 1), 0, "player must receive bound yield from actual vein");
    }

    /// @notice Invariant #3a: stopMining() else-branch (graduated & undocked) settles directly without dead IOU confiscation.
    function test_S35a_Inv3_StopMiningElseBranchNeverConfiscates() public {
        FleetStateMachine fsm = deploy.fsm();
        MainPlanetPool pool = deploy.mainPool();
        CargoLedger ledger = deploy.ledger();
        PlanetDocking docking = deploy.docking();

        vm.startPrank(deployer);
        deploy.fuel().setMinter(deployer, true);
        deploy.fuel().mint(alice, 200e18);
        vm.stopPrank();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        deploy.fuel().approve(address(deploy.pioneerShip()), type(uint256).max);
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(fsm.computeSectorId(0, 0, 0), fsm.spawnCoordHash());
        pool.startMining(fid);
        vm.stopPrank();

        // Warp past newbie graduation (15 days) and detach virtual berth so fleet is no longer docked at mainPlanetId
        vm.warp(vm.getBlockTimestamp() + 15 days);
        docking.detachGraduatedVirtualBerth(fid);
        assertEq(fsm.getFleetInfo(fid).dockedPlanetId, 0, "fleet should be detached from mainPlanetId");
        assertFalse(pool.isInNewbieOrbit(alice), "alice should be graduated");

        uint256 boundFuelBefore = ledger.boundBalance(alice, 0);
        uint256 tradFuelBefore = deploy.fuel().balanceOf(alice);

        // stopMining hits the else branch (canCredit == false because !inNewbie && dockedPlanetId != 1)
        vm.prank(alice);
        pool.stopMining();

        // Must credit directly, leaving zero dead IOU in accruedBound / accruedTradable
        assertEq(pool.accruedBound(alice), 0, "accruedBound must be 0 after stopMining");
        assertEq(pool.accruedTradable(alice), 0, "accruedTradable must be 0 after stopMining");
        assertGt(
            ledger.boundBalance(alice, 0) + deploy.fuel().balanceOf(alice),
            boundFuelBefore + tradFuelBefore,
            "stopMining else-branch must credit accrued yield instead of confiscating"
        );
    }

    /// @notice Invariant #3b: All 4 remaining parameter groups are permanently locked at runtime.
    function test_S35a_Inv3_AllFourRemainingParamGroupsLockedAtRuntime() public {
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();
        GameConfig cfg = deploy.gameConfig();
        MainPlanetPool pool = deploy.mainPool();

        vm.startPrank(deployer);

        // 1. hover burnBps locked
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setFleetFuelBurnBps(1, 20_000);

        // 2. storage decay permanently disabled & locked
        assertFalse(ledger.storageDecayEnabled(), "storage decay must be disabled in closed beta");
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setStorageDecayParams(true, 500);
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setPlanetVaultDecayReductionBps(8_000);

        // 3. pool cap & equilibrium regen locked
        vm.expectRevert(GameConfig.ParamLocked.selector);
        cfg.setMainPoolParams(18e18, 1_000e18, 1_000);
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setEquilibriumRegenParams(20e18, 2_000, 8_000, 15_000, 10_000, 5_000);

        // 4. moveVerifier locked once set (and also locked once any fleet exists)
        DummyVerifierS35a v2 = new DummyVerifierS35a();
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setMoveVerifier(address(v2));

        // Fresh cargo credited after time warp never suffers decay from stale timestamp
        fsm.setAuthorizedModule(deployer, true);
        uint256 fid = fsm.createFleet(alice, 2, keccak256("s35a-fresh-cargo"));
        vm.warp(vm.getBlockTimestamp() + 30 days);
        ledger.setAuthorizedModule(deployer, true);
        ledger.creditFleetCargo(fid, 1, 100);
        assertEq(ledger.pendingStorageDecay(fid, 1), 0, "new cargo must have 0 decay");
        assertEq(ledger.lastCargoDecayAt(fid, 1), uint64(vm.getBlockTimestamp()), "new cargo must stamp current timestamp");

        vm.stopPrank();
    }
}
