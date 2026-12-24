// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {FleetRegistry} from "../src/FleetRegistry.sol";
import {NavigationEngine} from "../src/NavigationEngine.sol";
import {PlanetManager} from "../src/PlanetManager.sol";
import {CombatRadar} from "../src/CombatRadar.sol";
import {MarketExchange} from "../src/MarketExchange.sol";
import {SpawnVerifier} from "../src/verifier/SpawnVerifier.sol";
import {MoveAbsVerifier} from "../src/verifier/MoveAbsVerifier.sol";
import {RadarEvadeVerifier} from "../src/verifier/RadarEvadeVerifier.sol";
import {IFleetRegistry, LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";

contract LastmoorV2Phase1Test is Test {
    WorldCore world;
    FleetRegistry fleets;
    NavigationEngine nav;
    PlanetManager planets;
    CombatRadar radar;
    MarketExchange market;

    SpawnVerifier spawnVerifier;
    MoveAbsVerifier moveAbsVerifier;
    RadarEvadeVerifier radarEvadeVerifier;

    uint256 alicePk = 0xA11CE;
    address alice;
    uint256 bobPk = 0xB0B;
    address bob;
    address radarBot = makeAddr("radarBot");
    address keeper = makeAddr("keeper");
    address charlie = makeAddr("charlie");

    // Exact Poseidon2 fixture values matching circuits/*/Prover.toml
    bytes32 constant H1 = 0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4;
    bytes32 constant H2 = 0x2e3e0ed02b8d14b248661f6f3019460df24c2467e475797e5c1842a1c5a7c6ad;
    uint64 constant S1 = 17592454483968; // (4096<<32)|(4096<<16)|4096 = MAIN_SECTOR_ID
    uint64 constant S2 = 17596749385729; // (4097<<32)|(4095<<16)|4097

    bytes spawnProof;
    bytes moveAbsProof;
    bytes radarEvadeProof;

    function setUp() public {
        // Set realistic timestamp after drand quicknet genesis
        vm.warp(1_766_534_400);

        alice = vm.addr(alicePk);
        bob = vm.addr(bobPk);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        vm.deal(keeper, 1 ether);

        world = new WorldCore(address(this));
        fleets = new FleetRegistry(address(world));
        nav = new NavigationEngine(address(world));
        planets = new PlanetManager(address(world));
        radar = new CombatRadar(address(world));
        market = new MarketExchange(address(world));

        spawnVerifier = new SpawnVerifier();
        moveAbsVerifier = new MoveAbsVerifier();
        radarEvadeVerifier = new RadarEvadeVerifier();

        // Register all 6 core modules + 3 real UltraHonk verifiers during maintenance pause
        world.pause();
        world.setModule(LastmoorKeys.FLEET_REGISTRY, address(fleets));
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, address(nav));
        world.setModule(LastmoorKeys.PLANET_MANAGER, address(planets));
        world.setModule(LastmoorKeys.COMBAT_RADAR, address(radar));
        world.setModule(LastmoorKeys.MARKET_EXCHANGE, address(market));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(spawnVerifier));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(moveAbsVerifier));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(radarEvadeVerifier));
        world.unpause();

        spawnProof = vm.parseBytes(vm.readFile("test/fixtures/spawn_proof.hex"));
        moveAbsProof = vm.parseBytes(vm.readFile("test/fixtures/move_abs_proof.hex"));
        radarEvadeProof = vm.parseBytes(vm.readFile("test/fixtures/radar_evade_proof.hex"));
    }

    function test_WorldCore_GameTimeFreezesDuringPauseAndSetModuleGated() public {
        uint64 t0 = world.gameTime();
        vm.expectRevert(WorldCore.MustBePaused.selector);
        world.setModule(keccak256("TEST"), address(this));

        world.pause();
        vm.warp(block.timestamp + 3600);
        assertEq(world.gameTime(), t0, "gameTime must freeze while paused");

        world.unpause();
        assertEq(world.gameTime(), t0, "gameTime resumes seamlessly without jumping");
        assertEq(world.totalPausedTime(), 3600);

        vm.warp(block.timestamp + 120);
        assertEq(world.gameTime(), t0 + 120);
    }

    function test_RealZK_Spawn_MoveAbs_RadarEvade_EndToEnd() public {
        // 1. Alice mints Pioneer using REAL spawn.nr UltraHonk proof
        vm.prank(alice);
        uint256 aliceFleet = fleets.mintPioneer(spawnProof, H1);
        IFleetRegistry.Fleet memory f = fleets.getFleet(aliceFleet);
        assertEq(f.owner, alice);
        assertEq(f.coordHash, H1);
        assertEq(f.sectorId, S1);
        assertEq(f.freeDepartures, 3);

        // Cannot mint a second free pioneer
        vm.prank(alice);
        vm.expectRevert(FleetRegistry.AlreadyMintedPioneer.selector);
        fleets.mintPioneer(spawnProof, H1);

        // Register single-responsibility radarDelegate hot key
        vm.prank(alice);
        fleets.setRadarDelegate(aliceFleet, radarBot);

        // 2. Alice signs EIP-712 MoveExploreIntent and departs Silentport -> Deep Space (S2) using REAL move_abs.nr proof
        NavigationEngine.MoveExploreIntent memory intent = NavigationEngine.MoveExploreIntent({
            account: alice,
            fleetId: aliceFleet,
            moveNonce: 0,
            targetCoordHash: H2,
            allowedSteps: nav.STEP_COMPLETE_MOVE() | nav.STEP_FINALIZE_EXPLORE(),
            maxFuelCost: 0, // Free departure ticket!
            maxGasPrice: 50 gwei,
            deadline: world.gameTime() + 1 hours
        });
        bytes32 digest = nav.hashIntent(intent);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, digest);
        bytes memory sig = abi.encodePacked(r, s, v);

        uint256 aliceBalBefore = alice.balance;
        vm.prank(alice);
        nav.initiateMove{value: 0.01 ether}(
            aliceFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], intent, sig
        );

        // Free departure ticket consumed (3 -> 2)
        assertEq(fleets.getFleet(aliceFleet).freeDepartures, 2);

        // 3. Permissionless completeMove + finalizeExplore by Keeper with same-tx ETH refund
        vm.warp(block.timestamp + 200);
        vm.txGasPrice(1 gwei);

        vm.prank(keeper);
        nav.completeMove(aliceFleet);
        assertEq(fleets.getFleet(aliceFleet).coordHash, H2);
        assertEq(fleets.getFleet(aliceFleet).sectorId, S2);

        uint256 keeperBalBefore = keeper.balance;
        vm.prank(keeper);
        nav.finalizeExplore(aliceFleet, hex"deadbeef");

        // Keeper reimbursed & Alice received remaining ETH in same tx
        assertGt(keeper.balance, keeperBalBefore, "keeper must receive gas reimbursement + tip");
        assertGt(alice.balance, aliceBalBefore - 0.01 ether, "alice must receive leftover escrow refund");
        assertEq(address(nav).balance, 0, "escrow must be completely cleared");

        // 4. Bob mints & moves to S2, scans Alice; Alice's radarDelegate responds with REAL radar_evade.nr proof
        vm.prank(bob);
        uint256 bobFleet = fleets.mintPioneer(spawnProof, H1);
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(bob);
        nav.initiateMove(bobFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.warp(block.timestamp + 200);
        vm.prank(bob);
        nav.selfFinalize(bobFleet);

        vm.prank(bob);
        uint256[] memory cids = radar.scanSector(bobFleet, [uint32(32779), uint32(32762), uint32(32777)], 0, 1);
        assertEq(cids.length, 1);

        // Unauthorized stranger cannot respond
        vm.prank(charlie);
        vm.expectRevert(CombatRadar.UnauthorizedResponder.selector);
        radar.respondRadarPing(cids[0], radarEvadeProof);

        // radarDelegate responds with REAL radar_evade.nr UltraHonk proof!
        vm.prank(radarBot);
        radar.respondRadarPing(cids[0], radarEvadeProof);

        (,,,, bool resolved, bool evaded) = radar.challenges(cids[0]);
        assertTrue(resolved && evaded);
    }

    function test_TransferIncrementsMoveNonceAndClearsRadarDelegate() public {
        vm.prank(alice);
        uint256 fid = fleets.mintPioneer(spawnProof, H1);
        vm.prank(alice);
        fleets.setRadarDelegate(fid, radarBot);

        vm.prank(alice);
        fleets.transferFrom(alice, bob, fid);

        IFleetRegistry.Fleet memory f = fleets.getFleet(fid);
        assertEq(f.owner, bob);
        assertEq(f.moveNonce, 1, "moveNonce must increment on transfer");
        assertEq(f.radarDelegate, address(0), "radarDelegate must clear on transfer");
    }

    function test_PlanetManager_PrepaidDock_LockedTax_TransferSplit_AndPortRepair() public {
        // Setup: Alice & Bob mint pioneers and move to S2
        vm.prank(alice);
        uint256 aliceFleet = fleets.mintPioneer(spawnProof, H1);
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(alice);
        nav.initiateMove(aliceFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.warp(block.timestamp + 200);
        vm.prank(alice);
        nav.selfFinalize(aliceFleet);

        // Discover planet at H2 owned by Bob
        vm.prank(address(nav));
        uint256 pid = planets.discoverPlanet(bob, H2, S2);

        // Alice docks for 2 hours & starts mining (locks 10% tax)
        vm.prank(alice);
        planets.dock(aliceFleet, pid, 2);
        vm.prank(alice);
        planets.startMining(aliceFleet, pid);

        // Bob tries to hike tax to 25% mid-session -> does NOT affect Alice's lockedTaxBps
        vm.prank(bob);
        planets.setPlanetTaxes(pid, 2500, 2500);

        // Settle after 1 hour: tax credited to Bob at locked 10%
        vm.warp(block.timestamp + 3600);
        vm.prank(alice);
        (uint256 net1, uint256 tax1) = planets.settleMining(aliceFleet);
        assertEq(tax1 * 10, net1 + tax1, "locked 10% tax must hold despite owner hike");
        assertEq(planets.claimableTax(bob), tax1);

        // Bob transfers Planet NFT to Charlie -> in-flight tax accrues to Charlie, already settled stays with Bob
        vm.prank(bob);
        planets.transferFrom(bob, charlie, pid);

        // Snapshot shows pending tax transparently before eviction
        vm.warp(block.timestamp + 3601); // past paidUntil (2h)
        PlanetManager.PlanetMarketSnapshot memory snap = planets.getPlanetMarketSnapshot(pid);
        assertGt(snap.pendingUnsettledTax, 0);
        assertEq(snap.activeBerths, 1);

        // Permissionless evict by keeper settles remaining mining -> tax goes to new owner Charlie
        vm.prank(keeper);
        planets.evict(aliceFleet);
        assertEq(planets.claimableTax(bob), tax1, "old owner keeps settled tax");
        assertGt(planets.claimableTax(charlie), 0, "new owner gets in-flight tax");
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_ACTIVE);

        // Hourly Silentport repair stepped weights (0-7d = 100)
        uint64 epoch = world.gameTime() / 3600;
        vm.prank(alice);
        planets.joinPortRepair(aliceFleet);
        assertEq(planets.epochPlayerWeight(epoch, alice), 100);
        vm.warp(block.timestamp + 3600);
        vm.prank(alice);
        uint256 reward = planets.claimPortRepair(epoch);
        assertEq(reward, planets.HOURLY_PORT_REPAIR_POOL());
    }

    function test_DeepSpaceP2P_LockCancelFill_AndDerelict14Plus14() public {
        vm.prank(alice);
        uint256 aliceFleet = fleets.mintPioneer(spawnProof, H1);
        vm.prank(bob);
        uint256 bobFleet = fleets.mintPioneer(spawnProof, H1);
        NavigationEngine.MoveExploreIntent memory emptyIntent;

        vm.prank(alice);
        nav.initiateMove(aliceFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.prank(bob);
        nav.initiateMove(bobFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.warp(block.timestamp + 200);
        vm.prank(alice);
        nav.selfFinalize(aliceFleet);
        vm.prank(bob);
        nav.selfFinalize(bobFleet);

        // Alice opens deep-space stall -> P2P_LOCKED
        vm.prank(alice);
        uint256 oid = market.createDeepSpaceOrder(aliceFleet, [uint32(32781), uint32(32764), uint32(32778)], 1, 100, 2, 50);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_P2P_LOCKED);

        // Bob fills at matching coordHash -> Alice unlocked
        vm.prank(bob);
        market.fillDeepSpaceOrder(oid, bobFleet);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_ACTIVE);

        // 14+14 day derelict & permanent purge
        vm.warp(block.timestamp + 14 days);
        fleets.markDerelict(aliceFleet);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_DERELICT);

        vm.warp(block.timestamp + 14 days);
        uint256 purged = fleets.purgeExpired(10);
        assertEq(purged, 1);
        assertEq(fleets.getFleet(aliceFleet).owner, address(0));
    }

    function test_CombatTimeout_Disabled_EmergencySelfRepair_AndTowBeacon() public {
        vm.prank(alice);
        uint256 aliceFleet = fleets.mintPioneer(spawnProof, H1);
        vm.prank(bob);
        uint256 bobFleet = fleets.mintPioneer(spawnProof, H1);
        NavigationEngine.MoveExploreIntent memory emptyIntent;

        vm.prank(alice);
        nav.initiateMove(aliceFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.prank(bob);
        nav.initiateMove(bobFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.warp(block.timestamp + 200);
        vm.prank(alice);
        nav.selfFinalize(aliceFleet);
        vm.prank(bob);
        nav.selfFinalize(bobFleet);

        // 3 timed-out attacks reduce durability 10000 -> 6000 -> 2000 -> 0 (DISABLED)
        for (uint256 i = 0; i < 3; ++i) {
            vm.prank(bob);
            uint256[] memory cids = radar.scanSector(bobFleet, [uint32(32781), uint32(32764), uint32(32778)], 0, 1);
            vm.warp(block.timestamp + 16 minutes);
            vm.prank(bob);
            radar.executeAttack(cids[0]);
        }
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_DISABLED);
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 0);

        // Tow beacon to Silentport (id = 0) resets salt to 0 on arrival
        vm.prank(alice);
        radar.activateTowBeacon(aliceFleet, 0);
        vm.warp(block.timestamp + 1 hours);
        radar.completeTow(aliceFleet);
        assertEq(fleets.getFleet(aliceFleet).sectorId, S1);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_DOCKED);

        // Emergency self-repair unlocks movement at 2000 bps
        vm.prank(alice);
        fleets.emergencySelfRepair(aliceFleet);
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 2000);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_ACTIVE);
    }
}
