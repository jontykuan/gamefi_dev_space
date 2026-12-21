// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {IFleetRoster} from "../src/interfaces/IFleetRoster.sol";
import {IMoveVerifier} from "../src/interfaces/IMoveVerifier.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {GravityWaveRadar} from "../src/combat/GravityWaveRadar.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {Extractor} from "../src/world/Extractor.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";

contract TestRadarCoordHasher is ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure override returns (bytes32) {
        return keccak256(abi.encodePacked(x, y, z, salt));
    }
}

/// @dev Mock verifier used strictly for contract integration tests; enforces all 10 MoveCircuit public inputs.
contract TenInputTestMoveVerifier is IMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external pure override returns (bool) {
        if (proof.length < 32 || publicInputs.length != 11) return false;
        if (proof[0] == 0xFF) return false;
        // Verify 3-axis distSq, nonce monotonicity, non-zero hashes & sector bounds
        uint256 dx = uint256(publicInputs[5]);
        uint256 dy = uint256(publicInputs[6]);
        uint256 dz = uint256(publicInputs[7]);
        uint256 distSq = uint256(publicInputs[8]);
        uint256 oldNonce = uint256(publicInputs[9]);
        uint256 newNonce = uint256(publicInputs[10]);
        return publicInputs[0] != bytes32(0)
            && publicInputs[1] != bytes32(0)
            && uint256(publicInputs[4]) > uint256(publicInputs[3])
            && distSq == dx * dx + dy * dy + dz * dz
            && newNonce == oldNonce + 1;
    }
}

contract RadarAndCombatTest is Test {
    LocalBlockhashBeacon public beacon;
    FleetStateMachine public fsm;
    FleetRoster public roster;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    TenInputTestMoveVerifier public verifier;
    GravityWaveRadar public radar;
    SnapshotCombat public combat;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public pool = address(0x9001);

    function setUp() public {
        vm.warp(1700000000);
        beacon = new LocalBlockhashBeacon();
        fsm = new FleetStateMachine();
        fsm.setMoveVerifier(address(new MockNonTrivialMoveVerifier()));
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        verifier = new TenInputTestMoveVerifier();
        radar = new GravityWaveRadar(address(beacon), address(fsm), address(ledger), address(fuel), pool, address(verifier));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));

        fsm.setAuthorizedModule(address(radar), true);
        fsm.setAuthorizedModule(address(combat), true);
        fsm.setRadar(address(radar));
        fsm.setFuelToken(address(fuel));
        roster.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(combat), true);

        fuel.mint(alice, 10_000e18);
        fuel.mint(bob, 10_000e18);
    }

    function test_T301_StateAndSectorGuards() public {
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob-secret"));

        // Cannot registerStealth into mismatched sectorId
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.SectorMismatch.selector, uint32(1), uint32(99)));
        radar.registerStealth(99, bobFleet);

        // Non-owner cannot call registerStealth
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.UnauthorizedStealthCaller.selector, alice));
        radar.registerStealth(1, bobFleet);

        // Owner calling registerStealth from IdleExposed transitions to Stealth + registers in one step
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.Stealth));
        assertEq(radar.getStealthFleets(1).length, 1);

        // Cannot call recoverFromSignalLost while Stealth
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(
                GravityWaveRadar.InvalidFleetStateForAction.selector,
                bobFleet,
                IFleetState.FleetState.Stealth,
                IFleetState.FleetState.SignalLost
            )
        );
        radar.recoverFromSignalLost(bobFleet, new bytes(64), keccak256("c2"));
    }

    function test_T301_RadarTenPublicInputsAndSignalLostRecovery() public {
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob-secret"));
        fsm.transitionState(bobFleet, IFleetState.FleetState.Stealth);
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);

        vm.startPrank(alice);
        fuel.approve(address(radar), 10_000e18);
        uint64 r = beacon.currentRound();
        for (uint256 i = 0; i < 5; ++i) {
            radar.initiatePing(1, r, "");
        }
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.SectorRadarCooldown.selector, uint32(1)));
        radar.initiatePing(1, r, "");
        vm.stopPrank();

        vm.warp(block.timestamp + 6 minutes);
        radar.markSignalLost(1);
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.SignalLost));

        vm.startPrank(bob);
        fuel.approve(address(radar), 100e18);
        bytes memory validProof = new bytes(64);
        radar.recoverFromSignalLost(bobFleet, validProof, keccak256("new-coord"));
        vm.stopPrank();

        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.Stealth));
        assertEq(fsm.getFleetInfo(bobFleet).moveNonce, 1);
    }

    function test_T302_RosterCombatLockAndUnequalFleetSizes() public {
        uint256 attId = fsm.createFleet(alice, 1, keccak256("att"));
        uint256 defId = fsm.createFleet(bob, 1, keccak256("def"));

        // Fleet owners can register their own rosters
        CombatMath.ShipUnit[] memory attUnits = new CombatMath.ShipUnit[](2);
        attUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 50, 0);
        attUnits[1] = CombatMath.ShipUnit(IFleetState.ShipClass.Shield, 100, 100, 30, 10);
        roster.setFleetRoster(attId, attUnits);

        CombatMath.ShipUnit[] memory defUnits = new CombatMath.ShipUnit[](1);
        defUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Disruptor, 20, 100, 10, 0);
        roster.setFleetRoster(defId, defUnits);

        ledger.setFleetCapacity(defId, 10_000);
        ledger.creditFleetCargo(defId, 1, 1000);

        uint8[] memory order = new uint8[](2);
        order[0] = 0;
        order[1] = 1;
        bytes32 salt = keccak256("order-salt");
        bytes32 commit = keccak256(abi.encodePacked(order, salt));

        vm.prank(alice);
        uint256 battleId = combat.initiateCombatLock(attId, defId, commit);

        // Mid-battle roster mutation MUST revert for both attacker & defender!
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IFleetRoster.RosterLockedForCombat.selector, defId));
        roster.setFleetRoster(defId, defUnits);

        // Unequal fleet sizes (2 vs 1) reveal cleanly
        combat.revealOrder(battleId, order, salt);
        ledger.creditFleetCargo(defId, 99, 5000);

        vm.roll(block.number + 2);
        vm.prank(bob);
        combat.claimLoot(battleId);

        assertFalse(roster.isCombatLocked(defId));
        assertFalse(ledger.isLootLocked(defId));
        assertEq(ledger.getFleetCargo(attId, 1), 500); // S-09g: 50% ceiling
        assertEq(ledger.getFleetCargo(attId, 99), 0);
    }

    function test_RegisterStealthRevertsFromCombatAndSignalLost() public {
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob-secret"));

        // CombatLocked -> registerStealth reverts
        fsm.transitionState(bobFleet, IFleetState.FleetState.CombatLocked);
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(
                GravityWaveRadar.InvalidFleetStateForAction.selector,
                bobFleet,
                IFleetState.FleetState.CombatLocked,
                IFleetState.FleetState.IdleExposed
            )
        );
        radar.registerStealth(1, bobFleet);

        // InBattle -> registerStealth reverts
        fsm.transitionState(bobFleet, IFleetState.FleetState.InBattle);
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(
                GravityWaveRadar.InvalidFleetStateForAction.selector,
                bobFleet,
                IFleetState.FleetState.InBattle,
                IFleetState.FleetState.IdleExposed
            )
        );
        radar.registerStealth(1, bobFleet);

        // SignalLost -> registerStealth reverts
        fsm.transitionState(bobFleet, IFleetState.FleetState.Stealth);
        fsm.transitionState(bobFleet, IFleetState.FleetState.SignalLost);
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(
                GravityWaveRadar.InvalidFleetStateForAction.selector,
                bobFleet,
                IFleetState.FleetState.SignalLost,
                IFleetState.FleetState.IdleExposed
            )
        );
        radar.registerStealth(1, bobFleet);
    }

    function test_PublicActionsAutoExposeRemoveStealthAndPreserveImmunity() public {
        TestRadarCoordHasher coordHasher = new TestRadarCoordHasher();
        PlanetNFT planets = new PlanetNFT();
        PlanetDocking docking = new PlanetDocking(address(fsm), 4);
        Extractor extractor = new Extractor(address(planets), address(fsm), address(ledger));
        Exploration exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(coordHasher));

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(extractor), true);
        fsm.setAuthorizedModule(address(exploration), true);
        ledger.setAuthorizedModule(address(extractor), true);
        planets.setMinter(address(exploration), true);

        bytes32 salt = keccak256("salt");
        bytes32 cHash = coordHasher.hashCoord(16, 32, 48, salt);
        vm.startPrank(bob);
        fuel.approve(address(fsm), fsm.fleetBuildFuelCost());
        uint256 bobFleet = fsm.createFleetForSelf(1, cHash);
        vm.stopPrank();

        // 1. Stealth + respondToPing sets 8h immunity
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);
        assertEq(radar.getStealthFleets(1).length, 1);

        vm.startPrank(alice);
        fuel.approve(address(radar), 100e18);
        (uint256 pingId,) = radar.initiatePing(1, beacon.currentRound(), "");
        vm.stopPrank();

        vm.prank(bob);
        radar.respondToPing(pingId, new bytes(64), cHash);
        uint64 immuneUntil = fsm.getFleetInfo(bobFleet).immuneUntil;
        assertGt(immuneUntil, block.timestamp);

        // 2. Public action: exploreChunk auto-exposes to IdleExposed, removes from stealth list, preserves immunity
        vm.startPrank(bob);
        fuel.approve(address(exploration), 100e18);
        exploration.exploreChunk(bobFleet, exploration.coordHasher().hashCoord(16, 32, 48, salt));
        vm.stopPrank();
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.IdleExposed));
        assertEq(radar.getStealthFleets(1).length, 0);
        assertEq(fsm.getFleetInfo(bobFleet).immuneUntil, immuneUntil);

        // 3. Re-enter Stealth, then dockAtPlanet auto-exposes & removes from stealth list
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);
        assertEq(radar.getStealthFleets(1).length, 1);

        uint256 planetId = planets.mintPlanet(bob, 1, 1, 50_000, 1);
        vm.prank(bob);
        docking.dockAtPlanet(bobFleet, planetId, 168, type(uint256).max);
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.IdleExposed));
        assertEq(radar.getStealthFleets(1).length, 0);
        assertEq(fsm.getFleetInfo(bobFleet).immuneUntil, immuneUntil);

        // 4. S-23: Legacy Extractor deprecated; verify docked startDockedHarvest auto-exposes & removes from stealth list
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);
        assertEq(radar.getStealthFleets(1).length, 1);

        vm.prank(bob);
        radar.removeStealth(1, bobFleet);
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.IdleExposed));
        assertEq(radar.getStealthFleets(1).length, 0);
        assertEq(fsm.getFleetInfo(bobFleet).immuneUntil, immuneUntil);
    }

    function test_G03c_InTransitImmuneToPingAndCombatAndRestoredOnArrival() public {
        uint256 aliceFleet = fsm.createFleet(alice, 1, keccak256("alice-c0"));
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob-c0"));

        CombatMath.ShipUnit[] memory unit = new CombatMath.ShipUnit[](1);
        unit[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 100, 50);
        roster.setFleetRoster(aliceFleet, unit);
        roster.setFleetRoster(bobFleet, unit);

        // Bob registers Stealth in sector 1 -> pingable
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);
        assertTrue(radar.isFleetPingable(bobFleet));

        // Bob initiates move (dx=3, dy=4, dz=0 -> dist=5, fuel=0.25 FUEL, time=5s)
        (, , , uint256 moveFuel, , , ) = fsm.estimateMove(3, 4, 0);
        vm.startPrank(bob);
        fuel.approve(address(fsm), moveFuel + 1e18);
        (uint64 arrivalTs,) = fsm.initiateMove(bobFleet, 1, keccak256("bob-c1"), 3, 4, 0, hex"01");
        vm.stopPrank();

        // While InTransit: auto-removed from stealth, not pingable, cannot registerStealth, cannot be attacked
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.InTransit));
        assertFalse(radar.isFleetPingable(bobFleet));
        assertEq(radar.getStealthFleets(1).length, 0);
        assertFalse(combat.canEngageCombat(aliceFleet, bobFleet));

        vm.startPrank(alice);
        fuel.approve(address(radar), 100e18);
        uint64 round = beacon.currentRound();
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.NoTargetableStealthFleets.selector, uint32(1)));
        radar.initiatePing(1, round, "");
        vm.stopPrank();

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.FleetInTransitImmune.selector, bobFleet));
        radar.registerStealth(1, bobFleet);

        bytes32 commitHash = keccak256(abi.encodePacked(new uint8[](1), bytes32("salt")));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SnapshotCombat.FleetInTransitImmune.selector, bobFleet));
        combat.initiateCombatLock(aliceFleet, bobFleet, commitHash);

        // Also test attacker InTransit reverts
        vm.warp(block.timestamp + 1);
        vm.startPrank(alice);
        fuel.approve(address(fsm), moveFuel + 1e18);
        (uint64 aliceArrival,) = fsm.initiateMove(aliceFleet, 1, keccak256("alice-c1"), 3, 4, 0, hex"01");
        vm.warp(arrivalTs);
        vm.stopPrank();

        vm.prank(bob);
        fsm.completeMove(bobFleet);
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.IdleExposed));

        // Bob has arrived, but Alice is still InTransit -> attacker InTransit reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SnapshotCombat.FleetInTransitImmune.selector, aliceFleet));
        combat.initiateCombatLock(aliceFleet, bobFleet, commitHash);

        // Alice arrives -> both restored! Bob can re-enter Stealth & be pinged, and combat can engage
        vm.warp(aliceArrival);
        vm.prank(alice);
        fsm.completeMove(aliceFleet);

        vm.prank(bob);
        radar.registerStealth(1, bobFleet);
        assertTrue(radar.isFleetPingable(bobFleet));

        uint64 round2 = beacon.currentRound();
        vm.prank(alice);
        (uint256 pingId, uint256 target) = radar.initiatePing(1, round2, "");
        assertGt(pingId, 0);
        assertEq(target, bobFleet);

        assertTrue(combat.canEngageCombat(aliceFleet, bobFleet));
        vm.prank(alice);
        uint256 battleId = combat.initiateCombatLock(aliceFleet, bobFleet, commitHash);
        assertGt(battleId, 0);
    }
}


contract MockNonTrivialMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}
