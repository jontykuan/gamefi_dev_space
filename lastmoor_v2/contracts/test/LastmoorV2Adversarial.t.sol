// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {ResourceVault} from "../src/ResourceVault.sol";
import {FleetRegistry} from "../src/FleetRegistry.sol";
import {NavigationEngine} from "../src/NavigationEngine.sol";
import {PlanetManager} from "../src/PlanetManager.sol";
import {FuelEconomy} from "../src/FuelEconomy.sol";
import {CombatRadar} from "../src/CombatRadar.sol";
import {MarketExchange} from "../src/MarketExchange.sol";
import {SpawnVerifier} from "../src/verifier/SpawnVerifier.sol";
import {MoveAbsVerifier} from "../src/verifier/MoveAbsVerifier.sol";
import {RadarEvadeVerifier} from "../src/verifier/RadarEvadeVerifier.sol";
import {Poseidon2Hasher} from "../src/crypto/Poseidon2Hasher.sol";
import {IVerifier} from "../src/interfaces/IVerifier.sol";
import {IFleetRegistry, LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";

contract MockAlwaysTrueVerifier is IVerifier {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

/// @title LastmoorV2AdversarialTest
/// @notice Regression & adversarial security test suite covering all Phase 1 audit findings,
///         EGM Goldfish spec amendments, Option A anti-Sybil invariants, and v2.3 rules.
contract LastmoorV2AdversarialTest is Test {
    WorldCore world;
    ResourceVault vault;
    FleetRegistry fleets;
    NavigationEngine nav;
    PlanetManager planets;
    FuelEconomy fuelEconomy;
    CombatRadar radar;
    MarketExchange market;

    SpawnVerifier spawnVerifier;
    MoveAbsVerifier moveAbsVerifier;
    RadarEvadeVerifier radarEvadeVerifier;
    Poseidon2Hasher poseidon2;

    uint256 alicePk = 0xA11CE;
    address alice;
    uint256 bobPk = 0xB0B;
    address bob;
    address keeper = makeAddr("keeper");
    address attacker = makeAddr("attacker");

    bytes32 constant H1 = 0x10878f0b9b942db5d1674bbc2950d0d24be114d77279662bd6a3a6f3e25359c4;
    bytes32 constant H2 = 0x2e3e0ed02b8d14b248661f6f3019460df24c2467e475797e5c1842a1c5a7c6ad;
    uint64 constant S1 = 17592454483968;
    uint64 constant S2 = 17596749385729;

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
        fuelEconomy = new FuelEconomy(address(world));
        radar = new CombatRadar(address(world));
        market = new MarketExchange(address(world));

        spawnVerifier = new SpawnVerifier();
        moveAbsVerifier = new MoveAbsVerifier();
        radarEvadeVerifier = new RadarEvadeVerifier();
        poseidon2 = new Poseidon2Hasher();

        world.pause();
        world.setModule(LastmoorKeys.RESOURCE_VAULT, address(vault));
        world.setModule(LastmoorKeys.FLEET_REGISTRY, address(fleets));
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, address(nav));
        world.setModule(LastmoorKeys.PLANET_MANAGER, address(planets));
        world.setModule(LastmoorKeys.FUEL_ECONOMY, address(fuelEconomy));
        world.setModule(LastmoorKeys.COMBAT_RADAR, address(radar));
        world.setModule(LastmoorKeys.MARKET_EXCHANGE, address(market));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(spawnVerifier));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(moveAbsVerifier));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(radarEvadeVerifier));
        world.setModule(LastmoorKeys.POSEIDON2_HASHER, address(poseidon2));
        world.unpause();

        vm.startPrank(address(planets));
        vault.mintResource(alice, LastmoorKeys.ID_FUEL, 50_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vault.mintResource(alice, LastmoorKeys.ID_HEX_STEEL, 50_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_FUEL, 50_000e18);
        vault.mintResource(bob, LastmoorKeys.ID_SILICON_IRON, 50_000e18);
        vm.stopPrank();

        spawnProof = vm.parseBytes(vm.readFile("test/fixtures/spawn_proof.hex"));
        moveAbsProof = vm.parseBytes(vm.readFile("test/fixtures/move_abs_proof.hex"));
        radarEvadeProof = vm.parseBytes(vm.readFile("test/fixtures/radar_evade_proof.hex"));
    }

    function _spawnAliceAndMoveToS2() internal returns (uint256 fid) {
        vm.prank(alice);
        fid = fleets.mintPioneer(spawnProof, H1);
        NavigationEngine.MoveExploreIntent memory emptyIntent;
        vm.prank(alice);
        nav.initiateMove(fid, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");
        vm.warp(block.timestamp + 3800);
        vm.prank(alice);
        nav.selfFinalize(fid);
    }

    function test_Adversarial_SpawnProofCrossAccountReplayRejected() public {
        vm.prank(bob);
        vm.expectRevert();
        fleets.mintPioneer(spawnProof, H1);

        vm.prank(alice);
        fleets.mintPioneer(spawnProof, H1);

        vm.prank(attacker);
        vm.expectRevert(FleetRegistry.DuplicateCoordHash.selector);
        fleets.mintPioneer(spawnProof, H1);
    }

    function test_Adversarial_EscrowRequiresIntentAndMaxEscrowEnforced() public {
        vm.prank(alice);
        uint256 fid = fleets.mintPioneer(spawnProof, H1);
        NavigationEngine.MoveExploreIntent memory emptyIntent;

        vm.prank(alice);
        vm.expectRevert(NavigationEngine.EscrowRequiresIntent.selector);
        nav.initiateMove{value: 0.01 ether}(fid, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], emptyIntent, "");

        NavigationEngine.MoveExploreIntent memory intent = NavigationEngine.MoveExploreIntent({
            account: alice,
            fleetId: fid,
            moveNonce: 0,
            targetCoordHash: H2,
            allowedSteps: nav.STEP_COMPLETE_MOVE() | nav.STEP_FINALIZE_EXPLORE(),
            maxFuelCost: 0,
            maxGasPrice: 50 gwei,
            maxEscrowWei: 0.005 ether,
            drandTargetOffset: 0,
            deadline: world.gameTime() + 1 hours
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, nav.hashIntent(intent));
        bytes memory sig = abi.encodePacked(r, s, v);

        vm.prank(alice);
        vm.expectRevert(NavigationEngine.EscrowExceedsMax.selector);
        nav.initiateMove{value: 0.01 ether}(fid, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], intent, sig);
    }

    function test_Adversarial_TransferBlockedWhileMoving_AndStaleEscrowRefundedAfterTransfer() public {
        vm.prank(alice);
        uint256 fid = fleets.mintPioneer(spawnProof, H1);

        NavigationEngine.MoveExploreIntent memory intent = NavigationEngine.MoveExploreIntent({
            account: alice,
            fleetId: fid,
            moveNonce: 0,
            targetCoordHash: H2,
            allowedSteps: nav.STEP_COMPLETE_MOVE() | nav.STEP_FINALIZE_EXPLORE(),
            maxFuelCost: 0,
            maxGasPrice: 50 gwei,
            maxEscrowWei: 0.02 ether,
            drandTargetOffset: 0,
            deadline: world.gameTime() + 1 hours
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, nav.hashIntent(intent));
        bytes memory sig = abi.encodePacked(r, s, v);

        vm.prank(alice);
        nav.initiateMove{value: 0.02 ether}(fid, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], intent, sig);

        vm.prank(alice);
        vm.expectRevert(NavigationEngine.PendingMoveAlreadyActive.selector);
        nav.initiateMove(fid, moveAbsProof, H2, S2, [uint32(10), uint32(5), uint32(3)], intent, sig);

        vm.prank(alice);
        vm.expectRevert(FleetRegistry.CannotTransferWhileMoving.selector);
        fleets.transferFrom(alice, bob, fid);

        vm.warp(block.timestamp + 200);
        vm.prank(keeper);
        nav.completeMove(fid);

        // v2.3.1: Transfer remains blocked while pendingMove is active (prevents bricking + escrow griefing)
        vm.prank(alice);
        vm.expectRevert(FleetRegistry.CannotTransferWhileMoving.selector);
        fleets.transferFrom(alice, bob, fid);

        // v2.3.2: After SELF_FINALIZE_GRACE (1 hour), alice can selfFinalize (forfeiting escrow to 0xdEaD) and transfer cleanly
        uint256 balBefore = alice.balance;
        uint256 deadBefore = address(0x000000000000000000000000000000000000dEaD).balance;
        vm.warp(block.timestamp + 3601);
        vm.prank(alice);
        nav.selfFinalize(fid);
        assertEq(alice.balance, balBefore, "alice forfeits escrow on selfFinalize");
        assertEq(address(0x000000000000000000000000000000000000dEaD).balance - deadBefore, 0.02 ether, "forfeited escrow burned to dead address");
        assertEq(address(nav).balance, 0);

        vm.prank(alice);
        fleets.transferFrom(alice, bob, fid);
        assertEq(fleets.ownerOf(fid), bob);
    }

    function test_Adversarial_EmergencySelfRepairCannotEscapeActiveOrDockedOrP2P() public {
        uint256 fid = _spawnAliceAndMoveToS2();

        // Cannot self-repair while ACTIVE
        vm.prank(alice);
        vm.expectRevert(FleetRegistry.FleetNotDisabled.selector);
        fleets.emergencySelfRepair(fid);

        // Cannot self-repair while P2P_LOCKED (at non-planet coordinate H2 before planet exists)
        vm.prank(alice);
        uint256 oid = market.createDeepSpaceOrder(
            fid, [uint32(32781), uint32(32764), uint32(32778)], bytes32(uint256(222222222)), LastmoorKeys.ID_SILICON_IRON, 10e18, LastmoorKeys.ID_FUEL, 5e18
        );
        vm.prank(alice);
        vm.expectRevert(FleetRegistry.FleetNotDisabled.selector);
        fleets.emergencySelfRepair(fid);
        vm.prank(alice);
        market.cancelDeepSpaceOrder(oid);

        // Cannot self-repair while DOCKED
        vm.prank(address(nav));
        uint256 pid = planets.discoverPlanet(bob, H2, S2);
        vm.prank(alice);
        planets.dock(fid, pid, 2);

        vm.prank(alice);
        vm.expectRevert(FleetRegistry.FleetNotDisabled.selector);
        fleets.emergencySelfRepair(fid);

        // Voluntary undock works & releases berth
        vm.prank(alice);
        planets.undock(fid);
        assertEq(fleets.getFleet(fid).status, LastmoorKeys.STATUS_ACTIVE);
        assertEq(planets.getPlanetMarketSnapshot(pid).activeBerths, 0);
    }

    function test_Adversarial_DerelictDockedFleetEvictedWithoutResurrection() public {
        uint256 fid = _spawnAliceAndMoveToS2();
        vm.prank(address(nav));
        uint256 pid = planets.discoverPlanet(bob, H2, S2);

        // Alice docks for 500 hours (> 14 days). While prepaid dock is unexpired, markDerelict MUST revert (v2.3)!
        vm.prank(alice);
        planets.dock(fid, pid, 500);
        assertEq(planets.getPlanetMarketSnapshot(pid).activeBerths, 1);

        vm.warp(block.timestamp + 14 days + 1);
        vm.expectRevert(FleetRegistry.NotEligibleForDerelict.selector);
        fleets.markDerelict(fid);

        // v2.3.1: After prepaid 500h expires, markDerelict succeeds AND immediately releases berth without resurrecting DERELICT!
        vm.warp(block.timestamp + 500 hours);
        fleets.markDerelict(fid);
        assertEq(fleets.getFleet(fid).status, LastmoorKeys.STATUS_DERELICT);
        assertEq(planets.getPlanetMarketSnapshot(pid).activeBerths, 0, "berth must be released immediately on markDerelict");
    }

    function test_Adversarial_RadarSkipsDocked_AntiStacking_SpatialLock_AndMinTier() public {
        uint256 aliceFleet = _spawnAliceAndMoveToS2();
        vm.prank(address(nav));
        uint256 bobFleet = fleets.mintTieredFleet(bob, H2, S2, 2);

        vm.prank(bob);
        uint256[] memory skipped = radar.scanSector(bobFleet, [uint32(32781), uint32(32764), uint32(32778)], 0, 2);
        assertEq(skipped.length, 0, "minTier=2 must skip T1 fleet");

        vm.warp(block.timestamp + 6 minutes);
        vm.startPrank(bob);
        uint256[] memory targets = radar.scanSector(bobFleet, [uint32(32779), uint32(32762), uint32(32777)], 0, 1);
        assertEq(targets.length, 1);
        uint256 cid = radar.challengeScannedTarget(bobFleet, targets[0]);
        vm.stopPrank();
        assertFalse(radar.hasActiveSpatialLock(aliceFleet));
        vm.warp(block.timestamp + 2 minutes);
        assertTrue(radar.hasActiveSpatialLock(aliceFleet));

        vm.warp(block.timestamp + 6 minutes);
        vm.prank(bob);
        uint256[] memory stacked = radar.scanSector(bobFleet, [uint32(32781), uint32(32764), uint32(32778)], 0, 1);
        assertEq(stacked.length, 0, "anti-stacking must prevent 2nd active challenge on same target");

        // Spatial lock blocks P2P order creation (before planet discovery so non-planet coord check passes)
        vm.prank(alice);
        vm.expectRevert(MarketExchange.FleetSpatiallyLocked.selector);
        market.createDeepSpaceOrder(aliceFleet, [uint32(32781), uint32(32764), uint32(32778)], bytes32(uint256(222222222)), 1, 1, 2, 1);

        // Spatial lock blocks dock and tow
        vm.prank(address(nav));
        uint256 pid = planets.discoverPlanet(bob, H2, S2);
        vm.prank(alice);
        vm.expectRevert(PlanetManager.FleetSpatiallyLocked.selector);
        planets.dock(aliceFleet, pid, 1);

        vm.prank(alice);
        vm.expectRevert(CombatRadar.FleetNotDisabled.selector);
        radar.activateTowBeacon(aliceFleet, 0);

        vm.prank(alice);
        radar.respondRadarPing(cid, radarEvadeProof);
        assertFalse(radar.hasActiveSpatialLock(aliceFleet));

        vm.prank(alice);
        planets.dock(aliceFleet, pid, 2);
        vm.warp(block.timestamp + 6 minutes);
        vm.prank(bob);
        uint256[] memory dockedScan = radar.scanSector(bobFleet, [uint32(32781), uint32(32764), uint32(32778)], 0, 1);
        assertEq(dockedScan.length, 0, "radar must never challenge DOCKED fleet");
    }

    function test_Adversarial_RadarBoundarySectorDedup() public {
        uint64 cornerSector = 0;
        vm.startPrank(address(nav));
        uint256 scannerF = fleets.mintTieredFleet(bob, keccak256("scan"), cornerSector, 2);
        uint256 targetF = fleets.mintTieredFleet(alice, keccak256("tgt"), cornerSector, 2);
        vm.stopPrank();

        vm.prank(bob);
        uint256[] memory targets = radar.scanSector(scannerF, [uint32(2), uint32(2), uint32(2)], 0, 1);
        assertEq(targets.length, 1, "clamped boundary sector must be scanned once with zero duplicates");
        assertEq(targets[0], targetF);
    }

    function test_AntiSybil_FreeDepartureAllowsCargo_CapsAt64Cells_AndT1RepairCap() public {
        MockAlwaysTrueVerifier mockV = new MockAlwaysTrueVerifier();
        world.pause();
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(mockV));
        world.unpause();

        vm.prank(alice);
        uint256 fid = fleets.mintPioneer(spawnProof, H1);
        vm.prank(address(planets));
        vault.creditFleetCargo(fid, LastmoorKeys.ID_SILICON_IRON, 500e18);

        NavigationEngine.MoveExploreIntent memory emptyIntent;
        uint256 fuelBefore = vault.balanceOf(alice, LastmoorKeys.ID_FUEL);

        vm.prank(alice);
        nav.initiateMove(fid, hex"00", keccak256("far"), S2, [uint32(30), uint32(20), uint32(15)], emptyIntent, "");
        assertEq(fleets.getFleet(fid).freeDepartures, 10, ">64 cells must not use free departure ticket");
        assertLt(vault.balanceOf(alice, LastmoorKeys.ID_FUEL), fuelBefore, ">64 cells must burn 3-axis fuel");

        // T1 Lifetime Port Repair cap on FuelEconomy (5,000e18 = 5 solo hourly epochs of 1,000e18)
        // v2.3.3+: Port Repair requires no prior damage (new-player starter fund)
        for (uint256 e = 0; e < 6; ++e) {
            uint64 epoch = world.gameTime() / 3600;
            vm.prank(alice);
            fuelEconomy.joinPortRepair(fid);
            vm.warp(block.timestamp + 3600);
            vm.prank(alice);
            uint256 r = fuelEconomy.claimPortRepair(epoch);
            if (e < 5) {
                assertEq(r, 1_000e18);
            } else {
                assertEq(r, 0, "6th epoch must yield 0 after hitting 5,000e18 T1 lifetime cap");
            }
        }
        assertEq(fuelEconomy.t1LifetimeRepairEarned(fid), fuelEconomy.T1_LIFETIME_PORT_REPAIR_CAP());
    }
}
