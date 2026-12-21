// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {IMoveVerifier} from "../src/interfaces/IMoveVerifier.sol";

contract MockAcceptVerifierS29a is IMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external pure override returns (bool) {
        return proof.length > 0 && publicInputs.length == 11;
    }
}

contract S29a_SectorBindingAndNewbieMoveTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal charlie = address(0xC0C);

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

    /// @notice S-29a #1: computeSectorId is strictly in [1, 999_999_999] (< 1e9) and matches between FSM, PlanetNFT & Noir circuit.
    function test_S29a_1_ComputeSectorIdInCircuitRangeAndCanonical() public view {
        uint32 s0 = deploy.fsm().computeSectorId(0, 0, 0);
        assertEq(s0, 829_804_551, "Silent Harbor sectorId must match Noir circuit constant");
        assertEq(deploy.planets().computeSectorId(0, 0, 0), s0, "PlanetNFT and FSM sectorId must match");
        assertGt(s0, 0);
        assertLt(s0, 1_000_000_000);

        int32[6] memory coords = [int32(0), int32(13), int32(-1), int32(100_000), int32(-100_000), int32(500_000)];
        for (uint256 i = 0; i < coords.length; ++i) {
            uint32 fSec = deploy.fsm().computeSectorId(coords[i], coords[(i + 1) % 6], coords[(i + 2) % 6]);
            uint32 pSec = deploy.planets().computeSectorId(coords[i], coords[(i + 1) % 6], coords[(i + 2) % 6]);
            assertEq(fSec, pSec, "FSM and PlanetNFT must agree");
            assertGt(fSec, 0, "sectorId must be non-zero");
            assertLt(fSec, 1_000_000_000, "sectorId must be < 1e9 for Noir circuit");
        }
    }

    /// @notice S-29a #2: createFleetForSelf records accountFirstSeenAt to block immortal non-mint virtual berth hoarding.
    function test_S29a_2_CreateFleetForSelfRecordsFirstSeen() public {
        MainPlanetPool pool = deploy.mainPool();
        FleetStateMachine fsm = deploy.fsm();

        // Give Charlie tradable FUEL directly (never calls claimStarterPack or mintPioneerShip)
        address fuelMinter = address(deploy.fsm());
        address fuelAddr = address(deploy.fuel());
        vm.prank(fuelMinter);
        FuelToken(fuelAddr).mint(charlie, 200e18);
        assertEq(pool.accountFirstSeenAt(charlie), 0, "firstSeen starts at 0");

        vm.startPrank(charlie);
        deploy.fuel().approve(address(fsm), type(uint256).max);
        uint256 fCharlie = fsm.createFleetForSelf(0, bytes32(0));
        vm.stopPrank();

        assertEq(pool.accountFirstSeenAt(charlie), uint64(block.timestamp), "createFleetForSelf must record firstSeen");
        assertTrue(pool.isInNewbieOrbit(charlie), "Newbie orbit active on day 0");

        // After 14 days, Charlie graduates out of newbie orbit (no immortal free berth!)
        vm.warp(block.timestamp + 14 days + 1);
        assertFalse(pool.isInNewbieOrbit(charlie), "Charlie must graduate after 14 days");
        assertEq(fsm.getFleetInfo(fCharlie).dockedPlanetId, 0);
    }

    /// @notice S-29a #3 (updated S-31): Exploring at Silent Harbor reverts; departing to distinct Poseidon2 coords never collides and increments fleetExploreNonce.
    function test_S29a_3_MultiNewbieExploreNoCollisionAndNonceIncrements() public {
        uint256 fAlice = _onboard(alice);
        uint256 fBob = _onboard(bob);
        Exploration exp = deploy.exploration();
        bytes32 spawnHash = deploy.fsm().spawnCoordHash();

        assertEq(exp.fleetExploreNonce(fAlice), 0);
        assertEq(exp.fleetExploreNonce(fBob), 0);

        // S-31: At Silent Harbor, exploreChunk reverts CannotExploreAtSpawn
        vm.prank(alice);
        vm.expectRevert(Exploration.CannotExploreAtSpawn.selector);
        exp.exploreChunk(fAlice, spawnHash);

        // Distinct deep-space Poseidon2 coordinates produce distinct chunkIds and increment fleetExploreNonce
        bytes32 chAlice1 = deploy.coordHasher().hashCoord(1, 0, 0, bytes32(uint256(1)));
        bytes32 chBob1 = deploy.coordHasher().hashCoord(2, 0, 0, bytes32(uint256(2)));
        uint32 sec1 = deploy.fsm().computeSectorId(1, 0, 0);
        vm.startPrank(deployer);
        uint256 fAliceDeep = deploy.fsm().createFleet(alice, sec1, chAlice1);
        uint256 fBobDeep = deploy.fsm().createFleet(bob, sec1, chBob1);
        vm.stopPrank();

        vm.prank(alice);
        (bytes32 chunkAlice1,) = exp.exploreChunk(fAliceDeep, chAlice1);
        assertEq(exp.fleetExploreNonce(fAliceDeep), 1, "Alice nonce must increment to 1");

        vm.prank(bob);
        (bytes32 chunkBob1,) = exp.exploreChunk(fBobDeep, chBob1);
        assertEq(exp.fleetExploreNonce(fBobDeep), 1, "Bob nonce must increment to 1");
        assertTrue(chunkAlice1 != chunkBob1, "Alice and Bob deep-space chunks must not collide");
    }

    /// @notice S-29a #4: Starter pack grants bound FOLD-X/Y/Z and initiateMove consumes bound axes first (zero tradable tokens needed).
    function test_S29a_4_NewbieStarterBoundAxesUnblockFirstMove() public {
        MockAcceptVerifierS29a acceptVerifier = new MockAcceptVerifierS29a();
        deploy = new DeployAether();
        deploy.runWithVerifier(address(0x9001), address(acceptVerifier));
        deployer = deploy.fsm().owner();
        FleetStateMachine fsm = deploy.fsm();

        uint256 fAlice = _onboard(alice);

        // Verify starter bound axis balances
        assertEq(deploy.ledger().getBoundBalance(alice, 10_001), 10e18, "Bound FOLD-X granted");
        assertEq(deploy.ledger().getBoundBalance(alice, 10_002), 10e18, "Bound FOLD-Y granted");
        assertEq(deploy.ledger().getBoundBalance(alice, 10_003), 10e18, "Bound FOLD-Z granted");
        assertEq(deploy.tokens().balanceOf(alice, 10_001), 0, "Tradable FOLD-X is 0");

        // Alice moves (dx=3, dy=4, dz=2) immediately with 0 tradable FUEL and 0 tradable axis tokens
        bytes32 dest = deploy.coordHasher().hashCoord(3, 4, 2, bytes32(uint256(777)));
        uint32 targetSec = fsm.computeSectorId(3, 4, 2);

        vm.prank(alice);
        (uint64 arrival,) = fsm.initiateMove(fAlice, targetSec, dest, 3, 4, 2, hex"deadbeef");
        assertGt(arrival, block.timestamp, "Move must be initiated");

        assertEq(deploy.ledger().getBoundBalance(alice, 10_001), 10e18 - 3 * fsm.AXIS_COST_PER_UNIT(), "Bound X consumed");
        assertEq(deploy.ledger().getBoundBalance(alice, 10_002), 10e18 - 4 * fsm.AXIS_COST_PER_UNIT(), "Bound Y consumed");
        assertEq(deploy.ledger().getBoundBalance(alice, 10_003), 10e18 - 2 * fsm.AXIS_COST_PER_UNIT(), "Bound Z consumed");
    }
}
