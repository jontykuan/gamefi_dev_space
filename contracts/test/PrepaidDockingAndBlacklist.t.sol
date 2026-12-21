// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";

/// @notice S-02 Prepaid Docking, Lazy Eviction to Orbital Safe Zone & Blacklist Grandfathering tests.
contract PrepaidDockingAndBlacklistTest is Test {
    GameConfig public config;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetInfra public infra;
    PlanetDocking public docking;
    OrderbookMarket public market;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public charlie = address(0xC4A1);

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.roll(100);

        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        docking = new PlanetDocking(address(fsm), 8);
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));

        fsm.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(this), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setGameConfig(address(config));

        infra.setGameConfig(address(config));
        infra.setAuthorizedMarket(address(market), true);
        infra.setMainPlanetCommFloor(1, 0);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setPlanetInfra(address(infra));
        docking.setFuelToken(address(fuel));
        docking.setResourceTokens(address(tokens));

        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(market), true);
        tokens.setOperator(address(ledger), true);

        fuel.mint(alice, 500e18);
        fuel.mint(bob, 500e18);
        fuel.mint(charlie, 500e18);
        vm.prank(alice);
        fuel.approve(address(docking), type(uint256).max);
        vm.prank(alice);
        fuel.approve(address(market), type(uint256).max);
        vm.prank(bob);
        fuel.approve(address(docking), type(uint256).max);
        vm.prank(bob);
        fuel.approve(address(market), type(uint256).max);
        vm.prank(charlie);
        fuel.approve(address(docking), type(uint256).max);
    }

    function testS02_PrepaidDockingCapAntiFrontrunOwnerFreeAndExtend() public {
        assertEq(config.maxDockingFeePerHour(), 10e18);

        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        uint256 p1 = planets.mintPlanet(bob, 1, 1, 50_000, 3);
        uint256 fAlice = fsm.createFleet(alice, 1, keccak256("fAlice"));
        uint256 fBob = fsm.createFleet(bob, 1, keccak256("fBob"));

        // Protocol cap: setting fee > 10 FUEL/hr reverts DockingFeeTooHigh
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetInfra.DockingFeeTooHigh.selector, 11e18, 10e18));
        infra.setPlanetDockingFeePerHour(p1, 11e18);

        // Bob sets fee = 4 FUEL/hr, then front-runs mempool to 8 FUEL/hr
        vm.startPrank(bob);
        infra.setPlanetDockingFeePerHour(p1, 4e18);
        infra.setPlanetDockingFeePerHour(p1, 8e18);
        vm.stopPrank();

        // Alice's tx with maxFeePerHour = 4e18 is blocked by anti-frontrunning check!
        LegacyDockAlign.align(vm, planets, fsm, fAlice, p1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.DockingFeeExceedsMax.selector, p1, 8e18, 4e18));
        docking.dockAtPlanet(fAlice, p1, 3, 4e18);

        // Alice docks with maxFeePerHour = 8e18 for 3 hours -> pays 24 FUEL to Bob, locks paidUntil
        uint256 bobFuelBefore = fuel.balanceOf(bob);
        uint256 aliceFuelBefore = fuel.balanceOf(alice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, p1);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, p1, 3, 8e18);

        assertEq(aliceFuelBefore - fuel.balanceOf(alice), 24e18);
        // S-26b: prepaid fee is held in escrow until settlement/undock
        assertEq(fuel.balanceOf(address(docking)), 24e18);
        assertEq(fuel.balanceOf(bob), bobFuelBefore);

        PlanetDocking.DockingStatus memory st = docking.getDockingStatus(fAlice);
        assertTrue(st.isDocked);
        assertEq(st.planetId, p1);
        assertEq(st.paidUntilTimestamp, uint64(block.timestamp + 3 hours));
        assertEq(st.lockedFeePerHour, 8e18);
        assertFalse(st.inOrbitalSafeZone);

        // Bob hikes fee to 10 FUEL/hr: Alice's locked 3 hours remain intact, extend with max 8e18 reverts
        vm.prank(bob);
        infra.setPlanetDockingFeePerHour(p1, 10e18);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.DockingFeeExceedsMax.selector, p1, 10e18, 8e18));
        docking.extendDocking(fAlice, 2, 8e18);

        // Alice extends with maxFeePerHour = 10e18 -> pays 20 FUEL, paidUntil extends by +2h
        vm.prank(alice);
        docking.extendDocking(fAlice, 2, 10e18);
        assertEq(docking.getDockingStatus(fAlice).paidUntilTimestamp, uint64(block.timestamp + 5 hours));

        // Planet owner's own ship docks & extends for FREE (0 FUEL charged)
        uint256 bobBeforeOwn = fuel.balanceOf(bob);
        vm.startPrank(bob);
        LegacyDockAlign.align(vm, planets, fsm, fBob, p1);
        docking.dockAtPlanet(fBob, p1, 4, 0);
        docking.extendDocking(fBob, 2, 0);
        vm.stopPrank();
        assertEq(fuel.balanceOf(bob), bobBeforeOwn);
        assertEq(docking.getDockingStatus(fBob).lockedFeePerHour, 0);
        assertEq(docking.getDockingStatus(fBob).paidUntilTimestamp, uint64(block.timestamp + 6 hours));
    }

    function testS02_LazyEvictionExpiredPaidUntilMovesToOrbitalSafeZone() public {
        // Infra Lv.0 -> berthCap = 2
        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        uint256 p1 = planets.mintPlanet(bob, 1, 1, 50_000, 2);
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("f1"));
        uint256 f2 = fsm.createFleet(charlie, 1, keccak256("f2"));
        uint256 f3 = fsm.createFleet(bob, 1, keccak256("f3"));

        // Credit 50 Silicon Iron onboard f1 to verify cargo preservation on eviction
        ledger.creditFleetCargo(f1, 1, 50);

        LegacyDockAlign.align(vm, planets, fsm, f1, p1);
        vm.prank(alice);
        docking.dockAtPlanet(f1, p1, 2, 10e18); // 2h prepaid
        vm.prank(alice);
        docking.startDockedHarvest(f1);

        LegacyDockAlign.align(vm, planets, fsm, f2, p1);
        vm.prank(charlie);
        docking.dockAtPlanet(f2, p1, 10, 10e18); // 10h prepaid

        // While f1 is still within paidUntil (1h elapsed < 2h), Bob CANNOT evict f1
        vm.warp(block.timestamp + 1 hours);
        uint256 f1LastAct = fsm.getFleetInfo(f1).lastActionAt;
        LegacyDockAlign.align(vm, planets, fsm, f3, p1);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.CandidateStillActive.selector, f1, f1LastAct));
        docking.dockAtPlanet(f3, p1, 2, 10e18, f1);

        // Once f1's paidUntil expires (2h + 1s total, well under 7d), Bob evicts f1 in O(1) to orbital safe zone
        vm.warp(block.timestamp + 1 hours + 1);
        LegacyDockAlign.align(vm, planets, fsm, f3, p1);
        vm.prank(bob);
        docking.dockAtPlanet(f3, p1, 2, 10e18, f1);

        // Verify f1 state: harvest stopped, not docked, in orbital safe zone, immune, cargo intact!
        (,,, bool harvestActive) = docking.harvestSessions(f1);
        assertFalse(harvestActive);
        assertEq(fsm.getFleetInfo(f1).dockedPlanetId, 0);
        assertGe(fsm.getFleetInfo(f1).immuneUntil, uint64(block.timestamp + docking.ORBITAL_SAFE_IMMUNITY()));
        // S-25b2: pending harvest (26) is settled before eviction rather than wiped (50 + 26 = 76)
        assertEq(ledger.getFleetCargo(f1, 1), 76);

        PlanetDocking.DockingStatus memory st1 = docking.getDockingStatus(f1);
        assertFalse(st1.isDocked);
        assertTrue(st1.inOrbitalSafeZone);
        assertEq(st1.orbitalSafePlanetId, p1);
        assertEq(docking.getDockedFleets(p1).length, 2);
    }

    function testS02_BlacklistGrandfatheringAllFourBoundariesAndTransferReset() public {
        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        uint256 p1 = planets.mintPlanet(bob, 1, 1, 50_000, 3);
        vm.prank(bob);
        infra.setInfraLevel(p1, 3);

        uint256 fAlice = fsm.createFleet(alice, 1, keccak256("fA1"));
        uint256 fAlice2 = fsm.createFleet(alice, 1, keccak256("fA2"));
        uint256 fAlice3 = fsm.createFleet(alice, 1, keccak256("fA3"));
        uint256 fCharlie = fsm.createFleet(charlie, 1, keccak256("fC1"));

        tokens.mint(alice, 1, 200);
        tokens.mint(bob, 1, 100);

        // Establish all 4 pre-blacklist positions for Alice:
        vm.startPrank(alice);
        // 1) Order on orderbook
        uint256 aliceOrderId = market.placeOrder(p1, 1, 50, 1e18, uint64(block.number + 500));
        // 2) Deposit into planet vault
        docking.depositToVault(p1, 1, 100);
        // 3) Docked fleet with 4h prepaid + active harvest
        LegacyDockAlign.align(vm, planets, fsm, fAlice, p1);
        docking.dockAtPlanet(fAlice, p1, 4, 10e18);
        docking.startDockedHarvest(fAlice);
        // 4) Bound tow beacon
        docking.bindTowBeacon(fAlice2, p1);
        vm.stopPrank();

        // Bob also places an order so we can test blacklisted fillOrder rejection
        vm.prank(bob);
        uint256 bobOrderId = market.placeOrder(p1, 1, 20, 1e18, uint64(block.number + 500));

        // Bob blacklists Alice at Lv.3
        vm.prank(bob);
        infra.setBlacklisted(p1, alice, true);
        assertTrue(infra.isBlacklisted(p1, alice));

        // === BLOCKED NEW ACTIONS ===
        vm.startPrank(alice);
        // 1) New placeOrder & fillOrder blocked
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BlacklistedByPlanet.selector, p1, alice));
        market.placeOrder(p1, 1, 10, 1e18, uint64(block.number + 500));
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BlacklistedByPlanet.selector, p1, alice));
        market.fillOrder(bobOrderId, 5, 5_000);

        // 2) New depositToVault blocked
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BlacklistedByPlanet.selector, p1, alice));
        docking.depositToVault(p1, 1, 10);

        // 3) New dockAtPlanet & extendDocking blocked
        LegacyDockAlign.align(vm, planets, fsm, fAlice2, p1);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BlacklistedByPlanet.selector, p1, alice));
        docking.dockAtPlanet(fAlice2, p1, 1, 10e18);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BlacklistedByPlanet.selector, p1, alice));
        docking.extendDocking(fAlice, 1, 10e18);

        // 4) New bindTowBeacon blocked
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BlacklistedByPlanet.selector, p1, alice));
        docking.bindTowBeacon(fAlice3, p1);
        vm.stopPrank();

        // === GRANDFATHERED EXISTING ACTIONS ===
        // 1) Cancel existing order succeeds
        vm.prank(alice);
        market.cancelOrder(aliceOrderId);
        assertEq(tokens.balanceOf(alice, 1), 100); // 50 unspent + 50 cancelled back

        // 2) Withdraw from vault blocked ONLY if LootLocked, succeeds once unlocked
        ledger.setLootLocked(fAlice, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.VaultWithdrawLootLocked.selector, fAlice));
        docking.withdrawFromVault(p1, fAlice, 1, 100);

        ledger.setLootLocked(fAlice, false);
        vm.prank(alice);
        docking.withdrawFromVault(p1, fAlice, 1, 100);
        assertEq(docking.vaultBalance(p1, alice, 1), 0);
        assertEq(tokens.balanceOf(alice, 1), 200);

        // 3) Already-docked fleet NOT force-kicked before paidUntil; can claim harvest & undock cleanly
        vm.warp(block.timestamp + 1 hours);
        vm.prank(alice);
        uint256 harvested = docking.claimDockedHarvest(fAlice);
        assertGt(harvested, 0);
        vm.prank(alice);
        docking.undock(fAlice);
        assertEq(fsm.getFleetInfo(fAlice).dockedPlanetId, 0);

        // 4) Already-bound tow beacon completes final tow & auto-unbinds
        vm.startPrank(alice);
        uint256 towedTo = docking.completeTowToBeacon(fAlice2);
        assertEq(towedTo, p1);
        assertEq(docking.boundTowBeaconPlanet(fAlice2), 0);
        // Second attempt reverts NoBoundTowBeacon, and re-binding reverts BlacklistedByPlanet
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.NoBoundTowBeacon.selector, fAlice2));
        docking.completeTowToBeacon(fAlice2);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.BlacklistedByPlanet.selector, p1, alice));
        docking.bindTowBeacon(fAlice2, p1);
        vm.stopPrank();

        // === PLANET TRANSFER RESETS BLACKLIST EPOCH ===
        vm.prank(bob);
        planets.transferFrom(bob, charlie, p1);
        assertFalse(infra.isBlacklisted(p1, alice));

        // Alice can now dock (after 24h free-outer redock cooldown), deposit, and bind beacon again!
        vm.warp(block.timestamp + 24 hours);
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice2, p1);
        docking.dockAtPlanet(fAlice2, p1, 1, 10e18);
        docking.depositToVault(p1, 1, 10);
        docking.bindTowBeacon(fAlice3, p1);
        vm.stopPrank();
        assertEq(docking.boundTowBeaconPlanet(fAlice3), p1);
        assertEq(fCharlie, fCharlie); // silence unused var
    }
}
