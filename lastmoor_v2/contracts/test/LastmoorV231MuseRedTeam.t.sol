// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {ResourceVault} from "../src/ResourceVault.sol";
import {FleetRegistry} from "../src/FleetRegistry.sol";
import {NavigationEngine} from "../src/NavigationEngine.sol";
import {PlanetManager} from "../src/PlanetManager.sol";
import {CombatRadar} from "../src/CombatRadar.sol";
import {CombatEngine} from "../src/CombatEngine.sol";
import {ShipRegistry} from "../src/ShipRegistry.sol";
import {MarketExchange} from "../src/MarketExchange.sol";
import {FuelEconomy} from "../src/FuelEconomy.sol";
import {MiningStakeManager} from "../src/MiningStakeManager.sol";
import {ItemConsumables} from "../src/ItemConsumables.sol";
import {EquipmentAndStations} from "../src/EquipmentAndStations.sol";
import {AssetMarketplace} from "../src/AssetMarketplace.sol";
import {DrandQuicknetBeacon} from "../src/beacon/DrandQuicknetBeacon.sol";
import {Poseidon2Hasher} from "../src/crypto/Poseidon2Hasher.sol";
import {LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";

contract MockRedTeamVerifier {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

contract MockRedTeamBeacon {
    mapping(uint64 => bytes32) public rands;

    function setRand(uint64 round, bytes32 r) external {
        rands[round] = r;
    }

    function targetRoundAfter(uint64 offset) external pure returns (uint64) { return 100 + offset; }

    function randomnessOf(uint64 round) external view returns (bytes32) {
        return rands[round];
    }

    function fulfillOrGet(uint64 round, bytes calldata) external returns (bytes32 r) {
        r = rands[round];
        if (r == bytes32(0)) {
            r = keccak256(abi.encode("mock_drand", round));
            rands[round] = r;
        }
    }
}

/// @title LastmoorV231MuseRedTeamTest
/// @notice Comprehensive adversarial verification for ALL MUSE v2.3 blast-audit items & K's 4 design rulings.
contract LastmoorV231MuseRedTeamTest is Test {
    WorldCore world;
    ResourceVault vault;
    FleetRegistry fleets;
    NavigationEngine nav;
    PlanetManager planets;
    CombatRadar radar;
    CombatEngine combat;
    ShipRegistry ships;
    MarketExchange market;
    FuelEconomy fuelEco;
    MiningStakeManager staking;
    ItemConsumables consumables;
    EquipmentAndStations equip;
    AssetMarketplace assetMarket;
    MockRedTeamVerifier verifier;
    MockRedTeamBeacon beacon;
    Poseidon2Hasher poseidon2;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address charlie = makeAddr("charlie");
    address keeper = makeAddr("keeper");

    uint64 constant S_DEEP = (uint64(4097) << 32) | (uint64(4096) << 16) | 4096;
    uint64 constant S_DEEP2 = (uint64(4098) << 32) | (uint64(4096) << 16) | 4096;
    bytes32 constant P1_SALT = bytes32(uint256(311111));
    bytes32 constant DEEP_SALT = bytes32(uint256(322222));
    bytes32 P1_HASH;
    bytes32 DEEP_HASH;
    bytes32 constant DEEP2_HASH = keccak256("rt_deep_2");

    uint256 aliceFleet;
    uint256 bobFleet;
    uint256 planet1;

    function setUp() public {
        vm.warp(1_730_000_000);
        world = new WorldCore(address(this));
        vault = new ResourceVault(address(world));
        fleets = new FleetRegistry(address(world));
        nav = new NavigationEngine(address(world));
        planets = new PlanetManager(address(world));
        radar = new CombatRadar(address(world));
        combat = new CombatEngine(address(world));
        ships = new ShipRegistry(address(world));
        market = new MarketExchange(address(world));
        fuelEco = new FuelEconomy(address(world));
        staking = new MiningStakeManager(address(world));
        consumables = new ItemConsumables(address(world));
        equip = new EquipmentAndStations(address(world));
        assetMarket = new AssetMarketplace(address(world));
        verifier = new MockRedTeamVerifier();
        beacon = new MockRedTeamBeacon();
        poseidon2 = new Poseidon2Hasher();
        P1_HASH = poseidon2.hashCoord([uint32(32776), uint32(32768), uint32(32768)], P1_SALT);
        DEEP_HASH = poseidon2.hashCoord([uint32(32776), uint32(32768), uint32(32768)], DEEP_SALT);

        world.pause();
        world.setModule(LastmoorKeys.RESOURCE_VAULT, address(vault));
        world.setModule(LastmoorKeys.FLEET_REGISTRY, address(fleets));
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, address(nav));
        world.setModule(LastmoorKeys.PLANET_MANAGER, address(planets));
        world.setModule(LastmoorKeys.COMBAT_RADAR, address(radar));
        world.setModule(LastmoorKeys.COMBAT_ENGINE, address(combat));
        world.setModule(LastmoorKeys.SHIP_REGISTRY, address(ships));
        world.setModule(LastmoorKeys.MARKET_EXCHANGE, address(market));
        world.setModule(LastmoorKeys.FUEL_ECONOMY, address(fuelEco));
        world.setModule(LastmoorKeys.MINING_STAKE_MANAGER, address(staking));
        world.setModule(LastmoorKeys.ITEM_CONSUMABLES, address(consumables));
        world.setModule(LastmoorKeys.EQUIPMENT_AND_STATIONS, address(equip));
        world.setModule(LastmoorKeys.ASSET_MARKETPLACE, address(assetMarket));
        world.setModule(LastmoorKeys.DRAND_BEACON, address(beacon));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.POSEIDON2_HASHER, address(poseidon2));
        world.unpause();

        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        vm.deal(charlie, 10 ether);

        vm.prank(alice);
        aliceFleet = fleets.mintPioneer(hex"01", keccak256("rt_alice_sp"));
        vm.prank(bob);
        bobFleet = fleets.mintPioneer(hex"01", keccak256("rt_bob_sp"));

        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, P1_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, P1_HASH, S_DEEP);
        planet1 = planets.discoverPlanet(bob, P1_HASH, S_DEEP);

        vault.mintResource(alice, LastmoorKeys.ID_FUEL, 50_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_HEX_STEEL, 20_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_RESONANCE_CRYSTAL, 10_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_FUEL, 50_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_HEX_STEEL, 20_000e18);
        vault.mintResource(charlie, LastmoorKeys.ID_FUEL, 50_000e18);
        vault.mintResource(charlie, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vm.stopPrank();

        vm.startPrank(bob);
        fuelEco.upgradeFuelExtractor(planet1);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_SHIPYARD);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_REFINING);
        vm.stopPrank();
    }

    // ─── H01: WorldCore RefCount + Scoped RBAC + Drand Beacon G2/G1 Validation ───
    function test_H01_WorldCoreRefCount_ScopedRBAC_AndDrandBeaconValidation() public {
        // 1. WorldCore refcount: registering same impl under 2 keys & clearing 1 keeps isModule == true
        bytes32 k1 = keccak256("TEST_KEY_1");
        bytes32 k2 = keccak256("TEST_KEY_2");
        address dummy = makeAddr("shared_impl");
        world.pause();
        world.setModule(k1, dummy);
        world.setModule(k2, dummy);
        // Idempotent re-set must not inflate refcount
        world.setModule(k1, dummy);
        assertEq(world.moduleRefCount(dummy), 2);
        assertTrue(world.isModule(dummy));

        world.setModule(k1, makeAddr("replacement_1"));
        assertEq(world.moduleRefCount(dummy), 1);
        assertTrue(world.isModule(dummy), "still registered under k2");

        world.setModule(k2, makeAddr("replacement_2"));
        assertEq(world.moduleRefCount(dummy), 0);
        assertFalse(world.isModule(dummy), "deregistered only when refcount reaches 0");
        world.unpause();

        // 2. Scoped RBAC blocks cross-module spoofing (MarketExchange cannot spoof combat/ship/equip/planet/vault)
        vm.startPrank(address(market));
        vm.expectRevert(ShipRegistry.UnauthorizedModule.selector);
        ships.mintShip(alice, LastmoorKeys.SHIP_ASSAULT);

        vm.expectRevert(FleetRegistry.Unauthorized.selector);
        fleets.syncFleetDurability(aliceFleet, 5000, false);

        uint256[] memory emptyShips = new uint256[](0);
        vm.expectRevert(EquipmentAndStations.Unauthorized.selector);
        equip.onBattleSettled(1, bob, alice, emptyShips, false);

        vm.expectRevert(PlanetManager.Unauthorized.selector);
        planets.discoverPlanet(alice, keccak256("fake_p"), S_DEEP);

        vm.expectRevert(ResourceVault.UnauthorizedModule.selector);
        vault.lockLootSnapshot(999, bobFleet);
        vm.stopPrank();

        // 3. DrandQuicknetBeacon rejects zero/garbage G2 pubkey & zero G1 proof
        bytes memory zeroPub = new bytes(256);
        vm.expectRevert(DrandQuicknetBeacon.InvalidQuicknetPubKey.selector);
        new DrandQuicknetBeacon(zeroPub);

        bytes memory garbagePub = new bytes(256);
        garbagePub[0] = 0x12;
        garbagePub[255] = 0x34;
        vm.expectRevert(DrandQuicknetBeacon.InvalidQuicknetPubKey.selector);
        new DrandQuicknetBeacon(garbagePub);

        // Default Quicknet pubkey deploys cleanly, and rejects zero G1 proof
        DrandQuicknetBeacon realBeacon = new DrandQuicknetBeacon(new bytes(0));
        bytes memory zeroProof = new bytes(128);
        vm.expectRevert();
        realBeacon.fulfillOrGet(1, zeroProof);
    }

    // ─── H02: Spatial Lock, Escape Deadline, Status Filter, Attacker Ship Lock, 200 FUEL Floor & Pause/Keeper ───
    function test_H02_CombatSpatialLock_StatusFilter_AttackerLock_DepositFloor_AndNavGuards() public {
        // Move both fleets to DEEP_HASH (non-planet)
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, DEEP_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, DEEP_HASH, S_DEEP);
        vm.stopPrank();

        // Mint an extra warship for Alice so she can try to transfer it before committing
        vm.prank(address(fleets));
        uint256 aWarship = ships.mintShip(alice, LastmoorKeys.SHIP_ASSAULT);

        // Invalid scanCenter outside S_DEEP reverts
        vm.prank(alice);
        vm.expectRevert(CombatRadar.InvalidScanCenter.selector);
        radar.scanSector(aliceFleet, [uint32(10), uint32(10), uint32(10)], 0, 1);

        uint32[3] memory deepCoord = [uint32(32776), uint32(32768), uint32(32768)];
        // Invalid challengeTarget coord outside S_DEEP reverts
        vm.prank(alice);
        vm.expectRevert(CombatRadar.InvalidTarget.selector);
        radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, [uint32(10), uint32(10), uint32(10)]);

        // Valid challengeTarget creates challenge
        vm.prank(alice);
        uint256 cid = radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, deepCoord);

        // Attacker CANNOT transfer uncommitted warship while active challenge exists
        vm.prank(alice);
        vm.expectRevert(ShipRegistry.FleetLocked.selector);
        ships.transferFrom(alice, charlie, aWarship);

        // Attacker CANNOT transfer fleet while active challenge exists
        vm.prank(alice);
        vm.expectRevert(FleetRegistry.CannotTransferWhileMoving.selector);
        fleets.transferFrom(alice, charlie, aliceFleet);

        // Commit 1 Pioneer (50 FUEL base) -> MIN_COMBAT_DEPOSIT_FUEL = 200e18 floor enforced & schedules 60s spatial lock (Ruling 2C)
        uint256 aliceFuelBefore = vault.balanceOf(alice, LastmoorKeys.ID_FUEL);
        uint256[] memory aIds = new uint256[](1);
        aIds[0] = 1; // alice Pioneer
        bytes32 commitHash = combat.computeCommitHash(cid, alice, aIds, keccak256("s"));
        vm.prank(alice);
        combat.commitFormation(cid, aIds, commitHash);
        assertEq(aliceFuelBefore - vault.balanceOf(alice, LastmoorKeys.ID_FUEL), 200e18, "200 FUEL deposit floor enforced");

        // Warp past spatial lock (60s for 1 ship) -> bob CANNOT initiateMove while spatially locked!
        vm.warp(block.timestamp + 65);
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(bob);
        vm.expectRevert(NavigationEngine.FleetSpatiallyLocked.selector);
        nav.initiateMove(bobFleet, hex"01", DEEP2_HASH, S_DEEP2, [uint32(8), uint32(0), uint32(0)], emptyIntent, "");

        // Warp past SCAN_COOLDOWN (300s) while still inside RESPONSE_WINDOW (600s)
        vm.warp(block.timestamp + 250);
        // Second challenge on bobFleet cannot coexist
        vm.prank(alice);
        vm.expectRevert(CombatRadar.InvalidTarget.selector);
        radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, deepCoord);

        // Warp past deadline -> escapeChallenge reverts with ChallengeExpired
        vm.warp(block.timestamp + 20 minutes);
        vm.prank(bob);
        vm.expectRevert(CombatRadar.ResponseWindowClosed.selector);
        radar.escapeChallenge(cid);

        // Settle timeout so fleets are free again
        combat.resolveTimeout(cid);

        // P2P_LOCKED fleet cannot be challenged
        vm.prank(address(planets));
        vault.creditFleetCargo(bobFleet, LastmoorKeys.ID_SILICON_IRON, 50e18);
        vm.prank(bob);
        uint256 p2pId = market.createDeepSpaceOrder(
            bobFleet, [uint32(32776), uint32(32768), uint32(32768)], DEEP_SALT, LastmoorKeys.ID_SILICON_IRON, 50e18, LastmoorKeys.ID_FUEL, 10e18
        );
        vm.prank(alice);
        vm.expectRevert(CombatRadar.InvalidTarget.selector);
        radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, deepCoord);
        vm.prank(bob);
        market.cancelDeepSpaceOrder(p2pId);

        // NavigationEngine: selfFinalize reverts while paused & before grace, and keeper gasprice is capped
        vm.prank(alice);
        nav.initiateMove(aliceFleet, hex"01", DEEP2_HASH, S_DEEP2, [uint32(8), uint32(0), uint32(0)], emptyIntent, "");
        vm.warp(block.timestamp + 200);
        vm.prank(alice);
        vm.expectRevert(NavigationEngine.SelfFinalizeTooEarly.selector);
        nav.selfFinalize(aliceFleet);

        vm.warp(block.timestamp + 3601);
        world.pause();
        vm.prank(alice);
        vm.expectRevert(NavigationEngine.GamePaused.selector);
        nav.selfFinalize(aliceFleet);
        world.unpause();

        vm.prank(alice);
        nav.selfFinalize(aliceFleet);
    }

    // ─── H03: Per-Planet Fuel Cap, Port Repair Anti-Sybil & Own-Planet 20% Dock Sink ───
    function test_H03_PerPlanetFuelCap_PortRepairFleetBound_AndPlanetGuards() public {
        // 1. Per-planet fuel cap: even with 2 fleets docked at planet1, settlePlanetFuel mints once per planet
        fuelEco.setGlobalFuelCap(10e18);
        uint256 bobFuel0 = vault.balanceOf(bob, LastmoorKeys.ID_FUEL);
        vm.warp(block.timestamp + 1 hours);
        vm.startPrank(bob);
        uint256 minted1 = fuelEco.settlePlanetFuel(planet1);
        uint256 minted2 = fuelEco.settlePlanetFuel(planet1);
        vm.stopPrank();
        assertGt(minted1, 0);
        assertLe(minted1, 10e18, "strictly capped to globalFuelCapPerHour");
        assertEq(minted2, 0, "cannot double-settle planet fuel");
        assertEq(vault.balanceOf(bob, LastmoorKeys.ID_FUEL) - bobFuel0, minted1);

        // 2. Own-planet dock STILL burns 20% protocol FUEL sink
        uint256 bobFuelBeforeDock = vault.balanceOf(bob, LastmoorKeys.ID_FUEL);
        vm.prank(bob);
        planets.dock(bobFleet, planet1, 10); // 10e18 totalFee -> 2e18 burned
        assertEq(bobFuelBeforeDock - vault.balanceOf(bob, LastmoorKeys.ID_FUEL), 2e18, "own planet dock must burn 20%");
        vm.prank(bob);
        planets.undock(bobFleet);

        // 3. Duplicate coordHash planet discovery reverts & public coordHash cannot be swapped
        vm.prank(address(nav));
        vm.expectRevert(PlanetManager.InvalidParam.selector);
        planets.discoverPlanet(alice, P1_HASH, S_DEEP);

        bytes32 pubHash1 = keccak256("real_public_coord");
        bytes32 pubHash2 = keccak256("fake_swapped_coord");
        vm.startPrank(bob);
        planets.setPlanetPublic(planet1, true, pubHash1);
        vm.expectRevert(PlanetManager.InvalidParam.selector);
        planets.setPlanetPublic(planet1, true, pubHash2);
        vm.stopPrank();

        // 4. Port Repair: bound to fleetId + Silentport re-check at claim
        vm.prank(charlie);
        uint256 charlieFleet = fleets.mintPioneer(hex"01", keccak256("rt_charlie_sp"));
        vm.prank(charlie);
        fuelEco.joinPortRepair(charlieFleet);
        uint64 ep = uint64(world.gameTime() / 1 hours);

        // Warp to next epoch; transfer charlieFleet to a fresh address -> new owner can claim once, charlie cannot
        address dave = makeAddr("dave");
        vm.warp(block.timestamp + 1 hours + 1);
        vm.prank(charlie);
        fleets.transferFrom(charlie, dave, charlieFleet);

        // Charlie has no fleet -> cannot claim
        vm.prank(charlie);
        vm.expectRevert(FuelEconomy.NothingToClaim.selector);
        fuelEco.claimPortRepair(ep);

        // Dave moves charlieFleet out of Silentport -> claim reverts (must be in Silentport at claim!)
        vm.startPrank(address(nav));
        fleets.setFleetMoving(charlieFleet, false);
        fleets.completeFleetMove(charlieFleet, DEEP_HASH, S_DEEP);
        vm.stopPrank();
        vm.prank(dave);
        vm.expectRevert(FuelEconomy.MustBeInSilentport.selector);
        fuelEco.claimPortRepair(ep);

        // Move back to Silentport -> Dave claims once, 2nd claim reverts
        vm.startPrank(address(nav));
        fleets.setFleetMoving(charlieFleet, false);
        fleets.completeFleetMove(charlieFleet, LastmoorKeys.SILENTPORT_SALT_ZERO_HASH, LastmoorKeys.MAIN_SECTOR_ID);
        vm.stopPrank();
        vm.prank(dave);
        uint256 reward = fuelEco.claimPortRepair(ep);
        assertGt(reward, 0);
        vm.prank(dave);
        vm.expectRevert(FuelEconomy.NothingToClaim.selector);
        fuelEco.claimPortRepair(ep);
    }

    // ─── H04: K Rulings #3 & #4 — FUEL Reserve Auto-Mine, No Hard Gate, Boost+Tax, Mandatory Recall Fee & No Remote Teleport ───
    function test_H04_KRulings3And4_FuelReserveAutoMine_NoGate_MandatoryRecallFee() public {
        // Alice & Bob dock at planet1 and build Assault ships
        vm.startPrank(alice);
        planets.dock(aliceFleet, planet1, 10);
        uint256 aliceShip = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);
        vm.stopPrank();

        vm.startPrank(bob);
        planets.dock(bobFleet, planet1, 10);
        uint256 bobShip = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);
        vm.stopPrank();

        // K Ruling #4: planetFuelReserve == 0 -> staking STILL SUCCEEDS (NO hard minimum gate!)
        assertEq(staking.planetFuelReserve(planet1), 0);
        vm.prank(alice);
        staking.stakeShip(aliceShip, planet1);
        vm.prank(bob);
        staking.stakeShip(bobShip, planet1);

        // Warp 2h with 0 FUEL reserve -> 0 auto-mine yield produced!
        uint256 veinBefore = planets.getPlanetVein(planet1);
        vm.warp(block.timestamp + 2 hours);
        staking.checkpointPlanet(planet1);
        assertEq(planets.getPlanetVein(planet1), veinBefore, "0 FUEL reserve must halt auto-mining");
        assertEq(staking.pendingAutoMine(planet1), 0);

        // Bob deposits FUEL into planetFuelReserve -> auto-mining starts with +40% boost (2 staked ships)
        vm.prank(bob);
        staking.depositPlanetFuel(planet1, 200e18);
        assertEq(staking.planetFuelReserve(planet1), 200e18);

        vm.warp(block.timestamp + 2 hours);

        // K Ruling #3: Own-planet auto-mine output credits directly to Bob's wallet
        uint256 rid = fuelEco.planetResourceType(planet1);
        if (rid == 0) rid = LastmoorKeys.ID_SILICON_IRON;
        uint256 bobMinBefore = vault.balanceOf(bob, rid);
        vm.prank(bob);
        uint256 ownerClaimed = staking.claimPlanetAutoMine(planet1);
        assertGt(ownerClaimed, 0, "owner must receive direct auto-mine + staker tax");
        assertEq(vault.balanceOf(bob, rid) - bobMinBefore, ownerClaimed);
        assertLt(staking.planetFuelReserve(planet1), 200e18, "auto-mining must burn planet FUEL reserve");

        // K Ruling #3: Own-planet ship recall STILL burns mandatory FUEL fee!
        uint256 bobFuelBefore = vault.balanceOf(bob, LastmoorKeys.ID_FUEL);
        vm.prank(bob);
        (uint256 bobShipYield, uint256 bobRecallFee) = staking.recallShip(bobShip);
        assertGt(bobShipYield, 0);
        assertGt(bobRecallFee, 0);
        assertEq(bobFuelBefore - vault.balanceOf(bob, LastmoorKeys.ID_FUEL), bobRecallFee, "own-planet recall MUST burn FUEL");

        // No remote cargo teleport: move Alice's fleet away -> recallShip reverts FleetNotAtPlanet
        vm.prank(alice);
        planets.undock(aliceFleet);
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, DEEP2_HASH, S_DEEP2);
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(MiningStakeManager.FleetNotAtPlanet.selector);
        staking.recallShip(aliceShip);

        // Return Alice to planet1 coordHash -> recall succeeds (even without berth deadlock)
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, P1_HASH, S_DEEP);
        vm.stopPrank();
        vm.prank(alice);
        (uint256 aliceYield,) = staking.recallShip(aliceShip);
        assertGt(aliceYield, 0);
    }

    // ─── H04: K Rulings #1 & #2 — One-Time Derelict Station, No Gear Battle Loot, P0 Ship Transfer Lock ───
    function test_H04_KRulings1And2_OneTimeStation_NoGearLoot_AndP0TransferLock() public {
        // Arbitrary stationId reverts
        vm.prank(alice);
        vm.expectRevert(EquipmentAndStations.StationUnavailable.selector);
        equip.startStationExplore(9999);

        // Spawn one-time derelict station at DEEP_HASH via NavigationEngine
        vm.prank(address(nav));
        uint256 sid = equip.spawnDerelictStation(DEEP_HASH, S_DEEP);

        // Alice is at P1_HASH (not DEEP_HASH) -> cannot explore
        vm.prank(alice);
        vm.expectRevert(EquipmentAndStations.StationUnavailable.selector);
        equip.startStationExplore(sid);

        // Move Alice & Bob to DEEP_HASH -> Alice explores & permanently consumes station
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, DEEP_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, DEEP_HASH, S_DEEP);
        vm.stopPrank();

        vm.prank(alice);
        equip.startStationExplore(sid);

        // Station is permanently consumed -> Bob gets StationUnavailable!
        vm.prank(bob);
        vm.expectRevert(EquipmentAndStations.StationUnavailable.selector);
        equip.startStationExplore(sid);

        // P0: Ship with equipped Ancient Gear cannot be transferred; K Ruling #2: onBattleSettled NEVER drops gear
        vm.prank(address(fleets));
        uint256 sId = ships.mintShip(bob, LastmoorKeys.SHIP_ASSAULT);
        vm.startPrank(bob);
        uint256 gearId = equip.buyAncientGearPrimary{value: 0.05 ether}();
        equip.equipAncientGear(gearId, sId);
        vm.expectRevert(ShipRegistry.ShipLocked.selector);
        ships.transferFrom(bob, charlie, sId);
        vm.stopPrank();

        uint256[] memory loserShips = new uint256[](1);
        loserShips[0] = sId;
        uint256[] memory winnerShips = new uint256[](0);
        vm.prank(address(combat));
        equip.onBattleSettled(1, alice, bob, loserShips, false);
        assertEq(equip.ownerOf(gearId), bob, "K Ruling #2: gear never looted in combat");
    }

    // ─── H04: Consumables 1-Point Repair Farming, AssetMarketplace Double-List/Dust/Planet, MarketExchange Anti-Wash ───
    function test_H04_ConsumablesProportional_AssetMarketGuards_AndMarketExchangeAntiWash() public {
        // 1. ItemConsumables: 1-point damage repair gives 0 fleet durability bump
        vm.startPrank(alice);
        planets.dock(aliceFleet, planet1, 5);
        uint256 sId = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);
        consumables.craftConsumable(LastmoorKeys.ID_REPAIR_KIT, 1);
        vm.stopPrank();

        vm.startPrank(address(combat));
        ships.applyShipCombatResult(1, 150, 0); // Pioneer at 150/500
        ships.applyShipCombatResult(sId, 999, 200); // Assault only 1 point damaged
        vm.stopPrank();
        // Unified SSOT: (150 + 999) * 10000 / 1500 = 7660 bps
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 7_660);

        vm.prank(alice);
        consumables.useRepairKit(sId);
        // 1-point repair only adds +6 bps (to 7666), never farming +2500 bps!
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 7_666, "1-point ship repair only reflects true 1/1300 hull delta");

        // 2. AssetMarketplace: blocks listing planet with active berths, double-listing ship, and 1-wei dust sale
        uint8 payEth = assetMarket.PAY_ETH();
        vm.startPrank(bob);
        planets.approve(address(assetMarket), planet1);
        vm.expectRevert(AssetMarketplace.AssetNotTradeable.selector);
        assetMarket.listAsset(address(planets), planet1, 1 ether, payEth);
        vm.stopPrank();

        vm.startPrank(alice);
        planets.undock(aliceFleet);
        ships.approve(address(assetMarket), sId);
        vm.expectRevert(AssetMarketplace.InvalidPrice.selector);
        assetMarket.listAsset(address(ships), sId, 1, payEth);

        uint256 lid = assetMarket.listAsset(address(ships), sId, 0.1 ether, payEth);
        vm.expectRevert(AssetMarketplace.AlreadyListed.selector);
        assetMarket.listAsset(address(ships), sId, 0.2 ether, payEth);
        assetMarket.cancelListing(lid);
        vm.stopPrank();

        // 3. MarketExchange: 2-address sub-threshold & repeat-pair wash trades do NOT hike dynamic tax to 1000 bps
        vm.prank(alice);
        planets.dock(aliceFleet, planet1, 4);
        vm.prank(bob);
        planets.dock(bobFleet, planet1, 4);

        uint64 hb = uint64(block.timestamp / 1 hours);
        uint16 taxBefore = market.currentDynamicTaxBps(market.hourlyTradeCount(S_DEEP, hb));
        for (uint256 i = 0; i < 5; ++i) {
            vm.prank(alice);
            uint256 oid = market.createSectorOrder(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 10e18, LastmoorKeys.ID_FUEL, 10e18);
            vm.prank(bob);
            market.fillSectorOrder(oid, bobFleet);
        }
        assertEq(market.currentDynamicTaxBps(market.hourlyTradeCount(S_DEEP, hb)), taxBefore, "sub-50e18 wash trades must not hike sector tax");

        // v2.3.2: Even >= 250e18 repeated by same pair (aged >= 1d) within same hour counts only ONCE (+10 bps)
        vm.prank(alice);
        planets.undock(aliceFleet);
        vm.prank(bob);
        planets.undock(bobFleet);
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(alice);
        planets.dock(aliceFleet, planet1, 4);
        vm.prank(bob);
        planets.dock(bobFleet, planet1, 4);
        uint64 hb2 = uint64(world.gameTime() / 1 hours);
        uint16 taxBefore2 = market.currentDynamicTaxBps(market.hourlyTradeCount(S_DEEP, hb2));
        for (uint256 i = 0; i < 4; ++i) {
            vm.prank(alice);
            uint256 oid = market.createSectorOrder(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 300e18, LastmoorKeys.ID_FUEL, 300e18);
            vm.prank(bob);
            market.fillSectorOrder(oid, bobFleet);
        }
        assertEq(market.currentDynamicTaxBps(market.hourlyTradeCount(S_DEEP, hb2)), taxBefore2 + 10, "same pair within 1h counts at most once (+10 bps)");
    }

    // ─── v2.3.3 Regression: K Rulings 1A (Coord Verify+Expose), 2C (Commit-Scaled Lock), WO-1 (PortRepair), WO-2 (Unified SSOT) ───
    function test_V233_KRulings_1A_2C_UnifiedDurability_AndPortRepair() public {
        // 1. WO-1: Undamaged newcomer fleet joins Port Repair Pool with pure age weight 100
        vm.prank(charlie);
        uint256 charlieFleet = fleets.mintPioneer(hex"01", keccak256("v233_charlie"));
        uint64 ep = world.gameTime() / 3600;
        vm.prank(charlie);
        fuelEco.joinPortRepair(charlieFleet);
        assertEq(fuelEco.epochFleetWeight(ep, charlieFleet), 100, "WO-1: undamaged newcomer gets weight 100");

        // 2. WO-2: Unified Ship/Fleet Durability SSOT across damage (<20% -> DISABLED), repair (>=20% -> ACTIVE), stake/unstake
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, DEEP_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, DEEP_HASH, S_DEEP);
        vm.stopPrank();

        // Damage Alice's sole Pioneer to 45/500 (9% < 20%) -> fleet immediately STATUS_DISABLED!
        vm.prank(address(combat));
        ships.applyShipCombatResult(1, 45, 0);
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 900);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_DISABLED);

        // Emergency repair restores Pioneer above 20% (105/500 = 21%) -> fleet immediately STATUS_ACTIVE!
        vm.prank(alice);
        ships.emergencyRepairShip(1);
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 2_100);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_ACTIVE);

        // 3. Ruling 1A: Extreme coord reverts cleanly with InvalidCoord() (no panic); out-of-range reverts InvalidTarget()
        uint32[3] memory deepCoord = [uint32(32776), uint32(32768), uint32(32768)];
        vm.startPrank(alice);
        vm.expectRevert(LastmoorKeys.InvalidCoord.selector);
        radar.challengeTarget(aliceFleet, bob, [type(uint32).max, uint32(32768), uint32(32768)], DEEP_SALT, deepCoord);
        vm.expectRevert(LastmoorKeys.InvalidCoord.selector);
        radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, [uint32(65536), uint32(32768), uint32(32768)]);
        // Out of radar range (distSq > 256, same sector boundary check -> 17 units away in adjacent sector fails sector check; 20 units away fails range)
        vm.expectRevert(CombatRadar.InvalidTarget.selector);
        radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, [uint32(32796), uint32(32768), uint32(32768)]);
        vm.stopPrank();

        // 4. Ruling 2C: Commit-triggered spatial lock scaled by formation size (4 ships -> 120s), escape refunds deposit!
        vm.startPrank(address(fleets));
        uint256 a2 = ships.mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        uint256 a3 = ships.mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        uint256 a4 = ships.mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        vm.stopPrank();

        vm.prank(alice);
        uint256 cid = radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, deepCoord);
        // Before commit: lockAt == 0, not spatially locked even after 200s
        (,,,, uint64 lockAt0,,,) = radar.challenges(cid);
        assertEq(lockAt0, 0);
        vm.warp(block.timestamp + 200);
        assertFalse(radar.hasActiveSpatialLock(bobFleet));

        // Alice commits 4 ships -> escape window = 60 + (4-1)*20 = 120s
        uint256[] memory aIds = new uint256[](4);
        aIds[0] = 1;
        aIds[1] = a2;
        aIds[2] = a3;
        aIds[3] = a4;
        uint256 aliceFuelBefore = vault.balanceOf(alice, LastmoorKeys.ID_FUEL);
        uint64 commitTime = world.gameTime();
        bytes32 h2c = combat.computeCommitHash(cid, alice, aIds, keccak256("s2c"));
        vm.prank(alice);
        combat.commitFormation(cid, aIds, h2c);
        (,,,, uint64 lockAt1,,,) = radar.challenges(cid);
        assertEq(lockAt1, commitTime + 120, "4 ships -> 120s escape window");

        // At +119s Bob is STILL unlocked and escapes via move -> Alice's deposit refunded & ships unlocked!
        vm.warp(block.timestamp + 119);
        assertFalse(radar.hasActiveSpatialLock(bobFleet));
        vm.startPrank(address(nav));
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, DEEP2_HASH, S_DEEP2);
        vm.stopPrank();
        radar.escapeChallenge(cid);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), aliceFuelBefore, "attacker deposit refunded on escape");
        assertFalse(ships.isShipLocked(a2), "attacker ships unlocked on escape");
    }

    // ─── v2.3.4: On-Chain Poseidon2 Exact coordHash Verification + Close FleetRegistry Dual-Ledger Residuals ───
    function test_V234_Poseidon2ExactCoordVerify_AndNoFleetEmergencyDesync() public {
        // 1. Bit-exact match against real Noir/Barretenberg BN254 Poseidon2 test vectors (circuits/spawn & move_abs)
        assertEq(
            poseidon2.hashCoord([uint32(32771), uint32(32769), uint32(32775)], bytes32(uint256(987654321))),
            bytes32(0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4),
            "must match Noir spawn H1 vector bit-for-bit"
        );
        assertEq(
            poseidon2.hashCoord([uint32(32781), uint32(32764), uint32(32778)], bytes32(uint256(222222222))),
            bytes32(0x2e3e0ed02b8d14b248661f6f3019460df24c2467e475797e5c1842a1c5a7c6ad),
            "must match Noir move_abs H2 vector bit-for-bit"
        );
        vm.expectRevert(Poseidon2Hasher.InvalidFieldElement.selector);
        poseidon2.hashCoord([uint32(32771), uint32(32769), uint32(32775)], bytes32(0));
        uint256 fr = poseidon2.BN254_FR();
        vm.expectRevert(Poseidon2Hasher.InvalidFieldElement.selector);
        poseidon2.hashCoord([uint32(32771), uint32(32769), uint32(32775)], bytes32(fr));

        // Move both fleets to non-planet DEEP_HASH at [32776, 32768, 32768] with DEEP_SALT
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, DEEP_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, DEEP_HASH, S_DEEP);
        vm.stopPrank();

        uint32[3] memory trueCoord = [uint32(32776), uint32(32768), uint32(32768)];
        uint32[3] memory fakeSameSectorCoord = [uint32(32777), uint32(32768), uint32(32768)];

        // 2. CombatRadar.challengeTarget rejects fake coord in same sector or wrong salt
        vm.startPrank(alice);
        vm.expectRevert(LastmoorKeys.InvalidCoord.selector);
        radar.challengeTarget(aliceFleet, bob, fakeSameSectorCoord, DEEP_SALT, trueCoord);
        vm.expectRevert(LastmoorKeys.InvalidCoord.selector);
        radar.challengeTarget(aliceFleet, bob, trueCoord, bytes32(uint256(999999)), trueCoord);
        uint256 cid = radar.challengeTarget(aliceFleet, bob, trueCoord, DEEP_SALT, trueCoord);
        assertGt(cid, 0, "true coord + salt must succeed");
        vm.stopPrank();

        // 3. MarketExchange.createDeepSpaceOrder rejects fake coord in same sector or wrong salt
        vm.prank(address(planets));
        vault.creditFleetCargo(bobFleet, LastmoorKeys.ID_SILICON_IRON, 50e18);
        // Clear active challenge on bob first via escape
        vm.warp(block.timestamp + 20 minutes);
        combat.resolveTimeout(cid);

        vm.startPrank(bob);
        vm.expectRevert(MarketExchange.CoordHashMismatch.selector);
        market.createDeepSpaceOrder(bobFleet, fakeSameSectorCoord, DEEP_SALT, LastmoorKeys.ID_SILICON_IRON, 50e18, LastmoorKeys.ID_FUEL, 10e18);
        vm.expectRevert(MarketExchange.CoordHashMismatch.selector);
        market.createDeepSpaceOrder(bobFleet, trueCoord, bytes32(uint256(999999)), LastmoorKeys.ID_SILICON_IRON, 50e18, LastmoorKeys.ID_FUEL, 10e18);
        uint256 oid = market.createDeepSpaceOrder(bobFleet, trueCoord, DEEP_SALT, LastmoorKeys.ID_SILICON_IRON, 50e18, LastmoorKeys.ID_FUEL, 10e18);
        assertGt(oid, 0, "true coord + salt P2P order must succeed");
        market.cancelDeepSpaceOrder(oid);
        vm.stopPrank();

        // 4. FleetRegistry dual-ledger residuals closed:
        //    - emergencySelfRepair reverts InvalidState() when SHIP_REGISTRY is registered
        //    - dead entrypoints applyCombatDamage & repairFleet removed from bytecode
        vm.prank(address(combat));
        ships.applyShipCombatResult(1, 0, 0);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_DISABLED);
        vm.prank(alice);
        vm.expectRevert(FleetRegistry.InvalidState.selector);
        fleets.emergencySelfRepair(aliceFleet);

        (bool okDmg,) = address(fleets).call(abi.encodeWithSignature("applyCombatDamage(uint256,uint16)", aliceFleet, 100));
        assertFalse(okDmg, "applyCombatDamage dead code must not exist");
        (bool okRep,) = address(fleets).call(abi.encodeWithSignature("repairFleet(uint256,uint16)", aliceFleet, 100));
        assertFalse(okRep, "repairFleet dead code must not exist");
    }
}
