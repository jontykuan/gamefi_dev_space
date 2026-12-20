// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDeedNFT} from "../src/world/PlanetDeedNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";

contract S25a_CoordDeedBoundPlanetAndClaimedTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    FleetStateMachine internal fsm;
    FuelToken internal fuel;
    CargoLedger internal ledger;
    PioneerShipNFT internal pioneer;
    PlanetNFT internal planets;
    PlanetDeedNFT internal deedNFT;
    PlanetDocking internal docking;
    Exploration internal exploration;
    MainPlanetPool internal mainPool;
    FacilityRegistry internal facility;
    FleetRoster internal roster;

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(makeAddr("s25a_deployer"));

        fsm = deploy.fsm();
        fuel = deploy.fuel();
        ledger = deploy.ledger();
        pioneer = deploy.pioneerShip();
        planets = deploy.planets();
        deedNFT = deploy.planetDeeds();
        docking = deploy.docking();
        exploration = deploy.exploration();
        mainPool = deploy.mainPool();
        facility = deploy.facilityRegistry();
        roster = deploy.roster();
        deployer = fuel.owner();
    }

    function test_S25a_1_ExploreAtSilentHarborDerivesOnChainAndBlocksSelfFill() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fAlice) = pioneer.mintPioneerShip(0, bytes32(0));

        // Self-filled arbitrary coordHash MUST revert InvalidCoordHash
        vm.expectRevert(Exploration.InvalidCoordHash.selector);
        exploration.exploreChunk(fAlice, keccak256("fake_player_coord"));

        // S-28a: bytes32(0) reverts InvalidCoordHash; passing exact Poseidon2(0,0,0,0) spawnCoordHash succeeds uniformly
        vm.expectRevert(Exploration.InvalidCoordHash.selector);
        exploration.exploreChunk(fAlice, bytes32(0));

        bytes32 spawnHash = fsm.spawnCoordHash();
        // S-31: Exploring at Silent Harbor / spawnCoordHash MUST revert CannotExploreAtSpawn
        vm.expectRevert(Exploration.CannotExploreAtSpawn.selector);
        exploration.exploreChunk(fAlice, spawnHash);
        vm.stopPrank();
    }

    function test_S25a_2_DeedLocksCoordHashAndLegacyZeroHashDockFailClosed() public {
        vm.startPrank(deployer);
        // Legacy mintPlanet leaves planetCoordHash == 0 -> docking MUST fail-closed
        uint256 legacyPid = planets.mintPlanet(deployer, 1, 1, 50_000, 2);
        assertEq(planets.planetCoordHash(legacyPid), bytes32(0));

        // Deed planet locks deterministic non-zero coordHash
        uint256 deedId = deedNFT.mintDeed(bob, 1, 50_000, 2);
        vm.stopPrank();

        vm.prank(bob);
        (uint256 deedPid, uint32 deedSec) = planets.mintPlanetWithDeed(deedId, 100, 200, 300);
        bytes32 expectedDeedHash = planets.computeCoordHash(100, 200, 300);
        assertEq(planets.planetCoordHash(deedPid), expectedDeedHash);

        // Spawn fleet at Silent Harbor cannot dock at legacy zero-hash planet OR deed planet
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fAlice) = pioneer.mintPioneerShip(0, bytes32(0));
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDockingHarvestLib.FleetNotAtPlanetCoord.selector, fAlice, legacyPid, fsm.spawnCoordHash(), bytes32(0)
            )
        );
        docking.dockAtPlanet(fAlice, legacyPid, 1, 10e18);

        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDockingHarvestLib.FleetNotAtPlanetCoord.selector, fAlice, deedPid, fsm.spawnCoordHash(), expectedDeedHash
            )
        );
        docking.dockAtPlanet(fAlice, deedPid, 1, 10e18);
        vm.stopPrank();

        // Fleet actually at deed planet's exact coordHash & sector CAN dock
        vm.prank(deployer);
        uint256 fBob = fsm.createFleet(bob, deedSec, expectedDeedHash);
        vm.prank(bob);
        docking.dockAtPlanet(fBob, deedPid, 1, 10e18);
        assertEq(fsm.getFleetInfo(fBob).dockedPlanetId, deedPid);
    }

    function test_S25a_3_SetSpawnLocationFailClosedOnZero() public {
        vm.startPrank(deployer);
        vm.expectRevert(FleetStateMachine.InvalidSpawnLocation.selector);
        fsm.setSpawnLocation(0, keccak256("x"));

        vm.expectRevert(FleetStateMachine.InvalidSpawnLocation.selector);
        fsm.setSpawnLocation(1, bytes32(0));
        vm.stopPrank();
    }

    function test_S25a_4_BoundPlanetNonTransferableAndYieldsStrictlyBound() public {
        vm.startPrank(deployer);
        bytes32 ch = keccak256("bound_planet_coord");
        uint32 sec = 999;
        uint256 pid = planets.mintPlanetWithCoordHash(alice, 1, sec, 1, 100_000, 2, ch);
        planets.markBoundPlanet(pid);
        assertTrue(planets.isBoundPlanet(pid));

        // Bound planet transfer MUST revert
        vm.stopPrank();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetNFT.BoundPlanetNonTransferable.selector, pid));
        planets.transferFrom(alice, bob, pid);

        // Harvest on bound planet MUST credit boundBalance, NOT tradable cargo
        vm.startPrank(deployer);
        uint256 fid = fsm.createFleet(alice, sec, ch);
        roster.appendShipUnit(fid, 101, CombatMath.ShipUnit({shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 10, shield: 10}));
        vm.stopPrank();

        vm.startPrank(alice);
        docking.dockAtPlanet(fid, pid, 24, 10e18);
        docking.startDockedHarvest(fid);
        vm.warp(block.timestamp + 2 hours);
        uint256 boundBefore = ledger.getBoundBalance(alice, 1);
        uint256 cargoBefore = ledger.getFleetCargo(fid, 1);
        uint256 claimed = docking.claimDockedHarvest(fid);
        assertGt(claimed, 0);
        assertGt(ledger.getBoundBalance(alice, 1), boundBefore);
        assertEq(ledger.getFleetCargo(fid, 1), cargoBefore);
        vm.stopPrank();
    }

    function test_S25a_5_CumulativeClaimedDoesNotDecreaseOnSpend() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fAlice) = pioneer.mintPioneerShip(0, bytes32(0));
        docking.dockAtPlanet(fAlice, 1, 24, 10e18);
        mainPool.startMining(fAlice);
        vm.warp(block.timestamp + 6 hours);
        mainPool.claimMainPoolReward();

        uint256 claimedBeforeSpend = mainPool.cumulativeClaimed(alice);
        assertGt(claimedBeforeSpend, 0);
        assertEq(claimedBeforeSpend, mainPool.accountTotalClaimed(alice));

        vm.stopPrank();
        // Spend bound FUEL via deep-space exploration -> cumulativeClaimed MUST NOT decrease
        bytes32 deepHash = keccak256("s25a_5_deep");
        uint32 deepSec = fsm.computeSectorId(10, 0, 0);
        vm.prank(deployer);
        uint256 fAliceDeep = fsm.createFleet(alice, deepSec, deepHash);
        vm.prank(alice);
        exploration.exploreChunk(fAliceDeep, deepHash);
        assertEq(mainPool.cumulativeClaimed(alice), claimedBeforeSpend);
    }
}
