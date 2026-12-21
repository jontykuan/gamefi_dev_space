// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingBerthLib} from "../src/libraries/PlanetDockingBerthLib.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";

contract NonTrivialVerifierS34b {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}

contract S34b_AbsoluteCapAndPreRevertTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = makeAddr("s34b_alice");
    address internal bob = makeAddr("s34b_bob");

    function setUp() public {
        vm.warp(1_700_000_000);
        NonTrivialVerifierS34b v = new NonTrivialVerifierS34b();
        deploy = new DeployAether();
        deploy.runWithVerifier(address(0x9001), address(v));
        deployer = deploy.fsm().owner();

        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 10_000e18);
        deploy.fuel().mint(bob, 10_000e18);
        deploy.tokens().mint(alice, 10_001, 500e18);
        deploy.tokens().mint(bob, 10_001, 500e18);
        vm.stopPrank();
    }

    function _mintOuter(address owner, int32 x, uint256 salt, uint256 feePerHour)
        internal
        returns (uint256 pid, uint32 sectorId, bytes32 coordHash)
    {
        coordHash = deploy.coordHasher().hashCoord(x, 0, 0, bytes32(salt));
        sectorId = deploy.fsm().computeSectorId(x, 0, 0);
        PlanetNFT planets = deploy.planets();
        vm.prank(address(deploy.exploration()));
        pid = planets.mintPlanetWithCoordHash(owner, 1, sectorId, 1, 50_000, 3, coordHash);
        vm.startPrank(owner);
        deploy.infra().setPlanetCoordsPublic(pid, true);
        deploy.infra().setPlanetDockingFeePerHour(pid, feePerHour);
        vm.stopPrank();
    }

    function _spawnAndMove(address player, int32 x, uint32 sectorId, bytes32 coordHash) internal returns (uint256 fid) {
        FleetStateMachine fsm = deploy.fsm();
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fid) = deploy.pioneerShip().mintPioneerShip(fsm.spawnSectorId(), fsm.spawnCoordHash());
        deploy.fuel().approve(address(deploy.docking()), type(uint256).max);
        fsm.initiateMove(fid, sectorId, coordHash, uint64(uint32(x)), 0, 0, hex"01");
        vm.stopPrank();
        vm.warp(block.timestamp + 2 hours);
        vm.prank(player);
        fsm.completeMove(fid);
    }

    /// @notice Inv #4a: Zero-fee & dust outer planets enforce absolute cap (paidUntil <= dockedAt + 168h), blocking rolling squat.
    function test_S34b_Inv4_ZeroFeeAndDustAbsoluteCapBlocksRollingSquat() public {
        PlanetDocking docking = deploy.docking();
        (uint256 zeroPid, uint32 secZ, bytes32 hashZ) = _mintOuter(bob, 5, 501, 0);
        uint256 fAlice = _spawnAndMove(alice, 5, secZ, hashZ);

        // Initial 168h dock succeeds
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, zeroPid, 168, 0, 0);

        // Warp 24h forward: under old sliding window, extending 24h would succeed forever.
        // Under S-34b absolute cap (dockedAt + 168h), extending even 1h MUST revert!
        vm.warp(block.timestamp + 24 hours);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, zeroPid, 169, 168)
        );
        docking.extendDocking(fAlice, 1, 0);

        // Dust fee (1 wei < 1e15) also strictly anchored to dockedAt + 168h
        (uint256 dustPid, uint32 secD, bytes32 hashD) = _mintOuter(alice, 6, 601, 1);
        uint256 fBob = _spawnAndMove(bob, 6, secD, hashD);
        vm.prank(bob);
        docking.dockAtPlanet(fBob, dustPid, 120, 1, 0);

        vm.warp(block.timestamp + 24 hours);
        // 120 + 48 = 168h from dockedAt -> succeeds
        vm.prank(bob);
        docking.extendDocking(fBob, 48, 1);

        // +1 more hour -> 169h from dockedAt -> MUST revert
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, dustPid, 169, 168)
        );
        docking.extendDocking(fBob, 1, 1);
    }

    /// @notice Inv #4b: Planet owner self-docking is subject to the exact same 168h absolute cap (blocks 730-day squat).
    function test_S34b_Inv4_OwnerSelfDockingSubjectToAbsolute168hCap() public {
        PlanetDocking docking = deploy.docking();
        (uint256 ownPid, uint32 secO, bytes32 hashO) = _mintOuter(bob, 7, 701, 10e18);
        uint256 fBob = _spawnAndMove(bob, 7, secO, hashO);

        // 730-day (or even 169h) self-dock MUST revert
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, ownPid, 169, 168)
        );
        docking.dockAtPlanet(fBob, ownPid, 169, type(uint256).max, 0);

        // 168h self-dock succeeds with 0 FUEL cost
        uint256 fuelBefore = deploy.fuel().balanceOf(bob);
        vm.prank(bob);
        docking.dockAtPlanet(fBob, ownPid, 168, type(uint256).max, 0);
        assertEq(deploy.fuel().balanceOf(bob), fuelBefore, "owner pays 0 FUEL");

        // Rolling extend after 24h MUST still revert (anchored to dockedAt + 168h)
        vm.warp(block.timestamp + 24 hours);
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, ownPid, 169, 168)
        );
        docking.extendDocking(fBob, 1, type(uint256).max);
    }

    /// @notice Inv #4c: Main planet dock/extend exceeding 7d cap reverts BEFORE deducting any FUEL.
    function test_S34b_Inv4_MainPlanetOverCapExtendRevertsBeforeChargingFuel() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();

        // Set main planet docking fee to 2 FUEL/hr (main planet owner is rewardPool 0x9001)
        address mainOwner = deploy.planets().ownerOf(1);
        address infraAddr = address(deploy.infra());
        vm.prank(mainOwner);
        (bool okFee,) = infraAddr.call(abi.encodeWithSignature("setPlanetDockingFeePerHour(uint256,uint256)", 1, 2e18));
        assertTrue(okFee, "set main planet docking fee");

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(fsm.spawnSectorId(), fsm.spawnCoordHash());
        deploy.fuel().approve(address(docking), type(uint256).max);
        vm.stopPrank();

        // Graduate Alice past 14-day newbie orbit
        vm.warp(block.timestamp + 15 days);
        assertFalse(deploy.mainPool().isInNewbieOrbit(alice), "Alice must be graduated");
        vm.prank(alice);
        docking.detachGraduatedVirtualBerth(fid);

        // Initial dock > 168h at main planet reverts BEFORE charging FUEL
        uint256 fuelBeforeDock = deploy.fuel().balanceOf(alice);
        vm.prank(alice);
        vm.expectRevert(PlanetDocking.InvalidDockingDuration.selector);
        docking.dockAtPlanet(fid, 1, 200, type(uint256).max, 0);
        assertEq(deploy.fuel().balanceOf(alice), fuelBeforeDock, "over-cap main dock must not charge FUEL");

        // Dock 120h at main planet succeeds
        vm.prank(alice);
        docking.dockAtPlanet(fid, 1, 120, type(uint256).max, 0);

        // Extend by 72h (120 + 72 = 192h > 168h main cap) reverts BEFORE charging FUEL
        uint256 fuelBeforeExtend = deploy.fuel().balanceOf(alice);
        vm.prank(alice);
        vm.expectRevert(PlanetDocking.InvalidDockingDuration.selector);
        docking.extendDocking(fid, 72, type(uint256).max);
        assertEq(deploy.fuel().balanceOf(alice), fuelBeforeExtend, "over-cap main extend must not charge FUEL");

        // Extending exactly 48h (120 + 48 = 168h) succeeds cleanly
        vm.prank(alice);
        docking.extendDocking(fid, 48, type(uint256).max);
    }
}
