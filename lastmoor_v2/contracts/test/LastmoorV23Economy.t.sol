// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {ResourceVault} from "../src/ResourceVault.sol";
import {ShipRegistry} from "../src/ShipRegistry.sol";
import {FleetRegistry} from "../src/FleetRegistry.sol";
import {NavigationEngine} from "../src/NavigationEngine.sol";
import {PlanetManager} from "../src/PlanetManager.sol";
import {FuelEconomy} from "../src/FuelEconomy.sol";
import {CombatRadar} from "../src/CombatRadar.sol";
import {CombatEngine} from "../src/CombatEngine.sol";
import {MarketExchange} from "../src/MarketExchange.sol";
import {Poseidon2Hasher} from "../src/crypto/Poseidon2Hasher.sol";
import {LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";

contract MockV23Verifier {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

/// @title LastmoorV23EconomyTest
/// @notice Full verification suite for v2.3 Wave 1 (E01-E04) & ADR-004 Goldfish Audit fixes.
contract LastmoorV23EconomyTest is Test {
    WorldCore world;
    ResourceVault vault;
    ShipRegistry ships;
    FleetRegistry fleets;
    NavigationEngine nav;
    PlanetManager planets;
    FuelEconomy fuelEconomy;
    CombatRadar radar;
    CombatEngine combat;
    MarketExchange market;
    MockV23Verifier verifier;
    Poseidon2Hasher poseidon2;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address charlie = makeAddr("charlie");

    uint64 constant S_DEEP = (uint64(4097) << 32) | (uint64(4096) << 16) | 4096;
    bytes32 constant P1_SALT = bytes32(uint256(111111));
    bytes32 constant DEEP_SALT = bytes32(uint256(222222));
    bytes32 P1_HASH;
    bytes32 DEEP_HASH;

    uint256 aliceFleet;
    uint256 bobFleet;
    uint256 planet1;

    function setUp() public {
        vm.warp(1_766_534_400);
        world = new WorldCore(address(this));
        vault = new ResourceVault(address(world));
        ships = new ShipRegistry(address(world));
        fleets = new FleetRegistry(address(world));
        nav = new NavigationEngine(address(world));
        planets = new PlanetManager(address(world));
        fuelEconomy = new FuelEconomy(address(world));
        radar = new CombatRadar(address(world));
        combat = new CombatEngine(address(world));
        market = new MarketExchange(address(world));
        verifier = new MockV23Verifier();
        poseidon2 = new Poseidon2Hasher();
        P1_HASH = poseidon2.hashCoord([uint32(32776), uint32(32768), uint32(32768)], P1_SALT);
        DEEP_HASH = poseidon2.hashCoord([uint32(32776), uint32(32768), uint32(32768)], DEEP_SALT);

        world.pause();
        world.setModule(LastmoorKeys.RESOURCE_VAULT, address(vault));
        world.setModule(LastmoorKeys.SHIP_REGISTRY, address(ships));
        world.setModule(LastmoorKeys.FLEET_REGISTRY, address(fleets));
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, address(nav));
        world.setModule(LastmoorKeys.PLANET_MANAGER, address(planets));
        world.setModule(LastmoorKeys.FUEL_ECONOMY, address(fuelEconomy));
        world.setModule(LastmoorKeys.COMBAT_RADAR, address(radar));
        world.setModule(LastmoorKeys.COMBAT_ENGINE, address(combat));
        world.setModule(LastmoorKeys.MARKET_EXCHANGE, address(market));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.POSEIDON2_HASHER, address(poseidon2));
        world.unpause();

        // K Ruling #1: mintPioneer gives NO starter FUEL pack (relies on 3 free departures)
        vm.prank(alice);
        aliceFleet = fleets.mintPioneer(hex"01", keccak256("alice_spawn"));
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), 0, "no starter FUEL pack on mintPioneer");
        assertEq(fleets.getFleet(aliceFleet).freeDepartures, 10);

        vm.prank(bob);
        bobFleet = fleets.mintPioneer(hex"01", keccak256("bob_spawn"));

        // Move both fleets to P1_HASH in S_DEEP
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, P1_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, P1_HASH, S_DEEP);
        planet1 = planets.discoverPlanet(bob, P1_HASH, S_DEEP);
        vault.mintResource(alice, LastmoorKeys.ID_FUEL, 10_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_HEX_STEEL, 5_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_FUEL, 10_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vm.stopPrank();
    }

    // ─── E01 + G4-16: Cargo <-> Wallet Bridge + Anti-Tax-Bypass ───
    function test_E01_CargoWalletBridge_AndDirectTransferBlocked() public {
        // Direct player-to-player ERC-1155 transfer MUST revert
        vm.prank(alice);
        vm.expectRevert(ResourceVault.DirectTransferForbidden.selector);
        vault.safeTransferFrom(alice, bob, LastmoorKeys.ID_SILICON_IRON, 100e18, "");

        // Cannot bridge in deep space while undocked
        vm.prank(alice);
        vm.expectRevert(ResourceVault.FleetCannotTransferCargo.selector);
        vault.loadCargoFromWallet(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 100e18);

        // Dock at planet1 -> load & unload work cleanly
        vm.prank(alice);
        planets.dock(aliceFleet, planet1, 4);

        vm.prank(alice);
        vault.loadCargoFromWallet(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 500e18);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_SILICON_IRON), 500e18);

        vm.prank(alice);
        vault.unloadCargoToWallet(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 200e18);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_SILICON_IRON), 300e18);
    }

    // ─── E02 + G4-01 + G4-02: FuelExtractor Prerequisite #1, Global Cap Accumulator, Early Undock Clamp ───
    function test_E02_TechTreePrerequisite_GlobalFuelCapAccumulator_AndEarlyUndock() public {
        // Upgrading any building BEFORE FuelExtractor >= 1 MUST revert
        vm.prank(bob);
        vm.expectRevert(PlanetManager.FuelExtractorRequired.selector);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_SHIPYARD);

        // Build FuelExtractor Lv 1 -> unlocks other buildings up to Lv 10 cap
        vm.prank(bob);
        fuelEconomy.upgradeFuelExtractor(planet1);
        assertEq(fuelEconomy.fuelExtractorLevel(planet1), 1);

        vm.prank(bob);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_SHIPYARD);

        // Set tight global cap (10e18/hr) to test MasterChef dampening mid-session
        fuelEconomy.setGlobalFuelCap(10e18);

        // Warp 1h at full cap -> upgrade FuelExtractor to Lv 2 (auto-settles 1h first, dampening kicks in) -> warp 1h
        uint256 bobFuelBefore = vault.balanceOf(bob, LastmoorKeys.ID_FUEL);
        vm.warp(block.timestamp + 3600);
        vm.prank(bob);
        fuelEconomy.upgradeFuelExtractor(planet1);
        vm.warp(block.timestamp + 3600);

        // Per-planet fuel settlement strictly obeys 10e18/hr global cap (<= 20e18 across 2h)
        vm.prank(bob);
        fuelEconomy.settlePlanetFuel(planet1);
        uint256 harvested = vault.balanceOf(bob, LastmoorKeys.ID_FUEL) - bobFuelBefore;
        assertGt(harvested, 0);
        assertLe(harvested, 20e18, "per-planet fuel emission must never exceed global cap");

        // Immediate re-settle mints 0 (no double-claim)
        vm.prank(bob);
        uint256 second = fuelEconomy.settlePlanetFuel(planet1);
        assertEq(second, 0, "immediate re-settle must mint 0");

        // Tow Beacon crafting at Shipyard works
        vm.prank(alice);
        planets.dock(aliceFleet, planet1, 2);
        vm.prank(alice);
        fuelEconomy.craftTowBeacon(planet1);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_TOW_BEACON), 1);
    }

    // ─── E03 + G4-06 + G4-07 + G4-12: Mining paidUntil/level lock, Refining recipe/1-use, 1-address-1-fleet ───
    function test_E03_MiningRefiningGuards_AndOneAddressOneFleet() public {
        vm.prank(bob);
        fuelEconomy.upgradeFuelExtractor(planet1);

        vm.prank(alice);
        planets.dock(aliceFleet, planet1, 1);
        vm.prank(alice);
        planets.startMining(aliceFleet, planet1);

        // Upgrade MINING mid-session -> lockedLevel prevents retroactive boost
        vm.prank(bob);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_MINING);

        // Warp 5 hours past 1h paidUntil -> mining capped strictly to 1h at Lv 1 (3600 * 1e15 = 3.6e18 gross)
        vm.warp(block.timestamp + 5 hours);
        vm.prank(alice);
        (uint256 net, uint256 tax) = planets.settleMining(aliceFleet);
        assertEq(net + tax, 3600 * planets.BASE_MINING_RATE_PER_SEC(), "mining must clamp to paidUntil and lockedLevel");

        // Expired dock cannot start refining (v2.3.1)
        vm.prank(alice);
        vm.expectRevert(PlanetManager.InvalidState.selector);
        planets.startRefining(aliceFleet, planet1, 1);

        // Undock and re-dock fresh -> refining requires LINE_REFINING >= 1 and recipeId == 1
        vm.prank(alice);
        planets.undock(aliceFleet);
        vm.prank(alice);
        planets.dock(aliceFleet, planet1, 2);

        vm.prank(alice);
        vm.expectRevert(PlanetManager.InvalidRecipe.selector);
        planets.startRefining(aliceFleet, planet1, 1);

        vm.prank(bob);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_REFINING);

        vm.prank(alice);
        vm.expectRevert(PlanetManager.InvalidRecipe.selector);
        planets.startRefining(aliceFleet, planet1, 99);

        vm.prank(alice);
        vault.loadCargoFromWallet(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 100e18);
        vm.prank(alice);
        planets.startRefining(aliceFleet, planet1, 1);
        vm.prank(alice);
        planets.settleRefining(aliceFleet, 50e18);

        // Second settleRefining on same session MUST revert (1-use session)
        vm.prank(alice);
        vm.expectRevert(PlanetManager.NotWorking.selector);
        planets.settleRefining(aliceFleet, 50e18);

        // 1-address-1-fleet: cannot transfer aliceFleet to bob (bob already owns bobFleet)
        vm.prank(alice);
        planets.undock(aliceFleet);
        vm.prank(alice);
        vm.expectRevert(FleetRegistry.RecipientAlreadyHasFleet.selector);
        fleets.transferFrom(alice, bob, aliceFleet);

        // Transfer to charlie (who has no fleet) succeeds and syncs ownerFleetId
        vm.prank(alice);
        fleets.transferFrom(alice, charlie, aliceFleet);
        assertEq(fleets.ownerFleetId(alice), 0);
        assertEq(fleets.ownerFleetId(charlie), aliceFleet);

        // Charlie now owns a fleet -> mintPioneer MUST revert (G4-06)
        vm.prank(charlie);
        vm.expectRevert(FleetRegistry.RecipientAlreadyHasFleet.selector);
        fleets.mintPioneer(hex"01", keccak256("charlie_spawn"));
    }

    // ─── E04 + G4-13 + G4-14 + G4-15: Strict Coordinate & Docking Trading Rules + Legacy Combat Disabled ───
    function test_E04_StrictTradingRules_AndLegacyExecuteAttackDisabled() public {
        // 1. Sector Market requires BOTH maker and taker to be STATUS_DOCKED
        vm.prank(alice);
        vm.expectRevert(MarketExchange.MustBeDockedAtPlanet.selector);
        market.createSectorOrder(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 100e18, LastmoorKeys.ID_FUEL, 50e18);

        vm.prank(alice);
        planets.dock(aliceFleet, planet1, 4);
        vm.prank(alice);
        uint256 oid = market.createSectorOrder(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 100e18, LastmoorKeys.ID_FUEL, 50e18);

        // Self-trade forbidden
        vm.prank(alice);
        vm.expectRevert(MarketExchange.SelfTradeForbidden.selector);
        market.fillSectorOrder(oid, aliceFleet);

        // Undocked bob cannot fill
        vm.prank(bob);
        vm.expectRevert(MarketExchange.MustBeDockedAtPlanet.selector);
        market.fillSectorOrder(oid, bobFleet);

        // Dock bob, then alice undocks -> G4-13 blocks fill because maker is no longer docked!
        vm.prank(bob);
        planets.dock(bobFleet, planet1, 4);
        vm.prank(alice);
        planets.undock(aliceFleet);
        vm.prank(bob);
        vm.expectRevert(MarketExchange.MustBeDockedAtPlanet.selector);
        market.fillSectorOrder(oid, bobFleet);

        // Re-dock alice -> fill succeeds!
        vm.prank(alice);
        planets.dock(aliceFleet, planet1, 4);
        vm.prank(bob);
        market.fillSectorOrder(oid, bobFleet);

        // 2. Deep-Space P2P forbidden on planet coordinates (P1_HASH)
        vm.prank(alice);
        planets.undock(aliceFleet);
        vm.prank(bob);
        planets.undock(bobFleet);
        vm.prank(alice);
        vm.expectRevert(MarketExchange.CannotP2POnPlanetCoord.selector);
        market.createDeepSpaceOrder(aliceFleet, [uint32(32776), uint32(32768), uint32(32768)], P1_SALT, LastmoorKeys.ID_SILICON_IRON, 10e18, LastmoorKeys.ID_FUEL, 5e18);

        // Move both to non-planet DEEP_HASH -> P2P works!
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, DEEP_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, DEEP_HASH, S_DEEP);
        vm.stopPrank();

        vm.prank(alice);
        uint256 p2pId = market.createDeepSpaceOrder(
            aliceFleet, [uint32(32776), uint32(32768), uint32(32768)], DEEP_SALT, LastmoorKeys.ID_SILICON_IRON, 10e18, LastmoorKeys.ID_FUEL, 5e18
        );
        vm.prank(bob);
        market.fillDeepSpaceOrder(p2pId, bobFleet);

        // 3. Legacy CombatRadar.executeAttack completely removed from bytecode
        (bool okLegacy,) = address(radar).call(abi.encodeWithSignature("executeAttack(uint256)", 1));
        assertFalse(okLegacy, "legacy executeAttack must not exist");
    }
}
