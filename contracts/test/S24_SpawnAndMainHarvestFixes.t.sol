// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {Shipyard} from "../src/core/Shipyard.sol";

/// @title S24_SpawnAndMainHarvestFixesTest
/// @notice Regression tests for S-24 P0 fixes:
///         1. createFleetForSelf ignores caller-supplied coordinates and forces Silent Harbor (#1) spawn.
///         2. Outer docked harvest is disabled on Main Planet (#1) so newbies cannot bypass MainPlanetPool.
contract S24_SpawnAndMainHarvestFixesTest is Test {
    DeployAether internal deploy;
    FuelToken internal fuel;
    DirectionTokens internal tokens;
    FleetStateMachine internal fsm;
    PlanetNFT internal planets;
    PlanetDocking internal docking;
    PioneerShipNFT internal pioneerShip;
    Shipyard internal shipyard;

    address internal deployer;
    address internal alice = makeAddr("s24_alice");

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(makeAddr("s24_deployer"));

        fuel = deploy.fuel();
        tokens = deploy.tokens();
        fsm = deploy.fsm();
        planets = deploy.planets();
        docking = deploy.docking();
        pioneerShip = deploy.pioneerShip();
        shipyard = deploy.shipyard();

        deployer = fuel.owner();
        vm.startPrank(deployer);
        fuel.setMinter(deployer, true);
        tokens.setOperator(deployer, true);
        fuel.mint(alice, 1_000e18);
        tokens.mint(alice, 1, 500);
        tokens.mint(alice, 2, 500);
        tokens.mint(alice, 4, 500);
        vm.stopPrank();
    }

    function test_S24_1_CreateFleetForSelfForcesSilentHarborSpawn() public {
        uint32 mainSec = planets.computeSectorId(0, 0, 0);
        bytes32 mainHash = planets.planetCoordHash(1);
        assertEq(fsm.spawnSectorId(), mainSec);
        assertEq(fsm.spawnCoordHash(), mainHash);

        uint32 spoofSector = mainSec + 777;
        bytes32 spoofHash = keccak256("foreign_outer_planet_teleport");

        vm.startPrank(alice);
        fuel.approve(address(fsm), type(uint256).max);
        uint256 fleetId = fsm.createFleetForSelf(spoofSector, spoofHash);
        vm.stopPrank();

        IFleetState.FleetInfo memory info = fsm.getFleetInfo(fleetId);
        assertEq(info.sectorId, mainSec, "createFleetForSelf must force Silent Harbor sectorId");
        assertEq(info.coordHash, mainHash, "createFleetForSelf must force Silent Harbor coordHash");
        assertTrue(info.sectorId != spoofSector);
        assertTrue(info.coordHash != spoofHash);
    }

    function test_S24_2_MainPlanetOuterHarvestDisabled() public {
        vm.startPrank(alice);
        pioneerShip.claimStarterPack();
        (, uint256 fleetId) = pioneerShip.mintPioneerShip(0, bytes32(0));
        fuel.approve(address(docking), type(uint256).max);
        fuel.approve(address(shipyard), type(uint256).max);
        docking.dockAtPlanet(fleetId, 1, 2, 10e18);

        vm.expectRevert(PlanetDockingHarvestLib.MainPlanetHarvestDisabled.selector);
        docking.startDockedHarvest(fleetId);
        vm.stopPrank();

        // Tradable Silicon / Crystal / Essence balance remains strictly 0 from harvest bypass attempt
        assertEq(tokens.balanceOf(alice, 3), 0);
    }
}
