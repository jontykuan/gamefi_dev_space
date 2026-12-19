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
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract MockBayLevelProvider is IRepairBayProvider {
    mapping(uint256 => uint8) public levels;

    function setLevel(uint256 planetId, uint8 lv) external {
        levels[planetId] = lv;
    }

    function hasRepairBay(uint256 planetId) external view override returns (bool) {
        return levels[planetId] > 0;
    }

    function getRepairBayLevel(uint256 planetId) external view override returns (uint8) {
        return levels[planetId];
    }
}

contract ShipRepairTest is Test {
    GameConfig public config;
    ResourceRegistry public resourceRegistry;
    ShipHullRegistry public hullRegistry;
    FleetStateMachine public fsm;
    FleetRoster public roster;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetDocking public docking;
    MockBayLevelProvider public bayProvider;
    ShipRepair public repair;

    address public alice = address(0xA11CE);
    address public planetOwner = address(0xCAFE);

    uint256 public mainPlanetId;
    uint256 public pLv1;
    uint256 public pLv2;
    uint256 public pLv3;
    uint256 public pNoBay;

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
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 8);
        bayProvider = new MockBayLevelProvider();
        repair = new ShipRepair(address(fsm), address(roster), address(ledger), address(fuel), address(planets));

        ledger.setGameConfig(address(config));
        ledger.setResourceRegistry(address(resourceRegistry));
        ledger.setShipHullRegistry(address(hullRegistry));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(repair), true);
        ledger.setAuthorizedModule(address(docking), true);

        roster.setGameConfig(address(config));
        roster.setShipHullRegistry(address(hullRegistry));
        roster.setAuthorizedModule(address(repair), true);

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(repair), true);
        tokens.setOperator(address(ledger), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));

        repair.setRepairBayProvider(address(bayProvider));

        mainPlanetId = planets.mintPlanet(planetOwner, 0, 1, 100_000, 3); // ID 1
        pLv1 = planets.mintPlanet(planetOwner, 2, 1, 50_000, 1);
        pLv2 = planets.mintPlanet(planetOwner, 3, 1, 50_000, 2);
        pLv3 = planets.mintPlanet(planetOwner, 4, 1, 50_000, 3);
        pNoBay = planets.mintPlanet(planetOwner, 5, 1, 50_000, 1);

        bayProvider.setLevel(pLv1, 1);
        bayProvider.setLevel(pLv2, 2);
        bayProvider.setLevel(pLv3, 3);
    }

    function testR07_MainPlanetFreeLv1CrippledPioneerExemptFromAetheriumAndTierDiscounts() public {
        uint256 fAlice = fsm.createFleet(alice, 0, keccak256("repair_fleet"));

        // Append Pioneer (0, maxHp 100) + Assault (101, maxHp 120)
        CombatMath.ShipUnit memory pioneerUnit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Civilian, hp: 10, maxHp: 100, attack: 10, shield: 10
        });
        CombatMath.ShipUnit memory assaultUnit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault, hp: 20, maxHp: 120, attack: 40, shield: 20
        });
        roster.appendShipUnit(fAlice, 0, pioneerUnit);
        roster.appendShipUnit(fAlice, 101, assaultUnit);

        // Dock at Main Planet (ID 1): free Lv.1 bay (0% fee, 100% material)
        LegacyDockAlign.align(vm, planets, fsm, fAlice, mainPlanetId);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, mainPlanetId, 168, type(uint256).max);

        // Pioneer crippled (10/100 <= 20%): exempt from ID 6 Aetherium!
        ShipRepair.RepairQuote memory qPioneer = repair.quoteRepair(fAlice, 0);
        assertEq(qPioneer.bayLevel, 1);
        assertTrue(qPioneer.isCrippled);
        assertEq(qPioneer.bayFeeBps, 0);
        assertEq(qPioneer.bayFeeFuel, 0);
        assertEq(qPioneer.materialCostBps, 10_000);
        assertEq(qPioneer.fuelBurn, 450e18); // 90 missing * 5 FUEL
        assertEq(qPioneer.siliconCost, 180); // 90 missing * 2 Silicon
        assertEq(qPioneer.hexSteelCost, 0);
        assertEq(qPioneer.aetheriumCost, 0);

        // Fund Alice with bound FUEL + Silicon (zero Aetherium!)
        ledger.creditBound(alice, 0, 450e18);
        ledger.creditBound(alice, 1, 180);

        vm.prank(alice);
        repair.repairShip(fAlice, 0);

        (CombatMath.ShipUnit memory pAfter,) = roster.getShipUnitAndHull(fAlice, 0);
        assertEq(pAfter.hp, 100);
        assertFalse(roster.isShipCrippled(fAlice, 0));

        // Assault crippled (20/120 <= 20%) at Outer Lv.2 (10% fee, 85% materials) & Lv.3 (15% fee, 75% materials)
        vm.startPrank(alice);
        docking.undock(fAlice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, pLv2);
        docking.dockAtPlanet(fAlice, pLv2, 168, type(uint256).max);
        vm.stopPrank();

        ShipRepair.RepairQuote memory qLv2 = repair.quoteRepair(fAlice, 1);
        assertEq(qLv2.bayLevel, 2);
        assertEq(qLv2.bayFeeBps, 1_000); // 10%
        assertEq(qLv2.fuelBurn, 400e18); // 100 missing * 5 FUEL * 80%
        assertEq(qLv2.bayFeeFuel, 40e18); // 10% of 400e18
        assertEq(qLv2.materialCostBps, 8_000); // 80% (8折)
        assertEq(qLv2.siliconCost, 160); // 100 missing * 2 Silicon * 80%
        assertEq(qLv2.hexSteelCost, 0);
        assertEq(qLv2.aetheriumCost, 0);

        vm.startPrank(alice);
        docking.undock(fAlice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, pLv3);
        docking.dockAtPlanet(fAlice, pLv3, 168, type(uint256).max);
        vm.stopPrank();

        ShipRepair.RepairQuote memory qLv3 = repair.quoteRepair(fAlice, 1);
        assertEq(qLv3.bayLevel, 3);
        assertEq(qLv3.bayFeeBps, 1_500); // 15%
        assertEq(qLv3.fuelBurn, 400e18);
        assertEq(qLv3.bayFeeFuel, 60e18); // 15% of 400e18
        assertEq(qLv3.materialCostBps, 8_000); // 80% (8折)
        assertEq(qLv3.siliconCost, 160);
        assertEq(qLv3.hexSteelCost, 0);
        assertEq(qLv3.aetheriumCost, 0);

        fuel.mint(alice, 500e18);
        tokens.mint(alice, 1, 160);

        uint256 ownerFuelBefore = fuel.balanceOf(planetOwner);
        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        fuel.approve(address(repair), type(uint256).max);
        repair.repairShip(fAlice, 1);
        vm.stopPrank();

        assertEq(fuel.balanceOf(planetOwner) - ownerFuelBefore, 60e18);
        (CombatMath.ShipUnit memory aAfter,) = roster.getShipUnitAndHull(fAlice, 1);
        assertEq(aAfter.hp, 120);
    }

    function testR07_LightDamageAndAdversarialGuardsUndockedFullHpInTransitNoBay() public {
        uint256 fAlice = fsm.createFleet(alice, 0, keccak256("guard_fleet"));
        CombatMath.ShipUnit memory unit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Shield, hp: 50, maxHp: 100, attack: 20, shield: 40
        });
        roster.appendShipUnit(fAlice, 201, unit);

        // 1. Undocked reverts FleetMustBeDocked
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ShipRepair.FleetMustBeDocked.selector, fAlice));
        repair.repairShip(fAlice, 0);

        // 2. InTransit reverts FleetInTransitCannotRepair
        fsm.transitionState(fAlice, IFleetState.FleetState.InTransit);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ShipRepair.FleetInTransitCannotRepair.selector, fAlice));
        repair.repairShip(fAlice, 0);
        fsm.transitionState(fAlice, IFleetState.FleetState.IdleExposed);

        // 3. Docked at planet WITHOUT repair bay reverts NoRepairBayOnPlanet
        LegacyDockAlign.align(vm, planets, fsm, fAlice, pNoBay);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, pNoBay, 168, type(uint256).max);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ShipRepair.NoRepairBayOnPlanet.selector, pNoBay));
        repair.repairShip(fAlice, 0);

        // 4. Docked at outer Lv.1 (5% fee, 100% materials) with 50% light damage (no ID6 needed)
        vm.startPrank(alice);
        docking.undock(fAlice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, pLv1);
        docking.dockAtPlanet(fAlice, pLv1, 168, type(uint256).max);
        vm.stopPrank();

        ShipRepair.RepairQuote memory qLight = repair.quoteRepair(fAlice, 0);
        assertFalse(qLight.isCrippled);
        assertEq(qLight.bayFeeBps, 500); // 5%
        assertEq(qLight.fuelBurn, 200e18); // 50 missing * 5 FUEL * 80%
        assertEq(qLight.bayFeeFuel, 10e18); // 5% of 200e18
        assertEq(qLight.siliconCost, 80); // 50 missing * 2 Silicon * 80%
        assertEq(qLight.hexSteelCost, 0);
        assertEq(qLight.aetheriumCost, 0);

        fuel.mint(alice, 250e18);
        tokens.mint(alice, 1, 80);
        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        fuel.approve(address(repair), type(uint256).max);
        repair.repairShip(fAlice, 0);

        // 5. Full HP reverts ShipAlreadyFullHp
        vm.expectRevert(abi.encodeWithSelector(ShipRepair.ShipAlreadyFullHp.selector, fAlice, 0));
        repair.repairShip(fAlice, 0);
        vm.stopPrank();
    }
}
