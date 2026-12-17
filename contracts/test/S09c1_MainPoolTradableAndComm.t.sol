// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";

contract S09c1MainPoolTradableAndCommTest is Test {
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    GameConfig config;
    PioneerShipNFT pioneer;
    PlanetNFT planets;
    PlanetInfra infra;
    FacilityRegistry fac;
    MainPlanetPool pool;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        config = new GameConfig();
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        fac = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        pool = new MainPlanetPool(address(pioneer), address(fsm), address(fuel), address(ledger), address(config));

        infra.setGameConfig(address(config));
        infra.setFacilityRegistry(address(fac));
        infra.setMainPlanetCommFloor(1, 2);

        pioneer.setCargoLedger(address(ledger));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(pioneer), true);
        ledger.setAuthorizedModule(address(pool), true);
        fsm.setAuthorizedModule(address(pioneer), true);
        fsm.setAuthorizedModule(address(pool), true);
        fsm.setMainPlanetPool(address(pool));
        fuel.setMinter(address(pool), true);
        fuel.setMinter(address(pioneer), true);

        pool.setTriSplitBoundEnabled(true);
        planets.mintPlanet(address(0xD00D), 0, 1, 129_600, 3); // planet #1 = Main Planet
        planets.mintPlanet(alice, 1, 1, 50_000, 3); // planet #2 = Outer Planet
    }

    function test_S09c1_MainPoolOutputsTradableFuelAndFleetCargoMinerals() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fId) = pioneer.mintPioneerShip(0, keccak256("p1"));
        vm.stopPrank();
        fsm.setDockedPlanet(fId, 1);

        pool.setNewbieOrbitEnabled(false);
        vm.prank(alice);
        pool.startMining(fId);

        vm.warp(block.timestamp + 2 hours);
        uint256 boundFuelBefore = ledger.getBoundBalance(alice, 0);
        uint256 tradFuelBefore = fuel.balanceOf(alice);

        vm.prank(alice);
        (uint256 fOut, uint256 silOut, uint256 cryOut) = pool.claimTriSplitReward();

        assertGt(fOut, 0);
        assertGt(silOut, 0);
        assertGt(cryOut, 0);
        // S-09c: outputs are TRADABLE, NOT bound!
        assertEq(ledger.getBoundBalance(alice, 0), boundFuelBefore);
        assertEq(ledger.getBoundBalance(alice, 1), 0);
        assertEq(ledger.getBoundBalance(alice, 2), 0);
        assertEq(fuel.balanceOf(alice) - tradFuelBefore, fOut);
        assertEq(ledger.getFleetCargo(fId, 1), silOut);
        assertEq(ledger.getFleetCargo(fId, 2), cryOut);
    }

    function test_S09c1_MainPlanetInitialTwoCommRelaysFixedEvenWithZeroBuilt() public {
        // FacilityRegistry has 0 built comm relays on planet #1
        assertEq(fac.activeCommCount(1), 0);
        // PlanetInfra fixes Main Planet #1 initial comm floor to 2
        (uint8 commCount, uint256 commRadius, uint256 dailyQuota, bool stdUnlocked, bool rareUnlocked) =
            infra.getCommTierCapabilities(1);
        assertEq(commCount, 2);
        assertEq(commRadius, 500);
        assertEq(dailyQuota, 5_000);
        assertTrue(stdUnlocked);
        assertFalse(rareUnlocked);

        // Outer planet #2 with 0 built comm relays still has 0
        (uint8 outerComm, uint256 outerRad, uint256 outerQuota, bool outerStd,) = infra.getCommTierCapabilities(2);
        assertEq(outerComm, 0);
        assertEq(outerRad, 50);
        assertEq(outerQuota, 0);
        assertFalse(outerStd);

        // Adversarial: non-owner cannot mutate mainPlanetCommFloor
        vm.prank(bob);
        vm.expectRevert();
        infra.setMainPlanetCommFloor(1, 3);
    }
}
