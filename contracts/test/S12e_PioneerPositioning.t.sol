// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract S12e_PioneerPositioningTest is Test {
    ShipHullRegistry hulls;
    FleetStateMachine fsm;
    FleetRoster roster;
    GameConfig config;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PlanetNFT planets;
    PlanetInfra infra;
    FacilityRegistry facilities;
    PlanetDocking docking;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    uint256 planetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        hulls = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        docking = new PlanetDocking(address(fsm), 8);

        fsm.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(docking), true);
        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(ledger), true);
        facilities.setGameConfig(address(config));
        facilities.setAuthorizedVeinConsumer(address(docking), true);
        docking.setPlanets(address(planets));
        docking.setPlanetInfra(address(infra));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setResourceTokens(address(tokens));
        docking.setFacilityRegistry(address(facilities));
        docking.setFleetRoster(address(roster));

        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        planetId = planets.mintPlanet(makeAddr("owner"), 2, 1, 10_000, 2);
    }

    function test_S12e_PioneerCargoSlotsAndMiningEfficiencyBelowMassProducedWhileExemptionsIntact() public {
        // 1. Cargo strictly below ALL mass-produced T1 warships (400 < 600, 800, 1600)
        assertLt(hulls.getCargoCapacity(0), hulls.getCargoCapacity(101));
        assertLt(hulls.getCargoCapacity(0), hulls.getCargoCapacity(201));
        assertLt(hulls.getCargoCapacity(0), hulls.getCargoCapacity(301));

        // 2. Harvest slot allowance & mining efficiency strictly below mass-produced ships
        assertLt(hulls.getHarvestSlotAllowance(0), hulls.getHarvestSlotAllowance(101));
        assertLt(hulls.getMiningEfficiencyBps(0), hulls.getMiningEfficiencyBps(101));
        assertEq(hulls.getMiningEfficiencyBps(0), 5_000);
        assertEq(hulls.getMiningEfficiencyBps(101), 10_000);

        // 3. Pioneer exemptions remain 100% intact (soulbound + durability wear & forced-scrap exempt)
        assertTrue(hulls.isSoulboundHull(0));
        uint256 fPioneer = fsm.createFleet(alice, 2, keccak256("pioneer_f"));
        uint256 fWarship = fsm.createFleet(bob, 2, keccak256("warship_f"));

        roster.appendShipUnit(fPioneer, 0, hulls.toCombatUnit(0));
        roster.appendShipUnit(fWarship, 101, hulls.toCombatUnit(101));

        // Wear test: Pioneer exempt, Warship takes wear
        roster.applyMiningDurabilityWear(fPioneer, 10 hours);
        roster.applyMiningDurabilityWear(fWarship, 10 hours);
        (CombatMath.ShipUnit memory pu,) = roster.getShipUnitAndHull(fPioneer, 0);
        (CombatMath.ShipUnit memory wu,) = roster.getShipUnitAndHull(fWarship, 0);
        assertEq(pu.hp, pu.maxHp);
        assertLt(wu.hp, wu.maxHp);

        // 4. Docked harvest efficiency: Pioneer fleet yields 50% of identical-duration Warship fleet
        assertEq(docking.getFleetHarvestEfficiencyBps(fPioneer), 5_000);
        assertEq(docking.getFleetHarvestEfficiencyBps(fWarship), 10_000);

        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fPioneer, planetId);
        docking.dockAtPlanet(fPioneer, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fPioneer);
        vm.stopPrank();
        vm.startPrank(bob);
        LegacyDockAlign.align(vm, planets, fsm, fWarship, planetId);
        docking.dockAtPlanet(fWarship, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fWarship);
        vm.stopPrank();

        vm.warp(block.timestamp + 10 hours);
        (uint256 pioneerPending,) = docking.pendingDockedHarvest(fPioneer);
        (uint256 warshipPending,) = docking.pendingDockedHarvest(fWarship);
        assertGt(warshipPending, 0);
        assertEq(pioneerPending, warshipPending / 2);
    }
}
