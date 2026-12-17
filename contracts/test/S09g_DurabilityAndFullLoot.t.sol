// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {IFleetRoster} from "../src/interfaces/IFleetRoster.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";

contract S09g_DurabilityAndFullLootTest is Test {
    GameConfig config;
    FuelToken fuel;
    DirectionTokens tokens;
    FleetStateMachine fsm;
    CargoLedger ledger;
    FleetRoster roster;
    SnapshotCombat combat;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address stranger = makeAddr("stranger");

    function setUp() public {
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        fsm = new FleetStateMachine();
        ledger = new CargoLedger(address(fsm), address(tokens));
        roster = new FleetRoster(address(fsm));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));

        fsm.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(this), true);
        ledger.setGameConfig(address(config));
        roster.setAuthorizedModule(address(combat), true);
        roster.setAuthorizedModule(address(this), true);
        tokens.setOperator(address(ledger), true);
    }

    function test_S09g_UnifiedDurabilityTransitMiningCombatCrippledAndPioneerExempt() public {
        uint256 fId = fsm.createFleet(alice, 10, keccak256("durability_fleet"));

        // Ship 0: Pioneer (hullModelId = 0, exempt); Ship 1: Assault (hullModelId = 101)
        CombatMath.ShipUnit memory pioneer = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Shield,
            hp: 100,
            maxHp: 100,
            attack: 5,
            shield: 5
        });
        CombatMath.ShipUnit memory assault = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault,
            hp: 100,
            maxHp: 100,
            attack: 50,
            shield: 10
        });
        roster.appendShipUnit(fId, 0, pioneer);
        roster.appendShipUnit(fId, 101, assault);

        // Adversarial: unauthorized caller cannot deduct durability
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IFleetRoster.UnauthorizedRosterCaller.selector, stranger));
        roster.deductDurability(fId, 1_000, FleetRoster.WearSource.Transit);

        // Transit wear 30% + Mining wear 30% + Combat wear 20% = 80% wear -> Assault drops to 20 (<= 20% crippled)
        // Pioneer remains at 100/100 (strictly exempt!)
        uint256 aff1 = roster.deductDurability(fId, 3_000, FleetRoster.WearSource.Transit);
        uint256 aff2 = roster.deductDurability(fId, 3_000, FleetRoster.WearSource.Mining);
        uint256 aff3 = roster.deductDurability(fId, 2_000, FleetRoster.WearSource.Combat);
        assertEq(aff1, 1);
        assertEq(aff2, 1);
        assertEq(aff3, 1);

        (
            FleetRoster.ShipDurabilityStatus[] memory statuses,
            uint256 totalDur,
            uint256 totalMaxDur,
            uint256 crippledCount
        ) = roster.getFleetDurabilityStatus(fId);

        assertEq(statuses.length, 2);
        assertEq(statuses[0].durability, 100);
        assertTrue(statuses[0].pioneerExempt);
        assertFalse(statuses[0].crippled);
        assertFalse(roster.isDurabilityCrippled(fId, 0));

        assertEq(statuses[1].durability, 20);
        assertFalse(statuses[1].pioneerExempt);
        assertTrue(statuses[1].crippled);
        assertTrue(roster.isDurabilityCrippled(fId, 1));
        assertEq(totalDur, 120);
        assertEq(totalMaxDur, 200);
        assertEq(crippledCount, 1);
    }

    function test_S09g_FullCargoLootAndClampedWinLossDifferential10To50Percent() public {
        // Pure formula verification: clamp(winnerRem/winnerDisp - loserRem/loserDisp, 10%, 50%)
        // 1) Ceiling clamp: 100% - 0% = 100% -> clamped to 50% (5000 bps)
        assertEq(combat.computeLootRatioBps(100, 100, 0, 100), 5_000);
        // 2) Floor clamp: 55% - 50% = 5% -> clamped to 10% (1000 bps)
        assertEq(combat.computeLootRatioBps(55, 100, 50, 100), 1_000);
        // 3) Negative / tie diff -> clamped to 10% (1000 bps)
        assertEq(combat.computeLootRatioBps(20, 100, 40, 100), 1_000);
        // 4) Interior value: 80% - 50% = 30% (3000 bps)
        assertEq(combat.computeLootRatioBps(80, 100, 50, 100), 3_000);

        // Live full-cargo-types battle: Attacker wipes Defender cleanly (100% vs 0% -> clamped to 50%)
        uint256 fAtt = fsm.createFleet(alice, 20, keccak256("att_full_loot"));
        uint256 fDef = fsm.createFleet(bob, 20, keccak256("def_full_loot"));

        CombatMath.ShipUnit memory attUnit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault,
            hp: 200,
            maxHp: 200,
            attack: 250,
            shield: 50
        });
        CombatMath.ShipUnit memory defUnit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Disruptor,
            hp: 100,
            maxHp: 100,
            attack: 50,
            shield: 0
        });
        roster.appendShipUnit(fAtt, 101, attUnit);
        roster.appendShipUnit(fDef, 301, defUnit);

        // Load 5 distinct cargo resource types onto Defender
        ledger.creditFleetCargo(fDef, 1, 100);
        ledger.creditFleetCargo(fDef, 2, 80);
        ledger.creditFleetCargo(fDef, 3, 60);
        ledger.creditFleetCargo(fDef, 4, 40);
        ledger.creditFleetCargo(fDef, 7, 20);

        uint8[] memory order = new uint8[](1);
        order[0] = 0;
        bytes32 salt = keccak256("s09g_salt");
        bytes32 commitHash = keccak256(abi.encodePacked(order, salt));

        vm.prank(alice);
        uint256 battleId = combat.initiateCombatLock(fAtt, fDef, commitHash);
        combat.revealOrder(battleId, order, salt);

        (,,,,,,, uint256 lootRatioBps,,) = combat.battles(battleId);
        assertEq(lootRatioBps, 5_000); // 100% - 0% clamped to 50%

        vm.roll(block.number + 3);
        combat.claimLoot(battleId);

        // All 5 cargo types looted at exact 50%
        assertEq(ledger.getFleetCargo(fAtt, 1), 50);
        assertEq(ledger.getFleetCargo(fAtt, 2), 40);
        assertEq(ledger.getFleetCargo(fAtt, 3), 30);
        assertEq(ledger.getFleetCargo(fAtt, 4), 20);
        assertEq(ledger.getFleetCargo(fAtt, 7), 10);

        assertEq(ledger.getFleetCargo(fDef, 1), 50);
        assertEq(ledger.getFleetCargo(fDef, 2), 40);
        assertEq(ledger.getFleetCargo(fDef, 3), 30);
        assertEq(ledger.getFleetCargo(fDef, 4), 20);
        assertEq(ledger.getFleetCargo(fDef, 7), 10);
    }
}
