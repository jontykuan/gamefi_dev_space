// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";

/// @notice R-05 RecipeEngine unit & adversarial tests (v5.8).
contract RecipeEngineTest is Test {
    GameConfig public config;
    ResourceRegistry public resources;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetInfra public infra;
    PlanetDocking public docking;
    RecipeEngine public engine;

    address public alice = address(0xA11CE);

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        resources = new ResourceRegistry();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        docking = new PlanetDocking(address(fsm), 8);
        engine = new RecipeEngine(address(fsm), address(ledger), address(fuel), address(tokens), address(infra));

        ledger.setGameConfig(address(config));
        ledger.setFuelToken(address(fuel));
        ledger.setResourceRegistry(address(resources));
        ledger.setAuthorizedModule(address(this), true);
        ledger.setAuthorizedModule(address(engine), true);

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(engine), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));

        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(engine), true);
        fuel.setMinter(address(engine), true);
    }

    function testR05_DockedGuardZeroInputOutputRegistrationAndRec08OuterInfraGate() public {
        assertEq(engine.getRegisteredRecipeIds().length, 8);

        // Zero-input / zero-output registration reverts
        uint16[] memory emptyIds = new uint16[](0);
        uint256[] memory emptyAmts = new uint256[](0);
        vm.expectRevert(RecipeEngine.EmptyRecipeInputs.selector);
        engine.registerRecipe(99, "BAD", emptyIds, emptyAmts, 1, 1, true, false, 0);

        uint16[] memory oneId = new uint16[](1);
        uint256[] memory oneAmt = new uint256[](1);
        oneId[0] = 1;
        oneAmt[0] = 1;
        vm.expectRevert(RecipeEngine.InvalidRecipeOutput.selector);
        engine.registerRecipe(99, "BAD_OUT", oneId, oneAmt, 2, 0, true, false, 0);

        uint256 pMain = planets.mintPlanet(alice, 0, 1, 100_000, 3); // planetId = 1 (main)
        uint256 pOuter = planets.mintPlanet(alice, 2, 7, 50_000, 3); // planetId = 2 (outer)
        uint256 f1 = fsm.createFleet(alice, 0, keccak256("f1"));

        fuel.mint(alice, 500e18);
        tokens.mint(alice, 2, 100); // Crystal
        tokens.mint(alice, 4, 100); // Hex Steel
        tokens.mint(alice, 5, 50); // Baryon Core
        tokens.mint(alice, 7, 50); // Supercond Cluster

        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);

        // Undocked craft reverts FleetMustBeDocked
        vm.expectRevert(abi.encodeWithSelector(RecipeEngine.FleetMustBeDocked.selector, f1));
        engine.craft(1, f1, 1, false);

        // Dock at Main Planet (ID 1): REC-08 (Radar Module) MUST revert RecipeForbiddenOnMainPlanet
        LegacyDockAlign.align(vm, planets, fsm, f1, pMain);
        docking.dockAtPlanet(f1, pMain, 168, type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(RecipeEngine.RecipeForbiddenOnMainPlanet.selector, 8, pMain));
        engine.craft(8, f1, 1, false);

        // Move to outer planet with Infra Lv.1 -> REC-08 MUST revert InsufficientInfraForRecipe
        docking.undock(f1);
        infra.setInfraLevel(pOuter, 1);
        LegacyDockAlign.align(vm, planets, fsm, f1, pOuter);
        docking.dockAtPlanet(f1, pOuter, 168, type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(RecipeEngine.InsufficientInfraForRecipe.selector, 8, pOuter, 1, 2));
        engine.craft(8, f1, 1, false);

        // Upgrade outer planet to Infra Lv.2 -> REC-08 succeeds (consumes 20 Hex + 10 Supercond + 5 Baryon + 50 FUEL)
        infra.setInfraLevel(pOuter, 2);
        (uint256 outAmt, bool outBound) = engine.craft(8, f1, 1, false);
        assertEq(outAmt, 1);
        assertFalse(outBound);
        assertEq(tokens.balanceOf(alice, engine.ITEM_RADAR_MODULE()), 1);
        assertEq(tokens.balanceOf(alice, 7), 40);
        assertEq(tokens.balanceOf(alice, 5), 45);
        vm.stopPrank();
    }

    function testR05_BoundInheritanceZeroDeadlockStarterAndAetheriumRecipe() public {
        uint256 pMain = planets.mintPlanet(alice, 0, 1, 100_000, 3);
        uint256 f1 = fsm.createFleet(alice, 0, keccak256("starter"));

        // Main-planet starter has ONLY bound Resonance Crystal (6) + bound FUEL (10e18), 0 unbound
        ledger.creditBound(alice, 2, 6);
        ledger.creditBound(alice, 0, 10e18);

        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, f1, pMain);
        docking.dockAtPlanet(f1, pMain, 168, type(uint256).max);

        // S-20: REC-01 from bound Crystal -> 600 bound AXIS_X (boolean contamination)
        (uint256 axisOut, bool axisBound) = engine.craft(1, f1, 6, false);
        assertEq(axisOut, 600);
        assertTrue(axisBound);
        assertEq(ledger.getBoundBalance(alice, engine.AXIS_X()), 600);
        assertEq(tokens.balanceOf(alice, engine.AXIS_X()), 0);

        // Mixed input (bound FUEL + unbound Crystal + unbound Essence) for REC-06 (Aetherium Crystal = 4+4+4)
        // S-20: boolean contamination -> output is bound, bound FUEL spent first (10 - 4 = 6 left)
        vm.stopPrank();
        tokens.mint(alice, 2, 4);
        tokens.mint(alice, 3, 4);
        vm.prank(alice);
        (uint256 aethOut, bool aethBound) = engine.craft(6, f1, 1, false);
        assertEq(aethOut, 1);
        assertTrue(aethBound);
        assertEq(ledger.getBoundBalance(alice, 6), 1);
        assertEq(tokens.balanceOf(alice, 6), 0);
        assertEq(ledger.getBoundBalance(alice, 0), 6e18); // 10 - 4 = 6 bound FUEL left
    }

    function testR05_CargoOverflowAndSeventeenthSlotAtomicRevert() public {
        uint256 pMain = planets.mintPlanet(alice, 0, 1, 100_000, 3);
        uint256 f1 = fsm.createFleet(alice, 0, keccak256("cargo_test"));

        // Unbound inputs for REC-06 (ID 6, unitWeight = 10)
        fuel.mint(alice, 1_000e18);
        tokens.mint(alice, 2, 500);
        tokens.mint(alice, 3, 500);

        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, f1, pMain);
        docking.dockAtPlanet(f1, pMain, 168, type(uint256).max);

        // 101 batches of ID 6 (weight 10 each = 1,010 > 1,000 cap) -> atomic revert (inputs NOT burned!)
        uint256 crysBefore = tokens.balanceOf(alice, 2);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoCapacityExceeded.selector, f1, 0, 1_010, 1_000));
        engine.craft(6, f1, 101, true);
        assertEq(tokens.balanceOf(alice, 2), crysBefore);
        vm.stopPrank();

        // Fill 16 distinct lootable slots (IDs 1..16 excluding 4, plus 17 -> 16 slots without ID 4)
        for (uint16 rid = 1; rid <= 17; ++rid) {
            if (rid == 4) continue;
            ledger.creditFleetCargo(f1, rid, 1);
        }
        tokens.mint(alice, 1, 10);

        // Crafting REC-05 (Hex Steel = ID 4) into full 16-slot cargo reverts CargoSlotLimitExceeded atomically
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoSlotLimitExceeded.selector, f1, 4));
        engine.craft(5, f1, 1, true);
    }
}
