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
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {IRepairBayProvider} from "../src/interfaces/IRepairBayProvider.sol";

contract MockBayProviderS12d is IRepairBayProvider {
    function hasRepairBay(uint256) external pure returns (bool) { return true; }
    function getRepairBayLevel(uint256) external pure returns (uint8) { return 3; }
}

contract S12d_ShipDismantleAndRecoveryCapTest is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    ShipHullRegistry hulls;
    FleetRoster roster;
    Shipyard shipyard;
    PlanetNFT planets;
    PlanetDocking docking;

    address planetOwner = makeAddr("planetOwner");
    address player = makeAddr("player");
    uint256 mainPlanetId;
    uint256 outerPlanetId;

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
        docking = new PlanetDocking(address(fsm), 8);

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(shipyard), true);
        roster.setShipHullRegistry(address(hulls));
        roster.setCargoLedger(address(ledger));
        roster.setAuthorizedModule(address(shipyard), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(shipyard), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(shipyard), true);
        tokens.setOperator(address(this), true);
        fuel.setMinter(address(shipyard), true);
        shipyard.setFuelToken(address(fuel));
        shipyard.setPlanets(address(planets));
        shipyard.setResourceTokens(address(tokens));
        shipyard.setRepairBayProvider(address(new MockBayProviderS12d()));

        mainPlanetId = planets.mintPlanet(makeAddr("treasury"), 1, 1, 1_000_000, 3);
        outerPlanetId = planets.mintPlanet(planetOwner, 2, 1, 10_000, 2);
        shipyard.setMainPlanetId(mainPlanetId);

        address[2] memory users = [planetOwner, player];
        for (uint256 i = 0; i < 2; ++i) {
            fuel.mint(users[i], 20_000e18);
            tokens.mint(users[i], 1, 5_000);
            tokens.mint(users[i], 2, 5_000);
            tokens.mint(users[i], 4, 5_000);
            vm.prank(users[i]);
            fuel.approve(address(ledger), type(uint256).max);
        }
    }

    /// @notice Adversarial: Recovery rate strictly < 65% prevents build-then-dismantle arbitrage even at Lv.3 Pro Shipyard;
    ///         general dismantle is very low (15%), Pro Shipyard improves recovery (55%) and pays planet owner dismantle tax.
    function test_S12d_AdversarialDismantleRecoveryCapStrictlyBelow65PercentAndOwnerTax() public {
        // Hard cap guard: >= 65% (6500 bps) MUST revert
        vm.expectRevert(abi.encodeWithSelector(Shipyard.RecoveryCapExceeded.selector, 6_500, 6_499));
        shipyard.setDismantleRecoveryRates(1_500, 6_500, 1_000);

        // 1. General dismantle at main planet (no Pro Shipyard): 15% recovery (22.5 FUEL out of 150 FUEL)
        uint256 fPlayer = fsm.createFleet(player, 1, keccak256("s12d_p"));
        vm.startPrank(player);
        docking.dockAtPlanet(fPlayer, mainPlanetId, 168, type(uint256).max);
        shipyard.buildShip(fPlayer, 101); // costs 150 FUEL
        (uint256 pFuel1, uint256 oTax1) = shipyard.dismantleShip(fPlayer, 0);
        vm.stopPrank();
        assertEq(pFuel1, 22.5e18); // exact 15%
        assertEq(oTax1, 0);
        assertEq(roster.getRosterLength(fPlayer), 0);

        // 2. Outer planet builds Lv.3 Pro Shipyard (65% build cost = 97.5 FUEL)
        vm.prank(planetOwner);
        shipyard.buildOrUpgradeProShipyard(outerPlanetId, 3);

        vm.startPrank(player);
        docking.undock(fPlayer);
        docking.dockAtPlanet(fPlayer, outerPlanetId, 168, type(uint256).max);
        (uint256 buildFuel,,,,) = shipyard.quoteEffectiveBuildCost(outerPlanetId, 101);
        assertEq(buildFuel, 97.5e18); // 65% of 150 FUEL
        shipyard.buildShip(fPlayer, 101);

        // Dismantle at Lv.3 Pro Shipyard: 55% gross recovery = 82.5 FUEL -> 10% (8.25) to planetOwner, 74.25 to player
        uint256 ownerBefore = fuel.balanceOf(planetOwner);
        (uint256 pFuel2, uint256 oTax2) = shipyard.dismantleShip(fPlayer, 0);
        vm.stopPrank();

        assertEq(oTax2, 8.25e18);
        assertEq(pFuel2, 74.25e18);
        assertEq(fuel.balanceOf(planetOwner) - ownerBefore, 8.25e18);

        // Strict anti-arbitrage invariant: total recovery (player + owner = 82.5) STRICTLY < 65% retail (97.5)
        assertLt(pFuel2 + oTax2, buildFuel);
        assertLt((pFuel2 + oTax2) * 10_000, 150e18 * 6_500);
    }
}
