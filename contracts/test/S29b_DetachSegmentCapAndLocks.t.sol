// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingBerthLib} from "../src/libraries/PlanetDockingBerthLib.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {IMoveVerifier} from "../src/interfaces/IMoveVerifier.sol";

contract MockAcceptVerifierS29b is IMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external pure override returns (bool) {
        return proof.length > 0 && publicInputs.length == 11;
    }
}

contract S29b_DetachSegmentCapAndLocksTest is Test {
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

    /// @notice S-29b #1: detachGraduatedVirtualBerth settles pending rolling docking fees (capped at available) before detaching.
    function test_S29b_1_DetachGraduatedVirtualBerthSettlesRollingFee() public {
        uint256 fAlice = _onboard(alice);
        PlanetDocking docking = deploy.docking();
        MainPlanetPool pool = deploy.mainPool();

        // Enable rolling dock fee on Silent Harbor (1 FUEL/h after 1h free)
        vm.prank(deployer);
        docking.setRollingDockFeeParams(true, 14 days, 1 hours, 24 hours, 1e18);

        // Alice docks in virtual newbie berth at Silent Harbor
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 1, type(uint256).max, 0);

        // Fast forward 15 days -> graduated out of newbie orbit AND accrued rolling fee (> 0)
        vm.warp(block.timestamp + 15 days);
        assertFalse(pool.isInNewbieOrbit(alice), "Alice graduated");

        uint256 boundBefore = deploy.ledger().getBoundBalance(alice, 0);
        assertGt(boundBefore, 0, "Alice has bound FUEL before detach");

        // Permissionless detach settles rolling fee (capped at available bound balance) without reverting
        vm.prank(bob);
        bool detached = docking.detachGraduatedVirtualBerth(fAlice);
        assertTrue(detached, "Graduated virtual berth must detach");
        assertEq(deploy.fsm().getFleetInfo(fAlice).dockedPlanetId, 0, "Fleet undocked");
        assertLt(deploy.ledger().getBoundBalance(alice, 0), boundBefore, "Pending rolling fee must be settled on detach");
    }

    /// @notice S-29b #2: PrepaidSegment[] merges same-rate extensions and caps distinct segments at 32.
    function test_S29b_2_PrepaidSegmentMergeAndCap32() public {
        uint256 fAlice = _onboard(alice);
        PlanetDocking docking = deploy.docking();
        FuelToken fuel = deploy.fuel();

        // Mint outer planet #2 owned by bob and align Alice to it
        vm.startPrank(deployer);
        bytes32 p2Hash = deploy.coordHasher().hashCoord(50, 50, 50, bytes32(uint256(222)));
        uint32 p2Sec = deploy.planets().computeSectorId(50, 50, 50);
        uint256 p2 = deploy.planets().mintPlanetWithCoordHash(bob, 1, p2Sec, 1, 100_000, 2, p2Hash);
        deploy.fsm().setStealthCoord(fAlice, p2Sec, p2Hash, 1);
        vm.stopPrank();
        address infraAddr0 = address(deploy.infra());
        vm.prank(bob);
        (bool okI0,) = infraAddr0.call(abi.encodeWithSignature("setInfraLevel(uint256,uint8)", p2, uint8(2)));
        require(okI0, "setInfraLevel 0 failed");

        // Give Alice plenty of tradable FUEL
        address fuelMinter = address(deploy.fsm());
        vm.prank(fuelMinter);
        fuel.mint(alice, 50_000e18);
        vm.prank(alice);
        fuel.approve(address(docking), type(uint256).max);

        address infraAddr = address(deploy.infra());
        // Bob sets initial docking fee = 1 FUEL/h
        vm.prank(bob);
        (bool okF0,) = infraAddr.call(abi.encodeWithSignature("setPlanetDockingFeePerHour(uint256,uint256)", p2, uint256(1e18)));
        require(okF0, "set fee 0 failed");

        // Alice docks for 1h -> 1 segment
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, p2, 1, type(uint256).max, 0);

        // Extending 35 times at the SAME rate merges cleanly into 1 segment (no revert!)
        for (uint256 i = 0; i < 35; ++i) {
            vm.prank(alice);
            docking.extendDocking(fAlice, 1, type(uint256).max);
        }

        // Now vary rate each extension to force distinct segments up to cap (32 total: 1 existing + 31 new)
        for (uint256 i = 2; i <= 32; ++i) {
            vm.prank(bob);
            (bool okFi,) = infraAddr.call(abi.encodeWithSignature("setPlanetDockingFeePerHour(uint256,uint256)", p2, (i % 2 == 0 ? uint256(2e18) : uint256(1e18))));
            require(okFi, "set fee i failed");
            vm.prank(alice);
            docking.extendDocking(fAlice, 1, type(uint256).max);
        }

        // 33rd distinct segment MUST revert PrepaidSegmentCapExceeded
        vm.prank(bob);
        (bool okF33,) = infraAddr.call(abi.encodeWithSignature("setPlanetDockingFeePerHour(uint256,uint256)", p2, uint256(3e18)));
        require(okF33, "set fee 33 failed");
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDockingBerthLib.PrepaidSegmentCapExceeded.selector, fAlice, 32));
        docking.extendDocking(fAlice, 1, type(uint256).max);
    }

    /// @notice S-29b #3: MainPlanetPool.setNewbieAndCutoffParams rejects newbieFuelCap == 0.
    function test_S29b_3_NewbieFuelCapZeroReverts() public {
        MainPlanetPool pool = deploy.mainPool();
        vm.prank(deployer);
        vm.expectRevert(MainPlanetPool.InvalidPoolParamBounds.selector);
        pool.setNewbieAndCutoffParams(14 days, 0, 45 days, 1_000);
    }

    /// @notice S-29b #4a: initiateMove blocks CargoLedger tow-impound zone.
    function test_S29b_4a_InitiateMoveBlocksTowImpound() public {
        MockAcceptVerifierS29b acceptVerifier = new MockAcceptVerifierS29b();
        deploy = new DeployAether();
        deploy.runWithVerifier(address(0x9001), address(acceptVerifier));
        deployer = deploy.fsm().owner();
        FleetStateMachine fsm = deploy.fsm();

        uint256 fAlice = _onboard(alice);
        bytes32 deepHash = deploy.coordHasher().hashCoord(5, 0, 0, bytes32(uint256(55)));
        uint32 spawnSec = fsm.spawnSectorId();
        vm.prank(alice);
        (uint64 arr,) = fsm.initiateMove(fAlice, spawnSec, deepHash, 5, 0, 0, hex"deadbeef");
        vm.warp(arr + 1);
        vm.prank(alice);
        fsm.completeMove(fAlice);

        address ledgerAddr = address(deploy.ledger());
        vm.prank(alice);
        (bool okTow,) = ledgerAddr.call(abi.encodeWithSignature("towFleetToDefaultPlanet(uint256)", fAlice));
        require(okTow, "tow failed");
        assertTrue(deploy.ledger().isTowImpoundZone(fAlice), "Fleet must be in tow impound zone");

        bytes32 dest2 = deploy.coordHasher().hashCoord(2, 0, 0, bytes32(uint256(99)));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsTowImpounded.selector, fAlice));
        fsm.initiateMove(fAlice, spawnSec, dest2, 2, 0, 0, hex"deadbeef");
    }

    /// @notice S-29b #4b: extendDocking blocks CombatLocked and InBattle states.
    function test_S29b_4b_ExtendDockingBlocksLockedStates() public {
        FleetStateMachine fsm = deploy.fsm();
        PlanetDocking docking = deploy.docking();
        FuelToken fuel = deploy.fuel();

        uint256 fAlice = _onboard(alice);
        address fuelMinter = address(fsm);
        vm.prank(fuelMinter);
        fuel.mint(alice, 500e18);
        vm.prank(alice);
        fuel.approve(address(docking), type(uint256).max);

        vm.startPrank(deployer);
        bytes32 p2Hash = deploy.coordHasher().hashCoord(50, 50, 50, bytes32(uint256(333)));
        uint32 p2Sec = deploy.planets().computeSectorId(50, 50, 50);
        uint256 p2 = deploy.planets().mintPlanetWithCoordHash(bob, 1, p2Sec, 1, 100_000, 2, p2Hash);
        fsm.setStealthCoord(fAlice, p2Sec, p2Hash, 1);
        vm.stopPrank();

        address infraAddr = address(deploy.infra());
        vm.prank(bob);
        (bool okI,) = infraAddr.call(abi.encodeWithSignature("setInfraLevel(uint256,uint8)", p2, uint8(2)));
        require(okI, "setInfraLevel failed");

        vm.prank(alice);
        docking.dockAtPlanet(fAlice, p2, 2, type(uint256).max, 0);

        vm.prank(deployer);
        fsm.transitionState(fAlice, IFleetState.FleetState.CombatLocked);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, fAlice, IFleetState.FleetState.CombatLocked));
        docking.extendDocking(fAlice, 1, type(uint256).max);

        vm.prank(deployer);
        fsm.transitionState(fAlice, IFleetState.FleetState.InBattle);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, fAlice, IFleetState.FleetState.InBattle));
        docking.extendDocking(fAlice, 1, type(uint256).max);
    }
}
