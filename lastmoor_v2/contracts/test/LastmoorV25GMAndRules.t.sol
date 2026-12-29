// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {ResourceVault} from "../src/ResourceVault.sol";
import {FleetRegistry} from "../src/FleetRegistry.sol";
import {ShipRegistry} from "../src/ShipRegistry.sol";
import {NavigationEngine} from "../src/NavigationEngine.sol";
import {PlanetManager} from "../src/PlanetManager.sol";
import {FuelEconomy} from "../src/FuelEconomy.sol";
import {CombatRadar} from "../src/CombatRadar.sol";
import {CombatEngine} from "../src/CombatEngine.sol";
import {MarketExchange} from "../src/MarketExchange.sol";
import {MiningStakeManager} from "../src/MiningStakeManager.sol";
import {LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";

contract MockVerifierPassV25 {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

contract MockBeaconV25 {
    function verifyRound(uint64, bytes calldata) external pure returns (bytes32) {
        return keccak256("v25-drand");
    }
}

contract LastmoorV25GMAndRulesTest is Test {
    WorldCore world;
    ResourceVault vault;
    FleetRegistry fleets;
    ShipRegistry ships;
    NavigationEngine nav;
    PlanetManager planets;
    FuelEconomy fuel;
    CombatRadar radar;
    CombatEngine combat;
    MarketExchange market;
    MiningStakeManager mining;
    MockVerifierPassV25 verifier;
    MockBeaconV25 beacon;

    address gm = address(this);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address newGm = address(0x9999);

    function setUp() public {
        vm.warp(1_766_534_400);
        world = new WorldCore(gm);
        vault = new ResourceVault(address(world));
        fleets = new FleetRegistry(address(world));
        ships = new ShipRegistry(address(world));
        nav = new NavigationEngine(address(world));
        planets = new PlanetManager(address(world));
        fuel = new FuelEconomy(address(world));
        radar = new CombatRadar(address(world));
        combat = new CombatEngine(address(world));
        market = new MarketExchange(address(world));
        mining = new MiningStakeManager(address(world));
        verifier = new MockVerifierPassV25();
        beacon = new MockBeaconV25();

        world.pause();
        world.setModule(LastmoorKeys.RESOURCE_VAULT, address(vault));
        world.setModule(LastmoorKeys.FLEET_REGISTRY, address(fleets));
        world.setModule(LastmoorKeys.SHIP_REGISTRY, address(ships));
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, address(nav));
        world.setModule(LastmoorKeys.PLANET_MANAGER, address(planets));
        world.setModule(LastmoorKeys.FUEL_ECONOMY, address(fuel));
        world.setModule(LastmoorKeys.COMBAT_RADAR, address(radar));
        world.setModule(LastmoorKeys.COMBAT_ENGINE, address(combat));
        world.setModule(LastmoorKeys.MARKET_EXCHANGE, address(market));
        world.setModule(LastmoorKeys.MINING_STAKE_MANAGER, address(mining));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.DRAND_BEACON, address(beacon));
        world.unpause();
    }

    function test_V25_GMManagement_And_10FreeMovesAnywhere_And_DiscoveryWeight() public {
        assertTrue(world.isGM(gm));
        assertFalse(world.isGM(alice));
        assertEq(nav.weightNewPlanet(), 3500);

        vm.prank(alice);
        vm.expectRevert();
        world.setGM(alice);

        world.setGM(newGm);
        assertTrue(world.isGM(newGm));
        assertTrue(world.isGM(gm)); // owner retains GM privilege
        world.setGM(gm);

        // Mint pioneer -> 10 free departures
        vm.prank(alice);
        uint256 fid = fleets.mintPioneer(hex"01", keccak256("alice_v25_1"));
        assertEq(fleets.getFleet(fid).freeDepartures, 10);

        NavigationEngine.MoveExploreIntent memory emptyIntent;
        uint64 sDeep = 123456;

        // Move #1: leaving Silentport (<= 64 cells) uses 1 free ticket
        vm.prank(alice);
        nav.initiateMove(fid, hex"01", keccak256("alice_v25_2"), sDeep, [uint32(30), uint32(20), uint32(14)], emptyIntent, "");
        assertEq(fleets.getFleet(fid).freeDepartures, 9);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), 0);

        // Complete + selfFinalize after 1-hour grace window
        vm.warp(block.timestamp + 700);
        vm.prank(alice);
        nav.completeMove(fid);
        vm.warp(block.timestamp + 3700);
        vm.prank(alice);
        nav.selfFinalize(fid);

        // Move #2: OUTSIDE Silentport (sDeep -> sDeep+1, <= 64 cells) ALSO uses free ticket in v2.5!
        vm.prank(alice);
        nav.initiateMove(fid, hex"01", keccak256("alice_v25_3"), sDeep + 1, [uint32(10), uint32(10), uint32(10)], emptyIntent, "");
        assertEq(fleets.getFleet(fid).freeDepartures, 8);
    }

    function test_V25_SilentportDispatch_FlagshipBlock_AutoSettle_And_GMRecall() public {
        vm.prank(alice);
        uint256 fid = fleets.mintPioneer(hex"01", keccak256("alice_port_1"));
        uint256 shipId = 1; // Pioneer ship #1

        // Dispatch flagship to Silentport
        vm.prank(alice);
        fuel.dispatchShipToPort(shipId, true);
        assertTrue(fuel.isFleetBlockedByPortDispatch(fid));

        // While flagship is dispatched, fleet cannot initiateMove
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(alice);
        vm.expectRevert();
        nav.initiateMove(fid, hex"01", keccak256("alice_port_2"), 999, [uint32(10), uint32(0), uint32(0)], emptyIntent, "");

        // Warp 2 hours -> 240 FUEL accrued automatically
        vm.warp(block.timestamp + 7200);
        assertEq(fuel.pendingPortDispatchFuel(shipId), 240e18);

        // Recall auto-settles FUEL directly to alice
        vm.prank(alice);
        uint256 minted = fuel.recallShipFromPort(shipId);
        assertEq(minted, 240e18);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), 240e18);
        assertFalse(fuel.isFleetBlockedByPortDispatch(fid));

        // Re-dispatch and test GM force recall
        vm.prank(alice);
        fuel.dispatchShipToPort(shipId, true);
        assertTrue(fuel.isFleetBlockedByPortDispatch(fid));
        vm.warp(block.timestamp + 3600);
        fuel.gmForceRecallPortDispatch(shipId);
        assertFalse(fuel.isFleetBlockedByPortDispatch(fid));
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), 240e18);
    }

    function test_V25_GMRescueSuite_Fuel_ResetCoord_ForceFinalize_Guards() public {
        vm.prank(alice);
        uint256 fid = fleets.mintPioneer(hex"01", keccak256("alice_rescue_1"));

        // Non-GM cannot grant FUEL
        vm.prank(bob);
        vm.expectRevert(ResourceVault.UnauthorizedGM.selector);
        vault.gmGrantFuel(alice, 500e18);

        // GM grants FUEL
        vault.gmGrantFuel(alice, 500e18);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), 500e18);

        // Alice starts a move -> stuck in MOVING
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(alice);
        nav.initiateMove(fid, hex"01", keccak256("alice_rescue_2"), 8888, [uint32(20), uint32(0), uint32(0)], emptyIntent, "");
        assertTrue(nav.hasPendingMove(fid));

        // GM force-finalizes pendingMove
        nav.gmForceFinalizePendingMove(fid);
        assertFalse(nav.hasPendingMove(fid));
        assertEq(fleets.getFleet(fid).sectorId, 8888);

        // GM resets stuck fleet coord (e.g. lost salt like Fleet #1) back to Silentport
        fleets.gmResetFleetCoord(fid, LastmoorKeys.SILENTPORT_SALT_ZERO_HASH, LastmoorKeys.MAIN_SECTOR_ID);
        assertEq(fleets.getFleet(fid).sectorId, LastmoorKeys.MAIN_SECTOR_ID);
        assertEq(fleets.getFleet(fid).coordHash, LastmoorKeys.SILENTPORT_SALT_ZERO_HASH);

        // Verify non-GM calls revert
        vm.prank(bob);
        vm.expectRevert();
        fleets.gmResetFleetCoord(fid, LastmoorKeys.SILENTPORT_SALT_ZERO_HASH, LastmoorKeys.MAIN_SECTOR_ID);
        vm.prank(bob);
        vm.expectRevert();
        nav.gmForceFinalizePendingMove(fid);
    }
}
