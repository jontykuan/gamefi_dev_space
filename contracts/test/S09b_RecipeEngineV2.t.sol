// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";

contract S09bRecipeEngineV2Test is Test {
    FleetStateMachine fsm;
    CargoLedger ledger;
    FuelToken fuel;
    DirectionTokens tokens;
    PlanetNFT planets;
    PlanetInfra infra;
    FacilityRegistry fac;
    RecipeEngine engine;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    uint256 mainPlanetId;
    uint256 outerCentrifugePlanet;
    uint256 fleetId;

    function setUp() public {
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        fac = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        engine = new RecipeEngine(address(fsm), address(ledger), address(fuel), address(tokens), address(infra));

        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(engine), true);
        ledger.setAuthorizedModule(address(this), true);
        fuel.setMinter(address(engine), true);
        fuel.setMinter(address(ledger), true);
        tokens.setOperator(address(engine), true);
        tokens.setOperator(address(ledger), true);
        fsm.setAuthorizedModule(address(engine), true);
        engine.setFacilityRegistry(address(fac));

        mainPlanetId = planets.mintPlanet(address(0xD00D), 0, 1, 100_000, 3);
        outerCentrifugePlanet = planets.mintPlanet(alice, 1, 3, 100_000, 3); // resourceId 3 = Subspace Essence
        vm.prank(alice);
        infra.setInfraLevel(outerCentrifugePlanet, 2);

        fleetId = fsm.createFleet(alice, 0, keccak256("f1"));
        fsm.setDockedPlanet(fleetId, mainPlanetId);
    }

    function test_S09b_Rec01To03ZeroFuelAndParameterizedUnifiedRate() public {
        // Zero FUEL in alice's wallet; only 3 Resonance Crystal (ID 2)
        tokens.mint(alice, 2, 3);
        assertEq(fuel.balanceOf(alice), 0);

        vm.startPrank(alice);
        (uint256 outX, bool boundX) = engine.craft(engine.REC_AXIS_X(), fleetId, 1, false);
        (uint256 outY, bool boundY) = engine.craft(engine.REC_AXIS_Y(), fleetId, 1, false);
        (uint256 outZ, bool boundZ) = engine.craft(engine.REC_AXIS_Z(), fleetId, 1, false);
        vm.stopPrank();

        assertEq(outX, 100);
        assertEq(outY, 100);
        assertEq(outZ, 100);
        assertFalse(boundX);
        assertFalse(boundY);
        assertFalse(boundZ);
        assertEq(tokens.balanceOf(alice, engine.AXIS_X()), 100);
        assertEq(tokens.balanceOf(alice, engine.AXIS_Y()), 100);
        assertEq(tokens.balanceOf(alice, engine.AXIS_Z()), 100);

        // Owner updates unified axis rate to 150 -> all three REC-01..03 update together
        engine.setAxisRefineOutputPerCrystal(150);
        assertEq(engine.getRecipe(engine.REC_AXIS_X()).outputAmount, 150);
        assertEq(engine.getRecipe(engine.REC_AXIS_Y()).outputAmount, 150);
        assertEq(engine.getRecipe(engine.REC_AXIS_Z()).outputAmount, 150);

        // Adversarial: non-owner cannot mutate rate, zero rate reverts
        vm.prank(bob);
        vm.expectRevert();
        engine.setAxisRefineOutputPerCrystal(500);

        vm.expectRevert(RecipeEngine.InvalidAxisRefineRate.selector);
        engine.setAxisRefineOutputPerCrystal(0);
    }

    function test_S09b_Rec04RequiresCentrifugeAndBurnsCeil15PercentSilicon() public {
        tokens.mint(alice, 3, 20); // 20 Subspace Essence
        tokens.mint(alice, 1, 10); // 10 Silicon Iron

        // Adversarial: docked at mainPlanetId without EXT_SUBSPACE -> reverts CentrifugeFacilityRequired
        uint16 rec04 = engine.REC_ESSENCE_TO_FUEL();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(RecipeEngine.CentrifugeFacilityRequired.selector, mainPlanetId));
        engine.craft(rec04, fleetId, 1, false);

        // Move to outerCentrifugePlanet BEFORE building centrifuge -> still reverts
        fsm.setDockedPlanet(fleetId, outerCentrifugePlanet);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(RecipeEngine.CentrifugeFacilityRequired.selector, outerCentrifugePlanet)
        );
        engine.craft(rec04, fleetId, 1, false);

        // Build EXT_SUBSPACE (type 3, Neutron Centrifuge) on outerCentrifugePlanet
        uint8 extSub = fac.EXT_SUBSPACE();
        vm.prank(alice);
        fac.buildExtractor(outerCentrifugePlanet, extSub, 1);
        assertTrue(engine.hasActiveCentrifuge(outerCentrifugePlanet));

        // Check ceil(batches * 15 / 100):
        // batches=1 => ceil(0.15) = 1 Silicon
        // batches=7 => ceil(1.05) = 2 Silicon
        // batches=20 => ceil(3.00) = 3 Silicon
        assertEq(engine.computeRec04SiliconFee(1), 1);
        assertEq(engine.computeRec04SiliconFee(7), 2);
        assertEq(engine.computeRec04SiliconFee(20), 3);

        uint256 silBefore = tokens.balanceOf(alice, 1);
        vm.prank(alice);
        (uint256 fuelOut, bool outBound) = engine.craft(rec04, fleetId, 7, false);
        assertEq(fuelOut, 70e18);
        assertFalse(outBound);
        assertEq(fuel.balanceOf(alice), 70e18);
        assertEq(silBefore - tokens.balanceOf(alice, 1), 2); // ceil(7 * 15 / 100) = 2

        // Adversarial: insufficient Silicon Iron reverts
        tokens.burn(alice, 1, tokens.balanceOf(alice, 1)); // drain silicon to 0
        vm.prank(alice);
        vm.expectRevert();
        engine.craft(rec04, fleetId, 1, false);
    }

    function test_S09b_BoundInheritanceCancelledOutputAlwaysTradable() public {
        // Credit bound Resonance Crystal & bound FUEL (e.g. from starter pack)
        ledger.creditBound(alice, 2, 1);
        ledger.creditBound(alice, 1, 3);
        ledger.creditBound(alice, 0, 2e18);

        // Craft REC-05 (Hex Steel = 3 Silicon + 1 Crystal + 2 FUEL) entirely from bound balance
        uint16 rec05 = engine.REC_HEX_STEEL();
        vm.prank(alice);
        (uint256 hexOut, bool outBound) = engine.craft(rec05, fleetId, 1, false);
        assertEq(hexOut, 1);
        assertTrue(outBound);
        // S-20: boolean bound contamination -> output enters boundBalance, NOT tradable ERC-1155
        assertEq(ledger.getBoundBalance(alice, engine.RES_HEX_STEEL()), 1);
        assertEq(tokens.balanceOf(alice, engine.RES_HEX_STEEL()), 0);
    }
}
