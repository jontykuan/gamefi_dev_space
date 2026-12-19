// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {IRepairBayProvider} from "../src/interfaces/IRepairBayProvider.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ShipRepair} from "../src/core/ShipRepair.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract S10cMockBayProvider is IRepairBayProvider {
    mapping(uint256 => uint8) public levels;
    function setLevel(uint256 planetId, uint8 lv) external { levels[planetId] = lv; }
    function hasRepairBay(uint256 planetId) external view override returns (bool) { return levels[planetId] > 0; }
    function getRepairBayLevel(uint256 planetId) external view override returns (uint8) { return levels[planetId]; }
}

contract S10c_LootMinOneAndRepairPricingTest is Test {
    GameConfig config;
    ResourceRegistry resourceRegistry;
    ShipHullRegistry hullRegistry;
    FleetStateMachine fsm;
    FleetRoster roster;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    SnapshotCombat combat;
    PlanetNFT planets;
    PlanetDocking docking;
    S10cMockBayProvider bayProvider;
    ShipRepair repair;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address planetOwner = makeAddr("planetOwner");
    address stranger = makeAddr("stranger");

    uint256 mainPlanetId;
    uint256 outerBayPlanetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        resourceRegistry = new ResourceRegistry();
        hullRegistry = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 8);
        bayProvider = new S10cMockBayProvider();
        repair = new ShipRepair(address(fsm), address(roster), address(ledger), address(fuel), address(planets));

        ledger.setGameConfig(address(config));
        ledger.setResourceRegistry(address(resourceRegistry));
        ledger.setShipHullRegistry(address(hullRegistry));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(repair), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(this), true);

        roster.setGameConfig(address(config));
        roster.setShipHullRegistry(address(hullRegistry));
        roster.setAuthorizedModule(address(combat), true);
        roster.setAuthorizedModule(address(repair), true);

        fsm.setAuthorizedModule(address(combat), true);
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(repair), true);
        tokens.setOperator(address(ledger), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        repair.setRepairBayProvider(address(bayProvider));

        mainPlanetId = planets.mintPlanet(planetOwner, 0, 1, 100_000, 3);
        outerBayPlanetId = planets.mintPlanet(planetOwner, 2, 1, 50_000, 2);
        bayProvider.setLevel(outerBayPlanetId, 1);
    }

    function test_S10c_LootMinOneEnabledVsDisabledAndAdversarialToggle() public {
        // S-21: min-1 loot floor removed to block 1-unit stack 100% loot exploit
        assertFalse(combat.lootMinOneEnabled());
        assertEq(combat.computeLootAmount(1, 1_000), 0);
        assertEq(combat.computeLootAmount(5, 1_000), 0);
        assertEq(combat.computeLootAmount(10, 1_000), 1);
        assertEq(combat.computeLootAmount(0, 5_000), 0);

        // Live battle with tiny 1-unit stack on Defender
        uint256 fAtt = fsm.createFleet(alice, 10, keccak256("s10c_att1"));
        uint256 fDef = fsm.createFleet(bob, 10, keccak256("s10c_def1"));
        CombatMath.ShipUnit memory u = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 20, shield: 10
        });
        roster.appendShipUnit(fAtt, 101, u);
        roster.appendShipUnit(fDef, 101, u);
        ledger.creditFleetCargo(fDef, 7, 1); // 1 unit of Supercond Crystal

        uint8[] memory order = new uint8[](1);
        order[0] = 0;
        bytes32 salt = keccak256("min1_on");
        vm.prank(alice);
        uint256 b1 = combat.initiateCombatLock(fAtt, fDef, keccak256(abi.encodePacked(order, salt)));
        combat.revealOrder(b1, order, salt);
        vm.roll(block.number + 3);
        combat.claimLoot(b1);

        // S-21: without min-1 floor, floor(1 * 10%) == 0 (no 100% loot on 1-unit stack)
        assertEq(ledger.getFleetCargo(fAtt, 7), 0);
        assertEq(ledger.getFleetCargo(fDef, 7), 1);

        // Adversarial: non-owner cannot toggle lootMinOneEnabled
        vm.prank(stranger);
        vm.expectRevert();
        combat.setLootMinOneEnabled(false);

        // Owner disables lootMinOneEnabled -> floor(1 * 10%) == 0 (no loot)
        combat.setLootMinOneEnabled(false);
        assertEq(combat.computeLootAmount(1, 1_000), 0);

        uint256 fAtt2 = fsm.createFleet(alice, 11, keccak256("s10c_att2"));
        uint256 fDef2 = fsm.createFleet(bob, 11, keccak256("s10c_def2"));
        roster.appendShipUnit(fAtt2, 101, u);
        roster.appendShipUnit(fDef2, 101, u);
        ledger.creditFleetCargo(fDef2, 7, 1);

        bytes32 salt2 = keccak256("min1_off");
        vm.prank(alice);
        uint256 b2 = combat.initiateCombatLock(fAtt2, fDef2, keccak256(abi.encodePacked(order, salt2)));
        combat.revealOrder(b2, order, salt2);
        vm.roll(block.number + 3);
        combat.claimLoot(b2);

        assertEq(ledger.getFleetCargo(fAtt2, 7), 0);
        assertEq(ledger.getFleetCargo(fDef2, 7), 1);
    }

    function test_S10c_RepairPricingPerDurabilityPointAndBay80PercentDiscount() public {
        assertEq(repair.repairSiliconPerDurability(), 2);
        assertEq(repair.repairFuelPerDurability(), 5e18);
        assertEq(repair.repairBayDiscountBps(), 8_000);

        uint256 fAlice = fsm.createFleet(alice, 0, keccak256("s10c_rep"));
        CombatMath.ShipUnit memory dmgUnit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault, hp: 90, maxHp: 100, attack: 40, shield: 10
        });
        roster.appendShipUnit(fAlice, 101, dmgUnit); // 10 missing durability points

        // Main Planet (no bay discount = 100%): 10 * 2 = 20 Silicon, 10 * 5 = 50 FUEL
        LegacyDockAlign.align(vm, planets, fsm, fAlice, mainPlanetId);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, mainPlanetId, 168, type(uint256).max);
        ShipRepair.RepairQuote memory qMain = repair.quoteRepair(fAlice, 0);
        assertEq(qMain.siliconCost, 20);
        assertEq(qMain.fuelBurn, 50e18);
        assertEq(qMain.bayFeeFuel, 0);

        // Outer Repair Bay (8折 = 80%): 20 * 0.8 = 16 Silicon, 50 * 0.8 = 40 FUEL
        vm.startPrank(alice);
        docking.undock(fAlice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, outerBayPlanetId);
        docking.dockAtPlanet(fAlice, outerBayPlanetId, 168, type(uint256).max);
        vm.stopPrank();
        ShipRepair.RepairQuote memory qOuter = repair.quoteRepair(fAlice, 0);
        assertEq(qOuter.siliconCost, 16);
        assertEq(qOuter.fuelBurn, 40e18);
        assertEq(qOuter.bayFeeFuel, 2e18); // 5% Lv.1 bay fee on 40 FUEL

        // Adversarial: non-owner cannot change repair unit costs; invalid discount reverts
        vm.prank(stranger);
        vm.expectRevert();
        repair.setRepairUnitCosts(3, 6e18, 7_500);

        vm.expectRevert(abi.encodeWithSelector(ShipRepair.InvalidRepairDiscountBps.selector, 0));
        repair.setRepairUnitCosts(2, 5e18, 0);

        vm.expectRevert(abi.encodeWithSelector(ShipRepair.InvalidRepairDiscountBps.selector, 10_001));
        repair.setRepairUnitCosts(2, 5e18, 10_001);

        // Owner updates unit costs -> quote updates dynamically
        repair.setRepairUnitCosts(4, 10e18, 5_000);
        ShipRepair.RepairQuote memory qCustom = repair.quoteRepair(fAlice, 0);
        assertEq(qCustom.siliconCost, 20); // 10 * 4 * 50%
        assertEq(qCustom.fuelBurn, 50e18); // 10 * 10 * 50%
    }
}
