// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingBerthLib} from "../src/libraries/PlanetDockingBerthLib.sol";

contract RevertingPoolStub {
    function recordAccountFirstSeen(address) external pure {
        revert("hook fail");
    }
}

contract GasHungryPoolStub {
    mapping(uint256 => uint256) public sink;
    function recordAccountFirstSeen(address) external {
        for (uint256 i = 0; i < 6; ++i) {
            sink[i] = block.timestamp + i;
        }
    }
}

contract S30a_FirstSeenTowAndSegmentsTest is Test {
    DeployAether internal deploy;
    FleetStateMachine internal fsm;
    CargoLedger internal ledger;
    PlanetDocking internal docking;
    address internal deployer;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal planetOwner = makeAddr("planetOwner");

    uint256 internal outerPlanetId;
    bytes32 internal outerHash;
    uint32 internal outerSector;

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.fuel().owner();
        fsm = deploy.fsm();
        ledger = deploy.ledger();
        docking = deploy.docking();

        outerHash = keccak256("outer-s30a");
        outerSector = fsm.computeSectorId(10, 0, 0);

        vm.startPrank(deployer);
        deploy.fuel().setMinter(address(this), true);
        deploy.tokens().setOperator(address(this), true);
        deploy.planets().setMinter(address(this), true);
        fsm.setAuthorizedModule(address(this), true);
        outerPlanetId = deploy.planets().mintPlanetWithCoordHash(
            planetOwner, 1, outerSector, 2, 1_000_000, 3, outerHash
        );
        vm.stopPrank();

        vm.prank(planetOwner);
        docking.setPublicPlanet(outerPlanetId, true);

        deploy.fuel().mint(alice, 100_000e18);
        deploy.fuel().mint(bob, 100_000e18);

        vm.startPrank(alice);
        deploy.fuel().approve(address(fsm), type(uint256).max);
        deploy.fuel().approve(address(docking), type(uint256).max);
        deploy.fuel().approve(address(ledger), type(uint256).max);
        vm.stopPrank();

        vm.startPrank(bob);
        deploy.fuel().approve(address(fsm), type(uint256).max);
        deploy.fuel().approve(address(docking), type(uint256).max);
        deploy.fuel().approve(address(ledger), type(uint256).max);
        vm.stopPrank();
    }

    /// @notice S-30a #1a: Reverting firstSeen hook reverts entire createFleetForSelf
    function test_CreateFleetForSelf_RevertsWhenFirstSeenHookFails() public {
        RevertingPoolStub badPool = new RevertingPoolStub();
        vm.prank(deployer);
        fsm.setMainPlanetPool(address(badPool));

        vm.prank(alice);
        vm.expectRevert(FleetStateMachine.FirstSeenHookFailed.selector);
        fsm.createFleetForSelf(0, bytes32(0));
    }

    /// @notice S-30a #1b: Tight gasLimit starving recordAccountFirstSeen reverts entire createFleetForSelf
    function test_CreateFleetForSelf_RevertsOnGasStarvationOfFirstSeenHook() public {
        GasHungryPoolStub hungryPool = new GasHungryPoolStub();
        vm.prank(deployer);
        fsm.setMainPlanetPool(address(hungryPool));

        vm.prank(alice);
        uint256 okId = fsm.createFleetForSelf{gas: 1_000_000}(0, bytes32(0));
        assertGt(okId, 0);

        uint256 beforeNext = fsm.nextFleetId();
        vm.prank(bob);
        (bool ok,) = address(fsm).call{gas: 220_000}(
            abi.encodeWithSelector(FleetStateMachine.createFleetForSelf.selector, uint32(0), bytes32(0))
        );
        assertFalse(ok, "gas-starved createFleetForSelf must revert");
        assertEq(fsm.nextFleetId(), beforeNext, "no fleet may be created when firstSeen hook is starved");
    }

    /// @notice S-30a #2: TowImpounded fleet blocked from undock, redock, and initiateRemoteRecall until redeemed
    function test_TowImpoundZone_BlocksUndockRedockAndRemoteRecall() public {
        uint256 fid = fsm.createFleet(alice, outerSector, outerHash);
        deploy.tokens().mint(alice, 10_001, 100);

        vm.prank(alice);
        ledger.towFleetToDefaultPlanet(fid);
        assertTrue(ledger.isTowImpoundZone(fid), "fleet must be in tow impound zone");
        assertEq(fsm.getFleetInfo(fid).dockedPlanetId, 1, "towed fleet docked at Silent Harbor");

        // 1. undock must revert FleetIsTowImpounded
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDockingBerthLib.FleetIsTowImpounded.selector, fid));
        docking.undock(fid);

        // 2. initiateRemoteRecall must revert FleetIsTowImpounded
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDockingBerthLib.FleetIsTowImpounded.selector, fid));
        docking.initiateRemoteRecall(fid, outerPlanetId, 10, 0, 0);

        // 3. Undocked fleet in tow impound zone (e.g. after berth release) cannot redock
        // Record firstSeen so alice graduates after 15d warp (S-33b strictly protects active newbie virtual orbit)
        vm.startPrank(address(fsm));
        deploy.mainPool().recordAccountFirstSeen(alice);
        vm.stopPrank();
        uint256 fid2 = fsm.createFleet(alice, outerSector, outerHash);
        vm.prank(alice);
        ledger.towFleetToDefaultPlanet(fid2);
        // Warp past 7d main berth cap so fid2 is evicted while still in tow impound zone
        vm.warp(vm.getBlockTimestamp() + 15 days);
        vm.prank(bob);
        docking.evictExpiredFleet(1, fid2);
        assertEq(fsm.getFleetInfo(fid2).dockedPlanetId, 0);

        vm.warp(vm.getBlockTimestamp() + 7 hours);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDockingBerthLib.FleetIsTowImpounded.selector, fid2));
        docking.dockAtPlanet(fid2, 1, 2, type(uint256).max);

        // After redeeming tow impound zone, undock & redock succeed
        vm.prank(alice);
        ledger.redeemTowImpoundZone(fid);
        vm.prank(alice);
        docking.undock(fid);
        assertEq(fsm.getFleetInfo(fid).dockedPlanetId, 0);

        vm.prank(alice);
        ledger.redeemTowImpoundZone(fid2);
        vm.prank(alice);
        docking.dockAtPlanet(fid2, 1, 2, type(uint256).max);
        assertEq(fsm.getFleetInfo(fid2).dockedPlanetId, 1);
    }

    /// @notice S-30a #3a: 40 consecutive same-rate renewals (including partial elapsed time) succeed without hitting cap 32
    function test_PrepaidSegments_40ConsecutiveSameRateRenewalsSucceed() public {
        vm.startPrank(planetOwner);
        deploy.infra().setPlanetDockingFeePerHour(outerPlanetId, 10e18);
        vm.stopPrank();

        uint256 fid = fsm.createFleet(alice, outerSector, outerHash);
        vm.prank(alice);
        docking.dockAtPlanet(fid, outerPlanetId, 2, type(uint256).max);

        uint256 ownerBefore = deploy.fuel().balanceOf(planetOwner);
        for (uint256 i = 0; i < 40; ++i) {
            vm.warp(vm.getBlockTimestamp() + 1000);
            vm.prank(alice);
            docking.extendDocking(fid, 2, type(uint256).max);
        }

        vm.prank(alice);
        docking.undock(fid);
        assertGt(deploy.fuel().balanceOf(planetOwner), ownerBefore, "planetOwner should earn accrued docking fees");
    }

    /// @notice S-30a #3b: 32 different-rate segments expire -> pruning frees slots & pays owner 100% -> renewal succeeds
    function test_PrepaidSegments_ExpiredSegmentsPrunedAndOwnerPaidBeforeCapCheck() public {
        uint256 fid = fsm.createFleet(alice, outerSector, outerHash);

        vm.startPrank(planetOwner);
        deploy.infra().setPlanetDockingFeePerHour(outerPlanetId, 1e17);
        vm.stopPrank();
        vm.prank(alice);
        docking.dockAtPlanet(fid, outerPlanetId, 1, type(uint256).max);

        uint256 expectedTotalPaid = 1e17;
        for (uint256 i = 2; i <= 32; ++i) {
            uint256 rate = i * 1e17;
            vm.startPrank(planetOwner);
            deploy.infra().setPlanetDockingFeePerHour(outerPlanetId, rate);
            vm.stopPrank();
            vm.prank(alice);
            docking.extendDocking(fid, 1, type(uint256).max);
            expectedTotalPaid += rate;
        }

        uint256 ownerBefore = deploy.fuel().balanceOf(planetOwner);
        vm.warp(vm.getBlockTimestamp() + 33 hours);

        vm.startPrank(planetOwner);
        deploy.infra().setPlanetDockingFeePerHour(outerPlanetId, 5e18);
        vm.stopPrank();
        vm.prank(alice);
        docking.extendDocking(fid, 1, type(uint256).max);

        assertEq(
            deploy.fuel().balanceOf(planetOwner) - ownerBefore,
            expectedTotalPaid,
            "planetOwner must receive 100% of expired segment fees upon pruning"
        );
    }
}
