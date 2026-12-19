// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {Extractor} from "../src/world/Extractor.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {GravityWaveRadar} from "../src/combat/GravityWaveRadar.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {DeepSpaceTrade} from "../src/world/DeepSpaceTrade.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";

/// @title S23_SecurityAndWiringFixesTest
/// @notice Regression suite covering all 7 S-23 contract-level security and wiring fixes.
contract S23_SecurityAndWiringFixesTest is Test {
    DeployAether internal deploy;
    FuelToken internal fuel;
    DirectionTokens internal tokens;
    FleetStateMachine internal fsm;
    CargoLedger internal ledger;
    PlanetNFT internal planets;
    PlanetDocking internal docking;
    PioneerShipNFT internal pioneerShip;
    GameConfig internal gameConfig;
    Exploration internal exploration;
    GravityWaveRadar internal radar;
    ShipModuleManager internal shipModuleManager;
    DeepSpaceTrade internal deepSpaceTrade;
    Shipyard internal shipyard;
    FleetRoster internal roster;
    ICoordHasher internal coordHasher;

    address internal deployer;
    address internal alice = makeAddr("s23_alice");
    address internal bob = makeAddr("s23_bob");

    function setUp() public {
        vm.warp(1_700_000_000);
        deployer = makeAddr("s23_deployer");
        deploy = new DeployAether();
        deploy.run(deployer);

        fuel = deploy.fuel();
        tokens = deploy.tokens();
        fsm = deploy.fsm();
        ledger = deploy.ledger();
        planets = deploy.planets();
        docking = deploy.docking();
        pioneerShip = deploy.pioneerShip();
        gameConfig = deploy.gameConfig();
        exploration = deploy.exploration();
        radar = deploy.radar();
        shipModuleManager = deploy.shipModuleManager();
        deepSpaceTrade = deploy.deepSpaceTrade();
        shipyard = deploy.shipyard();
        roster = deploy.roster();
        coordHasher = deploy.coordHasher();

        deployer = fuel.owner();
        vm.startPrank(deployer);
        fuel.setMinter(deployer, true);
        tokens.setOperator(deployer, true);
        planets.setMinter(deployer, true);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // 1. Main Planet coordHash locked + newbie spawn rejects self-filled coords
    // -------------------------------------------------------------------------
    function test_S23_1_MainPlanetCoordHashLockedAndSelfFillSpawnReverts() public {
        bytes32 mainHash = planets.planetCoordHash(1);
        uint32 mainSec = planets.computeSectorId(0, 0, 0);
        assertTrue(mainHash != bytes32(0), "Main Planet #1 must have non-zero coordHash");
        assertTrue(mainSec != 0, "Main Planet #1 must have non-zero sectorId");
        assertEq(pioneerShip.spawnCoordHash(), mainHash);
        assertEq(pioneerShip.spawnSectorId(), mainSec);

        // Newbie trying to self-fill a foreign target coordHash/sectorId MUST revert InvalidSpawnCoord
        vm.startPrank(alice);
        pioneerShip.claimStarterPack();
        bytes32 targetHash = keccak256("foreign_outer_planet_coord");
        vm.expectRevert(abi.encodeWithSelector(PioneerShipNFT.InvalidSpawnCoord.selector, uint32(999), targetHash));
        pioneerShip.mintPioneerShip(999, targetHash);

        // Passing (0, bytes32(0)) or exact (mainSec, mainHash) succeeds and locks fleet at Silent Harbor
        (, uint256 fAlice) = pioneerShip.mintPioneerShip(0, bytes32(0));
        IFleetState.FleetInfo memory info = fsm.getFleetInfo(fAlice);
        assertEq(info.sectorId, mainSec);
        assertEq(info.coordHash, mainHash);
        vm.stopPrank();

        // Cross-sector fleet cannot dock at Main Planet #1
        vm.prank(deployer);
        fuel.mint(bob, 300e18);
        vm.startPrank(bob);
        fuel.approve(address(fsm), type(uint256).max);
        vm.stopPrank();
        vm.prank(deployer);
        uint256 fBob = fsm.createFleet(bob, mainSec + 1, keccak256("other_sector"));
        vm.startPrank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDockingHarvestLib.FleetNotAtPlanetCoord.selector, fBob, uint256(1), keccak256("other_sector"), mainHash
            )
        );
        docking.dockAtPlanet(fBob, 1, 2, 10e18);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // 2. Legacy Extractor permanently disabled & stripped from DeployAether
    // -------------------------------------------------------------------------
    function test_S23_2_LegacyExtractorDeprecatedCannotInstallOrClaim() public {
        // Even a freshly deployed standalone Extractor permanently reverts install & claim
        Extractor legacy = new Extractor(address(planets), address(fsm), address(ledger));
        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        legacy.installExtractor(1, 1);

        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        legacy.claimInfraToAddress(1);

        vm.expectRevert(Extractor.LegacyExtractorDeprecated.selector);
        legacy.claimToFleet(1, 1);
    }

    // -------------------------------------------------------------------------
    // 3. GameConfig.setConfig enforces derelictIdleDays >= 7 and safe bounds
    // -------------------------------------------------------------------------
    function test_S23_3_GameConfigDerelictIdleDaysFloorForbidsZero() public {
        GameConfig.Config memory cfg = gameConfig.getConfig();

        cfg.derelictIdleDays = 0;
        vm.prank(deployer);
        vm.expectRevert(abi.encodeWithSelector(GameConfig.InvalidDerelictIdleDays.selector, uint64(0)));
        gameConfig.setConfig(cfg);

        cfg.derelictIdleDays = 6;
        vm.prank(deployer);
        vm.expectRevert(abi.encodeWithSelector(GameConfig.InvalidDerelictIdleDays.selector, uint64(6)));
        gameConfig.setConfig(cfg);

        cfg.derelictIdleDays = 7;
        cfg.halfLifeBlocks = 100; // below MIN_HALF_LIFE_BLOCKS
        vm.prank(deployer);
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        gameConfig.setConfig(cfg);

        // Valid config with derelictIdleDays = 7 succeeds
        cfg = gameConfig.getConfig();
        cfg.derelictIdleDays = 7;
        vm.prank(deployer);
        gameConfig.setConfig(cfg);
        assertEq(gameConfig.getConfig().derelictIdleDays, 7);
    }

    // -------------------------------------------------------------------------
    // 4. Exploration.exploreChunk takes coordHash only + finalize deadline + locked prob
    // -------------------------------------------------------------------------
    function test_S23_4_ExploreChunkCoordHashOnlyAndFinalizeDeadlineLocksProb() public {
        vm.prank(deployer);
        fuel.mint(alice, 300e18);

        bytes32 ch = coordHasher.hashCoord(500, 600, 700, keccak256("s23_salt"));
        uint32 sec = planets.computeSectorId(500, 600, 700);
        vm.startPrank(alice);
        fuel.approve(address(fsm), type(uint256).max);
        fuel.approve(address(exploration), type(uint256).max);
        vm.stopPrank();
        vm.prank(deployer);
        uint256 fid = fsm.createFleet(alice, sec, ch);
        vm.startPrank(alice);

        (bytes32 chunkId,) = exploration.exploreChunk(fid, ch);
        (
            ,
            ,
            ,
            uint32 storedSec,
            uint64 targetRound,
            uint64 deadlineRound,
            uint16 lockedProbBps,
            bytes32 storedHash,
            bool finalized
        ) = exploration.commits(chunkId);
        assertEq(storedSec, sec);
        assertEq(storedHash, ch);
        assertEq(deadlineRound, targetRound + exploration.FINALIZE_WINDOW_ROUNDS());
        assertGt(lockedProbBps, 0);
        assertFalse(finalized);
        vm.stopPrank();

        // Warp past deadlineRound -> finalizeExplore reverts ExploreCommitExpired
        uint256 pastDeadlineTs = block.timestamp + (uint256(exploration.FINALIZE_WINDOW_ROUNDS()) + 20) * 3;
        vm.warp(pastDeadlineTs);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                Exploration.ExploreCommitExpired.selector,
                chunkId,
                deadlineRound,
                deploy.beacon().currentRound()
            )
        );
        exploration.finalizeExplore(chunkId, "");
    }

    // -------------------------------------------------------------------------
    // 5. GravityWaveRadar.removeStealth sector guard + ShipModuleManager install fee
    // -------------------------------------------------------------------------
    function test_S23_5_RemoveStealthSectorGuardAndInstallModuleFee() public {
        vm.prank(deployer);
        fuel.mint(alice, 500e18);

        uint32 mainSec = pioneerShip.spawnSectorId();
        bytes32 mainHash = pioneerShip.spawnCoordHash();

        vm.startPrank(alice);
        fuel.approve(address(fsm), type(uint256).max);
        fuel.approve(address(docking), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        uint256 fid = fsm.createFleetForSelf(mainSec, mainHash);

        // Register stealth in mainSec
        radar.registerStealth(mainSec, fid);
        assertEq(uint256(fsm.getFleetState(fid)), uint256(IFleetState.FleetState.Stealth));

        // Cross-sector removeStealth MUST revert StealthSectorMismatch
        vm.expectRevert(
            abi.encodeWithSelector(GravityWaveRadar.StealthSectorMismatch.selector, fid, mainSec + 1, mainSec)
        );
        radar.removeStealth(mainSec + 1, fid);

        // Valid removeStealth exits Stealth -> IdleExposed
        radar.removeStealth(mainSec, fid);
        assertEq(uint256(fsm.getFleetState(fid)), uint256(IFleetState.FleetState.IdleExposed));

        // ShipModuleManager.installModule charges MODULE_TOW_INSTALL_COST (25 FUEL) bound-first
        docking.dockAtPlanet(fid, 1, 2, 10e18);
        uint256 fuelBefore = fuel.balanceOf(alice);
        shipModuleManager.installModule(fid, shipModuleManager.MODULE_TOW());
        assertEq(fuelBefore - fuel.balanceOf(alice), shipModuleManager.MODULE_TOW_INSTALL_COST());
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // 6. DeepSpaceTrade mainPlanetSectorId & CargoLedger defaultHomePlanet wired
    // -------------------------------------------------------------------------
    function test_S23_6_MainSectorDeepSpaceTradeRevertsAfterDeployWiring() public {
        uint32 mainSec = planets.computeSectorId(0, 0, 0);
        assertEq(deepSpaceTrade.mainPlanetSectorId(), mainSec);
        assertTrue(deepSpaceTrade.mainPlanetSectorId() != 0);
        assertEq(ledger.defaultHomePlanetId(), 1);

        vm.prank(deployer);
        fuel.mint(alice, 300e18);
        vm.prank(deployer);
        fuel.mint(bob, 300e18);

        vm.startPrank(alice);
        fuel.approve(address(fsm), type(uint256).max);
        uint256 fA = fsm.createFleetForSelf(mainSec, keccak256("a_main"));
        vm.stopPrank();

        vm.startPrank(bob);
        fuel.approve(address(fsm), type(uint256).max);
        uint256 fB = fsm.createFleetForSelf(mainSec, keccak256("b_main"));
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(DeepSpaceTrade.DeepSpaceTradeForbiddenInMainSector.selector, mainSec));
        deepSpaceTrade.createTradeOffer(fA, fB, 1, 10, 5e18, uint64(block.timestamp + 1 hours));
    }

    // -------------------------------------------------------------------------
    // 7. Harvest settlement scales down by min(snapshotShipCount, currentShipCount)
    // -------------------------------------------------------------------------
    function test_S23_7_HarvestReductionScalesDownAntiSnapshotOverclaim() public {
        uint32 mainSec = pioneerShip.spawnSectorId();
        bytes32 mainHash = pioneerShip.spawnCoordHash();

        vm.startPrank(deployer);
        fuel.mint(alice, 5_000e18);
        tokens.mint(alice, 1, 5_000);
        tokens.mint(alice, 2, 5_000);
        tokens.mint(alice, 4, 5_000);
        tokens.mint(alice, 10001, 10_000e18);
        uint256 outerPlanetId = planets.mintPlanetWithCoordHash(bob, 1, 1, 1, 100_000, 2, keccak256("at_outer_s23"));
        vm.stopPrank();

        vm.prank(bob);
        docking.setPublicPlanet(outerPlanetId, true);

        // Alice builds 2 Assault ships at Silent Harbor, moves to outerPlanetId, docks & starts harvest
        vm.startPrank(alice);
        fuel.approve(address(fsm), type(uint256).max);
        fuel.approve(address(docking), type(uint256).max);
        fuel.approve(address(shipyard), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        tokens.setApprovalForAll(address(fsm), true);

        uint256 fAlice = fsm.createFleetForSelf(mainSec, mainHash);
        docking.dockAtPlanet(fAlice, 1, 2, 10e18);
        shipyard.buildShip(fAlice, 101);
        shipyard.buildShip(fAlice, 101);
        assertEq(roster.getFleetRoster(fAlice).length, 2);
        docking.undock(fAlice);

        vm.mockCall(address(fsm.moveVerifier()), abi.encodeWithSignature("verify(bytes,bytes32[])"), abi.encode(true));
        (uint64 arr,) = fsm.initiateMove(fAlice, 1, keccak256("at_outer_s23"), 1, 0, 0, hex"01");
        vm.clearMockedCalls();
        vm.warp(uint256(arr) + 1);
        fsm.completeMove(fAlice);

        docking.dockAtPlanet(fAlice, outerPlanetId, 10, 10e18);
        docking.startDockedHarvest(fAlice);
        vm.stopPrank();

        // Advance 2 hours, then reduce Alice's fleet from 2 ships -> 1 ship BEFORE claiming
        vm.warp(block.timestamp + 2 hours);
        (uint256 pendingBeforeDrop,) = docking.pendingDockedHarvest(fAlice);
        assertGt(pendingBeforeDrop, 0);

        vm.prank(alice);
        shipyard.dismantleShip(fAlice, 1);
        assertEq(roster.getFleetRoster(fAlice).length, 1);

        // After ship count drops 2 -> 1, pending & claimed harvest MUST scale down by half (never over-claim at 2 ships)
        (uint256 pendingAfterDrop,) = docking.pendingDockedHarvest(fAlice);
        assertEq(pendingAfterDrop, pendingBeforeDrop / 2);

        vm.prank(alice);
        uint256 claimed = docking.claimDockedHarvest(fAlice);
        assertGt(claimed, 0);
        assertLe(claimed, pendingAfterDrop);
        assertLt(claimed, pendingBeforeDrop);
    }
}
