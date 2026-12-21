// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";

contract MockAcceptVerifierS25b2 {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) { return !(proof.length == 1 && proof[0] == 0x00); }
}

contract S25b2_BerthHarvestSettlementAndRecallTest is Test {
    DeployAether deploy;
    FleetStateMachine fsm;
    FleetRoster roster;
    CargoLedger cargo;
    PlanetDocking docking;
    PlanetNFT planets;
    FuelToken fuel;
    DirectionTokens tokens;

    address deployer = makeAddr("s25b2_deployer");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address charlie = makeAddr("charlie");

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(deployer);

        fsm = deploy.fsm();
        roster = deploy.roster();
        cargo = deploy.ledger();
        docking = deploy.docking();
        planets = deploy.planets();
        fuel = deploy.fuel();
        tokens = deploy.tokens();

        vm.startPrank(fuel.owner());
        fuel.setMinter(address(this), true);
        tokens.setOperator(address(this), true);
        fsm.setAuthorizedModule(address(this), true);
        cargo.setAuthorizedModule(address(this), true);
        roster.setAuthorizedModule(address(this), true);
        planets.setMinter(address(this), true);
        // Disable ZK move verifier for unit testing initiateMove berth release
        fsm.setMoveVerifier(address(new MockAcceptVerifierS25b2()));
        vm.stopPrank();

        fuel.mint(alice, 100_000e18);
        tokens.mint(alice, 10_001, 100e18);
        tokens.mint(alice, 10_002, 500);
        tokens.mint(alice, 10_003, 500);

        vm.startPrank(alice);
        fuel.approve(address(docking), type(uint256).max);
        fuel.approve(address(fsm), type(uint256).max);
        fuel.approve(address(cargo), type(uint256).max);
        tokens.setApprovalForAll(address(docking), true);
        tokens.setApprovalForAll(address(fsm), true);
        vm.stopPrank();
    }

    function _setupOuterPlanetAndFleet(int32 x, int32 y, int32 z) internal returns (uint256 planetId, uint256 fleetId) {
        planetId = planets.mintPlanet(bob, 1, 1, 100_000, 2);
        fleetId = fsm.createFleet(alice, fsm.spawnSectorId(), fsm.spawnCoordHash());
        CombatMath.ShipUnit memory u = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault,
            hp: 100,
            maxHp: 100,
            attack: 10,
            shield: 10
        });
        roster.appendShipUnit(fleetId, 101, u);
        LegacyDockAlign.alignAt(vm, planets, fsm, fleetId, planetId, x, y, z);
    }

    function test_S25b2_UndockSettlesPendingHarvestInsteadOfWiping() public {
        (uint256 pid, uint256 fid) = _setupOuterPlanetAndFleet(100, 0, 0);
        vm.prank(alice);
        docking.dockAtPlanet(fid, pid, 5, type(uint256).max);
        vm.prank(alice);
        docking.startDockedHarvest(fid);

        vm.warp(block.timestamp + 2 hours);
        assertEq(cargo.getFleetCargo(fid, 1), 0);

        vm.prank(alice);
        docking.undock(fid);

        assertGt(cargo.getFleetCargo(fid, 1), 0, "pending harvest must be credited on undock");
        assertEq(docking.getDockedFleets(pid).length, 0, "berth must be released");
    }

    function test_S25b2_InitiateMoveSettlesHarvestAndReleasesOuterBerth() public {
        (uint256 pid, uint256 fid) = _setupOuterPlanetAndFleet(200, 0, 0);
        vm.prank(alice);
        docking.dockAtPlanet(fid, pid, 5, type(uint256).max);
        vm.prank(alice);
        docking.startDockedHarvest(fid);

        vm.warp(block.timestamp + 2 hours);
        assertEq(docking.getDockedFleets(pid).length, 1);

        vm.prank(alice);
        fsm.initiateMove(fid, 1, keccak256("dest_move"), 10, 0, 0, hex"01");

        assertGt(cargo.getFleetCargo(fid, 1), 0, "pending harvest must be credited on initiateMove");
        assertEq(docking.getDockedFleets(pid).length, 0, "outer berth must be released on initiateMove");
        (,,, bool active) = docking.harvestSessions(fid);
        assertFalse(active);
    }

    function test_S25b2_TowSettlesHarvestAndReleasesOuterBerth() public {
        (uint256 pid, uint256 fid) = _setupOuterPlanetAndFleet(300, 0, 0);
        vm.prank(alice);
        docking.dockAtPlanet(fid, pid, 5, type(uint256).max);
        vm.prank(alice);
        docking.startDockedHarvest(fid);

        vm.warp(block.timestamp + 2 hours);
        assertEq(docking.getDockedFleets(pid).length, 1);

        vm.prank(alice);
        cargo.towFleetToDefaultPlanet(fid);

        assertGt(cargo.getFleetCargo(fid, 1), 0, "pending harvest must be credited on tow");
        assertEq(docking.getDockedFleets(pid).length, 0, "outer berth must be released on tow");
    }

    function test_S25b2_RemoteRecallFailClosedLootLockAndDestCoordSync() public {
        (uint256 pOrig, uint256 fid) = _setupOuterPlanetAndFleet(10, 0, 0);
        uint256 pNoCoord = planets.mintPlanet(bob, 1, 1, 100_000, 2);
        uint256 pDest = planets.mintPlanet(bob, 1, 2, 100_000, 2);

        vm.startPrank(bob);
        docking.setPublicPlanet(pOrig, true);
        docking.setPublicPlanet(pNoCoord, true);
        docking.setPublicPlanet(pDest, true);
        vm.stopPrank();

        vm.prank(alice);
        docking.dockAtPlanet(fid, pOrig, 10, type(uint256).max);

        // 1. Fail-closed when dest planet has hasCoord == false
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDockingHarvestLib.RemoteRecallCoordMismatch.selector, pOrig, pNoCoord));
        docking.initiateRemoteRecall(fid, pNoCoord, 5, 0, 0);

        // Align pDest at (25, 10, 5) -> dx=15, dy=10, dz=5
        (uint32 destSec, bytes32 destHash) = LegacyDockAlign.alignPlanetOnly(vm, planets, pDest, 25, 10, 5);

        // 2. LootLocked blocks initiateRemoteRecall
        cargo.setLootLocked(fid, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsLootLocked.selector, fid));
        docking.initiateRemoteRecall(fid, pDest, 15, 10, 5);
        cargo.setLootLocked(fid, false);

        // 3. Valid recall initiates cleanly
        vm.prank(alice);
        (uint64 arrivalAt,,) = docking.initiateRemoteRecall(fid, pDest, 15, 10, 5);
        vm.warp(uint256(arrivalAt) + 1);

        // 4. Unauthorized third party cannot completeRemoteRecall
        vm.prank(charlie);
        vm.expectRevert(PlanetDocking.UnauthorizedFleetOwner.selector);
        docking.completeRemoteRecall(fid);

        // 5. Owner completes recall -> destination sector & coordHash written to fleetState
        vm.prank(alice);
        docking.completeRemoteRecall(fid);

        IFleetState.FleetInfo memory fi = fsm.getFleetInfo(fid);
        assertEq(fi.sectorId, destSec, "recalled fleet sector must match destPlanet");
        assertEq(fi.coordHash, destHash, "recalled fleet coordHash must match destPlanet");
    }
}
