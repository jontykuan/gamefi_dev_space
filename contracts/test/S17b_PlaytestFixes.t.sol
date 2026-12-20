// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract S17bPlaytestFixesTest is Test {
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    GameConfig config;
    PioneerShipNFT pioneer;
    ShipHullRegistry hulls;
    ShipModuleManager modules;
    PlanetNFT planets;
    PlanetInfra infra;
    PlanetDocking docking;
    MainPlanetPool pool;
    RecipeEngine recipeEngine;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        config = new GameConfig();
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        hulls = new ShipHullRegistry();
        modules = new ShipModuleManager(address(fsm), address(ledger), address(hulls), address(fuel), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        docking = new PlanetDocking(address(fsm), 20);
        pool = new MainPlanetPool(address(pioneer), address(fsm), address(fuel), address(ledger), address(config));
        recipeEngine = new RecipeEngine(address(fsm), address(ledger), address(fuel), address(tokens), address(config));

        pioneer.setCargoLedger(address(ledger));
        ledger.setFuelToken(address(fuel));
        ledger.setGameConfig(address(config));
        ledger.setAuthorizedModule(address(pioneer), true);
        ledger.setAuthorizedModule(address(pool), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(modules), true);
        ledger.setAuthorizedModule(address(recipeEngine), true);

        fsm.setAuthorizedModule(address(pioneer), true);
        fsm.setAuthorizedModule(address(pool), true);
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(modules), true);
        fsm.setAuthorizedModule(address(recipeEngine), true);
        fsm.setMainPlanetPool(address(pool));
        fsm.setPlanetDocking(address(docking));

        modules.setPlanets(address(planets));
        modules.setPlanetDocking(address(docking));

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setPlanetInfra(address(infra));
        docking.setFuelToken(address(fuel));
        docking.setResourceTokens(address(tokens));

        pool.setPlanetDocking(address(docking));
        pool.setBoundOutputEnabled(true);
        pool.setTriSplitBoundEnabled(true);

        fuel.setMinter(address(pool), true);
        fuel.setMinter(address(pioneer), true);
        fuel.setMinter(address(docking), true);
        fuel.setMinter(address(recipeEngine), true);

        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(recipeEngine), true);
        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(modules), true);

        planets.mintPlanet(address(0xD00D), 0, 1, 129_600, 3); // planet #1 = Main Planet
        planets.mintPlanet(bob, 1, 1, 50_000, 3); // planet #2 = Outer Planet
    }

    function test_NewbieMainPoolClaim_CanUnloadBoundAndCraft() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fId) = pioneer.mintPioneerShip(0, keccak256("p1"));
        LegacyDockAlign.align(vm, planets, fsm, fId, 1);
        docking.dockAtPlanet(fId, 1, 1, 1e18);
        pool.startMining(fId);
        vm.stopPrank();

        vm.warp(block.timestamp + 2 hours);

        vm.startPrank(alice);
        (uint256 fOut, uint256 silOut, uint256 cryOut) = pool.claimTriSplitReward();
        assertGt(fOut, 0);
        assertGt(silOut, 0);
        assertGt(cryOut, 0);

        // Newbie orbit outputs into boundBalance (fleetCargo == 0)
        assertEq(ledger.getFleetCargo(fId, 1), 0);
        assertEq(ledger.getBoundBalance(alice, 1), silOut);
        assertEq(ledger.getBoundBalance(alice, 2), cryOut);

        // S-20: unloadCargo strictly rejects bound minerals (no laundering to ERC-1155)
        vm.expectRevert(
            abi.encodeWithSelector(ICargoLedger.InsufficientFleetCargo.selector, fId, uint16(1), uint256(0), silOut)
        );
        ledger.unloadCargo(fId, 1, 1, silOut);

        // Craft REC-01 (Axis X from 1 bound Crystal) works directly via RecipeEngine.craft() -> bound output
        (uint256 crafted, bool outputBound) = recipeEngine.craft(1, fId, 1, false);
        assertEq(crafted, 100);
        assertTrue(outputBound);
        assertEq(ledger.getBoundBalance(alice, recipeEngine.AXIS_X()), pioneer.STARTER_AXIS_GRANT() + 100);
        vm.stopPrank();
    }

    function test_AbandonFleet_FSM_ReleasesBerthNoLeak() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fId) = pioneer.mintPioneerShip(0, keccak256("p-fsm"));
        LegacyDockAlign.align(vm, planets, fsm, fId, 1);
        docking.dockAtPlanet(fId, 1, 1, 1e18);
        assertEq(docking.getDockedFleets(1).length, 1);

        fsm.abandonFleet(fId);
        vm.stopPrank();

        assertEq(docking.getDockedFleets(1).length, 0, "berth must be released on FSM abandonFleet");
        assertEq(fsm.getFleetInfo(fId).dockedPlanetId, 0);
        // Idempotent cleanup call succeeds cleanly
        docking.releaseDerelictBerth(fId);
    }

    function test_AbandonFleet_ShipModuleManager_ReleasesBerthNoLeak() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fId) = pioneer.mintPioneerShip(0, keccak256("p-smm"));
        LegacyDockAlign.align(vm, planets, fsm, fId, 1);
        docking.dockAtPlanet(fId, 1, 1, 1e18);
        assertEq(docking.getDockedFleets(1).length, 1);

        modules.abandonFleet(fId);
        vm.stopPrank();

        assertEq(docking.getDockedFleets(1).length, 0, "berth must be released on ShipModuleManager abandonFleet");
        assertEq(fsm.getFleetInfo(fId).dockedPlanetId, 0);
    }

    function test_AbandonAndResetAccount_ReleasesAnyLeakedDerelictBerth() public {
        // Simulate legacy/unhooked abandon leaving a berth leaked on PlanetDocking
        fsm.setPlanetDocking(address(0));

        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fId) = pioneer.mintPioneerShip(0, keccak256("p-reset"));
        LegacyDockAlign.align(vm, planets, fsm, fId, 1);
        docking.dockAtPlanet(fId, 1, 1, 1e18);
        assertEq(docking.getDockedFleets(1).length, 1);

        fsm.abandonFleet(fId);
        // Berth was leaked because FSM hook was unset
        assertEq(docking.getDockedFleets(1).length, 1);

        // MainPlanetPool.abandonAndResetAccount releases leaked derelict berths
        pool.abandonAndResetAccount();
        vm.stopPrank();

        assertEq(docking.getDockedFleets(1).length, 0, "abandonAndResetAccount must release derelict berths");
    }

    function test_ReleaseDerelictBerth_RevertsForActiveFleet() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fId) = pioneer.mintPioneerShip(0, keccak256("p-active"));
        LegacyDockAlign.align(vm, planets, fsm, fId, 1);
        docking.dockAtPlanet(fId, 1, 1, 1e18);
        vm.stopPrank();

        vm.prank(bob);
        vm.expectRevert();
        docking.releaseDerelictBerth(fId);
        assertEq(docking.getDockedFleets(1).length, 1);
    }
}
