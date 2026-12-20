// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;
import {FleetStateMachine} from "../../src/core/FleetStateMachine.sol";

import {Test, Vm} from "forge-std/Test.sol";
import {DeployAether} from "../../script/DeployAether.s.sol";
import {GameLens} from "../../src/lens/GameLens.sol";
import {CombatMath} from "../../src/libraries/CombatMath.sol";

/// @title FullPlayerJourneyAndLensTest
/// @notice S-07 acceptance test:
///         1) Single-test full player journey deployed via authentic `DeployAether.s.sol` with ZERO manual permission patching:
///            StarterPack -> Pioneer -> Exploration (real Quicknet Round 1000 BLS) -> MainPool & RecipeEngine ->
///            Shipyard -> Outer Dispatch & Remote Recall -> Prepaid Docking -> Market & PlanetVault ->
///            Emergency Tow & Balance Redemption -> SnapshotCombat & ShipRepair -> GameLens staticcall check.
///         2) GameLens batch `staticcall` stress test (10 fleets + 10 planets + 20 orders) proving zero OOG
///            and missing-ID safety without an off-chain indexer.
contract FullPlayerJourneyAndLensTest is Test {
    // Authentic drand Quicknet Round 1000 signature (128-byte EIP-2537 G1 format)
    bytes constant SIG_ROUND_1000 =
        hex"00000000000000000000000000000000144679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39"
        hex"0000000000000000000000000000000011f92e4521ef54f047b64b85fa98db2d46f0f44add1f60b93f8a0dbddd63b34f238657c2d93aed18b90bddd60a01b6d2";

    uint64 constant QUICKNET_GENESIS = 1692803367;
    uint64 constant QUICKNET_PERIOD = 3;

    uint256 constant MAIN_PLANET_ID = 1;
    bytes32 constant SALT = bytes32(uint256(77777));
    int32 constant START_X = 300;
    int32 constant START_Y = 400;
    int32 constant START_Z = 0;

    DeployAether internal deploy;
    address internal deployer;
    address internal rewardPool = address(0x9001);
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    struct JourneyCtx {
        uint256 aliceFleet;
        uint256 bobFleet;
        uint256 minerFleet;
        uint256 planet2;
        uint256 orderId;
        uint32 startSector;
        bytes32 startCoordHash;
    }

    function setUp() public {
        // Set timestamp so targetRoundAfter(1) == 1000 for authentic Drand Quicknet Round 1000 verification
        vm.warp(QUICKNET_GENESIS + 998 * QUICKNET_PERIOD);
        deploy = new DeployAether();
        deploy.run(rewardPool);
        deployer = deploy.planets().owner();
    }

    function testS07_FullPlayerJourneyViaRealDeployAetherZeroManualPermissions() public {
        JourneyCtx memory ctx;
        ctx.startCoordHash = deploy.coordHasher().hashCoord(START_X, START_Y, START_Z, SALT);
        ctx.startSector = deploy.planets().computeSectorId(START_X, START_Y, START_Z);

        _stage1to4_OnboardingExplorePoolAndRefine(ctx);
        _stage5to7_ShipyardOuterDispatchAndPrepaidDocking(ctx);
        _stage8to9_VaultMarketAndEmergencyTow(ctx);
        _stage10_CombatAndRepair(ctx);
        _stage11_GameLensCheck(ctx);
    }

    function _stage1to4_OnboardingExplorePoolAndRefine(JourneyCtx memory ctx) internal {
        // Stage 1 & 2: Starter Pack + Pioneer Ship Mint
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        assertEq(deploy.ledger().getBoundBalance(alice, 0), 100e18);
        (, ctx.aliceFleet) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        assertEq(deploy.ledger().getBoundBalance(alice, 0), 80e18);
        vm.stopPrank();

        vm.startPrank(bob);
        deploy.pioneerShip().claimStarterPack();
        (, ctx.bobFleet) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();

        // Stage 4a: S-31 Exploration from deep-space Poseidon2 coordinate with authentic Drand Quicknet Round 1000 proof
        address fsmOwner = deploy.fsm().owner();
        FleetStateMachine fsmRef = deploy.fsm();
        vm.prank(fsmOwner);
        uint256 aliceExploreFleet = fsmRef.createFleet(alice, ctx.startSector, ctx.startCoordHash);
        vm.startPrank(alice);
        (bytes32 chunkId,) = deploy.exploration().exploreChunk(aliceExploreFleet, ctx.startCoordHash);
        vm.stopPrank();

        vm.warp(vm.getBlockTimestamp() + QUICKNET_PERIOD);
        vm.startPrank(alice);
        deploy.exploration().finalizeExplore(chunkId, SIG_ROUND_1000);
        vm.stopPrank();
        // Bound FUEL: 80 - 55 + 10 (bound refund) = 35e18
        assertEq(deploy.ledger().getBoundBalance(alice, 0), 35e18);

        // Stage 3: Main Planet Pool Tri-Split Mining -> Instant RecipeEngine Refining
        vm.startPrank(alice);
        deploy.docking().dockAtPlanet(ctx.aliceFleet, MAIN_PLANET_ID, 24, 10e18);
        deploy.mainPool().startMining(ctx.aliceFleet);
        vm.stopPrank();

        vm.warp(vm.getBlockTimestamp() + 20 hours);

        vm.startPrank(alice);
        (uint256 fBound, uint256 sBound, uint256 cBound) = deploy.mainPool().claimTriSplitReward();
        assertGt(fBound, 0);
        assertGt(sBound, 0);
        assertGt(cBound, 0);
        deploy.mainPool().stopMining();

        // S-09c: MainPlanetPool outputs tradable minerals to fleet cargo; unload to wallet for refining
        uint256 silCargo = deploy.ledger().getFleetCargo(ctx.aliceFleet, 1);
        uint256 cryCargo = deploy.ledger().getFleetCargo(ctx.aliceFleet, 2);
        if (silCargo > 0) deploy.ledger().unloadCargo(ctx.aliceFleet, 1, 1, silCargo);
        if (cryCargo > 0) deploy.ledger().unloadCargo(ctx.aliceFleet, 1, 2, cryCargo);
        // Refine Axis X/Y/Z (REC-01..03) & Hex Steel (REC-05)
        deploy.recipeEngine().craft(1, ctx.aliceFleet, 1, false);
        deploy.recipeEngine().craft(2, ctx.aliceFleet, 1, false);
        deploy.recipeEngine().craft(3, ctx.aliceFleet, 1, false);
        deploy.recipeEngine().craft(5, ctx.aliceFleet, 10, false);
        assertGt(deploy.tokens().balanceOf(alice, 4) + deploy.ledger().getBoundBalance(alice, 4), 0, "Hex Steel crafted");
        vm.stopPrank();

        // Stage 4b: Outer Planet #2 mint via PlanetDeedNFT + getLogs discovery check
        vm.recordLogs();
        vm.startPrank(deployer);
        uint256 deedId = deploy.planetDeeds().mintDeed(bob, 1, 50_000, 3);
        vm.stopPrank();
        vm.startPrank(bob);
        (ctx.planet2,) = deploy.planets().mintPlanetWithDeed(deedId, 1200, 800, 0);
        vm.stopPrank();
        assertEq(ctx.planet2, 2);

        Vm.Log[] memory mintLogs = vm.getRecordedLogs();
        bool sawPlanetMintedLog;
        bytes32 planetMintedSig = keccak256("PlanetMintedWithDeed(uint256,uint256,address,uint32,int32,int32,int32)");
        for (uint256 i = 0; i < mintLogs.length; i++) {
            if (mintLogs[i].topics.length > 1 && mintLogs[i].topics[0] == planetMintedSig) {
                if (uint256(mintLogs[i].topics[1]) == ctx.planet2) sawPlanetMintedLog = true;
            }
        }
        assertTrue(sawPlanetMintedLog, "PlanetMintedWithDeed event discoverable via getLogs");
    }

    function _stage5to7_ShipyardOuterDispatchAndPrepaidDocking(JourneyCtx memory ctx) internal {
        // Seed tradable liquidity for shipyard, facilities, market & docking fees
        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 5_000e18);
        deploy.fuel().mint(bob, 5_000e18);
        deploy.tokens().mint(alice, 1, 500);
        deploy.tokens().mint(alice, 2, 500);
        deploy.tokens().mint(bob, 10001, 10_000e18);
        deploy.tokens().mint(alice, 4, 200);
        deploy.tokens().mint(alice, 6, 50);
        deploy.tokens().mint(alice, 101, 50); // Axis X for remote recall
        deploy.tokens().mint(alice, 10001, 10_000e18);
        deploy.tokens().mint(alice, 10002, 10_000e18);
        deploy.tokens().mint(bob, 1, 500);
        deploy.tokens().mint(bob, 2, 500);
        deploy.tokens().mint(bob, 4, 300);
        deploy.tokens().mint(bob, 7, 50);
        vm.stopPrank();

        // Stage 5: Shipyard T1 Warships (Pioneer 400 + Assault 600 + Shield 1600 -> roster len 3, cap 2600)
        vm.startPrank(alice);
        (uint256 len1, uint256 cap1) = deploy.shipyard().buildShip(ctx.aliceFleet, 101);
        assertEq(len1, 2);
        assertEq(cap1, 1000);
        (uint256 len2, uint256 cap2) = deploy.shipyard().buildShip(ctx.aliceFleet, 201);
        assertEq(len2, 3);
        assertEq(cap2, 2600);
        vm.stopPrank();

        vm.startPrank(bob);
        deploy.docking().dockAtPlanet(ctx.bobFleet, MAIN_PLANET_ID, 24, 10e18);
        deploy.shipyard().buildShip(ctx.bobFleet, 301); // Disruptor
        deploy.docking().undock(ctx.bobFleet);
        vm.stopPrank();

        // Stage 6 & 7: Outer Planet Infra/Facilities + Prepaid Docking + Outer Dispatch & Remote Recall
        vm.startPrank(bob);
        deploy.infra().setInfraLevel(ctx.planet2, 2);
        deploy.infra().setPlanetTaxBps(ctx.planet2, 200);
        deploy.infra().setPlanetDockingFeePerHour(ctx.planet2, 2e18);
        deploy.docking().setPublicPlanet(ctx.planet2, true);
        deploy.facilityRegistry().buildExtractor(ctx.planet2, deploy.facilityRegistry().EXT_SILICON(), 1);
        deploy.facilityRegistry().buildCommFacility(ctx.planet2);
        deploy.planetVaultAndRepairBay().buildOrUpgradeRepairBay(ctx.planet2);
        vm.stopPrank();

        vm.startPrank(alice);
        ctx.minerFleet = deploy.fsm().createFleetForSelf(deploy.pioneerShip().spawnSectorId(), deploy.pioneerShip().spawnCoordHash());
        deploy.fuel().approve(address(deploy.docking()), 1_000e18);
        deploy.docking().dockAtPlanet(ctx.minerFleet, MAIN_PLANET_ID, 2, 10e18);
        deploy.shipyard().buildShip(ctx.minerFleet, 101);
        deploy.docking().undock(ctx.minerFleet);
        (,,, uint32 p2Sector,) = deploy.planets().planetCoord(ctx.planet2);
        deploy.tokens().setApprovalForAll(address(deploy.fsm()), true);
        vm.mockCall(address(deploy.fsm().moveVerifier()), abi.encodeWithSignature("verify(bytes,bytes32[])"), abi.encode(true));
        (uint64 minerArr,) = deploy.fsm().initiateMove(ctx.minerFleet, p2Sector, deploy.planets().planetCoordHash(ctx.planet2), 1, 0, 0, hex"01");
        vm.clearMockedCalls();
        vm.warp(uint256(minerArr) + 1);
        deploy.fsm().completeMove(ctx.minerFleet);
        // Prepaid docking at planet2 (2h @ 2 FUEL/h) + extend 2h
        deploy.docking().dockAtPlanet(ctx.minerFleet, ctx.planet2, 2, 2e18);
        deploy.docking().extendDocking(ctx.minerFleet, 2, 2e18);
        assertGt(
            deploy.docking().getDockingStatus(ctx.minerFleet).paidUntilTimestamp, vm.getBlockTimestamp() + 3 hours
        );
        deploy.docking().startDockedHarvest(ctx.minerFleet);
        vm.stopPrank();

        vm.warp(vm.getBlockTimestamp() + 1 hours);

        vm.startPrank(alice);
        uint256 harvested = deploy.docking().claimDockedHarvest(ctx.minerFleet);
        assertGt(harvested, 0);
        (uint64 recallArrival,,) = deploy.docking().initiateRemoteRecall(ctx.minerFleet, MAIN_PLANET_ID, 1200, 800, 0);
        vm.stopPrank();

        vm.warp(uint256(recallArrival) + 1);
        vm.startPrank(alice);
        deploy.docking().completeRemoteRecall(ctx.minerFleet);
        deploy.docking().mergeRecalledFleet(ctx.minerFleet);
        assertFalse(deploy.docking().getRemoteRecallOrder(ctx.minerFleet).pendingMerge);
        assertFalse(deploy.docking().getRemoteRecallOrder(ctx.minerFleet).active);
        vm.stopPrank();
    }

    function _stage8to9_VaultMarketAndEmergencyTow(JourneyCtx memory ctx) internal {
        // Stage 8: PlanetVault deposit/withdraw + OrderbookMarket place/fill
        vm.startPrank(alice);
        deploy.docking().undock(ctx.aliceFleet);
        (,,, uint32 p2Sec,) = deploy.planets().planetCoord(ctx.planet2);
        vm.mockCall(address(deploy.fsm().moveVerifier()), abi.encodeWithSignature("verify(bytes,bytes32[])"), abi.encode(true));
        (uint64 aliceArr,) = deploy.fsm().initiateMove(ctx.aliceFleet, p2Sec, deploy.planets().planetCoordHash(ctx.planet2), 1, 0, 0, hex"01");
        vm.clearMockedCalls();
        vm.warp(uint256(aliceArr) + 1);
        deploy.fsm().completeMove(ctx.aliceFleet);
        deploy.docking().dockAtPlanet(ctx.aliceFleet, ctx.planet2, 2, 2e18);
        deploy.planetVaultAndRepairBay().depositToVault(ctx.planet2, ctx.aliceFleet, 1, 50);
        assertEq(deploy.planetVaultAndRepairBay().vaultBalance(ctx.planet2, alice, 1), 50);
        deploy.planetVaultAndRepairBay().withdrawFromVault(ctx.planet2, ctx.aliceFleet, 1, 20);
        assertEq(deploy.planetVaultAndRepairBay().vaultBalance(ctx.planet2, alice, 1), 30);
        vm.stopPrank();

        vm.startPrank(bob);
        ctx.orderId = deploy.market().placeOrder(ctx.planet2, 1, 40, 2e18, uint64(block.number + 200));
        vm.stopPrank();
        vm.startPrank(alice);
        deploy.fuel().approve(address(deploy.market()), 500e18);
        deploy.market().fillOrder(ctx.orderId, 20, 300);
        vm.stopPrank();

        // Stage 9: Emergency Tow (install -> refill -> deep-space tow -> payTowBalance)
        vm.startPrank(alice);
        deploy.shipModuleManager().installModule(ctx.aliceFleet, 1); // MODULE_TOW
        deploy.shipModuleManager().refillTowModule(ctx.aliceFleet);
        assertTrue(deploy.shipModuleManager().towCharged(ctx.aliceFleet));

        deploy.docking().undock(ctx.aliceFleet);
        vm.mockCall(address(deploy.fsm().moveVerifier()), abi.encodeWithSignature("verify(bytes,bytes32[])"), abi.encode(true));
        (uint64 backArr,) = deploy.fsm().initiateMove(ctx.aliceFleet, p2Sec, ctx.startCoordHash, 1, 0, 0, hex"01");
        vm.clearMockedCalls();
        vm.warp(uint256(backArr) + 1);
        deploy.fsm().completeMove(ctx.aliceFleet);
        (uint256 fuelDue, uint256 hexDue) = deploy.shipModuleManager().activateEmergencyTow(
            ctx.aliceFleet, START_X, START_Y, START_Z, SALT, MAIN_PLANET_ID
        );
        assertGt(fuelDue, 0);
        assertEq(hexDue, 0, "Pioneer hull is exempt from T2 hexSteel tow balance");
        assertTrue(deploy.shipModuleManager().isTowImpounded(ctx.aliceFleet));

        deploy.fuel().approve(address(deploy.shipModuleManager()), fuelDue);
        deploy.shipModuleManager().payTowBalance(ctx.aliceFleet);
        assertFalse(deploy.shipModuleManager().isTowImpounded(ctx.aliceFleet));
        vm.stopPrank();
    }

    function _stage10_CombatAndRepair(JourneyCtx memory ctx) internal {
        // Align bobFleet to Main Planet #1's sector (sector 0) via normal tow so both fleets engage in same sector
        if (deploy.fsm().getFleetInfo(ctx.bobFleet).sectorId != deploy.fsm().getFleetInfo(ctx.aliceFleet).sectorId) {
            vm.startPrank(bob);
            deploy.docking().dockAtPlanet(ctx.bobFleet, MAIN_PLANET_ID, 1, 10e18);
            deploy.shipModuleManager().installModule(ctx.bobFleet, 1);
            deploy.shipModuleManager().refillTowModule(ctx.bobFleet);
            deploy.docking().undock(ctx.bobFleet);
            (uint256 bFuelDue,) = deploy.shipModuleManager().activateEmergencyTow(
                ctx.bobFleet, START_X, START_Y, START_Z, SALT, MAIN_PLANET_ID
            );
            deploy.fuel().approve(address(deploy.shipModuleManager()), bFuelDue);
            deploy.shipModuleManager().payTowBalance(ctx.bobFleet);
            vm.stopPrank();
        }

        // Bob loads tradable Silicon into cargo at Main Planet #1 for combat loot snapshot
        vm.startPrank(bob);
        deploy.docking().dockAtPlanet(ctx.bobFleet, MAIN_PLANET_ID, 1, 10e18);
        deploy.ledger().loadCargo(ctx.bobFleet, MAIN_PLANET_ID, 1, 100);
        deploy.docking().undock(ctx.bobFleet);
        vm.stopPrank();

        // Stage 10: SnapshotCombat (real roster HP writeback) -> ShipRepair (restore full HP)
        uint8[] memory perm = new uint8[](3);
        perm[0] = 1; // Assault
        perm[1] = 2; // Shield
        perm[2] = 0; // Pioneer
        bytes32 cSalt = keccak256("s07-battle");

        vm.startPrank(alice);
        uint256 battleId = deploy.combat().initiateCombatLock(
            ctx.aliceFleet, ctx.bobFleet, keccak256(abi.encodePacked(perm, cSalt))
        );
        vm.stopPrank();
        deploy.combat().revealOrder(battleId, perm, cSalt);
        vm.roll(block.number + 2);
        vm.startPrank(alice);
        deploy.combat().claimLoot(battleId);
        vm.stopPrank();

        CombatMath.ShipUnit[] memory postUnits = deploy.roster().getFleetRoster(ctx.aliceFleet);
        uint256 damagedIdx = type(uint256).max;
        for (uint256 i = 0; i < postUnits.length; i++) {
            if (postUnits[i].hp < postUnits[i].maxHp) {
                damagedIdx = i;
                break;
            }
        }
        assertTrue(damagedIdx != type(uint256).max, "At least one attacker unit took damage");

        vm.startPrank(alice);
        deploy.docking().dockAtPlanet(ctx.aliceFleet, MAIN_PLANET_ID, 2, 10e18);
        deploy.shipRepair().repairShip(ctx.aliceFleet, damagedIdx);
        vm.stopPrank();

        (CombatMath.ShipUnit memory repairedUnit,) = deploy.roster().getShipUnitAndHull(ctx.aliceFleet, damagedIdx);
        assertEq(repairedUnit.hp, repairedUnit.maxHp, "Ship fully repaired");

    }

    function _stage11_GameLensCheck(JourneyCtx memory ctx) internal view {
        uint256[] memory fleetIds = new uint256[](3);
        fleetIds[0] = ctx.aliceFleet;
        fleetIds[1] = ctx.bobFleet;
        fleetIds[2] = ctx.minerFleet;

        uint256[] memory planetIds = new uint256[](2);
        planetIds[0] = MAIN_PLANET_ID;
        planetIds[1] = ctx.planet2;

        uint256[] memory orderIds = new uint256[](1);
        orderIds[0] = ctx.orderId;

        (bool ok, bytes memory ret) = address(deploy.gameLens()).staticcall(
            abi.encodeCall(GameLens.getDashboardBundle, (alice, fleetIds, planetIds, orderIds))
        );
        assertTrue(ok, "GameLens staticcall succeeded");

        (
            GameLens.AccountBalances memory bal,
            GameLens.FleetOverview[] memory fleets,
            GameLens.PlanetPanel[] memory panels,
            GameLens.OrderView[] memory orderViews
        ) = abi.decode(
            ret,
            (GameLens.AccountBalances, GameLens.FleetOverview[], GameLens.PlanetPanel[], GameLens.OrderView[])
        );

        assertEq(bal.account, alice);
        assertGt(bal.tradableBalances[0], 0);
        assertEq(fleets.length, 3);
        assertEq(fleets[0].units.length, 3);
        assertEq(fleets[0].maxCapacity, 2600);
        assertTrue(fleets[0].hasTow);
        assertFalse(fleets[0].towImpounded);
        assertTrue(fleets[0].isDocked);

        assertEq(panels.length, 2);
        assertEq(panels[1].planetId, ctx.planet2);
        assertEq(panels[1].x, 1200);
        assertEq(panels[1].y, 800);
        assertEq(panels[1].infraLevel, 2);
        assertEq(panels[1].repairBayLevel, 1);
        assertEq(panels[1].commUsed, 1);
        assertEq(panels[1].extractUsed, 1);
        assertEq(panels[1].auxUsed, 1);
        assertEq(panels[1].activeExtractorCount, 1);
        assertLt(panels[1].primaryVeinRemaining, 50_000);

        assertEq(orderViews.length, 1);
        assertEq(orderViews[0].orderId, ctx.orderId);
        assertEq(orderViews[0].remainingAmount, 20);
        assertTrue(orderViews[0].active);
    }

    function testS07_GameLensBatchStaticcallNoOogAndMissingIdSafety() public {
        // Seed 10 fleets, 10 planets (1 main + 9 outer), and 20 orders to benchmark single-staticcall gas
        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 50_000e18);
        deploy.tokens().mint(alice, 1, 5_000);
        deploy.tokens().mint(alice, 4, 2_000);
        vm.stopPrank();

        uint256[] memory fleetIds = new uint256[](10);
        uint256[] memory planetIds = new uint256[](10);
        uint256[] memory orderIds = new uint256[](20);

        planetIds[0] = MAIN_PLANET_ID;
        for (uint256 i = 1; i < 10; i++) {
            vm.startPrank(deployer);
            uint256 deedId = deploy.planetDeeds().mintDeed(alice, 1, 30_000, 2);
            vm.stopPrank();
            vm.startPrank(alice);
            (uint256 pid,) = deploy.planets().mintPlanetWithDeed(deedId, int32(int256(i * 500)), 0, 0);
            vm.stopPrank();
            planetIds[i] = pid;
            vm.startPrank(alice);
            deploy.infra().setInfraLevel(pid, 1);
            vm.stopPrank();
        }

        vm.startPrank(alice);
        for (uint256 i = 0; i < 10; i++) {
            fleetIds[i] = deploy.fsm().createFleetForSelf(uint32(i), keccak256(abi.encodePacked("f", i)));
        }
        // Build CommRelay #1 on planetIds[1] (quota 1,000) and place 20 orders of 10 Silicon (w=2 => 400 quota)
        deploy.facilityRegistry().buildCommFacility(planetIds[1]);
        for (uint256 i = 0; i < 20; i++) {
            orderIds[i] = deploy.market().placeOrder(planetIds[1], 1, 10, 1e18, uint64(block.number + 500));
        }
        vm.stopPrank();

        uint256 gasBefore = gasleft();
        (bool ok, bytes memory ret) = address(deploy.gameLens()).staticcall(
            abi.encodeCall(GameLens.getDashboardBundle, (alice, fleetIds, planetIds, orderIds))
        );
        uint256 gasUsed = gasBefore - gasleft();
        assertTrue(ok, "Batch staticcall must succeed");
        assertLt(gasUsed, 5_000_000, "Single staticcall batch well under OOG");

        (, GameLens.FleetOverview[] memory fleets, GameLens.PlanetPanel[] memory panels, GameLens.OrderView[] memory orders) =
            abi.decode(
                ret,
                (GameLens.AccountBalances, GameLens.FleetOverview[], GameLens.PlanetPanel[], GameLens.OrderView[])
            );
        assertEq(fleets.length, 10);
        assertEq(panels.length, 10);
        assertEq(orders.length, 20);

        // Missing / unminted IDs must NOT revert
        uint256[] memory missingIds = new uint256[](1);
        missingIds[0] = 999_999;
        GameLens.FleetOverview[] memory mf = deploy.gameLens().getFleetOverviews(missingIds);
        GameLens.PlanetPanel[] memory mp = deploy.gameLens().getPlanetPanels(missingIds);
        GameLens.OrderView[] memory mo = deploy.gameLens().getOrders(missingIds);
        assertEq(mf[0].owner, address(0));
        assertEq(mp[0].owner, address(0));
        assertTrue(mo[0].isExpired);
    }

    /// @notice S-09i end-to-end integration test through real DeployAether.s.sol (zero manual permissions):
    ///         exercises DeedMarket, PaymentEscrow, MainPlanet initial 2 CommRelays, RecipeEngine REC-01..04,
    ///         MasterChef crowding share, Facility maintenance, unified durability & all 4 new GameLens views.
    function testS09i_FullS09ModulesViaRealDeployAetherAndExtendedLens() public {
        // 1. Seed Alice & Bob with starter packs + Pioneer ships + FUEL/resources
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fAlice) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.docking().dockAtPlanet(fAlice, MAIN_PLANET_ID, 2, 10e18);
        deploy.mainPool().startMining(fAlice);
        vm.stopPrank();

        vm.startPrank(bob);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fBob) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();

        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 5_000e18);
        deploy.fuel().mint(bob, 5_000e18);
        deploy.tokens().mint(alice, 1, 500);
        deploy.tokens().mint(alice, 2, 500);
        deploy.tokens().mint(bob, 10001, 10_000e18);
        uint256 deedId = deploy.planetDeeds().mintDeed(alice, 3, 50_000, 2); // Subspace planet deed
        vm.stopPrank();

        // 2. S-09c1: Main Planet #1 starts with 2 CommRelays floor via DeployAether
        assertEq(deploy.infra().effectiveCommTier(MAIN_PLANET_ID), 2);

        // 3. S-09d: PlanetDeedMarket list & buy with 2% FUEL burn + atomic transfer
        vm.startPrank(alice);
        deploy.planetDeeds().approve(address(deploy.deedMarket()), deedId);
        uint256 listingId = deploy.deedMarket().listDeed(deedId, 1_000e18);
        vm.stopPrank();

        vm.startPrank(bob);
        deploy.fuel().approve(address(deploy.deedMarket()), 1_000e18);
        deploy.deedMarket().buyDeed(listingId);
        assertEq(deploy.planetDeeds().ownerOf(deedId), bob);
        (uint256 outerPlanetId,) = deploy.planets().mintPlanetWithDeed(deedId, 200, 0, 0);
        deploy.infra().setInfraLevel(outerPlanetId, 2);
        uint8 extSubspace = deploy.facilityRegistry().EXT_SUBSPACE();
        uint256 extId = deploy.facilityRegistry().buildExtractor(outerPlanetId, extSubspace, 1);
        vm.stopPrank();

        // 4. S-09h: PaymentEscrow create by Alice -> release by Bob once docked at outerPlanetId
        vm.startPrank(alice);
        deploy.fuel().approve(address(deploy.paymentEscrow()), 250e18);
        uint256 escrowId = deploy.paymentEscrow().createEscrow(bob, outerPlanetId, 250e18, uint64(block.timestamp + 2 hours));
        vm.stopPrank();

        vm.startPrank(bob);
        (,,, uint32 outerSec,) = deploy.planets().planetCoord(outerPlanetId);
        vm.mockCall(address(deploy.fsm().moveVerifier()), abi.encodeWithSignature("verify(bytes,bytes32[])"), abi.encode(true));
        (uint64 bobArr,) = deploy.fsm().initiateMove(fBob, outerSec, deploy.planets().planetCoordHash(outerPlanetId), 1, 0, 0, hex"01");
        vm.clearMockedCalls();
        vm.warp(uint256(bobArr) + 1);
        deploy.fsm().completeMove(fBob);
        deploy.docking().dockAtPlanet(fBob, outerPlanetId, 2, 10e18);
        deploy.paymentEscrow().releaseEscrow(escrowId, fBob);
        deploy.docking().startDockedHarvest(fBob);
        vm.stopPrank();

        // 5. Warp 2 hours so MainPool, MasterChef outer harvest, and Extractor all accrue
        vm.warp(block.timestamp + 2 hours);

        // 6. S-09f: Pay 1 day maintenance on extractor
        vm.startPrank(deployer);
        deploy.tokens().mint(bob, 1, 50);
        vm.stopPrank();
        vm.startPrank(bob);
        deploy.facilityRegistry().payMaintenance(extId, 1);
        vm.stopPrank();

        // 7. S-09i: Query all 4 new GameLens read-only batch views via staticcall
        GameLens.DeedValuationView memory dv = deploy.gameLens().getDeedValuation();
        assertEq(dv.totalSalesCount, 1);
        assertEq(dv.lastSalePrice, 1_000e18);
        assertEq(dv.averageSalePrice, 1_000e18);
        assertEq(dv.tradeTaxBps, 200);

        uint256[] memory fIds = new uint256[](2);
        fIds[0] = fAlice;
        fIds[1] = fBob;
        GameLens.PendingYieldEstimate[] memory py = deploy.gameLens().getPendingYieldEstimates(fIds);
        assertGt(py[0].pendingMainFuel, 0);
        assertGt(py[1].pendingOuterHarvest, 0);
        assertEq(py[0].pendingHoverFuel, 0); // docked -> 0 hover burn

        uint256[] memory instIds = new uint256[](1);
        instIds[0] = extId;
        GameLens.FacilityMaintenanceView[] memory fm = deploy.gameLens().getFacilityMaintenanceViews(instIds);
        assertTrue(fm[0].active);
        assertFalse(fm[0].delinquent);
        assertGt(fm[0].pendingOutput, 0);
        assertGt(fm[0].claimSiliconFee, 0);
        assertGt(fm[0].claimFuelFee, 0);

        GameLens.FleetDurabilityOverview[] memory fd = deploy.gameLens().getFleetDurabilityOverviews(fIds);
        assertEq(fd.length, 2);
        assertEq(fd[0].crippledCount, 0);
    }
}
