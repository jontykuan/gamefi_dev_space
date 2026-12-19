// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {YieldRegistry} from "../src/world/YieldRegistry.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";

contract YieldMainPoolOuterStakingAndDecayTest is Test {
    GameConfig public config;
    ResourceRegistry public resourceRegistry;
    ShipHullRegistry public hullRegistry;
    FleetStateMachine public fsm;
    PioneerShipNFT public pioneer;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetInfra public infra;
    FacilityRegistry public facilities;
    PlanetDocking public docking;
    MainPlanetPool public mainPool;
    YieldRegistry public yieldRegistry;
    DerelictSalvage public salvage;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public planetOwner = address(0xCAFE);

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.roll(100_000);

        config = new GameConfig();
        resourceRegistry = new ResourceRegistry();
        hullRegistry = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        docking = new PlanetDocking(address(fsm), 8);
        mainPool = new MainPlanetPool(address(pioneer), address(fsm), address(fuel), address(ledger), address(config));
        yieldRegistry = new YieldRegistry();
        salvage = new DerelictSalvage(address(fsm), address(ledger), address(fuel), address(config));

        ledger.setGameConfig(address(config));
        ledger.setResourceRegistry(address(resourceRegistry));
        ledger.setShipHullRegistry(address(hullRegistry));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(pioneer), true);
        ledger.setAuthorizedModule(address(mainPool), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(facilities), true);
        ledger.setAuthorizedModule(address(salvage), true);

        pioneer.setShipHullRegistry(address(hullRegistry));
        pioneer.setCargoLedger(address(ledger));
        fsm.setAuthorizedModule(address(pioneer), true);
        fsm.setAuthorizedModule(address(mainPool), true);
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(salvage), true);
        fuel.setMinter(address(pioneer), true);
        fuel.setMinter(address(mainPool), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(facilities), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setPlanetInfra(address(infra));
        docking.setFuelToken(address(fuel));
        docking.setResourceTokens(address(tokens));
        docking.setFacilityRegistry(address(facilities));
        docking.setOuterStakingLimitsEnabled(true);

        facilities.setGameConfig(address(config));
        facilities.setCargoLedger(address(ledger));
        facilities.setAuthorizedVeinConsumer(address(docking), true);
        yieldRegistry.setFacilityRegistry(address(facilities));

        mainPool.setBoundOutputEnabled(true);
        mainPool.setTradableOutputEnabled(false);
        mainPool.setTriSplitBoundEnabled(true);
        mainPool.setTradableOutputEnabled(false);

        salvage.setDecayEnabled(true);
        salvage.setShipHullRegistry(address(hullRegistry));
    }

    function test_R06_YieldRegistrySizeDistribution60_30_10AndMainPlanetConstants() public {
        YieldRegistry.MainPlanetParams memory mp = yieldRegistry.getMainPlanetParams();
        assertEq(mp.safeZoneRadius, 500);
        assertEq(mp.initialCommFacilities, 2);
        assertEq(mp.totalPoolCapacity, 129_600e18);
        assertEq(mp.regenPeriodSeconds, 7 days);
        assertEq(mp.regenBps, 1_000);
        assertEq(mp.fuelPerHour, 6e18);
        assertEq(mp.siliconPerHour, 8);
        assertEq(mp.crystalPerHour, 4);

        uint256 c1;
        uint256 c2;
        uint256 c3;
        for (uint256 i = 0; i < 100; ++i) {
            uint8 sz = yieldRegistry.rollPlanetSize(bytes32(i));
            if (sz == 1) c1++;
            else if (sz == 2) c2++;
            else if (sz == 3) c3++;
        }
        assertEq(c1, 60);
        assertEq(c2, 30);
        assertEq(c3, 10);

        (uint8 size, uint16 resId, uint256 reserves) = yieldRegistry.recordPlanetProfile(1, keccak256("planet_alpha"));
        assertTrue(size >= 1 && size <= 3);
        assertTrue(resId == 1 || resId == 2 || resId == 3 || resId == 5 || resId == 7);
        assertGt(reserves, 0);
    }

    function test_R06_MainPoolTriSplitBoundRegenAndCargoTruncationNoDeadlock() public {
        assertEq(mainPool.SAFE_ZONE_RADIUS(), 500);
        assertEq(mainPool.INITIAL_COMM_FACILITIES(), 2);

        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fAlice) = pioneer.mintPioneerShip(1, keccak256("alice_main"));
        vm.stopPrank();
        uint256 starterBoundFuel = ledger.getBoundBalance(alice, 0);
        assertEq(starterBoundFuel, 80e18);

        fsm.setDockedPlanet(fAlice, 1);
        vm.prank(alice);
        mainPool.startMining(fAlice);

        // 1 hour at base rate (no block age): 6 FUEL + 8 Silicon + 4 Crystal (all bound)
        vm.warp(block.timestamp + 1 hours);
        vm.prank(alice);
        (uint256 fOut, uint256 sOut, uint256 cOut) = mainPool.claimTriSplitReward();
        assertEq(fOut, 6e18);
        assertEq(sOut, 8);
        assertEq(cOut, 4);
        assertEq(ledger.getBoundBalance(alice, 0), starterBoundFuel + 6e18);
        assertEq(ledger.getBoundBalance(alice, 1), 8);
        assertEq(ledger.getBoundBalance(alice, 2), 4);
        assertEq(mainPool.poolReserve(), 10_000_000e18 - 18e18);

        // 7-day 10% regeneration restores pool up to total capacity 129,600e18
        vm.warp(block.timestamp + 7 days);
        assertEq(mainPool.currentPoolReserve(), 10_000_000e18);

        // Fill Pioneer cargo hold to 390 / 400 weight (195 Silicon * w2 = 390) -> 10 weight left (S-12e)
        ledger.creditFleetCargo(fAlice, 1, 195);
        vm.warp(block.timestamp + 10 hours);
        vm.prank(alice);
        (uint256 f2, uint256 s2, uint256 c2) = mainPool.claimTriSplitReward();
        assertGt(f2, 0);
        // 10 weight left -> truncated cleanly to 5 Silicon (w2=10) + 0 Crystal, zero revert/deadlock
        assertEq(s2, 5);
        assertEq(c2, 0);

        // Fill cargo 100% (400 / 400 weight) -> claim still succeeds with 0 minerals + full bound FUEL
        ledger.creditFleetCargo(fAlice, 2, 10);
        vm.warp(block.timestamp + 2 hours);
        vm.prank(alice);
        (uint256 f3, uint256 s3, uint256 c3) = mainPool.claimTriSplitReward();
        assertEq(f3, 12e18);
        assertEq(s3, 0);
        assertEq(c3, 0);
    }

    function testFuzz_R06_MainPoolTriSplitNoOverflow(uint64 elapsedSeconds, uint32 ageBlocks) public {
        mainPool.setHardAgeCutoffEnabled(false);
        elapsedSeconds = uint64(bound(elapsedSeconds, 1, 365 days * 10));
        ageBlocks = uint32(bound(ageBlocks, 0, 50_000_000));

        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fAlice) = pioneer.mintPioneerShip(1, keccak256("fuzz_pioneer"));
        vm.stopPrank();
        fsm.setDockedPlanet(fAlice, 1);
        vm.prank(alice);
        mainPool.startMining(fAlice);

        vm.roll(block.number + uint256(ageBlocks));
        vm.warp(block.timestamp + uint256(elapsedSeconds));

        uint256 reserve = mainPool.currentPoolReserve();
        assertLe(reserve, 10_000_000e18);

        (uint256 fOut, uint256 sOut, uint256 cOut, uint256 poolUnits) = mainPool.pendingTriSplitReward(alice);
        assertLe(poolUnits, 10_000_000e18);
        assertLe(sOut * 2 + cOut, 400);

        vm.prank(alice);
        (uint256 cf, uint256 cs, uint256 cc) = mainPool.claimTriSplitReward();
        assertEq(cf, fOut);
        assertEq(cs, sOut);
        assertEq(cc, cOut);
    }

    function test_R06_OuterPlanetStakingABCapsSharedVeinZeroOverExtractAndTaxes() public {
        // Mint 4 outer planets (ID 1 Silicon, 500 reserves, maxScale 1)
        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        uint256 p1 = planets.mintPlanet(planetOwner, 1, 1, 500, 1);
        uint256 p2 = planets.mintPlanet(planetOwner, 2, 1, 500, 1);
        uint256 p3 = planets.mintPlanet(planetOwner, 3, 1, 500, 1);
        uint256 p4 = planets.mintPlanet(planetOwner, 4, 1, 500, 1);

        // Upgrade p1 infra to Lv.1 (10% planet tax, 1 extract slot, 5 berths)
        vm.startPrank(planetOwner);
        infra.setInfraLevel(p1, 1);
        docking.scheduleOwnerMiningTaxBps(p1, 1_000); // S-21: 10% owner tax via 24h timelock
        vm.warp(block.timestamp + 24 hours);
        uint256 extId = facilities.buildExtractor(p1, facilities.EXT_SILICON(), 1);
        vm.stopPrank();

        // Create 5 fleets for alice
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("f1"));
        uint256 f1b = fsm.createFleet(alice, 1, keccak256("f1b"));
        uint256 f2 = fsm.createFleet(alice, 1, keccak256("f2"));
        uint256 f3 = fsm.createFleet(alice, 1, keccak256("f3"));
        uint256 f4 = fsm.createFleet(alice, 1, keccak256("f4"));

        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, f1, p1);
        docking.dockAtPlanet(f1, p1, 168, type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, f1b, p1);
        docking.dockAtPlanet(f1b, p1, 168, type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, f2, p2);
        docking.dockAtPlanet(f2, p2, 168, type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, f3, p3);
        docking.dockAtPlanet(f3, p3, 168, type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, f4, p4);
        docking.dockAtPlanet(f4, p4, 168, type(uint256).max);

        docking.startDockedHarvest(f1);

        // Rule A: 2nd fleet on same planet reverts PlanetStakingLimitReached
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.PlanetStakingLimitReached.selector, p1, alice, f1));
        docking.startDockedHarvest(f1b);

        docking.startDockedHarvest(f2);
        docking.startDockedHarvest(f3);
        assertEq(docking.activeDispatchedMiners(alice), 3);

        // Rule B: 4th planet exceeds global maxDispatchedMiners = 3
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.GlobalDispatchedMinerCapReached.selector, alice, 3, 3));
        docking.startDockedHarvest(f4);
        vm.stopPrank();

        // R-08 10x calibrated rate (10/hr): set shared vein to 50 to test exact cap/zero-over-extract
        facilities.setPlanetVein(p1, 1, 50);

        // Advance 3.5 hours: extractor claims 35 from shared 50 vein (15 left)
        vm.warp(block.timestamp + 3 hours + 30 minutes);
        tokens.setOperator(address(this), true);
        tokens.mint(planetOwner, 1, 10);
        fuel.mint(planetOwner, 10e18);
        vm.startPrank(planetOwner);
        fuel.approve(address(facilities), 10e18);
        fuel.approve(address(ledger), 10e18);
        uint256 extYield = facilities.claimExtractorOutput(extId);
        vm.stopPrank();
        assertEq(extYield, 35);
        assertEq(facilities.getVeinRemaining(p1, 1), 15);

        // Advance 0.5 hour more (4h total -> staker computes 40, capped at 15 shared vein -> zero over-extraction)
        vm.warp(block.timestamp + 30 minutes);
        uint256 ownerBalBefore = tokens.balanceOf(planetOwner, 1);

        vm.prank(alice);
        uint256 netClaimed = docking.claimDockedHarvest(f1);
        // S-16 ceil tri-split settlement: gross = 15, 5% system tax = 1, 10% owner tax = 2, net = 12
        assertEq(facilities.getVeinRemaining(p1, 1), 0);
        assertEq(tokens.balanceOf(planetOwner, 1) - ownerBalBefore, 2);
        assertEq(netClaimed, 12);
        assertEq(ledger.getFleetCargo(f1, 1), 12);
    }

    function test_R06_RemoteRecallPlan1PublicOnlyCostsTimeAndPendingMerge() public {
        uint256 pOrigin = planets.mintPlanet(planetOwner, 10, 1, 1_000, 1);
        uint256 pDest = planets.mintPlanet(planetOwner, 11, 2, 1_000, 1);
        uint256 fAlice = fsm.createFleet(alice, 1, keccak256("recall_f"));

        LegacyDockAlign.alignAt(vm, planets, fsm, fAlice, pOrigin, 0, 0, 0);
        LegacyDockAlign.alignPlanetOnly(vm, planets, pDest, 20, 15, 5);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, pOrigin, 168, type(uint256).max);

        // Non-public planets revert
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDocking.RemoteRecallRequiresPublicPlanet.selector, pOrigin, pDest)
        );
        docking.initiateRemoteRecall(fAlice, pDest, 20, 15, 5);

        // Mark both planets public
        vm.startPrank(planetOwner);
        docking.setPublicPlanet(pOrigin, true);
        docking.setPublicPlanet(pDest, true);
        vm.stopPrank();

        // Fund alice with bound FUEL (60e18) and axis tokens (20 X, 15 Y, 5 Z)
        ledger.creditBound(alice, 0, 60e18);
        tokens.mint(alice, 10_001, 20);
        tokens.mint(alice, 10_002, 15);
        tokens.mint(alice, 10_003, 5);

        uint256 startTs = block.timestamp;
        vm.prank(alice);
        (uint64 arrivalAt, uint256 fuelPaid, uint256 axisPaid) = docking.initiateRemoteRecall(fAlice, pDest, 20, 15, 5);
        // dist = 40 -> 1.5x FUEL = 60e18, full axis = 40, 1.25x travel time = 40 * 6 * 1.25 = 300s
        assertEq(fuelPaid, 60e18);
        assertEq(axisPaid, 40);
        assertEq(arrivalAt, startTs + 300);
        assertEq(ledger.getBoundBalance(alice, 0), 0);
        assertEq(tokens.balanceOf(alice, 10_001), 0);
        assertEq(tokens.balanceOf(alice, 10_002), 0);
        assertEq(tokens.balanceOf(alice, 10_003), 0);
        assertEq(uint8(fsm.getFleetState(fAlice)), uint8(IFleetState.FleetState.InTransit));

        // Early completion reverts
        vm.warp(startTs + 299);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.RemoteRecallStillInTransit.selector, fAlice, arrivalAt));
        docking.completeRemoteRecall(fAlice);

        // Arrive -> pending-merge staging (occupies 0 berths at destination)
        vm.warp(startTs + 300);
        docking.completeRemoteRecall(fAlice);
        PlanetDocking.RemoteRecallOrder memory ord = docking.getRemoteRecallOrder(fAlice);
        assertFalse(ord.active);
        assertTrue(ord.pendingMerge);
        assertEq(docking.getDockedFleets(pDest).length, 0);

        // Merge recalled fleet
        vm.prank(alice);
        docking.mergeRecalledFleet(fAlice);
        assertFalse(docking.getRemoteRecallOrder(fAlice).pendingMerge);
    }

    function test_R06_DerelictLinearDecay70To0Over10DaysAnd90PercentCap() public {
        uint256 f1 = fsm.createFleet(alice, 77, keccak256("d1"));
        uint256 f2 = fsm.createFleet(alice, 77, keccak256("d2"));
        uint256 f3 = fsm.createFleet(alice, 77, keccak256("d3"));
        uint256 fBob = fsm.createFleet(bob, 77, keccak256("salvager"));

        ledger.creditFleetCargo(f1, 2, 1_000); // weight 1 each -> 1,000 weight
        ledger.creditFleetCargo(f2, 2, 1_000);
        ledger.creditFleetCargo(f3, 2, 1_000);
        fuel.mint(bob, 100e18);

        vm.warp(block.timestamp + 7 days);
        salvage.markDerelict(f1);
        salvage.markDerelict(f2);
        salvage.markDerelict(f3);

        // Day 0 from becameDerelictAt -> 70%
        assertEq(salvage.getSalvageRatioBps(f1, fBob), 7_000);
        vm.startPrank(bob);
        fuel.approve(address(salvage), 100e18);
        salvage.scanDerelict(fBob, f1);
        uint256 gotDay0 = salvage.salvageDerelict(fBob, f1);
        assertEq(gotDay0, 700);
        vm.stopPrank();

        // Verify 90% cap with boosted salvageRecoveryBps (15,000 bps -> 70% * 1.5 = 105% -> capped at 90%)
        hullRegistry.registerShipHull(
            ShipHullRegistry.ShipHull({
                hullModelId: 401,
                code: "SALVAGE_RIG",
                name: "SalvageRig",
                shipClass: IFleetState.ShipClass.Disruptor,
                tier: 2,
                moduleSlots: 2,
                hp: 100,
                shield: 50,
                attack: 10,
                speedBps: 10_000,
                fuelBurnBps: 10_000,
                cargoCapacity: 2_000,
                miningBonusBps: 10_000,
                salvageRecoveryBps: 15_000,
                isSoulbound: false,
                enabled: true,
                exists: true
            })
        );
        uint256 fBoost = fsm.createFleet(bob, 77, keccak256("boost_salvager"));
        salvage.setFleetHullModel(fBoost, 401);
        assertEq(salvage.getSalvageRatioBps(f2, fBoost), 9_000);

        // Day 5 -> 35% (350 out of 1,000)
        vm.warp(block.timestamp + 5 days);
        assertEq(salvage.getSalvageRatioBps(f2, fBob), 3_500);
        ledger.clearFleetCargo(fBob);
        vm.startPrank(bob);
        salvage.scanDerelict(fBob, f2);
        uint256 gotDay5 = salvage.salvageDerelict(fBob, f2);
        assertEq(gotDay5, 350);
        vm.stopPrank();

        // Day 10 -> 0%
        vm.warp(block.timestamp + 5 days);
        assertEq(salvage.getSalvageRatioBps(f3, fBob), 0);
        ledger.clearFleetCargo(fBob);
        vm.startPrank(bob);
        salvage.scanDerelict(fBob, f3);
        uint256 gotDay10 = salvage.salvageDerelict(fBob, f3);
        assertEq(gotDay10, 0);
        vm.stopPrank();
    }
}
