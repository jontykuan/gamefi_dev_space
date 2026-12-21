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
        deploy.run(address(0x9001));
        deployer = deploy.fsm().owner();

        MockAcceptVerifierS32a2 verifier = new MockAcceptVerifierS32a2();
        FleetStateMachine fsm = deploy.fsm();
        vm.prank(deployer);
        fsm.setMoveVerifier(address(verifier));
    }

    function test_DetachGraduatedUsesLockedCfgNotGlobalChanges() public {
        PlanetDocking docking = deploy.docking();
        CargoLedger ledger = deploy.ledger();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(
            deploy.fsm().computeSectorId(0, 0, 0),
            deploy.fsm().spawnCoordHash()
        );
        // Enter virtual berth at Silent Harbor (planet 1) while newbie
        docking.dockAtPlanet(fid, 1, 24, 0, 0);
        vm.stopPrank();

        // Warp 15 days so alice graduates from 14-day newbie orbit and accrues rolling overtime (> 7d freeDuration)
        vm.warp(block.timestamp + 15 days);

        // Owner disables rolling fee and raises freeDuration globally BEFORE detach
        vm.prank(deployer);
        docking.setRollingDockFeeParams(false, 30 days, 30 days, 1 days, 100e18);

        uint256 boundBefore = ledger.boundBalance(alice, 0);
        // Keeper triggers detachGraduatedVirtualBerth -> MUST settle using lockedCfg (enabled=true, 7d freeDuration)
        vm.prank(keeper);
        bool detached = docking.detachGraduatedVirtualBerth(fid);
        assertTrue(detached);
        assertLt(ledger.boundBalance(alice, 0), boundBefore, "detach must still charge under lockedCfg");
    }

    function test_ThirdPartyEvictWhenRollingArrearsExceedPayableBalance() public {
        PlanetDocking docking = deploy.docking();
        FuelToken fuel = deploy.fuel();



        vm.prank(deployer);
        fuel.mint(alice, 500e18);

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(
            deploy.fsm().computeSectorId(0, 0, 0),
            deploy.fsm().spawnCoordHash()
        );
        docking.dockAtPlanet(fid, 1, 24, 0, 0);
        vm.stopPrank();

        // Graduate alice past 14d newbie orbit and detach virtual berth
        vm.warp(block.timestamp + 15 days);
        vm.prank(keeper);
        docking.detachGraduatedVirtualBerth(fid);

        // Set rolling freeDuration to 2 days so rolling overtime accrues within a 7-day prepaid paidUntil window
        vm.prank(deployer);
        docking.setRollingDockFeeParams(true, 7 days, 2 days, 1 days, 5e18);

        // Wait past redock cooldown (6h), approve FUEL, and dock paid berth for 168h (7 days)
        vm.warp(block.timestamp + 7 hours);
        vm.startPrank(alice);
        fuel.approve(address(docking), type(uint256).max);
        fuel.approve(address(deploy.ledger()), type(uint256).max);
        docking.dockAtPlanet(fid, 1, 168, 0, 10e18);
        // Drain alice's remaining tradable FUEL so she cannot cover rolling overtime fees
        uint256 rem = fuel.balanceOf(alice);
        if (rem > 0) fuel.transfer(bob, rem);
        vm.stopPrank();

        // S-33b Invariant #4: Paid berth is pure-prepaid -> protected within 7d paidUntil (must revert at 4d)
        vm.warp(block.timestamp + 4 days);
        vm.prank(keeper);
        vm.expectRevert();
        docking.evictExpiredFleet(1, fid);

        // After 7d paidUntil expires, any third party (keeper) can evict cleanly with 0 unpaid debt
        vm.warp(block.timestamp + 3 days + 1);
        vm.prank(keeper);
        docking.evictExpiredFleet(1, fid);
        assertEq(deploy.fsm().getFleetInfo(fid).dockedPlanetId, 0);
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
