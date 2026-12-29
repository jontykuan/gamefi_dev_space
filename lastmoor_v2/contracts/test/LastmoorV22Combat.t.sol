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
import {Poseidon2Hasher} from "../src/crypto/Poseidon2Hasher.sol";
import {LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";

contract MockAlwaysTrueVerifier {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

contract LastmoorV22CombatTest is Test {
    WorldCore world;
    ResourceVault vault;
    ShipRegistry ships;
    FleetRegistry fleets;
    NavigationEngine nav;
    PlanetManager planets;
    FuelEconomy fuelEconomy;
    CombatRadar radar;
    CombatEngine combat;
    MockAlwaysTrueVerifier verifier;
    Poseidon2Hasher poseidon2;
    bytes32 constant DEEP_SALT = bytes32(uint256(123456789));

    address owner = address(0xA001);
    address alice = address(0xB001);
    address bob = address(0xC001);
    address charlie = address(0xD001);
    address bot = address(0xE001);

    uint256 aliceFleet;
    uint256 bobFleet;
    uint256 alicePioneer;
    uint256 bobPioneer;

    uint64 constant S_DEEP = (uint64(4097) << 32) | (uint64(4096) << 16) | 4096;

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.startPrank(owner);
        world = new WorldCore(owner);
        vault = new ResourceVault(address(world));
        ships = new ShipRegistry(address(world));
        fleets = new FleetRegistry(address(world));
        nav = new NavigationEngine(address(world));
        planets = new PlanetManager(address(world));
        fuelEconomy = new FuelEconomy(address(world));
        radar = new CombatRadar(address(world));
        combat = new CombatEngine(address(world));
        verifier = new MockAlwaysTrueVerifier();
        poseidon2 = new Poseidon2Hasher();

        world.pause();
        world.setModule(LastmoorKeys.RESOURCE_VAULT, address(vault));
        world.setModule(LastmoorKeys.SHIP_REGISTRY, address(ships));
        world.setModule(LastmoorKeys.FLEET_REGISTRY, address(fleets));
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, address(nav));
        world.setModule(LastmoorKeys.PLANET_MANAGER, address(planets));
        world.setModule(LastmoorKeys.FUEL_ECONOMY, address(fuelEconomy));
        world.setModule(LastmoorKeys.COMBAT_RADAR, address(radar));
        world.setModule(LastmoorKeys.COMBAT_ENGINE, address(combat));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(verifier));
        world.setModule(LastmoorKeys.POSEIDON2_HASHER, address(poseidon2));
        world.unpause();
        vm.stopPrank();

        // Mint Alice & Bob fleets (auto-mints Pioneer ship #1 and #2)
        vm.prank(alice);
        aliceFleet = fleets.mintPioneer(hex"01", keccak256("alice_pos"));
        alicePioneer = 1;

        vm.prank(bob);
        bobFleet = fleets.mintPioneer(hex"01", keccak256("bob_pos"));
        bobPioneer = 2;

        // Move Alice & Bob into deep-space sector S_DEEP (outside Silentport safe zone)
        vm.startPrank(address(nav));
        fleets.setFleetMoving(aliceFleet, false);
        fleets.completeFleetMove(aliceFleet, poseidon2.hashCoord([uint32(32776), uint32(32768), uint32(32768)], DEEP_SALT), S_DEEP);
        fleets.setFleetMoving(bobFleet, false);
        fleets.completeFleetMove(bobFleet, keccak256("bob_deep"), S_DEEP);
        vm.stopPrank();

        // Give FUEL & non-FUEL cargo
        vm.startPrank(address(nav));
        vault.mintResource(alice, LastmoorKeys.ID_FUEL, 50_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_FUEL, 50_000e18);
        vault.mintResource(charlie, LastmoorKeys.ID_FUEL, 50_000e18);
        vault.creditFleetCargo(bobFleet, LastmoorKeys.ID_SILICON_IRON, 1_000e18);
        vault.creditFleetCargo(bobFleet, LastmoorKeys.ID_RESONANCE_CRYSTAL, 500e18);
        vault.creditFleetCargo(bobFleet, LastmoorKeys.ID_HEX_STEEL, 200e18);
        vault.creditFleetCargo(bobFleet, LastmoorKeys.ID_FUEL, 888e18); // Must NEVER be looted!
        vm.stopPrank();
    }

    function _mintShip(address to, uint16 shipType) internal returns (uint256) {
        vm.prank(address(fleets));
        return ships.mintShip(to, shipType);
    }

    function _scanChallenge(address scanner, uint256 scannerFleet) internal returns (uint256 cid) {
        vm.startPrank(scanner);
        uint256[] memory targets = radar.scanSector(scannerFleet, [uint32(32776), uint32(32768), uint32(32768)], 0, 1);
        require(targets.length > 0, "no target");
        cid = radar.challengeScannedTarget(scannerFleet, targets[0]);
        vm.stopPrank();
    }

    // ─── Test 1: Happy path commit-reveal + counter triangle + 2:1 shield + tail focus-fire + non-FUEL loot ───
    function test_CombatHappyPath_CounterShieldTailStopAndNonFuelLoot() public {
        uint256[] memory attSorted = new uint256[](4);
        attSorted[0] = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        attSorted[1] = _mintShip(alice, LastmoorKeys.SHIP_SHIELD);
        attSorted[2] = _mintShip(alice, LastmoorKeys.SHIP_DISRUPTOR);
        attSorted[3] = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);

        uint256[] memory defSorted = new uint256[](3);
        defSorted[0] = bobPioneer;
        defSorted[1] = _mintShip(bob, LastmoorKeys.SHIP_SHIELD);
        defSorted[2] = _mintShip(bob, LastmoorKeys.SHIP_DISRUPTOR);

        uint256 cid = _scanChallenge(alice, aliceFleet);
        uint256 aliceFuelBefore = vault.balanceOf(alice, LastmoorKeys.ID_FUEL);

        {
            uint256[] memory defOrdered = new uint256[](3);
            defOrdered[0] = defSorted[1];
            defOrdered[1] = defSorted[2];
            defOrdered[2] = bobPioneer;

            bytes32 attSalt = keccak256("alice_secret_salt");
            bytes32 defSalt = keccak256("bob_secret_salt");

            {
                bytes32 _h = combat.computeCommitHash(cid, alice, attSorted, attSalt);
                vm.prank(alice);
                combat.commitFormation(cid, attSorted, _h);
            }
            assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), aliceFuelBefore - 800e18);

            {
                bytes32 _h = combat.computeCommitHash(cid, bob, defOrdered, defSalt);
                vm.prank(bob);
                combat.commitFormation(cid, defSorted, _h);
            }
            assertEq(combat.getBattle(cid).phase, combat.PHASE_REVEAL());

            uint16[] memory attPerm = new uint16[](4);
            attPerm[0] = 0;
            attPerm[1] = 1;
            attPerm[2] = 2;
            attPerm[3] = 3;
            vm.prank(alice);
            combat.revealFormation(cid, attPerm, attSalt);

            uint16[] memory defPerm = new uint16[](3);
            defPerm[0] = 1;
            defPerm[1] = 2;
            defPerm[2] = 0;
            vm.prank(bob);
            combat.revealFormation(cid, defPerm, defSalt);
        }

        combat.settleCombatBatch(cid, 50);
        assertEq(combat.getBattle(cid).phase, combat.PHASE_DONE());

        // Verify exact durability & shield write-back
        assertEq(ships.getShip(attSorted[0]).shield, 140);
        assertEq(ships.getShip(attSorted[0]).durability, 1000);
        assertEq(ships.getShip(defSorted[1]).shield, 374);
        assertEq(ships.getShip(defSorted[1]).durability, 1400);
        assertEq(ships.getShip(defSorted[2]).shield, 216);
        assertEq(ships.getShip(defSorted[2]).durability, 1100);
        assertEq(ships.getShip(bobPioneer).shield, 0);
        assertEq(ships.getShip(bobPioneer).durability, 238);

        // Attacker remaining ratio = 4500/4500 = 10000 bps; Defender = 2738/3000 = 9126 bps -> lootBps = 874
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), aliceFuelBefore);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_SILICON_IRON), (1_000e18 * 874) / 10_000);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_RESONANCE_CRYSTAL), (500e18 * 874) / 10_000);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_HEX_STEEL), (200e18 * 874) / 10_000);
        assertEq(vault.fleetCargo(bobFleet, LastmoorKeys.ID_FUEL), 888e18);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_FUEL), 0);
        assertFalse(ships.isShipLocked(attSorted[0]));
        assertFalse(ships.isShipLocked(bobPioneer));
    }

    // ─── Test 2: Tail-Stop rule (focus fire stops at 0 durability, never cascades) ───
    function test_TailStopRule_DoesNotCascade() public {
        // Alice brings 6 Assaults (180*1.4=252 vs Pioneer); Bob brings 1 Shield + 1 Pioneer (tail)
        // Pair 0: a1 vs b1; Pair 1: a2 vs bobPioneer -> bobPioneer dur 490, shd 0
        // Extra 0 (a3): 490 - 252 = 238; Extra 1 (a4): 238 - 252 = 0 (tail hits 0!)
        // Extra 2 (a5) & Extra 3 (a6): MUST STOP! b1 MUST NOT take any extra damage.
        uint256[] memory attIds = new uint256[](6);
        for (uint256 i = 0; i < 6; ++i) {
            attIds[i] = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        }
        uint256 b1 = _mintShip(bob, LastmoorKeys.SHIP_SHIELD);
        uint256 cid = _scanChallenge(alice, aliceFleet);

        uint256[] memory defSorted = new uint256[](2);
        defSorted[0] = bobPioneer;
        defSorted[1] = b1;
        uint256[] memory defOrdered = new uint256[](2);
        defOrdered[0] = b1;
        defOrdered[1] = bobPioneer;

        bytes32 sA = keccak256("sA");
        bytes32 sB = keccak256("sB");
        {
            bytes32 _h = combat.computeCommitHash(cid, alice, attIds, sA);
            vm.prank(alice);
            combat.commitFormation(cid, attIds, _h);
        }
        {
            bytes32 _h = combat.computeCommitHash(cid, bob, defOrdered, sB);
            vm.prank(bob);
            combat.commitFormation(cid, defSorted, _h);
        }

        uint16[] memory pA = new uint16[](6);
        for (uint16 i = 0; i < 6; ++i) pA[i] = i;
        uint16[] memory pB = new uint16[](2);
        pB[0] = 1;
        pB[1] = 0;

        vm.prank(alice);
        combat.revealFormation(cid, pA, sA);
        vm.prank(bob);
        combat.revealFormation(cid, pB, sB);

        combat.settleCombatBatch(cid, 50);

        assertEq(ships.getShip(bobPioneer).durability, 0);
        // b1 only took pair 0 hit from a1 (shd 374, dur 1400) — untouched by a5/a6!
        assertEq(ships.getShip(b1).shield, 374);
        assertEq(ships.getShip(b1).durability, 1400);
        // Bob now has 1 disabled active ship (bobPioneer at 0 durability)
        assertEq(ships.disabledActiveShipCount(bob), 1);
        assertTrue(ships.hasDisabledActiveShip(bob));
    }

    // ─── Test 3: Disabled ship blocks movement & attacking, CAN meatshield (0 dmg), blocks transfer ───
    function test_DisabledShipLocksAndMeatshieldZeroDamage() public {
        uint256 a1 = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        uint256 b1 = _mintShip(bob, LastmoorKeys.SHIP_ASSAULT);

        // Damage b1 down to 20% (200/1000) -> DISABLED
        vm.prank(address(combat));
        ships.applyShipCombatResult(b1, 200, 0);
        assertTrue(ships.isDisabled(b1));
        assertEq(ships.disabledActiveShipCount(bob), 1);

        // Bob cannot transfer disabled ship to bypass lock
        vm.prank(bob);
        vm.expectRevert(ShipRegistry.ShipDisabled.selector);
        ships.transferFrom(bob, charlie, b1);

        // Bob cannot move fleet while holding disabled ship
        vm.prank(address(nav));
        vm.expectRevert(FleetRegistry.DisabledShipInFleet.selector);
        fleets.setFleetMoving(bobFleet, false);

        // Bob cannot scan to initiate combat while holding disabled ship
        vm.prank(bob);
        vm.expectRevert(CombatRadar.FleetCannotScan.selector);
        radar.scanSector(bobFleet, [uint32(32776), uint32(32768), uint32(32768)], 0, 1);

        uint256[] memory bobBatch = new uint256[](1);
        bobBatch[0] = b1;

        // Alice challenges Bob -> Bob CAN stake disabled b1 as meatshield, and b1 deals 0 damage!
        uint256 cid = _scanChallenge(alice, aliceFleet);
        uint256[] memory aBatch = new uint256[](1);
        aBatch[0] = a1;
        uint16[] memory p1 = new uint16[](1);
        p1[0] = 0;

        {
            bytes32 _h = combat.computeCommitHash(cid, alice, aBatch, bytes32(uint256(1)));
            vm.prank(alice);
            combat.commitFormation(cid, aBatch, _h);
        }
        {
            bytes32 _h = combat.computeCommitHash(cid, bob, bobBatch, bytes32(uint256(2)));
            vm.prank(bob);
            combat.commitFormation(cid, bobBatch, _h);
        }
        vm.prank(alice);
        combat.revealFormation(cid, p1, bytes32(uint256(1)));
        vm.prank(bob);
        combat.revealFormation(cid, p1, bytes32(uint256(2)));
        combat.settleCombatBatch(cid, 20);

        // Alice's a1 took ZERO damage from disabled b1!
        assertEq(ships.getShip(a1).shield, 200);
        assertEq(ships.getShip(a1).durability, 1000);
        // Bob's b1 took 180 damage -> 200 - 180 = 20
        assertEq(ships.getShip(b1).durability, 20);

        // Repairing b1 above 20% unlocks Bob's fleet
        vm.prank(address(nav));
        vault.mintResource(bob, LastmoorKeys.ID_SILICON_IRON, 500e18);
        vm.prank(bob);
        ships.emergencyRepairShip(b1);
        assertEq(ships.disabledActiveShipCount(bob), 0);
        assertFalse(ships.hasDisabledActiveShip(bob));
    }

    // ─── Test 4: Soulbound Pioneer, Combat Transfer Lock & Non-FUEL Cargo Lock ───
    function test_SoulboundAndLocksDuringCombat() public {
        // Pioneer is strictly soulbound
        vm.prank(alice);
        vm.expectRevert(ShipRegistry.SoulboundPioneer.selector);
        ships.transferFrom(alice, charlie, alicePioneer);

        uint256 a1 = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        uint256 cid = _scanChallenge(alice, aliceFleet);

        uint256[] memory aBatch = new uint256[](1);
        aBatch[0] = a1;
        vm.prank(alice);
        combat.commitFormation(cid, aBatch, keccak256("h"));

        // Locked warship cannot be transferred
        vm.prank(alice);
        vm.expectRevert(ShipRegistry.ShipLocked.selector);
        ships.transferFrom(alice, charlie, a1);

        // Bob's non-FUEL cargo is locked by snapshot; cannot be debited during active challenge
        vm.prank(address(nav));
        vm.expectRevert(ResourceVault.InsufficientCargo.selector);
        vault.debitFleetCargo(bobFleet, LastmoorKeys.ID_SILICON_IRON, 1e18);

        // Bob's FUEL in cargo is NOT locked
        vm.prank(address(nav));
        vault.debitFleetCargo(bobFleet, LastmoorKeys.ID_FUEL, 10e18);
        assertEq(vault.fleetCargo(bobFleet, LastmoorKeys.ID_FUEL), 878e18);
    }

    // ─── Test 5: Adversarial Permutation Forgery, Duplicate ShipIds, Replay & Tampered Salt ───
    function test_AdversarialCommitRevealRejections() public {
        uint256 a1 = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        uint256 a2 = _mintShip(alice, LastmoorKeys.SHIP_SHIELD);
        uint256 b1 = _mintShip(bob, LastmoorKeys.SHIP_ASSAULT);
        uint256 cid = _scanChallenge(alice, aliceFleet);

        // Unsorted or duplicate shipIds rejected
        uint256[] memory badSorted = new uint256[](2);
        badSorted[0] = a2;
        badSorted[1] = a1;
        vm.prank(alice);
        vm.expectRevert(ShipRegistry.UnsortedOrDuplicateShipIds.selector);
        combat.commitFormation(cid, badSorted, keccak256("h"));

        badSorted[0] = a1;
        badSorted[1] = a1;
        vm.prank(alice);
        vm.expectRevert(ShipRegistry.UnsortedOrDuplicateShipIds.selector);
        combat.commitFormation(cid, badSorted, keccak256("h"));

        // Valid commit
        uint256[] memory goodA = new uint256[](2);
        goodA[0] = a1;
        goodA[1] = a2;
        uint256[] memory goodB = new uint256[](1);
        goodB[0] = b1;
        bytes32 sA = keccak256("goodA");
        bytes32 sB = keccak256("goodB");
        {
            bytes32 _h = combat.computeCommitHash(cid, alice, goodA, sA);
            vm.prank(alice);
            combat.commitFormation(cid, goodA, _h);
        }
        {
            bytes32 _h = combat.computeCommitHash(cid, bob, goodB, sB);
            vm.prank(bob);
            combat.commitFormation(cid, goodB, _h);
        }

        // Duplicate index in permIndices rejected
        uint16[] memory dupPerm = new uint16[](2);
        dupPerm[0] = 0;
        dupPerm[1] = 0;
        vm.prank(alice);
        vm.expectRevert(CombatEngine.InvalidPermutation.selector);
        combat.revealFormation(cid, dupPerm, sA);

        // Wrong salt rejected
        uint16[] memory okPerm = new uint16[](2);
        okPerm[0] = 0;
        okPerm[1] = 1;
        vm.prank(alice);
        vm.expectRevert(CombatEngine.CommitHashMismatch.selector);
        combat.revealFormation(cid, okPerm, keccak256("wrong_salt"));
    }

    // ─── Test 6A: Pause Freeze + Defender Commit Timeout (50% non-FUEL loot, FUEL untouched) ───
    function test_PauseFreezeAndDefenderCommitTimeout() public {
        uint256 a1 = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        uint256 cid1 = _scanChallenge(alice, aliceFleet);
        uint256[] memory aBatch = new uint256[](1);
        aBatch[0] = a1;
        uint256 aliceFuel0 = vault.balanceOf(alice, LastmoorKeys.ID_FUEL);
        {
            bytes32 _h = combat.computeCommitHash(cid1, alice, aBatch, bytes32(uint256(1)));
            vm.prank(alice);
            combat.commitFormation(cid1, aBatch, _h);
        }

        // Pause for 1 hour -> gameTime freezes, window must still be open!
        vm.prank(owner);
        world.pause();
        vm.warp(block.timestamp + 1 hours);
        vm.prank(owner);
        world.unpause();

        vm.expectRevert(CombatEngine.WindowStillOpen.selector);
        combat.resolveTimeout(cid1);

        // Advance 11 minutes of gameTime -> defender commit timeout
        vm.warp(block.timestamp + 11 minutes);
        combat.resolveTimeout(cid1);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), aliceFuel0);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_SILICON_IRON), 500e18);
        assertEq(vault.fleetCargo(bobFleet, LastmoorKeys.ID_FUEL), 888e18);
    }

    // ─── Test 6B: Attacker Reveal Timeout & Double Forfeit -> 100% Deposit to Defender, 0 Loot ───
    function test_AttackerRevealTimeoutForfeitsDeposit() public {
        uint256 a1 = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        uint256 b1 = _mintShip(bob, LastmoorKeys.SHIP_ASSAULT);
        uint256 cid2 = _scanChallenge(alice, aliceFleet);
        uint256[] memory aBatch = new uint256[](1);
        aBatch[0] = a1;
        uint256[] memory bBatch = new uint256[](1);
        bBatch[0] = b1;
        uint256 bobFuelBefore = vault.balanceOf(bob, LastmoorKeys.ID_FUEL);
        {
            bytes32 _h = combat.computeCommitHash(cid2, alice, aBatch, bytes32(uint256(2)));
            vm.prank(alice);
            combat.commitFormation(cid2, aBatch, _h);
        }
        {
            bytes32 _h = combat.computeCommitHash(cid2, bob, bBatch, bytes32(uint256(3)));
            vm.prank(bob);
            combat.commitFormation(cid2, bBatch, _h);
        }

        uint16[] memory p1 = new uint16[](1);
        p1[0] = 0;
        vm.prank(bob);
        combat.revealFormation(cid2, p1, bytes32(uint256(3)));
        vm.warp(block.timestamp + 11 minutes);
        combat.resolveTimeout(cid2);
        assertEq(vault.balanceOf(bob, LastmoorKeys.ID_FUEL), bobFuelBefore + 200e18);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_SILICON_IRON), 0);
    }

    // ─── Test 6C: Exact Tie -> Defender Wins Deposit, 0 Loot ───
    function test_ExactTieDefenderWins() public {
        uint256 a1 = _mintShip(alice, LastmoorKeys.SHIP_ASSAULT);
        uint256 b1 = _mintShip(bob, LastmoorKeys.SHIP_ASSAULT);
        uint256 cid3 = _scanChallenge(alice, aliceFleet);
        uint256[] memory aBatch = new uint256[](1);
        aBatch[0] = a1;
        uint256[] memory bBatch = new uint256[](1);
        bBatch[0] = b1;
        uint16[] memory p1 = new uint16[](1);
        p1[0] = 0;
        uint256 bobFuelBeforeTie = vault.balanceOf(bob, LastmoorKeys.ID_FUEL);
        {
            bytes32 _h = combat.computeCommitHash(cid3, alice, aBatch, bytes32(uint256(4)));
            vm.prank(alice);
            combat.commitFormation(cid3, aBatch, _h);
        }
        {
            bytes32 _h = combat.computeCommitHash(cid3, bob, bBatch, bytes32(uint256(5)));
            vm.prank(bob);
            combat.commitFormation(cid3, bBatch, _h);
        }
        vm.prank(alice);
        combat.revealFormation(cid3, p1, bytes32(uint256(4)));
        vm.prank(bob);
        combat.revealFormation(cid3, p1, bytes32(uint256(5)));
        combat.settleCombatBatch(cid3, 20);
        assertEq(vault.balanceOf(bob, LastmoorKeys.ID_FUEL), bobFuelBeforeTie + 200e18);
        assertEq(vault.fleetCargo(aliceFleet, LastmoorKeys.ID_SILICON_IRON), 0);
    }

    // ─── Test 7: Sector-Wide Shared Radar Escalation (6 allies jamming: 10->20->40->80->160->160) ───
    function test_SectorWideSharedRadarEscalation() public {
        uint256[6] memory expected = [uint256(10e18), 20e18, 40e18, 80e18, 160e18, 160e18];
        for (uint256 i = 0; i < 6; ++i) {
            address scanner = address(uint160(0xF100 + i));
            vm.prank(scanner);
            uint256 fid = fleets.mintPioneer(hex"01", keccak256(abi.encode("ally", i)));
            vm.startPrank(address(nav));
            vault.mintResource(scanner, LastmoorKeys.ID_FUEL, 1_000e18);
            fleets.setFleetMoving(fid, false);
            fleets.completeFleetMove(fid, keccak256(abi.encode("ally_deep", i)), S_DEEP);
            vm.stopPrank();

            uint256 before = vault.balanceOf(scanner, LastmoorKeys.ID_FUEL);
            vm.prank(scanner);
            radar.scanSector(fid, [uint32(32776), uint32(32768), uint32(32768)], 0, 1);
            assertEq(before - vault.balanceOf(scanner, LastmoorKeys.ID_FUEL), expected[i]);
        }

        // After 10-min gameTime window, sector cost resets to 10 FUEL
        vm.warp(block.timestamp + 10 minutes);
        uint256 beforeReset = vault.balanceOf(alice, LastmoorKeys.ID_FUEL);
        vm.prank(alice);
        radar.scanSector(aliceFleet, [uint32(32776), uint32(32768), uint32(32768)], 0, 1);
        assertEq(beforeReset - vault.balanceOf(alice, LastmoorKeys.ID_FUEL), 10e18);
    }

    // ─── Test 8: Large Fleet Batched Settlement (35 vs 25 ships, maxSteps=5) + Scoped Delegate ───
    function test_LargeFleetBatchedSettlementAndDelegate() public {
        // Set bot as Bob's radarDelegate
        vm.prank(bob);
        fleets.setRadarDelegate(bobFleet, bot);

        uint256[] memory attIds = new uint256[](35);
        for (uint256 i = 0; i < 35; ++i) {
            attIds[i] = _mintShip(alice, i % 2 == 0 ? LastmoorKeys.SHIP_ASSAULT : LastmoorKeys.SHIP_DISRUPTOR);
        }
        uint256[] memory defIds = new uint256[](25);
        for (uint256 i = 0; i < 25; ++i) {
            defIds[i] = _mintShip(bob, LastmoorKeys.SHIP_SHIELD);
        }

        uint256 cid = _scanChallenge(alice, aliceFleet);
        bytes32 sA = keccak256("bigA");
        bytes32 sB = keccak256("bigB");

        {
            bytes32 _h = combat.computeCommitHash(cid, alice, attIds, sA);
            vm.prank(alice);
            combat.commitFormation(cid, attIds, _h);
        }
        // Bot commits on behalf of Bob!
        {
            bytes32 _h = combat.computeCommitHash(cid, bob, defIds, sB);
            vm.prank(bot);
            combat.commitFormation(cid, defIds, _h);
        }

        uint16[] memory pA = new uint16[](35);
        for (uint16 i = 0; i < 35; ++i) pA[i] = i;
        uint16[] memory pB = new uint16[](25);
        for (uint16 i = 0; i < 25; ++i) pB[i] = i;

        vm.prank(alice);
        combat.revealFormation(cid, pA, sA);
        // Bot reveals on behalf of Bob!
        vm.prank(bot);
        combat.revealFormation(cid, pB, sB);

        // Permissionless batched settlement with small maxSteps=5 (requires multiple transactions)
        uint256 batches = 0;
        while (combat.getBattle(cid).phase != combat.PHASE_DONE()) {
            vm.prank(charlie); // Anyone can advance settlement!
            combat.settleCombatBatch(cid, 5);
            batches++;
            require(batches < 50, "infinite loop");
        }
        assertGt(batches, 10);
        assertEq(combat.getBattle(cid).phase, combat.PHASE_DONE());
        // O(1) lazy unlock works for all 60 ships
        assertFalse(ships.isShipLocked(attIds[0]));
        assertFalse(ships.isShipLocked(attIds[34]));
        assertFalse(ships.isShipLocked(defIds[24]));
    }

    // ─── Test 9: Direct Target Challenge + Pre-Lock Escape Window vs Post-Lock Irreversible Capture ───
    function test_DirectChallengeTarget_PreLockEscapeAndPostLockCapture() public {
        // Discover a planet at Bob's deep-space coord so Bob can attempt docking to escape
        vm.prank(address(nav));
        uint256 pid = planets.discoverPlanet(bob, keccak256("bob_deep"), S_DEEP);

        // Alice initiates direct targeted challenge exposing her own coord + target coord (Ruling 1A)
        uint32[3] memory deepCoord = [uint32(32776), uint32(32768), uint32(32768)];
        vm.prank(alice);
        uint256 cid1 = radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, deepCoord);
        assertGt(cid1, 0);

        // Before attacker commits, spatial lock is NOT active (Ruling 2C) -> Bob can dock to escape!
        assertFalse(radar.hasActiveSpatialLock(bobFleet));
        vm.prank(bob);
        planets.dock(bobFleet, pid, 1);

        // Escape invalidates the challenge & clears CombatEngine
        radar.escapeChallenge(cid1);
        assertFalse(combat.isChallengeActive(cid1));
        assertEq(radar.activeChallengeForTarget(bobFleet), 0);

        // Bob undocks back to deep space; after cooldown Alice challenges again
        vm.prank(bob);
        planets.undock(bobFleet);
        vm.warp(block.timestamp + 6 minutes);
        vm.prank(alice);
        uint256 cid2 = radar.challengeTarget(aliceFleet, bob, deepCoord, DEEP_SALT, deepCoord);

        // Attacker commits 1 ship -> activates spatial lock after 60s escape window (Ruling 2C)
        uint256[] memory aIds = new uint256[](1);
        aIds[0] = 1; // Alice pioneer
        bytes32 commitHash = combat.computeCommitHash(cid2, alice, aIds, keccak256("lock_test"));
        vm.prank(alice);
        combat.commitFormation(cid2, aIds, commitHash);
        assertFalse(radar.hasActiveSpatialLock(bobFleet));

        // Bob fails to leave before 60s escape window ends -> caught in spatial lock!
        vm.warp(block.timestamp + 61);
        assertTrue(radar.hasActiveSpatialLock(bobFleet));

        // Docking is now blocked (cannot escape after lockAt)
        vm.prank(bob);
        vm.expectRevert(PlanetManager.FleetSpatiallyLocked.selector);
        planets.dock(bobFleet, pid, 1);

        // escapeChallenge reverts because Bob did not escape
        vm.expectRevert(CombatRadar.TargetDidNotEscape.selector);
        radar.escapeChallenge(cid2);
    }

    // ─── Test 10: Shipyard Location Mint Gate + Emergency/Shipyard Repair + Disabled Tow Beacon ───
    function test_ShipyardMintGate_RepairFlows_AndShipDisabledTowBeacon() public {
        vm.startPrank(address(nav));
        vault.mintResource(bob, LastmoorKeys.ID_HEX_STEEL, 5_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_SILICON_IRON, 5_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_TOW_BEACON, 2);
        uint256 pid = planets.discoverPlanet(bob, keccak256("bob_deep"), S_DEEP);
        vm.stopPrank();

        // Planet has no shipyard yet -> buildShipAtShipyard reverts
        vm.prank(bob);
        vm.expectRevert(ShipRegistry.FleetNotAtShipyard.selector);
        ships.buildShipAtShipyard(pid, LastmoorKeys.SHIP_ASSAULT);

        // Prerequisite #1: FuelExtractor Lv 1 before upgrading shipyard
        vm.prank(bob);
        fuelEconomy.upgradeFuelExtractor(pid);
        vm.prank(bob);
        planets.upgradeBuilding(pid, LastmoorKeys.LINE_SHIPYARD);

        // Alice is NOT at pid's coordHash -> cannot build at Bob's planet
        vm.prank(alice);
        vm.expectRevert(ShipRegistry.FleetNotAtShipyard.selector);
        ships.buildShipAtShipyard(pid, LastmoorKeys.SHIP_ASSAULT);

        // v2.3.1: Bob must be actively docked (not just at coordHash) to build at shipyard
        vm.prank(bob);
        vm.expectRevert(ShipRegistry.FleetNotAtShipyard.selector);
        ships.buildShipAtShipyard(pid, LastmoorKeys.SHIP_ASSAULT);

        vm.startPrank(bob);
        planets.dock(bobFleet, pid, 2);
        uint256 newShip = ships.buildShipAtShipyard(pid, LastmoorKeys.SHIP_ASSAULT);
        planets.undock(bobFleet);
        vm.stopPrank();
        assertEq(ships.ownerOf(newShip), bob);
        assertEq(ships.getShip(newShip).shipType, LastmoorKeys.SHIP_ASSAULT);

        // Damage newShip to 10% (100/1000, shield 0) -> DISABLED
        vm.prank(address(combat));
        ships.applyShipCombatResult(newShip, 100, 0);
        assertTrue(ships.hasDisabledActiveShip(bob));

        // Emergency deep-space repair lifts durability to 21% (210/1000), clears disabled lock, shield stays 0
        vm.prank(bob);
        ships.emergencyRepairShip(newShip);
        assertEq(ships.getShip(newShip).durability, 210);
        assertEq(ships.getShip(newShip).shield, 0);
        assertFalse(ships.hasDisabledActiveShip(bob));

        // Shipyard repair requires active dock and restores full durability (1000) AND full shield (200)
        vm.startPrank(bob);
        planets.dock(bobFleet, pid, 2);
        ships.shipyardRepairShip(newShip, pid);
        planets.undock(bobFleet);
        vm.stopPrank();
        assertEq(ships.getShip(newShip).durability, 1000);
        assertEq(ships.getShip(newShip).shield, 200);

        // Re-damage newShip to 10% -> DISABLED, then verify instant single-step Tow Beacon return to Silentport
        vm.prank(address(combat));
        ships.applyShipCombatResult(newShip, 100, 0);
        assertTrue(ships.hasDisabledActiveShip(bob));
        vm.prank(bob);
        radar.activateTowBeacon(bobFleet, 0);
        assertEq(fleets.getFleet(bobFleet).sectorId, LastmoorKeys.MAIN_SECTOR_ID);
    }
}
