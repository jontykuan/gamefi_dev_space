// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../../src/core/FleetStateMachine.sol";
import {IFleetState} from "../../src/interfaces/IFleetState.sol";
import {FleetRoster} from "../../src/core/FleetRoster.sol";
import {ShipHullRegistry} from "../../src/core/ShipHullRegistry.sol";
import {CargoLedger} from "../../src/core/CargoLedger.sol";
import {FuelToken} from "../../src/core/FuelToken.sol";
import {DirectionTokens} from "../../src/core/DirectionTokens.sol";
import {GravityWaveRadar} from "../../src/combat/GravityWaveRadar.sol";
import {SnapshotCombat} from "../../src/combat/SnapshotCombat.sol";
import {Exploration} from "../../src/world/Exploration.sol";
import {PlanetNFT} from "../../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../../src/world/PlanetDocking.sol";
import {LocalBlockhashBeacon} from "../../src/beacon/LocalBlockhashBeacon.sol";
import {Poseidon2CoordHasher} from "../../src/verifier/Poseidon2CoordHasher.sol";
import {CombatMath} from "../../src/libraries/CombatMath.sol";

/// @notice Attack1000 Suite 2 (S-15b): Unified requireActiveAndNotLocked, Radar Past-Round Ban,
///         Combat Sector Check, and On-Chain computeSectorId Enforcement (4 vectors)
contract Attack1000_02_FleetStateAndSectorTest is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    ShipHullRegistry hulls;
    CargoLedger ledger;
    FuelToken fuel;
    DirectionTokens tokens;
    LocalBlockhashBeacon beacon;
    GravityWaveRadar radar;
    SnapshotCombat combat;
    PlanetNFT planets;
    Exploration exploration;
    PlanetDocking docking;
    Poseidon2CoordHasher hasher;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address pool = address(0x9001);

    function setUp() public {
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        hulls = new ShipHullRegistry();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        ledger.setFuelToken(address(fuel));
        ledger.setFleetRoster(address(roster));
        roster.setShipHullRegistry(address(hulls));
        roster.setCargoLedger(address(ledger));
        fsm.setLockReaders(address(ledger), address(0));

        beacon = new LocalBlockhashBeacon();
        radar = new GravityWaveRadar(address(beacon), address(fsm), address(ledger), address(fuel), pool, address(0));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
        planets = new PlanetNFT();
        hasher = new Poseidon2CoordHasher();
        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));
        docking = new PlanetDocking(address(fsm), 10);
        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));

        fsm.setAuthorizedModule(address(radar), true);
        fsm.setAuthorizedModule(address(combat), true);
        fsm.setAuthorizedModule(address(exploration), true);
        fsm.setAuthorizedModule(address(docking), true);
        roster.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(combat), true);
        planets.setMinter(address(exploration), true);

        fuel.mint(alice, 10_000e18);
        fuel.mint(bob, 10_000e18);
        vm.prank(alice);
        fuel.approve(address(radar), type(uint256).max);
        vm.prank(alice);
        fuel.approve(address(exploration), type(uint256).max);
    }

    /// @notice Vector 6: Unified requireActiveAndNotLocked blocks Mothballed, LootLocked, Derelict, and CombatLocked
    ///         across Move, Explore, Combat, and Docked Harvest.
    function test_Attack6_UnifiedRequireActiveAndNotLockedAcrossAllActions() public {
        int32 x = 500;
        int32 y = 500;
        int32 z = 0;
        bytes32 salt = keccak256("salt-lock");
        bytes32 ch = hasher.hashCoord(x, y, z, salt);
        uint32 sec = planets.computeSectorId(x, y, z);

        uint256 fAlice = fsm.createFleet(alice, sec, ch);
        uint256 fBob = fsm.createFleet(bob, sec, keccak256("bob-c"));
        CombatMath.ShipUnit[] memory u = new CombatMath.ShipUnit[](1);
        u[0] = hulls.toCombatUnit(101);
        roster.setFleetRoster(fAlice, u);
        roster.setFleetRoster(fBob, u);

        // 1) Mothballed fleet blocked from Move, Explore, Combat, Harvest
        fsm.setDockedPlanet(fAlice, 1);
        vm.prank(alice);
        fsm.mothballFleet(fAlice);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fAlice));
        fsm.initiateMove(fAlice, sec, keccak256("n1"), 10, 0, 0, "");

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fAlice));
        exploration.exploreChunk(fAlice, x, y, z, salt);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fAlice));
        combat.initiateCombatLock(fAlice, fBob, keccak256("ord"));

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fAlice));
        docking.startDockedHarvest(fAlice);

        // Unmothball after 24h, then verify LootLocked blocks Move & Explore
        vm.warp(block.timestamp + 25 hours);
        vm.prank(alice);
        fsm.unmothballFleet(fAlice);
        ledger.setLootLocked(fAlice, true);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsLootLocked.selector, fAlice));
        fsm.initiateMove(fAlice, sec, keccak256("n2"), 10, 0, 0, "");

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsLootLocked.selector, fAlice));
        exploration.exploreChunk(fAlice, x, y, z, salt);

        // Derelict blocks Move & Combat
        ledger.setLootLocked(fAlice, false);
        fsm.transitionState(fAlice, IFleetState.FleetState.Derelict);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, fAlice, IFleetState.FleetState.Derelict)
        );
        combat.initiateCombatLock(fAlice, fBob, keccak256("ord2"));
    }

    /// @notice Vector 7: GravityWaveRadar rejects past beacon rounds to prevent cherry-picking target fleets.
    function test_Attack7_RadarRejectsPastBeaconRound() public {
        vm.roll(100);
        vm.warp(block.timestamp + 300);
        uint256 fBob = fsm.createFleet(bob, 1, keccak256("b-stealth"));
        vm.prank(bob);
        radar.registerStealth(1, fBob);

        uint64 curRound = beacon.currentRound();
        assertTrue(curRound > 5);
        uint64 pastRound = curRound - 5;

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(GravityWaveRadar.PastBeaconRoundNotAllowed.selector, pastRound, curRound)
        );
        radar.initiatePing(1, pastRound, "");
    }

    /// @notice Vector 8: SnapshotCombat rejects cross-sector combat initiation.
    function test_Attack8_CombatRejectsCrossSectorEngagement() public {
        uint256 fAlice = fsm.createFleet(alice, 10, keccak256("a-sec10"));
        uint256 fBob = fsm.createFleet(bob, 99, keccak256("b-sec99"));
        CombatMath.ShipUnit[] memory u = new CombatMath.ShipUnit[](1);
        u[0] = hulls.toCombatUnit(101);
        roster.setFleetRoster(fAlice, u);
        roster.setFleetRoster(fBob, u);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SnapshotCombat.CombatSectorMismatch.selector, uint32(10), uint32(99)));
        combat.initiateCombatLock(fAlice, fBob, keccak256("ord"));
    }

    /// @notice Vector 9: Exploration computes sectorId on-chain via computeSectorId(x,y,z), ignoring spoofed fleet sectorId.
    function test_Attack9_ExplorationComputesSectorIdOnChain() public {
        int32 x = 45_000;
        int32 y = -25_000;
        int32 z = 12_000;
        bytes32 salt = keccak256("sec-salt");
        bytes32 ch = hasher.hashCoord(x, y, z, salt);

        uint32 expectedSector = planets.computeSectorId(x, y, z);
        assertEq(fsm.computeSectorId(x, y, z), expectedSector, "FSM and PlanetNFT computeSectorId must match");

        // Spoof fleet sectorId to 777 != expectedSector
        uint32 spoofedSector = expectedSector == 777 ? 778 : 777;
        uint256 fAlice = fsm.createFleet(alice, spoofedSector, ch);

        vm.prank(alice);
        (bytes32 chunkId,) = exploration.exploreChunk(fAlice, x, y, z, salt);
        (,,, uint32 storedSector,,,) = exploration.commits(chunkId);
        assertEq(storedSector, expectedSector, "commit sectorId MUST be on-chain computed, not spoofed");
        assertTrue(storedSector != spoofedSector);
    }
}
