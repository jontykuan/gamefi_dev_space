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
import {MiningStakeManager} from "../src/MiningStakeManager.sol";
import {ItemConsumables} from "../src/ItemConsumables.sol";
import {EquipmentAndStations} from "../src/EquipmentAndStations.sol";
import {AssetMarketplace} from "../src/AssetMarketplace.sol";
import {LastmoorKeys, IShipRegistry} from "../src/interfaces/ILastmoorV2.sol";
import {IRandomnessBeacon} from "../src/interfaces/IRandomnessBeacon.sol";

contract MockW2Verifier {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

contract MockDrandBeacon is IRandomnessBeacon {
    uint64 public round = 100;
    mapping(uint64 => bytes32) public rounds;

    function currentRound() external view returns (uint64) {
        return round;
    }

    function targetRoundAfter(uint64 delayRounds) external view returns (uint64) {
        return round + delayRounds;
    }

    function getRandomness(uint64 r) external view returns (bytes32 randomness, bool fulfilled) {
        randomness = rounds[r];
        fulfilled = randomness != bytes32(0);
    }

    function fulfillOrGet(uint64 r, bytes calldata) external returns (bytes32 randomness) {
        if (rounds[r] == bytes32(0)) {
            rounds[r] = keccak256(abi.encode("drand", r));
        }
        return rounds[r];
    }

    function setRandomness(uint64 r, bytes32 val) external {
        rounds[r] = val;
    }
}

/// @title LastmoorV23Wave2Test
/// @notice Full verification suite for v2.3 Wave 2 (E05-E06) & ADR-005 Goldfish Audit invariants.
contract LastmoorV23Wave2Test is Test {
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
    MiningStakeManager staking;
    ItemConsumables consumables;
    EquipmentAndStations equip;
    AssetMarketplace assetMarket;
    MockDrandBeacon beacon;
    MockW2Verifier verifier;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address charlie = makeAddr("charlie");

    uint64 constant S_DEEP = (uint64(4097) << 32) | (uint64(4096) << 16) | 4096;
    bytes32 constant P1_HASH = keccak256("w2_planet_1");
    bytes32 constant DEEP_HASH = keccak256("w2_deep_space");

    uint256 aliceFleet;
    uint256 bobFleet;
    uint256 alicePioneer;
    uint256 bobPioneer;
    uint256 planet1;

    receive() external payable {}
    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external pure returns (bytes4) { return 0xf23a6e61; }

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
        staking = new MiningStakeManager(address(world));
        consumables = new ItemConsumables(address(world));
        equip = new EquipmentAndStations(address(world));
        assetMarket = new AssetMarketplace(address(world));
        beacon = new MockDrandBeacon();
        verifier = new MockW2Verifier();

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
        world.setModule(LastmoorKeys.MINING_STAKE_MANAGER, address(staking));
        world.setModule(LastmoorKeys.ITEM_CONSUMABLES, address(consumables));
        world.setModule(LastmoorKeys.EQUIPMENT_AND_STATIONS, address(equip));
        world.setModule(LastmoorKeys.ASSET_MARKETPLACE, address(assetMarket));
        world.setModule(LastmoorKeys.DRAND_BEACON, address(beacon));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(verifier));
        world.unpause();

        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        vm.deal(charlie, 10 ether);

        vm.prank(alice);
        aliceFleet = fleets.mintPioneer(hex"01", keccak256("w2_alice"));
        alicePioneer = 1;

        vm.prank(bob);
        bobFleet = fleets.mintPioneer(hex"01", keccak256("w2_bob"));
        bobPioneer = 2;

        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, P1_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, P1_HASH, S_DEEP);
        planet1 = planets.discoverPlanet(bob, P1_HASH, S_DEEP);
        vault.mintResource(alice, LastmoorKeys.ID_FUEL, 20_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_RESONANCE_CRYSTAL, 10_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_HEX_STEEL, 10_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_FUEL, 20_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_HEX_STEEL, 10_000e18);
        vm.stopPrank();

        vm.startPrank(bob);
        fuelEconomy.upgradeFuelExtractor(planet1);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_SHIPYARD);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_SHIPYARD);
        planets.upgradeBuilding(planet1, LastmoorKeys.LINE_REFINING);
        vm.stopPrank();
    }

    function _runBattle3v1(uint256 cid, uint256 a1, uint256 a2, uint256 a3, uint256 b1) internal {
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, DEEP_HASH, S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, DEEP_HASH, S_DEEP);
        vm.stopPrank();

        vm.startPrank(address(radar));
        vault.lockLootSnapshot(cid, bobFleet);
        combat.registerChallenge(cid, aliceFleet, bobFleet, alice, bob, uint64(block.timestamp + 600));
        vm.stopPrank();

        uint256[] memory attIds = new uint256[](3);
        attIds[0] = a1;
        attIds[1] = a2;
        attIds[2] = a3;
        uint16[] memory attPerm = new uint16[](3);
        attPerm[0] = 0;
        attPerm[1] = 1;
        attPerm[2] = 2;
        bytes32 attSalt = keccak256("att");
        bytes32 attHash = combat.computeCommitHash(cid, alice, attIds, attSalt);

        uint256[] memory defIds = new uint256[](1);
        defIds[0] = b1;
        uint16[] memory defPerm = new uint16[](1);
        defPerm[0] = 0;
        bytes32 defSalt = keccak256("def");
        bytes32 defHash = combat.computeCommitHash(cid, bob, defIds, defSalt);

        vm.prank(alice);
        combat.commitFormation(cid, attIds, attHash);
        vm.prank(bob);
        combat.commitFormation(cid, defIds, defHash);

        vm.prank(alice);
        combat.revealFormation(cid, attPerm, attSalt);
        vm.prank(bob);
        combat.revealFormation(cid, defPerm, defSalt);

        combat.settleCombatBatch(cid, 50);
    }

    // ─── E05: Staked Ship Mining & Recall Fuel to New Planet Owner + Cargo Loot Entry ───
    function test_E05_MiningStakeRecall_PaysNewPlanetOwnerAndEntersCargoLoot() public {
        vm.startPrank(alice);
        planets.dock(aliceFleet, planet1, 10);
        uint256 assaultId = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);

        vm.expectRevert(MiningStakeManager.PioneerCannotStake.selector);
        staking.stakeShip(alicePioneer, planet1);

        staking.stakeShip(assaultId, planet1);
        assertEq(ships.getShip(assaultId).stakedPlanetId, uint64(planet1));
        vm.stopPrank();

        // Bob funds planet FUEL reserve for auto-mining (K Ruling #4)
        vm.prank(bob);
        staking.depositPlanetFuel(planet1, 1000e18);

        // v2.3.1: Planet cannot be transferred while ships are staked or fleets docked
        vm.prank(bob);
        vm.expectRevert(PlanetManager.InvalidState.selector);
        planets.transferFrom(bob, charlie, planet1);

        uint256 veinBefore = planets.getPlanetVein(planet1);
        uint256 bobFuelBefore = vault.balanceOf(bob, LastmoorKeys.ID_FUEL);
        uint256 rid = fuelEconomy.planetResourceType(planet1);
        if (rid == 0) rid = LastmoorKeys.ID_SILICON_IRON;

        vm.warp(block.timestamp + 3 hours);

        vm.prank(alice);
        (uint256 netYield, uint256 fuelFee) = staking.recallShip(assaultId);

        assertGt(netYield, 0, "recalled ship must yield minerals");
        assertEq(fuelFee, 13e18, "10e18 base + 3h * 1e18/h");
        assertEq(vault.balanceOf(bob, LastmoorKeys.ID_FUEL) - bobFuelBefore, fuelFee, "fee paid to planet owner");
        assertEq(vault.fleetCargo(aliceFleet, rid), netYield, "recalled yield credited to fleet cargo for loot snapshots");
        assertLt(planets.getPlanetVein(planet1), veinBefore, "planet vein decremented");
        assertEq(ships.getShip(assaultId).stakedPlanetId, 0, "ship unstaked");

        // After undock + recall, planet transfer succeeds
        vm.prank(alice);
        planets.undock(aliceFleet);
        vm.prank(bob);
        planets.transferFrom(bob, charlie, planet1);
        assertEq(planets.ownerOf(planet1), charlie);
    }

    // ─── E05: Consumables Crafting, Usage & Adversarial Guards ───
    function test_E05_ItemConsumables_CraftUseAndAdversarialGuards() public {
        vm.startPrank(alice);
        planets.dock(aliceFleet, planet1, 5);
        uint256 assaultId = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);

        consumables.craftConsumable(LastmoorKeys.ID_REPAIR_KIT, 2);
        consumables.craftConsumable(LastmoorKeys.ID_SHIELD_CELL, 2);
        consumables.craftConsumable(LastmoorKeys.ID_TOW_BEACON, 1);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_REPAIR_KIT), 2);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_SHIELD_CELL), 2);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_TOW_BEACON), 1);

        vm.expectRevert(ItemConsumables.ShipAlreadyFull.selector);
        consumables.useRepairKit(assaultId);
        vm.expectRevert(ItemConsumables.ShipAlreadyFull.selector);
        consumables.useShieldCell(assaultId);
        vm.stopPrank();

        vm.prank(address(combat));
        ships.applyShipCombatResult(assaultId, 150, 0);
        assertTrue(ships.isDisabled(assaultId));
        // Unified SSOT: (500 Pioneer + 150 Assault) * 10000 / 1500 = 4333 bps
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 4_333);

        vm.startPrank(alice);
        consumables.useRepairKit(assaultId);
        consumables.useShieldCell(assaultId);
        vm.stopPrank();

        IShipRegistry.Ship memory s = ships.getShip(assaultId);
        assertEq(s.durability, 550, "+40% of 1000 maxDurability");
        assertEq(s.shield, 100, "+50% of 200 maxShield");
        // Unified SSOT: (500 Pioneer + 550 Assault) * 10000 / 1500 = 7000 bps
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 7_000, "unified fleet durability synced from ShipRegistry SSOT");
        assertFalse(ships.isDisabled(assaultId));

        vm.startPrank(alice);
        staking.stakeShip(assaultId, planet1);
        vm.expectRevert(ItemConsumables.ShipUnavailable.selector);
        consumables.useRepairKit(assaultId);
        vm.stopPrank();
    }

    // ─── E06: Standard Gear, Ancient Gear Sale/Equip/TransferLock & Combat Defeat Drop ───
    function test_E06_EquipmentBonuses_AncientGearSaleDropAndTransferLock() public {
        vm.startPrank(alice);
        planets.dock(aliceFleet, planet1, 4);
        uint256 a1 = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);
        uint256 a2 = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);
        uint256 a3 = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);
        equip.installStandardGear(a1, planet1, true);
        planets.undock(aliceFleet);
        vm.stopPrank();

        vm.startPrank(bob);
        planets.dock(bobFleet, planet1, 4);
        uint256 b1 = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);
        equip.installStandardGear(b1, planet1, false);
        uint256 gearId = equip.buyAncientGearPrimary{value: 0.05 ether}();
        assertEq(equip.tokenURI(gearId), "https://lastmoor.gg/meta/ancient-gear/1");
        equip.equipAncientGear(gearId, b1);
        planets.undock(bobFleet);

        vm.expectRevert(EquipmentAndStations.GearEquipped.selector);
        equip.transferFrom(bob, charlie, gearId);
        vm.stopPrank();

        (uint16 bAtk, uint16 bDef) = equip.getShipBonuses(b1);
        assertEq(bAtk, 11_000);
        assertEq(bDef, 10_700);

        uint256 balBefore = address(this).balance;
        equip.withdrawTreasury(address(this));
        assertEq(address(this).balance - balBefore, 0.05 ether);

        // P0 fix: ship with equipped Ancient Gear cannot be transferred
        vm.prank(bob);
        vm.expectRevert(ShipRegistry.ShipLocked.selector);
        ships.transferFrom(bob, charlie, b1);

        // K Ruling #2: Equipment & items are NEVER lootable in combat -> Ancient Gear stays with Bob
        _runBattle3v1(777, a1, a2, a3, b1);

        assertEq(equip.ownerOf(gearId), bob, "K Ruling #2: Ancient Gear must NEVER drop in combat");
        assertEq(equip.equippedToShip(gearId), b1, "Ancient Gear remains equipped");
        assertEq(equip.shipEquippedAncientGear(b1), gearId);

        (,, uint8 condAfter) = equip.shipStdGear(b1);
        assertEq(condAfter, 80, "standard gear condition degraded by 20");
        vm.prank(bob);
        equip.repairStandardGear(b1);
        (,, uint8 condRepaired) = equip.shipStdGear(b1);
        assertEq(condRepaired, 100);
    }

    // ─── E06: Drand Two-Step Derelict Station Explore & Vanguard Blueprint Redemption ───
    function test_E06_DrandStationExplore_AndVanguardBlueprintRedemption() public {
        // K Ruling #1: Derelict station must be spawned by NavigationEngine & is one-time consumable
        vm.prank(address(nav));
        uint256 sid = equip.spawnDerelictStation(P1_HASH, S_DEEP);
        vm.prank(alice);
        equip.startStationExplore(sid);
        // Second explore on consumed station MUST revert
        vm.prank(bob);
        vm.expectRevert(EquipmentAndStations.StationUnavailable.selector);
        equip.startStationExplore(sid);
        (, uint64 targetRound, bool active) = equip.exploreSessions(alice);
        assertTrue(active);

        vm.prank(alice);
        vm.expectRevert(EquipmentAndStations.RandomnessNotReady.selector);
        equip.claimStationExplore();

        beacon.setRandomness(targetRound, keccak256("deterministic_drand_seed"));
        vm.prank(alice);
        (uint8 rewardType, uint256 rewardVal) = equip.claimStationExplore();
        assertTrue(rewardType >= 1 && rewardType <= 4 && rewardVal > 0);

        vm.prank(address(equip));
        vault.mintResource(alice, LastmoorKeys.ID_BLUEPRINT_VANGUARD, 1);

        vm.startPrank(alice);
        planets.dock(aliceFleet, planet1, 4);

        vm.expectRevert(ShipRegistry.InvalidShipType.selector);
        ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_VANGUARD);

        uint256 vanguardId = equip.redeemVanguardBlueprint(planet1);
        vm.stopPrank();

        IShipRegistry.Ship memory v = ships.getShip(vanguardId);
        assertEq(v.shipType, LastmoorKeys.SHIP_VANGUARD);
        assertEq(v.maxDurability, 1800);
        assertEq(v.maxShield, 600);
        assertEq(v.attack, 240);
        assertEq(v.cargoCap, 1200);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_BLUEPRINT_VANGUARD), 0);
    }

    // ─── E06: Non-Custodial AssetMarketplace (Tax Only, No Royalties, No Self-Trade) & tokenURI ───
    function test_E06_AssetMarketplace_NonCustodialTaxNoSelfTradeAndTokenURI() public {
        uint8 payEth = assetMarket.PAY_ETH();
        uint8 payHex = assetMarket.PAY_HEX_STEEL();

        vm.startPrank(alice);
        planets.dock(aliceFleet, planet1, 4);
        uint256 assaultId = ships.buildShipAtShipyard(planet1, LastmoorKeys.SHIP_ASSAULT);
        planets.undock(aliceFleet);

        assertEq(ships.tokenURI(assaultId), "https://lastmoor.gg/meta/ships/3");
        assertEq(planets.tokenURI(planet1), "https://lastmoor.gg/meta/planets/1");

        ships.approve(address(assetMarket), alicePioneer);
        vm.expectRevert(AssetMarketplace.AssetNotTradeable.selector);
        assetMarket.listAsset(address(ships), alicePioneer, 1 ether, payEth);

        ships.approve(address(assetMarket), assaultId);
        uint256 lid = assetMarket.listAsset(address(ships), assaultId, 1 ether, payEth);

        vm.expectRevert(AssetMarketplace.SelfTradeForbidden.selector);
        assetMarket.buyAsset{value: 1 ether}(lid);
        vm.stopPrank();

        vm.prank(bob);
        assetMarket.buyAsset{value: 1 ether}(lid);
        assertEq(ships.ownerOf(assaultId), bob);
        assertEq(assetMarket.pendingEth(alice), 0.95 ether);
        assertEq(assetMarket.pendingEth(address(this)), 0.05 ether);

        uint256 aliceEthBefore = alice.balance;
        vm.prank(alice);
        assetMarket.withdrawEth();
        assertEq(alice.balance - aliceEthBefore, 0.95 ether);

        vm.startPrank(bob);
        planets.approve(address(assetMarket), planet1);
        uint256 pLid = assetMarket.listAsset(address(planets), planet1, 1000e18, payHex);
        vm.stopPrank();

        uint256 bobHexBefore = vault.balanceOf(bob, LastmoorKeys.ID_HEX_STEEL);
        uint256 treasuryHexBefore = vault.balanceOf(address(this), LastmoorKeys.ID_HEX_STEEL);

        vm.prank(alice);
        assetMarket.buyAsset(pLid);

        assertEq(planets.ownerOf(planet1), alice);
        assertEq(vault.balanceOf(bob, LastmoorKeys.ID_HEX_STEEL) - bobHexBefore, 950e18, "95% to seller");
        assertEq(vault.balanceOf(address(this), LastmoorKeys.ID_HEX_STEEL) - treasuryHexBefore, 50e18, "5% market tax");
    }
}
