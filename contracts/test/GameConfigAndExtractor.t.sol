// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {Extractor} from "../src/world/Extractor.sol";

contract GameConfigAndExtractorTest is Test {
    GameConfig public cfg;
    FleetStateMachine public fsm;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    Extractor public extractor;

    address public alice = address(0xA11CE);

    function setUp() public {
        cfg = new GameConfig();
        fsm = new FleetStateMachine();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        extractor = new Extractor(address(planets), address(fsm), address(ledger));
        extractor.setGameConfig(address(cfg));
    }

    function test_GameConfigDefaultsAndGetConfig() public view {
        GameConfig.Config memory c = cfg.getConfig();
        assertEq(c.starterFuelGrant, 100e18);
        assertEq(c.pioneerMintCost, 20e18);
        assertEq(c.fleetBuildFuelCost, 150e18);
        assertEq(c.halfLifeBlocks, 1_296_000);
        assertEq(c.commRadius, 100);
        assertEq(c.dailyQuotas[0], 0);
        assertEq(c.dailyQuotas[1], 1_000);
        assertEq(c.dailyQuotas[2], 5_000);
        assertEq(c.dailyQuotas[3], 25_000);
        assertEq(c.fakeTradeCost, 10e18);
        assertEq(c.timeFactor, 6);
        assertEq(c.derelictIdleDays, 7);
        assertEq(cfg.derelictIdleSeconds(), 7 days);
        assertEq(c.extractorBaseRatePerHour, 10);
        assertEq(cfg.commRadiusForLevel(0), 50);
        assertEq(cfg.commRadiusForLevel(1), 100);
        assertEq(cfg.commRadiusForLevel(2), 500);
        assertEq(cfg.commRadiusForLevel(3), 1_200);
        assertEq(cfg.defaultCargoCapacity(), 1_000);
        assertEq(cfg.towCostFuel(), 50e18);
        assertEq(cfg.mainPoolBaseRatePerHour(), 18e18);
        assertEq(cfg.mainPoolTotalCapacity(), 10_000_000e18);
        assertEq(cfg.mainPoolRegenBps(), 1_000);
    }

    function test_NonAdminCannotModifyGameConfig() public {
        GameConfig.Config memory next = cfg.getConfig();
        next.fakeTradeCost = 1e18;

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        cfg.setConfig(next);
    }

    function test_CallerCannotSpecifyRatePerHourReverts() public {
        uint256 planetId = planets.mintPlanet(alice, 1, 1, 50_000, 2);

        vm.prank(alice);
        vm.expectRevert(Extractor.CallerCannotSpecifyRatePerHour.selector);
        extractor.installExtractor(planetId, 1, 999_999);
    }

    function test_ExtractorRateDerivedFromConfigAndPlanetScale() public {
        uint256 planetId = planets.mintPlanet(alice, 1, 1, 50_000, 3);

        vm.prank(alice);
        extractor.installExtractor(planetId, 2);

        (uint8 level, uint256 ratePerHour,,) = extractor.extractors(planetId);
        assertEq(level, 2);
        // baseRate (10) * level (2) * maxScale (3) = 60 (R-08)
        assertEq(ratePerHour, 60);
    }
}
