// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";

contract S12c_ShipyardThreeTiersTest is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    ShipHullRegistry hulls;
    FleetRoster roster;
    Shipyard shipyard;
    PlanetNFT planets;

    address alice = makeAddr("alice");
    uint256 planetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        hulls = new ShipHullRegistry();
        roster = new FleetRoster(address(fsm));
        shipyard = new Shipyard(address(fsm), address(hulls), address(roster), address(ledger), address(config));
        planets = new PlanetNFT();

        shipyard.setPlanets(address(planets));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(shipyard), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(this), true);

        planetId = planets.mintPlanet(alice, 2, 1, 1_000, 2);
        fuel.mint(alice, 20_000e18);
        tokens.mint(alice, 1, 5_000);
        tokens.mint(alice, 2, 5_000);
        tokens.mint(alice, 4, 5_000);
        vm.prank(alice);
        fuel.approve(address(ledger), type(uint256).max);
    }

    function test_S12c_ThreeTierDiscountsDeltaUpgradeAndRisingMaintenance() public {
        // Tier 1: low entry barrier (300 FUEL), 8% discount (within 5%-10%), 20 FUEL/day maintenance
        uint256 bal0 = fuel.balanceOf(alice);
        vm.prank(alice);
        shipyard.buildOrUpgradeProShipyard(planetId, 1);
        assertEq(bal0 - fuel.balanceOf(alice), 300e18);
        (uint256 f1,,,, bool p1) = shipyard.quoteEffectiveBuildCost(planetId, 101);
        assertTrue(p1);
        assertEq(f1, 138e18); // 150 * 92% = 138 FUEL (8% discount)

        // Maintenance at Lv.1 = 20 FUEL / day
        uint256 m1Before = fuel.balanceOf(alice);
        vm.prank(alice);
        shipyard.payProShipyardMaintenance(planetId, 1);
        assertEq(m1Before - fuel.balanceOf(alice), 20e18);

        // Upgrade Lv.1 -> Lv.2: pays ONLY delta (900 - 300 = 600 FUEL), 20% discount, 50 FUEL/day maintenance
        (uint256 d2Fuel, uint256 d2Sil, uint256 d2Hex, uint256 d2Cry) = shipyard.quoteProShipyardUpgradeCost(planetId, 2);
        assertEq(d2Fuel, 600e18);
        assertEq(d2Sil, 160);
        assertEq(d2Hex, 80);
        assertEq(d2Cry, 30);

        uint256 bal1 = fuel.balanceOf(alice);
        vm.prank(alice);
        shipyard.buildOrUpgradeProShipyard(planetId, 2);
        assertEq(bal1 - fuel.balanceOf(alice), 600e18);
        (uint256 f2,,,,) = shipyard.quoteEffectiveBuildCost(planetId, 101);
        assertEq(f2, 120e18); // 150 * 80% = 120 FUEL (20% discount)

        uint256 m2Before = fuel.balanceOf(alice);
        vm.prank(alice);
        shipyard.payProShipyardMaintenance(planetId, 1);
        assertEq(m2Before - fuel.balanceOf(alice), 50e18);

        // Upgrade Lv.2 -> Lv.3: pays ONLY delta (2000 - 900 = 1100 FUEL), 35% discount, 100 FUEL/day maintenance
        uint256 bal2 = fuel.balanceOf(alice);
        vm.prank(alice);
        shipyard.buildOrUpgradeProShipyard(planetId, 3);
        assertEq(bal2 - fuel.balanceOf(alice), 1_100e18);
        (uint256 f3,,,,) = shipyard.quoteEffectiveBuildCost(planetId, 101);
        assertEq(f3, 97.5e18); // 150 * 65% = 97.5 FUEL (35% discount — supersedes S-11g 35%, NO stacking)
        assertGt(f3, 63.375e18); // strictly not stacked 65% * 65% = 42.25%
        vm.expectRevert(abi.encodeWithSelector(Shipyard.InvalidProDiscountBps.selector, 3_501));
        shipyard.setProShipyardDiscountBps(3_501);
        (, uint256 playerRecFuel, uint256 ownerTaxFuel,,,) = shipyard.quoteDismantle(planetId, 101);
        assertLt(playerRecFuel + ownerTaxFuel, f3); // dismantle recovery strictly < Lv.3 effective build cost (zero arbitrage)

        // Total paid across Lv.1+Lv.2+Lv.3 == 300 + 600 + 1100 == 2,000 FUEL (exact parity with direct Lv.3)
        uint256 m3Before = fuel.balanceOf(alice);
        vm.prank(alice);
        shipyard.payProShipyardMaintenance(planetId, 1);
        assertEq(m3Before - fuel.balanceOf(alice), 100e18);

        // Downgrading or same-level upgrade reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.InvalidProShipyardTargetLevel.selector, 3, 2));
        shipyard.buildOrUpgradeProShipyard(planetId, 2);
    }
}
