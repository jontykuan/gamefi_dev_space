// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingBerthLib} from "../src/libraries/PlanetDockingBerthLib.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";

contract NonTrivialMockVerifierS33b {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}

contract S33b_PurePrepaidAndZeroFeeCapTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = makeAddr("s33b_alice");
    address internal bob = makeAddr("s33b_bob");
    address internal keeper = makeAddr("s33b_keeper");

    function setUp() public {
        deploy = new DeployAether();
        vm.warp(1_700_000_000);
        NonTrivialMockVerifierS33b v = new NonTrivialMockVerifierS33b();
        deploy.runWithVerifier(address(0x9001), address(v));
        deployer = deploy.fsm().owner();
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

    function _onboardAndMoveTo(address player, uint32 sectorId, bytes32 coordHash, int32 x)
        internal
        returns (uint256 fid)
    {
        FleetStateMachine fsm = deploy.fsm();
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fid) = deploy.pioneerShip().mintPioneerShip(
            fsm.computeSectorId(0, 0, 0),
            fsm.spawnCoordHash()
        );
        fsm.initiateMove(fid, sectorId, coordHash, uint64(uint32(x)), 0, 0, hex"01");
        vm.stopPrank();
        vm.warp(block.timestamp + 2 hours);
        vm.prank(player);
        fsm.completeMove(fid);
    }

    function test_S33b_GraduatedPaidBerthPurePrepaidZeroArrearsAndEarlyRefund() public {
        PlanetDocking docking = deploy.docking();
        FuelToken fuel = deploy.fuel();

        (uint256 pid, uint32 pSec, bytes32 pHash) = _mintOuterPlanet(bob, 8, 88, 10e18);
        uint256 fid = _onboardAndMoveTo(alice, pSec, pHash, 8);

        // Give alice 240 FUEL (24h * 10 FUEL/hr)
        vm.startPrank(deployer);
        fuel.mint(alice, 240e18);
        vm.stopPrank();

        vm.startPrank(alice);
        fuel.approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fid, pid, 24, 10e18, 0);
        vm.stopPrank();

        // Alice now has 0 tradable FUEL left; warp 12h (halfway through paidUntil)
        assertEq(fuel.balanceOf(alice), 0);
        vm.warp(block.timestamp + 12 hours);

        // Within paidUntil, 3rd party CANNOT evict even though alice has 0 balance left
        vm.prank(keeper);
        vm.expectRevert();
        docking.evictExpiredFleet(pid, fid);

        // Rolling arrears preview must be 0 on pure-prepaid paid berth
        (,, uint256 rollingPending,,) = docking.getRollingDockInfo(fid);
        assertEq(rollingPending, 0, "pure prepaid berth must have 0 rolling arrears");

        // Early undock at 12h settles 120 FUEL to bob and refunds 120 FUEL to alice
        uint256 bobBefore = fuel.balanceOf(bob);
        vm.prank(alice);
        docking.undock(fid);
        assertEq(fuel.balanceOf(bob) - bobBefore, 120e18, "planet owner receives 12h earned escrow");
        assertEq(fuel.balanceOf(alice), 120e18, "player receives 12h unconsumed escrow refund");
    }

    function test_S33b_NewbieVirtualOrbitProtectedWithin14dAndEvictableAfterGraduation() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(
            fsm.computeSectorId(0, 0, 0),
            fsm.spawnCoordHash()
        );
        docking.dockAtPlanet(fid, 1, 24, 0, 0);
        vm.stopPrank();

        // Warp 10 days (still < 14 days newbie orbit, < 800 FUEL claimed) -> MUST NOT be evicted!
        vm.warp(block.timestamp + 10 days);
        vm.prank(keeper);
        vm.expectRevert();
        docking.evictExpiredFleet(1, fid);
        assertEq(fsm.getFleetInfo(fid).dockedPlanetId, 1, "newbie virtual orbit must stay protected");

        // Warp past 14 days -> graduated -> 3rd party can detach or evict
        vm.warp(block.timestamp + 5 days);
        vm.prank(keeper);
        bool detached = docking.detachGraduatedVirtualBerth(fid);
        assertTrue(detached, "graduated virtual berth must be detachable");
        assertEq(fsm.getFleetInfo(fid).dockedPlanetId, 0);

        // Zero unpaid arrears debt left behind
        (,, uint256 unpaidAfter,,) = docking.getRollingDockInfo(fid);
        assertEq(unpaidAfter, 0, "zero rolling arrears debt after graduation detach");
    }

    function test_S33b_ExpiredPaidBerthEvictableByAnyThirdPartyAndAbandonHasZeroDebt() public {
        PlanetDocking docking = deploy.docking();
        FuelToken fuel = deploy.fuel();

        (uint256 pid, uint32 pSec, bytes32 pHash) = _mintOuterPlanet(bob, 9, 99, 5e18);
        uint256 fid = _onboardAndMoveTo(alice, pSec, pHash, 9);

        vm.startPrank(deployer);
        fuel.mint(alice, 120e18);
        vm.stopPrank();

        vm.startPrank(alice);
        fuel.approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fid, pid, 24, 5e18, 0);
        vm.stopPrank();

        // At 24h - 1s: cannot evict
        vm.warp(block.timestamp + 24 hours - 1);
        vm.prank(keeper);
        vm.expectRevert();
        docking.evictExpiredFleet(pid, fid);

        // At 24h + 1s: any 3rd party can evict & planet owner receives full 120 FUEL
        uint256 bobBefore = fuel.balanceOf(bob);
        vm.warp(block.timestamp + 2);
        vm.prank(keeper);
        docking.evictExpiredFleet(pid, fid);
        assertEq(deploy.fsm().getFleetInfo(fid).dockedPlanetId, 0);
        assertEq(fuel.balanceOf(bob) - bobBefore, 120e18, "owner receives full expired escrow");
    }

    function test_S33b_ZeroAndLowFeeOuterPlanetExtendDockingCumulativeCapBlocks917DayLock() public {
        PlanetDocking docking = deploy.docking();

        // 1. fee == 0 outer planet
        (uint256 pidZero, uint32 secZ, bytes32 hashZ) = _mintOuterPlanet(bob, 10, 101, 0);
        uint256 fidZ = _onboardAndMoveTo(alice, secZ, hashZ, 10);

        vm.startPrank(alice);
        // Initial 168h dock succeeds
        docking.dockAtPlanet(fidZ, pidZero, 168, 0, 0);
        // Immediate extendDocking(168h) would push remaining to 336h > 168h -> MUST revert!
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, pidZero, 336, 168)
        );
        docking.extendDocking(fidZ, 168, 0);

        // S-34b: Absolute cap anchored to dockedAt + 168h -> even after 24h elapse, extending 25h (193h total) or 1h (169h total) reverts!
        vm.warp(block.timestamp + 24 hours);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, pidZero, 193, 168)
        );
        docking.extendDocking(fidZ, 25, 0);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, pidZero, 169, 168)
        );
        docking.extendDocking(fidZ, 1, 0);
        vm.stopPrank();

        // 2. Ultra-low-fee (1 wei/hr) outer planet also capped at 168h cumulative remaining
        (uint256 pidLow, uint32 secL, bytes32 hashL) = _mintOuterPlanet(bob, 11, 111, 1);
        address carol = makeAddr("s33b_carol");
        uint256 fidL = _onboardAndMoveTo(carol, secL, hashL, 11);
        vm.startPrank(deployer);
        deploy.fuel().mint(carol, 1e18);
        vm.stopPrank();
        vm.startPrank(carol);
        deploy.fuel().approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fidL, pidLow, 168, 1, 0);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingBerthLib.ZeroFeeOuterDockCapExceeded.selector, pidLow, 336, 168)
        );
        docking.extendDocking(fidL, 168, 1);
        vm.stopPrank();
    }
}
