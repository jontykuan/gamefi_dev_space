// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {IRandomnessBeacon} from "../src/interfaces/IRandomnessBeacon.sol";

contract MockAcceptVerifierS31 {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}

contract S31_ExploreSpawnAndTowGuardsTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = makeAddr("s31_alice");
    address internal bob = makeAddr("s31_bob");

    function setUp() public {
        deploy = new DeployAether();
        vm.warp(1_700_000_000);
        deploy.run(address(0x9001));
        deployer = deploy.fsm().owner();

        MockAcceptVerifierS31 verifier = new MockAcceptVerifierS31();
        FleetStateMachine fsm = deploy.fsm();
        vm.prank(deployer);
        fsm.setMoveVerifier(address(verifier));
    }

    function _onboard(address player) internal returns (uint256 fId) {
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.fuel().approve(address(deploy.exploration()), type(uint256).max);
        deploy.fuel().approve(address(deploy.docking()), type(uint256).max);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        vm.stopPrank();
    }

    /// @notice S-31 #1a: Both docked AND undocked at Silent Harbor (0,0,0) MUST revert CannotExploreAtSpawn.
    function test_S31_1_CannotExploreAtSilentHarborDockedOrUndocked() public {
        uint256 fAlice = _onboard(alice);
        Exploration exp = deploy.exploration();
        bytes32 spawnHash = deploy.fsm().spawnCoordHash();

        // 1) Freshly minted at (0,0,0) undocked -> coordHash == spawnCoordHash -> reverts!
        assertEq(deploy.fsm().getFleetInfo(fAlice).dockedPlanetId, 0);
        assertEq(deploy.fsm().getFleetInfo(fAlice).coordHash, spawnHash);
        vm.prank(alice);
        vm.expectRevert(Exploration.CannotExploreAtSpawn.selector);
        exp.exploreChunk(fAlice, spawnHash);

        // 2) Docked at planet 1 (Silent Harbor) -> dockedPlanetId == 1 -> reverts!
        PlanetDocking docking = deploy.docking();
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 1, 0);
        assertEq(deploy.fsm().getFleetInfo(fAlice).dockedPlanetId, 1);
        vm.prank(alice);
        vm.expectRevert(Exploration.CannotExploreAtSpawn.selector);
        exp.exploreChunk(fAlice, spawnHash);

        // 3) Undock in-place at (0,0,0) -> dockedPlanetId == 0, coordHash == spawnCoordHash -> still reverts!
        vm.prank(alice);
        docking.undock(fAlice);
        assertEq(deploy.fsm().getFleetInfo(fAlice).dockedPlanetId, 0);
        vm.prank(alice);
        vm.expectRevert(Exploration.CannotExploreAtSpawn.selector);
        exp.exploreChunk(fAlice, spawnHash);
    }

    /// @notice S-31 #1b: Move (0,0,0) -> (1,0,0) -> completeMove -> exploreChunk -> finalizeExplore mints a reachable planet
    ///         whose planetCoordHash equals the fleet's real Poseidon2 coordHash, and another fleet can move to & dock on it.
    function test_S31_2_DepartAndExploreMintsReachableDockablePlanet() public {
        uint256 fAlice = _onboard(alice);
        uint256 fBob = _onboard(bob);
        uint32 sec = deploy.fsm().computeSectorId(1, 0, 0);
        bytes32 targetHash = deploy.coordHasher().hashCoord(1, 0, 0, bytes32(uint256(777)));

        // Alice departs Silent Harbor (0,0,0) -> (1,0,0)
        FleetStateMachine fsm = deploy.fsm();
        vm.prank(alice);
        (uint64 arrival,) = fsm.initiateMove(fAlice, sec, targetHash, 1, 0, 0, hex"01");
        vm.warp(arrival + 1);
        vm.prank(alice);
        fsm.completeMove(fAlice);

        assertEq(deploy.fsm().getFleetInfo(fAlice).dockedPlanetId, 0);
        assertEq(deploy.fsm().getFleetInfo(fAlice).coordHash, targetHash);

        // Alice explores at real Poseidon2 coordHash
        Exploration exp = deploy.exploration();
        vm.prank(alice);
        (bytes32 chunkId,) = exp.exploreChunk(fAlice, targetHash);

        {
            (,,,, uint64 targetRound,,, bytes32 storedCoordHash,) = deploy.exploration().commits(chunkId);
            assertEq(storedCoordHash, targetHash, "Commit coordHash must be real Poseidon2 coordHash");
            address beaconAddr = address(deploy.exploration().beacon());
            vm.mockCall(beaconAddr, abi.encodeWithSelector(IRandomnessBeacon.currentRound.selector), abi.encode(targetRound));
            vm.mockCall(beaconAddr, abi.encodeWithSelector(IRandomnessBeacon.fulfillOrGet.selector), abi.encode(bytes32(uint256(0))));
        }

        vm.prank(alice);
        (bool spawned, uint256 newPlanetId) = exp.finalizeExplore(chunkId, "");
        assertTrue(spawned, "Planet should spawn");
        assertGt(newPlanetId, 1, "Minted planetId > 1");
        assertEq(deploy.planets().planetCoordHash(newPlanetId), targetHash, "Planet coordHash must equal real Poseidon2 coordHash");

        // Bob moves from Silent Harbor to the exact same Poseidon2 coordHash and docks on Alice's minted planet!
        vm.prank(bob);
        (uint64 bobArrival,) = fsm.initiateMove(fBob, sec, targetHash, 1, 0, 0, hex"01");
        vm.warp(bobArrival + 1);
        vm.prank(bob);
        fsm.completeMove(fBob);

        FuelToken fuel = deploy.fuel();
        vm.prank(address(fsm));
        fuel.mint(bob, 100e18);

        PlanetDocking docking = deploy.docking();
        vm.prank(bob);
        docking.dockAtPlanet(fBob, newPlanetId, 1, 50e18);
        assertEq(deploy.fsm().getFleetInfo(fBob).dockedPlanetId, newPlanetId, "Bob successfully docked at newly explored planet");
    }

    /// @notice S-31 #2: TowImpounded fleet MUST revert on extendDocking, loadCargo, unloadCargo, and abandonFleet
    ///         until redeemTowImpoundZone is paid.
    function test_S31_3_TowImpoundedBlocksExtendLoadUnloadAndAbandon() public {
        uint256 fAlice = _onboard(alice);
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();
        PlanetDocking docking = deploy.docking();

        // Give Alice tradable FUEL + tradable resource token (id=1) + cargo in fleet
        FuelToken fuel = deploy.fuel();
        vm.prank(address(fsm));
        fuel.mint(alice, 500e18);
        address tokAddr = address(deploy.tokens());
        vm.prank(address(ledger));
        (bool okTok,) = tokAddr.call(abi.encodeWithSignature("mint(address,uint256,uint256)", alice, uint256(1), uint256(100)));
        require(okTok, "mint failed");
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 1, 0);
        vm.prank(alice);
        ledger.loadCargo(fAlice, 1, 1, 40);

        // Tow fleet -> sets isTowImpoundZone[fAlice] = true and docks at Silent Harbor
        vm.prank(alice);
        ledger.towFleetToDefaultPlanet(fAlice);
        assertTrue(ledger.isTowImpoundZone(fAlice), "Fleet must be in tow impound zone");

        // 1) extendDocking reverts FleetIsTowImpounded
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsTowImpounded.selector, fAlice));
        docking.extendDocking(fAlice, 1, 50e18);

        // 2) loadCargo reverts FleetIsTowImpounded
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CargoLedger.FleetIsTowImpounded.selector, fAlice));
        ledger.loadCargo(fAlice, 1, 1, 10);

        // 3) unloadCargo reverts FleetIsTowImpounded
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CargoLedger.FleetIsTowImpounded.selector, fAlice));
        ledger.unloadCargo(fAlice, 1, 1, 10);

        // 4) abandonFleet reverts FleetIsTowImpounded
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsTowImpounded.selector, fAlice));
        fsm.abandonFleet(fAlice);

        // Redeem tow impound zone -> clears impound and restores all operations!
        vm.prank(alice);
        ledger.redeemTowImpoundZone(fAlice);
        assertFalse(ledger.isTowImpoundZone(fAlice), "Impound cleared after redeem");

        // Now loadCargo, unloadCargo, and abandonFleet succeed
        vm.prank(alice);
        ledger.loadCargo(fAlice, 1, 1, 5);
        vm.prank(alice);
        ledger.unloadCargo(fAlice, 1, 1, 5);
        vm.prank(alice);
        fsm.abandonFleet(fAlice);
        assertEq(uint256(fsm.getFleetState(fAlice)), uint256(IFleetState.FleetState.Derelict));
    }
}
