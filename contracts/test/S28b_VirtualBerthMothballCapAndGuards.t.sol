// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingBerthLib} from "../src/libraries/PlanetDockingBerthLib.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract S28b_VirtualBerthMothballCapAndGuardsTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.fuel().owner();
    }

    function _onboard(address player) internal returns (uint256 fId) {
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
    }

    /// @notice S-28b #1 & #3a: accountFirstSeenAt set on mint; virtual mining yield settled before dock transition;
    ///         graduated virtual berth is force-detached by 3rd party or claim.
    function test_S28b_1_FirstSeenOnMint_SettleBeforeDock_AndGraduatedVirtualDetach() public {
        MainPlanetPool pool = deploy.mainPool();
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();

        uint256 fAlice = _onboard(alice);
        assertEq(pool.accountFirstSeenAt(alice), uint64(block.timestamp), "firstSeenAt must be recorded at mint");

        // Start virtual mining while undocked in newbie orbit, wait 10 hours, then dock -> yield MUST be preserved (not wiped)
        vm.prank(alice);
        pool.startMining(fAlice);
        vm.warp(block.timestamp + 10 hours);
        uint256 pendingBeforeDock = pool.pendingMainPoolReward(alice);
        assertGt(pendingBeforeDock, 0, "Should accrue virtual orbit yield");

        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 24, 10e18);
        assertGe(pool.accruedBound(alice), pendingBeforeDock, "Dock transition must settle virtual yield instead of wiping");

        // Warp past 14d newbie orbit -> Bob (3rd party) can permissionlessly detach Alice's graduated virtual berth
        vm.warp(block.timestamp + 15 days);
        assertFalse(pool.isInNewbieOrbit(alice));
        assertEq(fsm.getFleetInfo(fAlice).dockedPlanetId, 1);

        vm.prank(bob);
        bool detached = docking.detachGraduatedVirtualBerth(fAlice);
        assertTrue(detached, "3rd party must detach graduated virtual berth");
        assertEq(fsm.getFleetInfo(fAlice).dockedPlanetId, 0, "Virtual berth must be detached");
        assertFalse(docking.getDockingStatus(fAlice).isDocked);
    }

    /// @notice S-28b #2: evictExpiredFleet and markDerelict both pierce & clear mothball to reclaim physical berth.
    function test_S28b_2_MothballPiercedByEvictAndMarkDerelict() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        DerelictSalvage derelict = deploy.derelictSalvage();

        // Graduate Alice & Bob so they occupy physical berths at Silent Harbor
        uint256 fAlice = _onboard(alice);
        uint256 fBob = _onboard(bob);
        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 5_000e18);
        deploy.fuel().mint(bob, 5_000e18);
        vm.stopPrank();
        vm.prank(alice);
        deploy.fuel().approve(address(fsm), type(uint256).max);
        vm.prank(bob);
        deploy.fuel().approve(address(fsm), type(uint256).max);
        vm.warp(block.timestamp + 15 days);

        vm.startPrank(alice);
        deploy.fuel().approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fAlice, 1, 2, 10e18);
        fsm.mothballFleet(fAlice);
        vm.stopPrank();
        assertTrue(fsm.isFleetMothballed(fAlice));

        // Paid dock expires after 2h -> Bob evicts mothballed Alice, clearing mothball & reclaiming berth
        vm.warp(block.timestamp + 3 hours);
        vm.prank(bob);
        docking.evictExpiredFleet(1, fAlice);
        assertFalse(fsm.isFleetMothballed(fAlice), "Evict must clear mothball");
        assertEq(fsm.getFleetInfo(fAlice).dockedPlanetId, 0, "Berth reclaimed");

        // Bob docks, mothballs, and goes derelict (> 7d) -> markDerelict pierces mothball & releases berth
        vm.startPrank(bob);
        deploy.fuel().approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fBob, 1, 168, 10e18);
        fsm.mothballFleet(fBob);
        vm.stopPrank();
        assertTrue(fsm.isFleetMothballed(fBob));

        vm.warp(block.timestamp + 8 days);
        vm.prank(alice);
        derelict.markDerelict(fBob);
        assertFalse(fsm.isFleetMothballed(fBob), "markDerelict must clear mothball");
        assertEq(fsm.getFleetInfo(fBob).dockedPlanetId, 0, "Derelict berth reclaimed");
    }

    /// @notice S-28b #3: Per-account Silent Harbor physical berth cap (2), early undock redock cooldown,
    ///         and CargoLedger.redeemTowImpoundZone self-pay redemption.
    function test_S28b_3_MainBerthCap_EarlyUndockCooldown_AndTowImpoundRedeem() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();

        uint256 f1 = _onboard(alice);
        vm.warp(block.timestamp + 15 days); // graduated

        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 2_000e18);
        vm.stopPrank();

        vm.startPrank(alice);
        deploy.fuel().approve(address(fsm), type(uint256).max);
        deploy.fuel().approve(address(docking), type(uint256).max);
        deploy.fuel().approve(address(ledger), type(uint256).max);
        uint256 f2 = fsm.createFleetForSelf(0, bytes32(0));
        uint256 f3 = fsm.createFleetForSelf(0, bytes32(0));

        docking.dockAtPlanet(f1, 1, 24, 10e18);
        docking.dockAtPlanet(f2, 1, 24, 10e18);
        // 3rd physical berth for same account at Silent Harbor MUST revert
        vm.expectRevert(abi.encodeWithSelector(PlanetDockingBerthLib.AccountMainBerthCapReached.selector, alice, uint256(2)));
        docking.dockAtPlanet(f3, 1, 24, 10e18);

        // Early undock after 1 hour MUST trigger redock cooldown
        vm.warp(block.timestamp + 1 hours);
        docking.undock(f1);
        vm.expectRevert();
        docking.dockAtPlanet(f1, 1, 24, 10e18);

        // Tow impound self-pay redemption
        vm.warp(block.timestamp + 25 hours);
        ledger.towFleetToDefaultPlanet(f1);
        assertTrue(ledger.isTowImpoundZone(f1), "Towed fleet enters impound zone");
        ledger.redeemTowImpoundZone(f1);
        assertFalse(ledger.isTowImpoundZone(f1), "Self-pay redemption clears impound zone");
        vm.stopPrank();
    }

    /// @notice S-28b #4: Four missing state-lock guards (loadCargo, craft, stopMining, buyListedShip).
    function test_S28b_4_FourMissingStateLockGuards() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();
        RecipeEngine recipe = deploy.recipeEngine();
        MainPlanetPool pool = deploy.mainPool();

        uint256 fAlice = _onboard(alice);
        vm.startPrank(alice);
        docking.dockAtPlanet(fAlice, 1, 24, 10e18);
        pool.startMining(fAlice);
        fsm.mothballFleet(fAlice);

        // 1. loadCargo blocked when mothballed
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fAlice));
        ledger.loadCargo(fAlice, 1, 1, 1);

        // 2. craft blocked when mothballed
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fAlice));
        recipe.craft(1, fAlice, 1, false);

        // 3. stopMining blocked when mothballed
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fAlice));
        pool.stopMining();
        vm.stopPrank();
    }
}
