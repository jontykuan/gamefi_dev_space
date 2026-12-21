// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";

contract NonTrivialMockVerifierS35b {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return proof.length > 0 && proof[0] == 0x01;
    }
}

/// @title S35b_NoRollingCapAndCooldown
/// @notice Verifies S-35b Invariant #4:
///   1. Zero residual rolling dock debt (pure prepaid escrow only).
///   2. Unified extendDocking hard cap: newPaidUntil <= block.timestamp + 30 days (even at fee=1e15).
///   3. Zero-fee & dust (< 1e15) outer planet 24h (account, planetId) undock->redock cooldown.
contract S35b_NoRollingCapAndCooldown is Test {
    DeployAether deploy;
    address deployer;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        deploy = new DeployAether();
        vm.warp(1_700_000_000);
        NonTrivialMockVerifierS35b v = new NonTrivialMockVerifierS35b();
        deploy.runWithVerifier(address(0x9001), address(v));
        deployer = deploy.fsm().owner();

        vm.startPrank(deployer);
        deploy.fuel().setMinter(deployer, true);
        deploy.fuel().mint(alice, 1_000_000e18);
        vm.stopPrank();
        vm.startPrank(alice);
        deploy.fuel().approve(address(deploy.docking()), type(uint256).max);
        vm.stopPrank();
    }

    function _mintOuterPlanet(address owner, int32 x, uint256 saltNum, uint256 feePerHour)
        internal
        returns (uint256 pid, uint32 sectorId, bytes32 coordHash)
    {
        FleetStateMachine fsm = deploy.fsm();
        coordHash = deploy.coordHasher().hashCoord(x, 0, 0, bytes32(saltNum));
        sectorId = fsm.computeSectorId(x, 0, 0);
        vm.startPrank(address(deploy.exploration()));
        pid = deploy.planets().mintPlanetWithCoordHash(owner, 1, sectorId, 1, 50_000, 2, coordHash);
        vm.stopPrank();
        vm.startPrank(owner);
        deploy.infra().setPlanetCoordsPublic(pid, true);
        if (feePerHour > 0) {
            deploy.infra().setPlanetDockingFeePerHour(pid, feePerHour);
        }
        vm.stopPrank();
    }

    function _createFleetAtOuter(address owner, uint32 sectorId, bytes32 coordHash) internal returns (uint256 fid) {
        FleetStateMachine fsm = deploy.fsm();
        vm.prank(deployer);
        fsm.setAuthorizedModule(address(this), true);
        fid = fsm.createFleet(owner, sectorId, coordHash);
    }

    function test_S35b_1_ExtendDockingUnified30DayHardCapBlocks1e15() public {
        (uint256 outerPid, uint32 secId, bytes32 cHash) = _mintOuterPlanet(bob, 100, 3501, 1e15);
        uint256 fid = _createFleetAtOuter(alice, secId, cHash);
        PlanetDocking docking = deploy.docking();

        // Initial dock > 720h (30 days) reverts
        vm.prank(alice);
        vm.expectRevert(PlanetDocking.InvalidDockingDuration.selector);
        docking.dockAtPlanet(fid, outerPid, 721, 1e15);

        // Dock for 20 days (480h) succeeds
        vm.prank(alice);
        docking.dockAtPlanet(fid, outerPid, 480, 1e15);

        // Extend by 10 days (240h) -> total 30 days from now -> succeeds
        vm.prank(alice);
        docking.extendDocking(fid, 240, 1e15);

        // Extending by even 1 more hour exceeds block.timestamp + 30 days -> MUST revert!
        vm.prank(alice);
        vm.expectRevert(PlanetDocking.InvalidDockingDuration.selector);
        docking.extendDocking(fid, 1, 1e15);

        // S-36: Fixed dockAnchor + 30d cap applies unconditionally (even at fee=1e15); warping 5d does NOT unlock rolling extension
        vm.warp(block.timestamp + 5 days);
        vm.prank(alice);
        vm.expectRevert(PlanetDocking.InvalidDockingDuration.selector);
        docking.extendDocking(fid, 1, 1e15);
    }

    function test_S35b_2_ZeroFeeAndDustOuterPlanet24hUndockRedockCooldown() public {
        (uint256 outerPid, uint32 secId, bytes32 cHash) = _mintOuterPlanet(bob, 105, 3502, 0);
        uint256 fid1 = _createFleetAtOuter(alice, secId, cHash);
        uint256 fid2 = _createFleetAtOuter(alice, secId, cHash);
        PlanetDocking docking = deploy.docking();

        // Case A: zero-fee outer planet (fee = 0)
        vm.prank(alice);
        docking.dockAtPlanet(fid1, outerPid, 24, 0);

        vm.warp(block.timestamp + 1 hours);
        vm.prank(alice);
        docking.undock(fid1);

        uint64 expectedAvail = uint64(block.timestamp) + 24 hours;
        assertEq(docking.outerFreeRedockAvailableAt(alice, outerPid), expectedAvail);

        // Same fleet immediate redock blocked
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDocking.OuterFreeRedockCooldownActive.selector, alice, outerPid, expectedAvail
            )
        );
        docking.dockAtPlanet(fid1, outerPid, 24, 0);

        // Alt fleet on same account also blocked for 24h (account-scoped cooldown)
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDocking.OuterFreeRedockCooldownActive.selector, alice, outerPid, expectedAvail
            )
        );
        docking.dockAtPlanet(fid2, outerPid, 24, 0);

        // After 24h cooldown expires, redock succeeds
        vm.warp(expectedAvail);
        vm.prank(alice);
        docking.dockAtPlanet(fid1, outerPid, 24, 0);

        // Case B: dust fee (< 1e15, e.g. 5e14) also triggers 24h cooldown
        vm.prank(alice);
        docking.undock(fid1);
        vm.warp(block.timestamp + 24 hours);

        vm.startPrank(bob);
        deploy.infra().setPlanetDockingFeePerHour(outerPid, 5e14);
        vm.stopPrank();

        vm.prank(alice);
        docking.dockAtPlanet(fid1, outerPid, 24, 1e15);
        vm.warp(block.timestamp + 1 hours);
        vm.prank(alice);
        docking.undock(fid1);

        uint64 expectedAvailDust = uint64(block.timestamp) + 24 hours;
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDocking.OuterFreeRedockCooldownActive.selector, alice, outerPid, expectedAvailDust
            )
        );
        docking.dockAtPlanet(fid1, outerPid, 24, 1e15);

        // S-36: Fee-flip to >= 1e15 MUST NOT bypass or reset active 24h cooldown
        vm.startPrank(bob);
        deploy.infra().setPlanetDockingFeePerHour(outerPid, 1e15);
        vm.stopPrank();
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDocking.OuterFreeRedockCooldownActive.selector, alice, outerPid, expectedAvailDust
            )
        );
        docking.dockAtPlanet(fid1, outerPid, 24, 1e15);
        // After cooldown expires, docking succeeds
        vm.warp(expectedAvailDust);
        vm.prank(alice);
        docking.dockAtPlanet(fid1, outerPid, 24, 1e15);
    }

    function test_S35b_3_ZeroRollingDebtOnGraduatedDetachAndUndock() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fMain) = deploy.pioneerShip().mintPioneerShip(
            fsm.computeSectorId(0, 0, 0),
            fsm.spawnCoordHash()
        );
        if (fsm.getFleetInfo(fMain).dockedPlanetId == 0) {
            docking.dockAtPlanet(fMain, 1, 24, type(uint256).max);
        }
        vm.stopPrank();
        assertEq(docking.getDockingStatus(fMain).paidUntilTimestamp, 0);

        // Warp 20 days -> Alice graduates; detachGraduatedVirtualBerth must NOT charge any rolling debt
        vm.warp(block.timestamp + 20 days);
        uint256 fuelBefore = deploy.fuel().balanceOf(alice);
        bool detached = docking.detachGraduatedVirtualBerth(fMain);
        assertTrue(detached, "graduated virtual berth detached");
        assertEq(deploy.fuel().balanceOf(alice), fuelBefore, "zero rolling debt charged on detach");
    }
}
