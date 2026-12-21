// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {IMoveVerifier} from "../src/interfaces/IMoveVerifier.sol";

contract StrictRejectVerifierS28a is IMoveVerifier {
    function verify(bytes calldata, bytes32[] calldata) external pure override returns (bool) {
        return false;
    }
}

contract MockAcceptNonEmptyVerifierS28a is IMoveVerifier {
    bytes32 public lastOriginHash;
    bytes32 public lastTargetHash;

    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external pure override returns (bool) {
        return proof.length > 0 && publicInputs.length == 11 && publicInputs[0] != bytes32(0) && publicInputs[1] != bytes32(0);
    }
}

contract S28a_PoseidonSpawnAndBoundMoveTest is Test {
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

    /// @notice S-28a #1: Silent Harbor spawnCoordHash equals Poseidon2(0, 0, 0, salt=0) and sectorId == computeSectorId(0,0,0).
    function test_S28a_1_SilentHarborSpawnIsPoseidon2Zero() public view {
        bytes32 expected = deploy.coordHasher().hashCoord(0, 0, 0, bytes32(0));
        uint32 expectedSector = deploy.planets().computeSectorId(0, 0, 0);
        assertEq(deploy.fsm().spawnCoordHash(), expected, "FSM spawnCoordHash must be Poseidon2(0,0,0,0)");
        assertEq(deploy.pioneerShip().spawnCoordHash(), expected, "Pioneer spawnCoordHash must be Poseidon2(0,0,0,0)");
        assertEq(deploy.planets().planetCoordHash(1), expected, "Planet #1 coordHash must be Poseidon2(0,0,0,0)");
        assertEq(deploy.fsm().spawnSectorId(), expectedSector, "spawnSectorId must match computeSectorId(0,0,0)");
    }

    /// @notice S-28a #2 & #3: First move uses bound FUEL first (0 tradable FUEL needed) and requires valid ZK proof;
    ///         empty proof / arbitrary teleport reverts; towing back to Silent Harbor still requires proof on next move.
    function test_S28a_2_FirstMoveBoundFuelAndStrictZkProofAfterTow() public {
        MockAcceptNonEmptyVerifierS28a acceptVerifier = new MockAcceptNonEmptyVerifierS28a();
        deploy = new DeployAether();
        deploy.runWithVerifier(address(0x9001), address(acceptVerifier));
        deployer = deploy.fsm().owner();
        FleetStateMachine fsm = deploy.fsm();

        uint256 fAlice = _onboard(alice);
        assertEq(deploy.fuel().balanceOf(alice), 0, "Newbie starts with 0 tradable FUEL");
        uint256 boundBefore = deploy.ledger().getBoundBalance(alice, 0);
        assertEq(boundBefore, 80e18, "Newbie has 80 bound FUEL after mint");

        // Give Alice 100 X-axis tokens so only FUEL bound-first is tested
        address re = address(deploy.recipeEngine());
        address dtAddr = address(deploy.tokens());
        vm.prank(re);
        (bool ok,) = dtAddr.call(abi.encodeWithSignature("mint(address,uint256,uint256)", alice, uint256(10_001), uint256(100e18)));
        require(ok, "mint X failed");

        bytes32 dest1 = deploy.coordHasher().hashCoord(1, 0, 0, bytes32(uint256(42)));
        uint32 spawnSec = fsm.spawnSectorId();

        // Empty proof MUST revert (spawn exemption removed)
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IFleetState.InvalidMoveProof.selector, fAlice));
        fsm.initiateMove(fAlice, spawnSec, dest1, 1, 0, 0, "");

        // Valid proof with 0 tradable FUEL succeeds by consuming bound FUEL first
        vm.prank(alice);
        (uint64 arrival,) = fsm.initiateMove(fAlice, spawnSec, dest1, 1, 0, 0, hex"deadbeef");
        assertLt(deploy.ledger().getBoundBalance(alice, 0), boundBefore, "Bound FUEL must be consumed for move");
        assertEq(deploy.fuel().balanceOf(alice), 0, "Tradable FUEL remains 0");

        vm.warp(arrival + 1);
        vm.prank(alice);
        fsm.completeMove(fAlice);
        assertEq(fsm.getFleetInfo(fAlice).coordHash, dest1, "Fleet arrived at dest1");

        // Tow back to Silent Harbor -> coordHash resets to Poseidon2(0,0,0,0), redeem impound, next move STILL requires ZK proof
        address ledgerAddr = address(deploy.ledger());
        vm.prank(alice);
        (bool okTow,) = ledgerAddr.call(abi.encodeWithSignature("towFleetToDefaultPlanet(uint256)", fAlice));
        require(okTow, "tow failed");
        vm.prank(alice);
        (bool okRedeem,) = ledgerAddr.call(abi.encodeWithSignature("redeemTowImpoundZone(uint256)", fAlice));
        require(okRedeem, "redeem tow impound failed");
        assertEq(fsm.getFleetInfo(fAlice).coordHash, fsm.spawnCoordHash(), "Towed back to Silent Harbor coordHash");

        bytes32 dest2 = deploy.coordHasher().hashCoord(2, 0, 0, bytes32(uint256(99)));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IFleetState.InvalidMoveProof.selector, fAlice));
        fsm.initiateMove(fAlice, spawnSec, dest2, 2, 0, 0, "");

        // Strict reject verifier (locked at deploy) also blocks arbitrary proof, and runtime swap reverts ParamLocked
        StrictRejectVerifierS28a rejectVerifier = new StrictRejectVerifierS28a();
        vm.prank(deployer);
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setMoveVerifier(address(rejectVerifier));
        DeployAether d2 = new DeployAether();
        d2.runWithVerifier(address(0x9001), address(rejectVerifier));
        vm.startPrank(alice);
        d2.pioneerShip().claimStarterPack();
        (, uint256 fReject) = d2.pioneerShip().mintPioneerShip(d2.fsm().spawnSectorId(), d2.fsm().spawnCoordHash());
        FleetStateMachine fsm2 = d2.fsm();
        uint32 sec2 = fsm2.spawnSectorId();
        vm.expectRevert(abi.encodeWithSelector(IFleetState.InvalidMoveProof.selector, fReject));
        fsm2.initiateMove(fReject, sec2, dest2, 2, 0, 0, hex"deadbeef");
        vm.stopPrank();
    }

    /// @notice S-28a #2: Exploration spawn exemption removed; uniform coordHash == info.coordHash check applies.
    function test_S28a_3_ExplorationUniformNoSpawnExemption() public {
        uint256 fAlice = _onboard(alice);
        bytes32 spawnHash = deploy.fsm().spawnCoordHash();

        Exploration exp = deploy.exploration();
        vm.startPrank(alice);
        // bytes32(0) no longer exempted at spawn
        vm.expectRevert(Exploration.InvalidCoordHash.selector);
        exp.exploreChunk(fAlice, bytes32(0));

        // S-31: Silent Harbor spawnCoordHash MUST revert CannotExploreAtSpawn (players must move out first)
        vm.expectRevert(Exploration.CannotExploreAtSpawn.selector);
        exp.exploreChunk(fAlice, spawnHash);
        vm.stopPrank();
    }
}
