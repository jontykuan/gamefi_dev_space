// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";

contract TestCargoCoordHasher is ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure override returns (bytes32) {
        return keccak256(abi.encodePacked(x, y, z, salt));
    }
}

contract CargoLedgerTest is Test {
    FleetStateMachine public fsm;
    FleetRoster public roster;
    DirectionTokens public tokens;
    FuelToken public fuel;
    GameConfig public cfg;
    CargoLedger public ledger;
    SnapshotCombat public combat;
    TestCargoCoordHasher public hasher;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    uint256 public fleetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        tokens = new DirectionTokens();
        fuel = new FuelToken();
        cfg = new GameConfig();
        ledger = new CargoLedger(address(fsm), address(tokens));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
        hasher = new TestCargoCoordHasher();

        tokens.setOperator(address(ledger), true);
        ledger.setGameConfig(address(cfg));
        ledger.setFuelToken(address(fuel));
        ledger.setCoordHasher(address(hasher));
        ledger.setAuthorizedModule(address(combat), true);
        fsm.setAuthorizedModule(address(ledger), true);
        fsm.setAuthorizedModule(address(combat), true);
        roster.setAuthorizedModule(address(combat), true);

        fleetId = fsm.createFleet(alice, 1, hasher.hashCoord(10, 20, -5, bytes32("salt1")));
        fsm.setDockedPlanet(fleetId, 101);
    }

    function test_ExternalTransferCannotIncreaseFleetCargo() public {
        tokens.mint(alice, 1, 500);
        assertEq(tokens.balanceOf(alice, 1), 500);
        assertEq(ledger.getFleetCargo(fleetId, 1), 0);
    }

    function test_SeventeenthResourceSlotReverts() public {
        for (uint16 rid = 1; rid <= 16; ++rid) {
            ledger.creditFleetCargo(fleetId, rid, 10);
        }
        assertEq(ledger.getFleetResourceIds(fleetId).length, 16);

        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoSlotLimitExceeded.selector, fleetId, uint16(17)));
        ledger.creditFleetCargo(fleetId, 17, 1);
    }

    function test_LootLockedBlocksOutboundAllowsInbound() public {
        ledger.creditFleetCargo(fleetId, 1, 100);
        ledger.setLootLocked(fleetId, true);

        // Outbound unload reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoLootLocked.selector, fleetId));
        ledger.unloadCargo(fleetId, 101, 1, 50);

        // Inbound credit still allowed
        ledger.creditFleetCargo(fleetId, 2, 25);
        assertEq(ledger.getFleetCargo(fleetId, 2), 25);
    }

    function test_OutOfPlanetCommRadiusReverts() public {
        tokens.mint(alice, 1, 100);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.OutOfPlanetCommRadius.selector, fleetId, 999));
        ledger.loadCargo(fleetId, 999, 1, 10);
    }

    function test_G03d_DualCargoCapsAndGetCargoUsage() public {
        (uint256 usedSlots, uint256 maxSlots, uint256 usedCap, uint256 maxCap) = ledger.getCargoUsage(fleetId);
        assertEq(usedSlots, 0);
        assertEq(maxSlots, 16);
        assertEq(usedCap, 0);
        assertEq(maxCap, 1_000);

        // Fill up to exact 1,000 total capacity across 2 resource types
        ledger.creditFleetCargo(fleetId, 1, 600);
        ledger.creditFleetCargo(fleetId, 2, 400);
        (usedSlots, maxSlots, usedCap, maxCap) = ledger.getCargoUsage(fleetId);
        assertEq(usedSlots, 2);
        assertEq(usedCap, 1_000);
        assertEq(maxCap, 1_000);

        // Adding 1 more unit exceeds total hull capacity -> reverts CargoCapacityExceeded
        vm.expectRevert(
            abi.encodeWithSelector(ICargoLedger.CargoCapacityExceeded.selector, fleetId, 1_000, 1, 1_000)
        );
        ledger.creditFleetCargo(fleetId, 1, 1);

        // loadCargo also enforces total capacity cap
        tokens.mint(alice, 3, 10);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(ICargoLedger.CargoCapacityExceeded.selector, fleetId, 1_000, 10, 1_000)
        );
        ledger.loadCargo(fleetId, 101, 3, 10);

        // Unloading frees capacity cleanly
        vm.prank(alice);
        ledger.unloadCargo(fleetId, 101, 2, 400);
        (usedSlots,, usedCap,) = ledger.getCargoUsage(fleetId);
        assertEq(usedSlots, 1);
        assertEq(usedCap, 600);
    }

    /// @notice A-01 acceptance: 16-slot full cargo snapshot in combat + anti-dilution under LootLocked.
    function test_G03d_A01_SixteenSlotFullSnapshotAndAntiDilution() public {
        uint256 attFleet = fsm.createFleet(bob, 1, keccak256("bob-att"));

        // Strong attacker vs weak defender -> 100% lootRatioBps (10000 bps)
        CombatMath.ShipUnit[] memory attUnits = new CombatMath.ShipUnit[](1);
        attUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 60, 0);
        CombatMath.ShipUnit[] memory defUnits = new CombatMath.ShipUnit[](1);
        defUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Disruptor, 20, 100, 10, 0);

        vm.prank(bob);
        roster.setFleetRoster(attFleet, attUnits);
        vm.prank(alice);
        roster.setFleetRoster(fleetId, defUnits);

        // Load all 16 lootable slots (16 * 50 = 800 <= 1,000 capacity)
        for (uint16 rid = 1; rid <= 16; ++rid) {
            ledger.creditFleetCargo(fleetId, rid, 50);
        }
        (uint256 usedSlots,, uint256 usedCap,) = ledger.getCargoUsage(fleetId);
        assertEq(usedSlots, 16);
        assertEq(usedCap, 800);

        uint8[] memory order = new uint8[](1);
        order[0] = 0;
        bytes32 salt = keccak256("a01-salt");
        bytes32 commitHash = keccak256(abi.encodePacked(order, salt));

        vm.prank(bob);
        uint256 battleId = combat.initiateCombatLock(attFleet, fleetId, commitHash);

        // Outbound unload blocked while LootLocked
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoLootLocked.selector, fleetId));
        ledger.unloadCargo(fleetId, 101, 1, 10);

        // Reveal snapshots all 16 slots
        vm.expectEmit(true, false, false, true, address(combat));
        emit SnapshotCombat.BattleRevealed(battleId, 5_000, 16);
        combat.revealOrder(battleId, order, salt);

        // Anti-dilution: inbound credit after snapshot (150 more of rid=1 -> total 950) is NOT looted or diluting snapshot
        ledger.creditFleetCargo(fleetId, 1, 150);
        assertEq(ledger.getFleetCargo(fleetId, 1), 200);

        // 17th slot reverts even during LootLocked (capacity still has room: 950 + 1 <= 1,000)
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoSlotLimitExceeded.selector, fleetId, uint16(17)));
        ledger.creditFleetCargo(fleetId, 17, 1);

        // Exceeding total capacity reverts even during LootLocked (950 + 51 > 1,000)
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoCapacityExceeded.selector, fleetId, 950, 51, 1_000));
        ledger.creditFleetCargo(fleetId, 1, 51);

        vm.roll(block.number + 2);
        vm.prank(bob);
        combat.claimLoot(battleId);

        // Attacker received exact snapshot (50 of each of the 16 slots = 800 total); post-snapshot 150 stays with defender
        for (uint16 rid = 1; rid <= 16; ++rid) {
            assertEq(ledger.getFleetCargo(attFleet, rid), 25); // S-09g: 50% ceiling
        }
        assertEq(ledger.getFleetCargo(fleetId, 1), 175); // 25 remaining + 150 post-snapshot
        assertEq(ledger.getFleetCargo(fleetId, 2), 25);
        assertFalse(ledger.isLootLocked(fleetId));
    }

    function test_G03d_TowFleetBurns50FuelAndReturnsHome() public {
        // Put fleet in deep space Stealth (undocked)
        fsm.setDockedPlanet(fleetId, 0);
        fsm.transitionState(fleetId, IFleetState.FleetState.Stealth);

        // Insufficient FUEL reverts
        vm.prank(alice);
        vm.expectRevert();
        ledger.towFleetToDefaultPlanet(fleetId);

        // Blocked while LootLocked
        fuel.mint(alice, 100e18);
        vm.prank(alice);
        fuel.approve(address(ledger), 100e18);
        ledger.setLootLocked(fleetId, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoLootLocked.selector, fleetId));
        ledger.towFleetToDefaultPlanet(fleetId);
        ledger.setLootLocked(fleetId, false);

        // Blocked while InTransit
        fsm.transitionState(fleetId, IFleetState.FleetState.InTransit);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ICargoLedger.FleetCannotBeTowed.selector, fleetId, IFleetState.FleetState.InTransit
            )
        );
        ledger.towFleetToDefaultPlanet(fleetId);
        fsm.transitionState(fleetId, IFleetState.FleetState.Stealth);

        // Successful tow burns 50 FUEL, auto-exposes, docks at home planet 1
        vm.expectEmit(true, true, true, true, address(ledger));
        emit ICargoLedger.FleetTowedToHome(fleetId, alice, 1, 0, 50e18);
        vm.prank(alice);
        ledger.towFleetToDefaultPlanet(fleetId);

        assertEq(fuel.balanceOf(alice), 50e18);
        IFleetState.FleetInfo memory info = fsm.getFleetInfo(fleetId);
        assertEq(uint256(info.state), uint256(IFleetState.FleetState.IdleExposed));
        assertEq(info.dockedPlanetId, 1);
        assertEq(info.sectorId, 0);
        assertEq(info.moveNonce, 1);
    }

    function test_G03d_PublicDistressSignalFreeAndExposesSector() public {
        fsm.setDockedPlanet(fleetId, 0);
        fsm.transitionState(fleetId, IFleetState.FleetState.Stealth);

        // Wrong plaintext coordinates revert
        vm.prank(alice);
        vm.expectRevert(ICargoLedger.InvalidDistressCoordHash.selector);
        ledger.broadcastDistressSignal(fleetId, 99, 20, -5, bytes32("salt1"));

        // Valid coordinates: free (0 FUEL), exposes sector & coordinates, transitions Stealth -> IdleExposed
        assertEq(fuel.balanceOf(alice), 0);
        vm.expectEmit(true, true, true, true, address(ledger));
        emit ICargoLedger.DistressSignalBroadcast(fleetId, alice, 1, 10, 20, -5);
        vm.prank(alice);
        ledger.broadcastDistressSignal(fleetId, 10, 20, -5, bytes32("salt1"));

        assertEq(uint256(fsm.getFleetState(fleetId)), uint256(IFleetState.FleetState.IdleExposed));
        ICargoLedger.DistressSignal memory sig = ledger.getDistressSignal(fleetId);
        assertTrue(sig.active);
        assertEq(sig.sectorId, 1);
        assertEq(sig.x, 10);
        assertEq(sig.y, 20);
        assertEq(sig.z, -5);
    }
}
