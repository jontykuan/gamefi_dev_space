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
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";

contract S12b_FacilityPlanetBindingAndDeedTransferTest is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    ShipHullRegistry hulls;
    FleetRoster roster;
    Shipyard shipyard;
    PlanetNFT planets;
    PlanetInfra infra;
    FacilityRegistry facilities;
    PlanetDocking docking;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address homeless = makeAddr("homeless");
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
        infra = new PlanetInfra(address(planets));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        docking = new PlanetDocking(address(fsm), 8);

        shipyard.setFuelToken(address(fuel));
        shipyard.setPlanets(address(planets));
        facilities.setGameConfig(address(config));
        facilities.setAuthorizedVeinConsumer(address(this), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(shipyard), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(this), true);

        planetId = planets.mintPlanet(alice, 2, 1, 100, 1);

        address[3] memory users = [alice, bob, homeless];
        for (uint256 i = 0; i < 3; ++i) {
            fuel.mint(users[i], 20_000e18);
            tokens.mint(users[i], 1, 5_000);
            tokens.mint(users[i], 2, 5_000);
            tokens.mint(users[i], 4, 5_000);
            vm.prank(users[i]);
            fuel.approve(address(ledger), type(uint256).max);
        }
    }

    /// @notice Adversarial 1: Building Pro Shipyard or Refinery without owning the planet MUST revert.
    function test_S12b_AdversarialCannotBuildIndustrialFacilityWithoutOwningPlanet() public {
        vm.prank(homeless);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.OnlyPlanetOwner.selector, homeless, planetId));
        shipyard.buildProShipyard(planetId);

        vm.prank(homeless);
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.OnlyPlanetOwner.selector, homeless, planetId));
        facilities.buildRefinery(planetId);

        // Non-existent planet reverts ERC721NonexistentToken
        vm.prank(homeless);
        vm.expectRevert();
        shipyard.buildProShipyard(999);
    }

    /// @notice Adversarial 2 & 3: Transferring planet/deed preserves facilities without demolition,
    ///         transfers ownership dynamically to new owner, and depleted-vein planets remain operational industrial hubs.
    function test_S12b_DeedTransferPreservesFacilitiesAndDepletedVeinRemainsIndustrialHub() public {
        // Alice builds Pro Shipyard & Refinery on her planet
        vm.startPrank(alice);
        shipyard.buildProShipyard(planetId);
        facilities.buildRefinery(planetId);
        vm.stopPrank();

        assertEq(shipyard.getProShipyardOwner(planetId), alice);
        assertTrue(shipyard.isProShipyardActive(planetId));
        assertTrue(facilities.hasRefinery(planetId));

        // Completely deplete the planet's vein (cap=100, depletionCap=300)
        facilities.consumeVeinReserve(planetId, 1, 100);
        vm.roll(block.number + 2_000_000);
        facilities.consumeVeinReserve(planetId, 1, 100);
        vm.roll(block.number + 5_000_000);
        facilities.consumeVeinReserve(planetId, 1, 100);
        assertEq(facilities.getVeinRemaining(planetId, 1), 0);
        assertEq(facilities.effectiveVeinRegenBps(planetId, 1), 0);

        // Transfer PlanetNFT (deed transfer) from Alice -> Bob
        vm.prank(alice);
        planets.transferFrom(alice, bob, planetId);
        assertEq(planets.ownerOf(planetId), bob);

        // Facilities are NOT demolished, dynamically belong to Bob, and depleted planet remains an operational hub!
        assertEq(shipyard.getProShipyardOwner(planetId), bob);
        assertTrue(shipyard.isProShipyardActive(planetId));
        assertTrue(facilities.hasRefinery(planetId));

        (address curOwner, bool refActive,, bool veinDepleted, bool hubOp) =
            facilities.getIndustrialHubStatus(planetId, 1);
        assertEq(curOwner, bob);
        assertTrue(refActive);
        assertTrue(veinDepleted);
        assertTrue(hubOp);
    }
}
