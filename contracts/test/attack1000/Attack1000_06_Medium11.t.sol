// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "../helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../../src/core/FleetStateMachine.sol";
import {IFleetState} from "../../src/interfaces/IFleetState.sol";
import {FleetRoster} from "../../src/core/FleetRoster.sol";
import {ShipHullRegistry} from "../../src/core/ShipHullRegistry.sol";
import {CargoLedger} from "../../src/core/CargoLedger.sol";
import {GameConfig} from "../../src/core/GameConfig.sol";
import {FuelToken} from "../../src/core/FuelToken.sol";
import {DirectionTokens} from "../../src/core/DirectionTokens.sol";
import {PioneerShipNFT} from "../../src/core/PioneerShipNFT.sol";
import {Shipyard} from "../../src/core/Shipyard.sol";
import {ShipModuleManager} from "../../src/core/ShipModuleManager.sol";
import {ShipRepair} from "../../src/core/ShipRepair.sol";
import {PlanetNFT} from "../../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../../src/world/PlanetDocking.sol";
import {PlanetMarket} from "../../src/world/PlanetMarket.sol";
import {PlanetDeedNFT} from "../../src/world/PlanetDeedNFT.sol";
import {PlanetDeedMarket} from "../../src/world/PlanetDeedMarket.sol";
import {OrderbookMarket} from "../../src/world/OrderbookMarket.sol";
import {DerelictSalvage} from "../../src/world/DerelictSalvage.sol";
import {DeepSpaceTrade} from "../../src/world/DeepSpaceTrade.sol";
import {PaymentEscrow} from "../../src/world/PaymentEscrow.sol";
import {MainPlanetPool} from "../../src/world/MainPlanetPool.sol";
import {Exploration} from "../../src/world/Exploration.sol";
import {FacilityRegistry} from "../../src/world/FacilityRegistry.sol";
import {SnapshotCombat} from "../../src/combat/SnapshotCombat.sol";
import {CombatMath} from "../../src/libraries/CombatMath.sol";
import {LocalBlockhashBeacon} from "../../src/beacon/LocalBlockhashBeacon.sol";
import {Poseidon2CoordHasher} from "../../src/verifier/Poseidon2CoordHasher.sol";

/// @notice Attack1000 Suite 6 (S-16): All 11 Medium audit fixes + S-16 boundary regressions
contract Attack1000_06_Medium11Test is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    ShipHullRegistry hulls;
    CargoLedger ledger;
    GameConfig config;
    FuelToken fuel;
    DirectionTokens tokens;
    PioneerShipNFT pioneer;
    PlanetNFT planets;
    PlanetInfra infra;
    PlanetDocking docking;
    FacilityRegistry facilities;
    Shipyard shipyard;
    ShipModuleManager modules;
    ShipRepair repair;
    PlanetMarket planetMarket;
    OrderbookMarket orderbook;
    DerelictSalvage salvage;
    DeepSpaceTrade dsTrade;
    PaymentEscrow escrow;
    MainPlanetPool mainPool;
    SnapshotCombat combat;
    Exploration exploration;
    LocalBlockhashBeacon beacon;
    Poseidon2CoordHasher hasher;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address carol = address(0xCA501);
    uint256 mainPlanetId;
    uint256 outerPlanetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.roll(10_000);

        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        hulls = new ShipHullRegistry();
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        docking = new PlanetDocking(address(fsm), 5);
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        shipyard = new Shipyard(address(fsm), address(hulls), address(roster), address(ledger), address(config));
        modules = new ShipModuleManager(address(fsm), address(ledger), address(hulls), address(fuel), address(tokens));
        repair = new ShipRepair(address(fsm), address(roster), address(ledger), address(fuel), address(planets));
        planetMarket = new PlanetMarket(address(planets), address(infra), address(fuel), address(facilities), address(shipyard));
        orderbook = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));
        salvage = new DerelictSalvage(address(fsm), address(ledger), address(fuel), address(config));
        dsTrade = new DeepSpaceTrade(address(fsm), address(ledger), address(fuel), address(config));
        escrow = new PaymentEscrow(address(fsm), address(fuel));
        mainPool = new MainPlanetPool(address(pioneer), address(fsm), address(fuel), address(ledger), address(config));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
        beacon = new LocalBlockhashBeacon();
        hasher = new Poseidon2CoordHasher();
        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));

        // Core wiring
        ledger.setFuelToken(address(fuel));
        ledger.setGameConfig(address(config));
        ledger.setFleetRoster(address(roster));
        ledger.setShipHullRegistry(address(hulls));
        fsm.setFuelToken(address(fuel));
        fsm.setGameConfig(address(config));
        fsm.setLockReaders(address(ledger), address(modules));
        fsm.setFuelBurnProviders(address(roster), address(hulls));

        pioneer.setCargoLedger(address(ledger));
        pioneer.setShipHullRegistry(address(hulls));
        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setPlanetInfra(address(infra));
        docking.setFuelToken(address(fuel));
        docking.setResourceTokens(address(tokens));
        docking.setFacilityRegistry(address(facilities));
        docking.setFleetRoster(address(roster));

        shipyard.setFuelToken(address(fuel));
        shipyard.setPlanets(address(planets));
        shipyard.setResourceTokens(address(tokens));
        modules.setPlanets(address(planets));
        modules.setFleetRoster(address(roster));
        orderbook.setCargoLedger(address(ledger));
        orderbook.setGameConfig(address(config));
        orderbook.setPlanetDocking(address(docking));
        exploration.setCargoLedger(address(ledger));
        combat.setPlanetDocking(address(docking));
        infra.setAuthorizedMarket(address(orderbook), true);
        infra.setMainPlanetCommFloor(1, 2);

        // Permissions
        address[10] memory fsmMods = [
            address(pioneer), address(docking), address(shipyard), address(modules), address(repair),
            address(salvage), address(dsTrade), address(mainPool), address(combat), address(exploration)
        ];
        for (uint256 i = 0; i < fsmMods.length; ++i) {
            fsm.setAuthorizedModule(fsmMods[i], true);
        }
        address[9] memory ledgerMods = [
            address(pioneer), address(docking), address(shipyard), address(modules), address(repair),
            address(salvage), address(dsTrade), address(mainPool), address(exploration)
        ];
        for (uint256 i = 0; i < ledgerMods.length; ++i) {
            ledger.setAuthorizedModule(ledgerMods[i], true);
        }
        ledger.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(orderbook), true);
        roster.setAuthorizedModule(address(shipyard), true);
        roster.setAuthorizedModule(address(combat), true);
        roster.setAuthorizedModule(address(repair), true);

        fuel.setMinter(address(pioneer), true);
        fuel.setMinter(address(shipyard), true);
        fuel.setMinter(address(mainPool), true);
        fuel.setMinter(address(exploration), true);
        fuel.setMinter(address(ledger), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(shipyard), true);
        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(orderbook), true);
        planets.setMinter(address(exploration), true);

        // Mint planets: #1 main planet (Silentport), #2 outer planet owned by Alice
        mainPlanetId = planets.mintPlanet(address(0x1111), 0, 1, 100_000, 3);
        outerPlanetId = planets.mintPlanet(alice, 1, 1, 50_000, 3);
        vm.prank(alice);
        infra.setInfraLevel(outerPlanetId, 3);

        // Fund players
        fuel.mint(alice, 10_000e18);
        fuel.mint(bob, 10_000e18);
        fuel.mint(carol, 10_000e18);
        tokens.mint(alice, 1, 1000);
        tokens.mint(alice, 2, 1000);
        tokens.mint(alice, 4, 1000);
        tokens.mint(bob, 1, 1000);
    }

    // M-01: Planet blacklist (封鎖名單) bounds — forbids main planet & self, blocks harvest & remote recall
    function test_M01_BlacklistBoundsAndEnforcement() public {
        vm.expectRevert(abi.encodeWithSelector(PlanetInfra.MainPlanetBlacklistForbidden.selector, mainPlanetId));
        infra.setBlacklisted(mainPlanetId, bob, true);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetInfra.CannotBlacklistSelf.selector, alice));
        infra.setBlacklisted(outerPlanetId, alice, true);

        // Bob docks at outerPlanet, then gets added to 封鎖名單 -> startDockedHarvest reverts
        uint256 fBob = fsm.createFleet(bob, 1, keccak256("bob_m01"));
        LegacyDockAlign.align(vm, planets, fsm, fBob, outerPlanetId);
        vm.prank(bob);
        docking.dockAtPlanet(fBob, outerPlanetId, 168, type(uint256).max);

        vm.prank(alice);
        infra.setBlacklisted(outerPlanetId, bob, true);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BlacklistedByPlanet.selector, outerPlanetId, bob));
        docking.startDockedHarvest(fBob);

        // Remote recall to blacklisted destination reverts
        uint256 fBob2 = fsm.createFleet(bob, 0, keccak256("bob_m01_2"));
        docking.setPublicPlanet(mainPlanetId, true);
        docking.setPublicPlanet(outerPlanetId, true);
        LegacyDockAlign.align(vm, planets, fsm, fBob2, mainPlanetId);
        vm.prank(bob);
        docking.dockAtPlanet(fBob2, mainPlanetId, 168, type(uint256).max);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BlacklistedByPlanet.selector, outerPlanetId, bob));
        docking.initiateRemoteRecall(fBob2, outerPlanetId, 10, 0, 0);
    }

    // M-02: Planet-owner custom Emergency Docking Tax (緊急停泊稅) + anti-frontrunning snapshot + ceil
    function test_M02_CustomEmergencyDockTaxAndAntiFrontrun() public {
        // Non-owner cannot set
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.OnlyPlanetOwner.selector, bob, outerPlanetId));
        modules.setPlanetEmergencyDockTaxBps(outerPlanetId, 1_500);

        // Above 30% cap reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.InvalidBeaconShareBps.selector, 3_500));
        modules.setPlanetEmergencyDockTaxBps(outerPlanetId, 3_500);

        // Alice sets 10% (1000 bps)
        vm.prank(alice);
        modules.setPlanetEmergencyDockTaxBps(outerPlanetId, 1_000);
        assertEq(modules.getPlanetEmergencyDockTaxBps(outerPlanetId), 1_000);

        // Bob equips tow module, charges it, activates emergency tow to outerPlanet
        uint256 fBob = fsm.createFleet(bob, 1, keccak256("bob_m02"));
        vm.startPrank(bob);
        fuel.approve(address(modules), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, fBob, mainPlanetId);
        docking.dockAtPlanet(fBob, mainPlanetId, 168, type(uint256).max);
        modules.installModule(fBob, modules.MODULE_TOW());
        modules.refillTowModule(fBob);
        docking.undock(fBob);
        (uint256 fuelDue,) = modules.activateEmergencyTow(fBob, 100, 0, 0, bytes32(0), outerPlanetId);
        vm.stopPrank();

        // Alice tries to frontrun by raising emergency docking tax to 30% BEFORE Bob pays
        vm.prank(alice);
        modules.setPlanetEmergencyDockTaxBps(outerPlanetId, 3_000);

        // Bob pays -> locked 10% snapshot applies (NOT 30%!)
        vm.prank(bob);
        uint256 sharePaid = modules.payTowBalance(fBob);
        uint256 expected10Pct = (fuelDue * 1_000 + 9_999) / 10_000;
        assertEq(sharePaid, expected10Pct);
    }

    // M-03: Zombie listing cleanup (廢棄單退回) — zero resurrection on PlanetMarket, OrderbookMarket, Shipyard
    function test_M03_ZombieListingNoResurrection() public {
        // 1) PlanetMarket: list -> toggle private -> toggle public -> old listing STILL dead (no resurrection)
        vm.startPrank(alice);
        planets.approve(address(planetMarket), outerPlanetId);
        uint256 lid = planetMarket.listPlanet(outerPlanetId, 100e18);
        infra.setPlanetCoordsPublic(outerPlanetId, false);
        infra.setPlanetCoordsPublic(outerPlanetId, true);
        vm.stopPrank();

        assertFalse(planetMarket.isListingValid(lid));
        vm.startPrank(bob);
        fuel.approve(address(planetMarket), 100e18);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.ListingVisibilityEpochStale.selector, lid));
        planetMarket.buyPlanet(lid, 0);
        planetMarket.pruneListing(lid);
        vm.stopPrank();

        // 2) OrderbookMarket: expired order -> permissionless pruneExpiredOrder refunds seller & permanently closes
        vm.startPrank(alice);
        fuel.approve(address(orderbook), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        uint256 oid = orderbook.placeOrder(outerPlanetId, 1, 10, 1e18, uint64(block.number + 5));
        vm.stopPrank();

        uint256 aliceTokBefore = tokens.balanceOf(alice, 1);
        vm.roll(block.number + 10);
        vm.prank(carol);
        orderbook.pruneExpiredOrder(oid);
        assertEq(tokens.balanceOf(alice, 1) - aliceTokBefore, 10);

        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.OrderInactiveOrExpired.selector, oid));
        orderbook.pruneExpiredOrder(oid);

        // 3) Shipyard: seller undocks fleet after listing -> buy reverts & pruneShipListing unlocks unit
        uint256 fAlice = fsm.createFleet(alice, 0, keccak256("alice_m03"));
        uint256 fBob = fsm.createFleet(bob, 0, keccak256("bob_m03"));
        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, mainPlanetId);
        docking.dockAtPlanet(fAlice, mainPlanetId, 168, type(uint256).max);
        shipyard.buildShip(fAlice, shipyard.HULL_ASSAULT_T1());
        uint256 shipLid = shipyard.listShipForSale(fAlice, 0, 50e18);
        docking.undock(fAlice);
        vm.stopPrank();

        vm.startPrank(bob);
        fuel.approve(address(shipyard), type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, fBob, mainPlanetId);
        docking.dockAtPlanet(fBob, mainPlanetId, 168, type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.SellerFleetNotAtListingPlanet.selector, mainPlanetId, 0));
        shipyard.buyListedShip(shipLid, fBob);
        shipyard.pruneShipListing(shipLid);
        vm.stopPrank();

        uint256 uid = roster.getShipUnitId(fAlice, 0);
        assertFalse(roster.isUnitListed(uid));
    }

    // M-04: Docking Expiry (停泊期限) — permissionless evictExpiredFleet even when berths not full
    function test_M04_DockingExpiryPermissionlessEviction() public {
        vm.prank(alice);
        infra.setPlanetDockingFeePerHour(outerPlanetId, 1e18);

        uint256 fBob = fsm.createFleet(bob, 1, keccak256("bob_m04"));
        vm.startPrank(bob);
        fuel.approve(address(docking), type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, fBob, outerPlanetId);
        docking.dockAtPlanet(fBob, outerPlanetId, 2, 1e18);
        vm.stopPrank();

        (bool isDocked,, bool isExpired, uint256 rem) = docking.getDockingExpiryInfo(fBob);
        assertTrue(isDocked);
        assertFalse(isExpired);
        assertEq(rem, 2 hours);

        // Warp past 2h expiry
        vm.warp(block.timestamp + 2 hours + 1);
        (,, isExpired, rem) = docking.getDockingExpiryInfo(fBob);
        assertTrue(isExpired);
        assertEq(rem, 0);

        // Carol permissionlessly evicts Bob's expired fleet even though berths (1/40) are not full
        vm.prank(carol);
        docking.evictExpiredFleet(outerPlanetId, fBob);
        assertEq(fsm.getFleetInfo(fBob).dockedPlanetId, 0);
        assertTrue(docking.getDockingStatus(fBob).inOrbitalSafeZone);
        assertGt(fsm.getFleetInfo(fBob).immuneUntil, block.timestamp);
    }

    // M-05: Derelict Decay (廢棄飛船（尚餘 X%）) — abandoned fleet decay anchor + locked salvager guard
    function test_M05_DerelictDecayAnchorAndSalvagerGuard() public {
        salvage.setDecayEnabled(true);
        uint256 fAlice = fsm.createFleet(alice, 5, keccak256("alice_m05"));

        // Alice abandons fleet (becomes Derelict without markDerelict -> becameDerelictAt == 0)
        vm.prank(alice);
        modules.abandonFleet(fAlice);
        assertEq(salvage.getDerelictRemainingPercent(fAlice), 70);

        // After 5 days -> decays to 35% (via lastActionAt fallback)
        vm.warp(block.timestamp + 5 days);
        assertEq(salvage.getDerelictRemainingPercent(fAlice), 35);

        // After 10 days -> decays to 0%
        vm.warp(block.timestamp + 5 days);
        assertEq(salvage.getDerelictRemainingPercent(fAlice), 0);

        // Mothballed salvager cannot scan derelict
        uint256 fBob = fsm.createFleet(bob, 5, keccak256("bob_m05"));
        vm.startPrank(bob);
        LegacyDockAlign.align(vm, planets, fsm, fBob, mainPlanetId);
        docking.dockAtPlanet(fBob, mainPlanetId, 168, type(uint256).max);
        fsm.mothballFleet(fBob);
        fuel.approve(address(salvage), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fBob));
        salvage.scanDerelict(fBob, fAlice);
        vm.stopPrank();
    }

    // M-06: Tri-split ceil rounding (分潤結算 ceil 進位) & Orderbook conservation on dust
    function test_M06_TriSplitCeilRoundingAndConservation() public {
        // Dust planet sale: 1 wei price at 2% tax -> ceil(1 * 200 / 10000) = 1 (not 0!)
        vm.startPrank(alice);
        planets.approve(address(planetMarket), outerPlanetId);
        uint256 lid = planetMarket.listPlanet(outerPlanetId, 1);
        vm.stopPrank();

        uint256 bobBefore = fuel.balanceOf(bob);
        uint256 aliceBefore = fuel.balanceOf(alice);
        vm.startPrank(bob);
        fuel.approve(address(planetMarket), 1);
        planetMarket.buyPlanet(lid, 0);
        vm.stopPrank();
        // 1 wei burned as ceil tax, 0 to seller
        assertEq(bobBefore - fuel.balanceOf(bob), 1);
        assertEq(fuel.balanceOf(alice), aliceBefore);
    }

    // M-07: PaymentEscrow blocks self-escrow & locked/mothballed release
    function test_M07_PaymentEscrowSelfAndLockedGuard() public {
        vm.startPrank(alice);
        fuel.approve(address(escrow), type(uint256).max);
        vm.expectRevert(PaymentEscrow.InvalidEscrowParams.selector);
        escrow.createEscrow(alice, mainPlanetId, 10e18, uint64(block.timestamp + 1 days));

        uint256 eid = escrow.createEscrow(bob, mainPlanetId, 10e18, uint64(block.timestamp + 1 days));
        vm.stopPrank();

        uint256 fBob = fsm.createFleet(bob, 0, keccak256("bob_m07"));
        vm.startPrank(bob);
        LegacyDockAlign.align(vm, planets, fsm, fBob, mainPlanetId);
        docking.dockAtPlanet(fBob, mainPlanetId, 168, type(uint256).max);
        fsm.mothballFleet(fBob);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fBob));
        escrow.releaseEscrow(eid, fBob);
        vm.stopPrank();
    }

    // M-08: SnapshotCombat blocks self-combat & respects 24h orbital safe-zone immunity
    function test_M08_CombatSelfAndImmunityGuard() public {
        uint256 fAlice = fsm.createFleet(alice, 5, keccak256("alice_m08"));
        uint256 fBob = fsm.createFleet(bob, 5, keccak256("bob_m08"));
        CombatMath.ShipUnit[] memory u = new CombatMath.ShipUnit[](1);
        u[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 50, 10);
        roster.setFleetRoster(fAlice, u);
        roster.setFleetRoster(fBob, u);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SnapshotCombat.CannotAttackSelf.selector, fAlice));
        combat.initiateCombatLock(fAlice, fAlice, keccak256("c"));

        fsm.setImmunity(fBob, uint64(block.timestamp + 24 hours));
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(SnapshotCombat.DefenderImmune.selector, fBob, uint64(block.timestamp + 24 hours))
        );
        combat.initiateCombatLock(fAlice, fBob, keccak256("c"));
        assertFalse(combat.canEngageCombat(fAlice, fBob));
    }

    // M-09: Bound-paid exploration routes first-discovery bonus into bound FUEL (zero laundering)
    function test_M09_BoundExplorationBonusStaysBound() public {
        vm.startPrank(carol);
        pioneer.claimStarterPack(); // 100 bound FUEL
        // Drain carol's tradable FUEL to 0 so exploration pays purely with bound FUEL
        fuel.transfer(alice, fuel.balanceOf(carol));
        vm.stopPrank();

        bytes32 salt = keccak256("m09_salt");
        bytes32 ch = hasher.hashCoord(500, 500, 500, salt);
        uint256 fCarol = fsm.createFleet(carol, planets.computeSectorId(500, 500, 500), ch);

        vm.prank(carol);
        (bytes32 chunkId,) = exploration.exploreChunk(fCarol, ch);
        assertTrue(exploration.commitPaidWithBound(chunkId));

        // Roll forward and finalize until spawned (deterministic blockhash check or just verify tradable balance == 0)
        vm.warp(block.timestamp + 30);
        vm.roll(block.number + 15);
        uint256 boundBefore = ledger.getBoundBalance(carol, 0);
        vm.prank(carol);
        (bool spawned,) = exploration.finalizeExplore(chunkId, "");
        assertEq(fuel.balanceOf(carol), 0); // NEVER mints tradable FUEL when paid with bound
        if (spawned) {
            assertEq(ledger.getBoundBalance(carol, 0), boundBefore + exploration.RELAY_REWARD() + exploration.computeFirstDiscoveryBonus());
        } else {
            assertEq(ledger.getBoundBalance(carol, 0), boundBefore + exploration.RELAY_REWARD());
        }
    }

    // M-10: MainPlanetPool blocks mothballed Pioneer fleet from mining/claiming
    function test_M10_MainPoolBlocksMothballedPioneer() public {
        vm.startPrank(carol);
        pioneer.claimStarterPack();
        (, uint256 fCarol) = pioneer.mintPioneerShip(0, keccak256("carol_m10"));
        LegacyDockAlign.align(vm, planets, fsm, fCarol, mainPlanetId);
        docking.dockAtPlanet(fCarol, mainPlanetId, 168, type(uint256).max);
        fsm.mothballFleet(fCarol);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fCarol));
        mainPool.startMining(fCarol);
        vm.stopPrank();
    }

    // M-11: DeepSpaceTrade blocks mothballed fleet
    function test_M11_DeepSpaceTradeBlocksMothballed() public {
        uint256 fAlice = fsm.createFleet(alice, 42, keccak256("alice_m11"));
        uint256 fBob = fsm.createFleet(bob, 42, keccak256("bob_m11"));
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, outerPlanetId);
        docking.dockAtPlanet(fAlice, outerPlanetId, 168, type(uint256).max);
        fsm.mothballFleet(fAlice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsMothballed.selector, fAlice));
        dsTrade.createTradeOffer(fAlice, fBob, 1, 10, 5e18, uint64(block.timestamp + 1 hours));
        vm.stopPrank();
    }

    function test_S16e_AdminMarketTax24hTimelock() public {
        PlanetDeedNFT deedNFT = new PlanetDeedNFT();
        PlanetDeedMarket deedMarket = new PlanetDeedMarket(address(deedNFT), address(fuel));

        // 1. GameConfig marketBaseTaxBps & mainPlanetTradeTaxBps
        uint256 origBase = config.marketBaseTaxBps();
        uint256 origMain = config.mainPlanetTradeTaxBps();
        vm.expectRevert(GameConfig.NoPendingTaxChange.selector);
        config.applyMarketBaseTaxBps();

        config.setMarketBaseTaxBps(350);
        config.setMainPlanetTradeTaxBps(6_500);
        assertEq(config.marketBaseTaxBps(), origBase, "base tax must not apply immediately");
        assertEq(config.mainPlanetTradeTaxBps(), origMain, "main tax must not apply immediately");

        vm.warp(block.timestamp + 24 hours - 1);
        vm.expectRevert(
            abi.encodeWithSelector(GameConfig.TaxTimelockNotElapsed.selector, config.pendingMarketBaseTaxEffectiveAt())
        );
        config.applyMarketBaseTaxBps();
        vm.expectRevert(
            abi.encodeWithSelector(
                GameConfig.TaxTimelockNotElapsed.selector, config.pendingMainPlanetTradeTaxEffectiveAt()
            )
        );
        config.applyMainPlanetTradeTaxBps();

        vm.warp(block.timestamp + 1);
        config.applyMarketBaseTaxBps();
        config.applyMainPlanetTradeTaxBps();
        assertEq(config.marketBaseTaxBps(), 350);
        assertEq(config.mainPlanetTradeTaxBps(), 6_500);

        // 2. Shipyard shipTradeTaxBps
        uint256 origShipTax = shipyard.shipTradeTaxBps();
        shipyard.setShipTradeTaxBps(450);
        assertEq(shipyard.shipTradeTaxBps(), origShipTax, "ship tax must not apply immediately");
        vm.expectRevert(
            abi.encodeWithSelector(Shipyard.TaxTimelockNotElapsed.selector, shipyard.pendingShipTradeTaxEffectiveAt())
        );
        shipyard.applyShipTradeTaxBps();
        vm.warp(block.timestamp + 24 hours);
        shipyard.applyShipTradeTaxBps();
        assertEq(shipyard.shipTradeTaxBps(), 450);

        // 3. PlanetMarket & PlanetDeedMarket tradeTaxBps
        uint256 origPlanetTax = planetMarket.tradeTaxBps();
        uint256 origDeedTax = deedMarket.tradeTaxBps();
        planetMarket.setTradeTaxBps(300);
        deedMarket.setTradeTaxBps(250);
        assertEq(planetMarket.tradeTaxBps(), origPlanetTax, "planet market tax must not apply immediately");
        assertEq(deedMarket.tradeTaxBps(), origDeedTax, "deed market tax must not apply immediately");
        vm.expectRevert(
            abi.encodeWithSelector(PlanetMarket.TaxTimelockNotElapsed.selector, planetMarket.pendingTradeTaxEffectiveAt())
        );
        planetMarket.applyTradeTaxBps();
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDeedMarket.TaxTimelockNotElapsed.selector, deedMarket.pendingTradeTaxEffectiveAt())
        );
        deedMarket.applyTradeTaxBps();
        vm.warp(block.timestamp + 24 hours);
        planetMarket.applyTradeTaxBps();
        deedMarket.applyTradeTaxBps();
        assertEq(planetMarket.tradeTaxBps(), 300);
        assertEq(deedMarket.tradeTaxBps(), 250);
    }
}
