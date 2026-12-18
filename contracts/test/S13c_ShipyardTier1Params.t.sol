// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {IRepairBayProvider} from "../src/interfaces/IRepairBayProvider.sol";

contract MockBayS13c is IRepairBayProvider {
    function hasRepairBay(uint256) external pure override returns (bool) {
        return true;
    }
    function getRepairBayLevel(uint256) external pure override returns (uint8) {
        return 1;
    }
}

/// @title S13c_ShipyardTier1ParamsTest
/// @notice Verifies S-13c parameterized Lv.1 Pro Shipyard thresholds, Lv.2 upper-bound guard,
///         non-owner guard, bound-first material deduction continuity, and automatic Lv.1->Lv.2 delta sync.
contract S13c_ShipyardTier1ParamsTest is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    ShipHullRegistry hulls;
    DirectionTokens tokens;
    FuelToken fuel;
    CargoLedger ledger;
    PlanetNFT planets;
    Shipyard shipyard;

    address alice = makeAddr("alice");
    uint256 planetId;

    function setUp() public {
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        hulls = new ShipHullRegistry();
        tokens = new DirectionTokens();
        fuel = new FuelToken();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        shipyard = new Shipyard(address(fsm), address(roster), address(hulls), address(ledger), address(tokens));

        shipyard.setRepairBayProvider(address(new MockBayS13c()));
        shipyard.setFuelToken(address(fuel));
        shipyard.setPlanets(address(planets));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(shipyard), true);
        ledger.setAuthorizedModule(address(this), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(this), true);

        planets.mintPlanet(makeAddr("treasury"), 1, 1, 1_000_000, 3);
        planetId = planets.mintPlanet(alice, 2, 1, 10_000, 2);

        // Give Alice bound FUEL + bound Silicon to verify existing bound-first deduction works with new Lv.1 params
        ledger.creditBound(alice, 0, 100e18); // 100 bound FUEL
        ledger.creditBound(alice, 1, 40);     // 40 bound Silicon
        fuel.mint(alice, 2_000e18);
        tokens.mint(alice, 1, 500);
        tokens.mint(alice, 2, 500);
        tokens.mint(alice, 4, 500);

        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        fuel.approve(address(shipyard), type(uint256).max);
        vm.stopPrank();
    }

    function test_S13c_ParameterizedTier1ThresholdsBoundFirstAndDeltaSync() public {
        // Non-owner cannot adjust Tier 1 costs
        vm.prank(alice);
        vm.expectRevert();
        shipyard.setProShipyardTier1Costs(180e18, 60, 20, 8, 12e18, 6);

        // Exceeding Tier 2 ceiling reverts InvalidProShipyardTier1Costs
        vm.expectRevert(Shipyard.InvalidProShipyardTier1Costs.selector);
        shipyard.setProShipyardTier1Costs(901e18, 60, 20, 8, 12e18, 6);

        // Owner updates Lv.1 threshold after simulation tuning
        shipyard.setProShipyardTier1Costs(180e18, 60, 20, 8, 12e18, 6);

        Shipyard.ProShipyardTierSpec memory spec1 = shipyard.getProShipyardTierSpec(1);
        assertEq(spec1.totalFuelCost, 180e18);
        assertEq(spec1.totalSiliconCost, 60);
        assertEq(spec1.totalHexSteelCost, 20);
        assertEq(spec1.totalCrystalCost, 8);
        assertEq(spec1.maintFuelPerDay, 12e18);
        assertEq(spec1.maintSiliconPerDay, 6);

        // Build Lv.1 consumes 100 bound FUEL + 80 tradable FUEL (existing bound-first deduction)
        uint256 fuelBefore = fuel.balanceOf(alice);
        vm.prank(alice);
        shipyard.buildOrUpgradeProShipyard(planetId, 1);

        assertEq(ledger.getBoundBalance(alice, 0), 0); // 100 bound FUEL consumed first
        assertEq(fuelBefore - fuel.balanceOf(alice), 80e18); // remaining 80 tradable FUEL
        assertEq(ledger.getBoundBalance(alice, 1), 0); // 40 bound Silicon consumed first

        // Lv.1 -> Lv.2 delta automatically adjusts: 900 - 180 = 720 FUEL, 260 - 60 = 200 Sil
        (uint256 dFuel, uint256 dSil, uint256 dHex, uint256 dCry) = shipyard.quoteProShipyardUpgradeCost(planetId, 2);
        assertEq(dFuel, 720e18);
        assertEq(dSil, 200);
        assertEq(dHex, 100);
        assertEq(dCry, 37);
    }
}
