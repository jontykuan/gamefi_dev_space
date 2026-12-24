// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {ResourceVault} from "../src/ResourceVault.sol";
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
    ResourceVault vault;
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
        vm.warp(1_766_534_400);

        alice = vm.addr(alicePk);
        bob = vm.addr(bobPk);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        vm.deal(keeper, 1 ether);

        world = new WorldCore(address(this));
        vault = new ResourceVault(address(world));
        fleets = new FleetRegistry(address(world));
        nav = new NavigationEngine(address(world));
        planets = new PlanetManager(address(world));
        radar = new CombatRadar(address(world));
        market = new MarketExchange(address(world));

        spawnVerifier = new SpawnVerifier();
        moveAbsVerifier = new MoveAbsVerifier();
        radarEvadeVerifier = new RadarEvadeVerifier();

        world.pause();
        world.setModule(LastmoorKeys.RESOURCE_VAULT, address(vault));
        world.setModule(LastmoorKeys.FLEET_REGISTRY, address(fleets));
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, address(nav));
        world.setModule(LastmoorKeys.PLANET_MANAGER, address(planets));
        world.setModule(LastmoorKeys.COMBAT_RADAR, address(radar));
        world.setModule(LastmoorKeys.MARKET_EXCHANGE, address(market));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(spawnVerifier));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(moveAbsVerifier));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(radarEvadeVerifier));
        world.unpause();

        // Seed players with fuel & materials via authorized module for end-to-end flows
        vm.startPrank(address(planets));
        vault.mintResource(alice, LastmoorKeys.ID_FUEL, 10_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_SILICON_IRON, 10_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_TOW_BEACON, 5);
        vault.mintResource(bob, LastmoorKeys.ID_FUEL, 10_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_SILICON_IRON, 10_000e18);
        vm.stopPrank();

        spawnProof = vm.parseBytes(vm.readFile("test/fixtures/spawn_proof.hex"));
        moveAbsProof = vm.parseBytes(vm.readFile("test/fixtures/move_abs_proof.hex"));
        radarEvadeProof = vm.parseBytes(vm.readFile("test/fixtures/radar_evade_proof.hex"));
    }

    function _mintBobFleetAtS2() internal returns (uint256) {
        vm.prank(address(planets));
        return fleets.mintTieredFleet(bob, H2, S2, 2);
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
        // 1. Alice mints Pioneer using REAL context-bound spawn.nr UltraHonk proof (player=alice, chain_id=31337)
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

        // 2. Alice signs EIP-712 MoveExploreIntent (with maxEscrowWei + drandTargetOffset) and departs Silentport -> S2
        NavigationEngine.MoveExploreIntent memory intent = NavigationEngine.MoveExploreIntent({
            account: alice,
            fleetId: aliceFleet,
            moveNonce: 0,
            targetCoordHash: H2,
            allowedSteps: nav.STEP_COMPLETE_MOVE() | nav.STEP_FINALIZE_EXPLORE(),
            maxFuelCost: 0, // Free departure ticket (<= 64 Manhattan cells)
            maxGasPrice: 50 gwei,
            maxEscrowWei: 0.01 ether,
            drandTargetOffset: 0,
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

        assertGt(keeper.balance, keeperBalBefore, "keeper must receive gas reimbursement + tip");
        assertGt(alice.balance, aliceBalBefore - 0.01 ether, "alice must receive leftover escrow refund");
        assertEq(address(nav).balance, 0, "escrow must be completely cleared");

        // 4. Bob's T2 fleet in S2 scans Alice; Alice's radarDelegate responds with REAL radar_evade.nr proof
        uint256 bobFleet = _mintBobFleetAtS2();

        vm.prank(bob);
        uint256[] memory cids = radar.scanSector(bobFleet, [uint32(32779), uint32(32762), uint32(32777)], 0, 1);
        assertEq(cids.length, 1);

        // Unauthorized stranger cannot respond
        vm.prank(charlie);
        vm.expectRevert(CombatRadar.UnauthorizedResponder.selector);
        radar.respondRadarPing(cids[0], radarEvadeProof);

        // radarDelegate responds with REAL radar_evade.nr UltraHonk proof (bound to challenge_id = 1)!
        vm.prank(radarBot);
        radar.respondRadarPing(cids[0], radarEvadeProof);

        (,,,,, bool resolved, bool evaded) = radar.challenges(cids[0]);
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
        vm.prank(alice);
        uint256 aliceFleet = fleets.mintPioneer(spawnProof, H1);
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(alice);
        nav.initiateMove(aliceFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.warp(block.timestamp + 200);
        vm.prank(alice);
        nav.selfFinalize(aliceFleet);

        vm.prank(address(nav));
        uint256 pid = planets.discoverPlanet(bob, H2, S2);

        vm.prank(alice);
        planets.dock(aliceFleet, pid, 2);
        vm.prank(alice);
        planets.startMining(aliceFleet, pid);

        // Bob hikes tax to 25% mid-session -> does NOT affect Alice's lockedTaxBps
        vm.prank(bob);
        planets.setPlanetTaxes(pid, 2500, 2500);

        vm.warp(block.timestamp + 3600);
        vm.prank(alice);
        (uint256 net1, uint256 tax1) = planets.settleMining(aliceFleet);
        assertEq(tax1 * 10, net1 + tax1, "locked 10% tax must hold despite owner hike");
        assertEq(planets.claimableTax(bob), tax1);

        // Bob transfers Planet NFT to Charlie -> in-flight tax accrues to Charlie
        vm.prank(bob);
        planets.transferFrom(bob, charlie, pid);

        vm.warp(block.timestamp + 3601);
        PlanetManager.PlanetMarketSnapshot memory snap = planets.getPlanetMarketSnapshot(pid);
        assertGt(snap.pendingUnsettledTax, 0);
        assertEq(snap.activeBerths, 1);

        vm.prank(keeper);
        planets.evict(aliceFleet);
        assertEq(planets.claimableTax(bob), tax1);
        assertGt(planets.claimableTax(charlie), 0);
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
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(alice);
        nav.initiateMove(aliceFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.warp(block.timestamp + 200);
        vm.prank(alice);
        nav.selfFinalize(aliceFleet);

        uint256 bobFleet = _mintBobFleetAtS2();

        // Seed cargo in ResourceVault for real P2P cargo swap
        vm.startPrank(address(planets));
        vault.creditFleetCargo(aliceFleet, LastmoorKeys.ID_SILICON_IRON, 100e18);
        vault.creditFleetCargo(bobFleet, LastmoorKeys.ID_FUEL, 50e18);
        vm.stopPrank();

        // Alice opens deep-space stall -> P2P_LOCKED
        vm.prank(alice);
        uint256 oid = market.createDeepSpaceOrder(
            aliceFleet, [uint32(32781), uint32(32764), uint32(32778)], LastmoorKeys.ID_SILICON_IRON, 100e18, LastmoorKeys.ID_FUEL, 50e18
        );
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_P2P_LOCKED);

        // Bob fills at matching coordHash -> Alice unlocked & cargo swapped
        vm.prank(bob);
        market.fillDeepSpaceOrder(oid, bobFleet);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_ACTIVE);
        assertEq(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), 10_050e18);
        assertEq(vault.balanceOf(bob, LastmoorKeys.ID_SILICON_IRON), 10_100e18);

        // 14+14 day derelict & permanent purge
        vm.warp(block.timestamp + 14 days);
        fleets.markDerelict(aliceFleet);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_DERELICT);

        vm.warp(block.timestamp + 14 days);
        uint256 purged = fleets.purgeExpired(10);
        assertEq(purged, 1);
        assertEq(fleets.getFleet(aliceFleet).owner, address(0));
    }

    function test_CombatTimeout_Disabled_TowBeaconNormalSpeed_AndEmergencySelfRepair() public {
        vm.prank(alice);
        uint256 aliceFleet = fleets.mintPioneer(spawnProof, H1);
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(alice);
        nav.initiateMove(aliceFleet, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.warp(block.timestamp + 200);
        vm.prank(alice);
        nav.selfFinalize(aliceFleet);

        uint256 bobFleet = _mintBobFleetAtS2();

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

        // Tow beacon to Silentport (id = 0) at NORMAL speed, writes real BN254 Poseidon2 salt=0 hash, stays DISABLED (not fake-DOCKED)
        vm.prank(alice);
        radar.activateTowBeacon(aliceFleet, 0);
        // S2=(4097,4095,4097) -> S1=(4096,4096,4096): sector Manhattan=3, estCells=24, normal speed=24*10=240s
        vm.warp(block.timestamp + 240);
        radar.completeTow(aliceFleet);
        IFleetRegistry.Fleet memory afterTow = fleets.getFleet(aliceFleet);
        assertEq(afterTow.sectorId, S1);
        assertEq(afterTow.coordHash, LastmoorKeys.SILENTPORT_SALT_ZERO_HASH, "must write real BN254 Poseidon2 salt=0 hash");
        assertEq(afterTow.status, LastmoorKeys.STATUS_DISABLED, "must remain DISABLED until repaired or docked");

        // Emergency self-repair unlocks movement at 2000 bps (strictly from STATUS_DISABLED)
        vm.prank(alice);
        fleets.emergencySelfRepair(aliceFleet);
        assertEq(fleets.getFleet(aliceFleet).durabilityBps, 2000);
        assertEq(fleets.getFleet(aliceFleet).status, LastmoorKeys.STATUS_ACTIVE);
    }
}
