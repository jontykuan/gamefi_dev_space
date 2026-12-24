// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, console2} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDeedNFT} from "../src/world/PlanetDeedNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {PlanetMarket} from "../src/world/PlanetMarket.sol";
import {PlanetDeedMarket} from "../src/world/PlanetDeedMarket.sol";

/// @title Round4Blast2 — front-running blast (mempool ordering simulated by tx sequence)
/// @notice Each test = victim tx visible in mempool, attacker tx ordered first (or vice versa).
///         Assertions encode the OBSERVED outcome (exploit succeeds / defense holds), log = 卡點.
contract Round4Blast2Test is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PlanetNFT planets;
    PlanetDeedNFT deeds;
    PlanetInfra infra;
    FacilityRegistry facilities;
    PlanetDocking docking;
    OrderbookMarket market;
    PlanetMarket pMarket;
    PlanetDeedMarket dMarket;

    address alice = makeAddr("alice"); // planet owner / seller
    address bob = makeAddr("bob"); // seller / miner
    address carol = makeAddr("carol"); // buyer / victim
    address dave = makeAddr("dave"); // attacker / second buyer
    uint256 planetId; // outer planet owned by alice

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        deeds = new PlanetDeedNFT();
        infra = new PlanetInfra(address(planets));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        docking = new PlanetDocking(address(fsm), 8);
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));
        pMarket = new PlanetMarket(address(planets), address(infra), address(fuel), address(facilities), address(0));
        dMarket = new PlanetDeedMarket(address(deeds), address(fuel));

        // Wiring mirrors DeployAether
        infra.setGameConfig(address(config));
        infra.setAuthorizedMarket(address(market), true);
        facilities.setGameConfig(address(config));
        facilities.setAuthorizedVeinConsumer(address(docking), true);
        fsm.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(market), true);
        ledger.setFuelToken(address(fuel));
        tokens.setOperator(address(market), true);
        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(facilities), true);
        fuel.setMinter(address(market), true);
        fuel.setMinter(address(ledger), true);
        fuel.setMinter(address(docking), true);
        fuel.setMinter(address(dMarket), true);
        // NOTE: planetMarket is NOT a fuel minter in DeployAether -> burnFrom spends buyer allowance
        docking.setPlanets(address(planets));
        docking.setPlanetInfra(address(infra));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setFuelToken(address(fuel));
        docking.setResourceTokens(address(tokens));
        docking.setFacilityRegistry(address(facilities));
        market.setCargoLedger(address(ledger));
        market.setGameConfig(address(config));
        market.setPlanetDocking(address(docking));
        planets.setDeedNFT(address(deeds));
        deeds.setAuthorizedRedeemer(address(planets), true);

        planets.mintPlanet(makeAddr("mainOwner"), 1, 1, 1_000_000, 3); // id 1 = main
        planetId = planets.mintPlanet(alice, 2, 1, 1_000_000, 2); // id 2

        address[4] memory actors = [alice, bob, carol, dave];
        for (uint256 i = 0; i < 4; i++) {
            fuel.mint(actors[i], 100_000e18);
            tokens.mint(actors[i], 1, 100_000);
            vm.startPrank(actors[i]);
            fuel.approve(address(market), type(uint256).max);
            fuel.approve(address(pMarket), type(uint256).max);
            fuel.approve(address(dMarket), type(uint256).max);
            fuel.approve(address(docking), type(uint256).max);
            vm.stopPrank();
        }
        vm.prank(alice);
        infra.setInfraLevel(planetId, 3);
    }

    function _placeOrder(address seller, uint256 price) internal returns (uint256 oid) {
        vm.prank(seller);
        oid = market.placeOrder(planetId, 1, 100, price, uint64(block.number + 100));
    }

    // ---------- 市場掛單/吃單 ----------

    /// Seller broadcasts cancelOrder (stale cheap price); attacker fillOrder ordered first.
    /// No reprice path exists: cancel is the only escape and it loses the race.
    function test_B2_01_CancelFrontRunByFill_SnipeStalePrice() public {
        uint256 oid = _placeOrder(bob, 1e18); // 100 units @1 FUEL, market moved to 10
        // attacker fill lands BEFORE seller cancel
        vm.prank(dave);
        market.fillOrder(oid, 100, 0);
        assertEq(tokens.balanceOf(dave, 1), 100_100);
        // seller cancel now reverts: order fully filled at stale price
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.OrderInactiveOrExpired.selector, oid));
        market.cancelOrder(oid);
        console2.log("B2-01 KADIAN: cancel-vs-fill race, seller has no reprice/min-price-update; mempool cancel = free snipe signal");
    }

    /// Reverse race: seller cancel front-runs buyer fill -> buyer reverts, no funds move. Defense holds.
    /// Expiry boundary: fill at expiryBlock ok, prune needs block > expiry.
    function test_B2_02_FillFrontRunByCancel_BuyerNoLoss_ExpiryBoundary() public {
        uint256 oid = _placeOrder(bob, 1e18);
        vm.prank(bob);
        market.cancelOrder(oid);
        uint256 carolBefore = fuel.balanceOf(carol);
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.OrderInactiveOrExpired.selector, oid));
        market.fillOrder(oid, 100, 0);
        assertEq(fuel.balanceOf(carol), carolBefore);

        uint256 oid2 = _placeOrder(bob, 1e18);
        (,,,,, uint64 expiry,,,,,) = market.orders(oid2);
        vm.roll(expiry);
        vm.prank(dave);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.OrderNotExpiredYet.selector, oid2, expiry));
        market.pruneExpiredOrder(oid2); // cannot prune-steal at expiry block
        vm.prank(carol);
        market.fillOrder(oid2, 100, 0); // fill at expiry block still valid
        console2.log("B2-02 OK: cancel-first => buyer loses gas only; prune cannot front-run fill at expiry block");
    }

    /// Planet tax is INSTANT (no timelock). Seller snapshot protects seller leg only;
    /// when seller == planet owner, hiking tax front-running the fill extracts up to buyer's max headroom.
    function test_B2_03_PlanetTaxInstantHike_SellerOwnerCollusion() public {
        vm.prank(alice);
        infra.setPlanetTaxBps(planetId, 200);
        uint256 oid = _placeOrder(alice, 1e18); // snapshot sellerTax=200
        // alice sees carol fill (maxBuyerTax=1500 tolerance) and hikes 200 -> 1500 first
        vm.prank(alice);
        infra.setPlanetTaxBps(planetId, 1_500);
        // defense exists ONLY if frontend sets max == quoted tax
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BuyerTaxExceedsMax.selector, 1_500, 200));
        market.fillOrder(oid, 100, 200);
        uint256 aliceBefore = fuel.balanceOf(alice);
        uint256 carolBefore = fuel.balanceOf(carol);
        vm.prank(carol);
        market.fillOrder(oid, 100, 1_500);
        // alice: sellerNet 96 + planetTax (2 snapshot + 15 buyer) = 113 on 100 gross; honest tax would give 100
        assertEq(fuel.balanceOf(alice) - aliceBefore, 113e18);
        assertEq(carolBefore - fuel.balanceOf(carol), 115e18);
        console2.log("B2-03 KADIAN: planetTaxBps instant, no timelock; snapshot covers seller leg, buyer leg extractable up to maxBuyerTax headroom; seller=owner nets 113/100");
    }

    /// Owner toggles planet private front-running fill: escrow trapped, buyer cannot prune before expiry.
    function test_B2_04_PrivateToggleTrapsOrderEscrow() public {
        uint256 oid = _placeOrder(bob, 1e18);
        vm.prank(alice);
        infra.setPlanetCoordsPublic(planetId, false);
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.PlanetNotPublic.selector, planetId));
        market.fillOrder(oid, 100, 1_500);
        vm.prank(carol);
        vm.expectRevert(); // prune: not expired yet
        market.pruneExpiredOrder(oid);
        // only seller cancel (or expiry) releases escrow; bob absent => locked till expiryBlock
        vm.prank(bob);
        market.cancelOrder(oid);
        console2.log("B2-04 KADIAN: private-toggle front-run freezes fills; escrow release = seller cancel or expiry prune only");
    }

    /// Admin base-tax: 24h timelock on schedule, but applyTradeTax-style apply can front-run a fill.
    /// fillOrder has NO maxBaseTax param; base burn is deducted from seller leg.
    function test_B2_05_BaseTaxApplyFrontRun_SellerUnprotected() public {
        uint256 oid = _placeOrder(bob, 1e18); // quoted at baseTax 200bps
        config.setMarketBaseTaxBps(5_000); // admin = this
        vm.warp(block.timestamp + 24 hours);
        config.applyMarketBaseTaxBps(); // ordered immediately before carol's fill
        uint256 bobBefore = fuel.balanceOf(bob);
        uint256 carolBefore = fuel.balanceOf(carol);
        vm.prank(carol);
        market.fillOrder(oid, 100, 0);
        assertEq(fuel.balanceOf(bob) - bobBefore, 50e18); // expected 98e18 at quote time
        assertEq(carolBefore - fuel.balanceOf(carol), 100e18); // buyer total unchanged
        console2.log("B2-05 KADIAN: applyMarketBaseTaxBps front-runs fill; no maxBaseTax in fillOrder, seller bears 50% vs 2% quoted (cap 100%)");
    }

    // ---------- 星球買賣 ----------

    /// PlanetMarket tax apply front-runs buyPlanet: seller net cut, buyer total fixed, no maxTax/minNet param.
    function test_B2_06_PlanetMarketTaxApplyFrontRun() public {
        vm.startPrank(alice);
        planets.approve(address(pMarket), planetId);
        uint256 lid = pMarket.listPlanet(planetId, 1_000e18);
        vm.stopPrank();
        pMarket.setTradeTaxBps(2_000); // owner = this, schedule
        vm.warp(block.timestamp + 24 hours);
        pMarket.applyTradeTaxBps(); // front-runs carol buy
        uint256 aliceBefore = fuel.balanceOf(alice);
        vm.prank(carol);
        pMarket.buyPlanet(lid, 0);
        assertEq(planets.ownerOf(planetId), carol);
        assertEq(fuel.balanceOf(alice) - aliceBefore, 800e18); // expected 980e18 at 2%
        console2.log("B2-06 KADIAN: buyPlanet has no maxTaxBps; admin apply 2%->20% front-run cuts seller net 980->800, buyer pays same 1000");
    }

    /// Double-buy race + seller cancel race: loser reverts, funds intact. Defense holds.
    function test_B2_07_PlanetDoubleBuyAndCancelRace() public {
        vm.startPrank(alice);
        planets.approve(address(pMarket), planetId);
        uint256 lid = pMarket.listPlanet(planetId, 1_000e18);
        vm.stopPrank();
        vm.prank(carol);
        pMarket.buyPlanet(lid, 0);
        uint256 daveBefore = fuel.balanceOf(dave);
        vm.prank(dave);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.ListingNotActive.selector, lid));
        pMarket.buyPlanet(lid, 0);
        assertEq(fuel.balanceOf(dave), daveBefore);

        // cancel-first variant on a second planet
        uint256 pid2 = planets.mintPlanet(alice, 2, 1, 1_000_000, 2);
        vm.startPrank(alice);
        planets.approve(address(pMarket), pid2);
        uint256 lid2 = pMarket.listPlanet(pid2, 1_000e18);
        pMarket.cancelPlanetListing(lid2);
        vm.stopPrank();
        vm.prank(dave);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.ListingNotActive.selector, lid2));
        pMarket.buyPlanet(lid2, 0);
        console2.log("B2-07 OK: planet double-buy / cancel race loser reverts atomically, no fund loss");
    }

    /// Stripping beyond minShipyard/minFacilities: seller poisons every unguarded parameter
    /// front-running buy. Most are buyer-reversible instantly; scheduled mining tax is NOT.
    function test_B2_08_PlanetSaleParamPoisoning_MiningTaxSticks() public {
        vm.startPrank(alice);
        planets.approve(address(pMarket), planetId);
        uint256 lid = pMarket.listPlanet(planetId, 1_000e18);
        // front-run carol's buyPlanet(lid,0,0): degrade everything buyPlanet does not check
        infra.setInfraLevel(planetId, 0);
        infra.setPlanetDockingFeePerHour(planetId, 10e18);
        infra.setPlanetTaxBps(planetId, 1_500);
        docking.scheduleOwnerMiningTaxBps(planetId, 1_500);
        docking.setPlanetOwnerShareBps(planetId, 3_500);
        vm.stopPrank();

        vm.prank(carol);
        pMarket.buyPlanet(lid, 0, 0); // succeeds at full price for degraded planet
        assertEq(infra.infraLevel(planetId), 0);
        assertEq(infra.planetDockingFeePerHour(planetId), 10e18);
        assertEq(infra.planetTaxBps(planetId), 1_500);
        assertEq(docking.getPlanetOwnerShareBps(planetId), 3_500);

        vm.warp(block.timestamp + 24 hours);
        assertEq(docking.getActiveOwnerMiningTaxBps(planetId), 1_500);
        // buyer fixes the instant params for free...
        vm.startPrank(carol);
        infra.setInfraLevel(planetId, 3);
        infra.setPlanetDockingFeePerHour(planetId, 0);
        infra.setPlanetTaxBps(planetId, 0);
        docking.setPlanetOwnerShareBps(planetId, 0);
        // ...but mining-tax correction itself is timelocked: another 24h at seller's 15%
        docking.scheduleOwnerMiningTaxBps(planetId, 500);
        vm.stopPrank();
        vm.warp(block.timestamp + 23 hours);
        assertEq(docking.getActiveOwnerMiningTaxBps(planetId), 1_500);
        console2.log("B2-08 KADIAN: buyPlanet guards shipyard/facilities only; infra/tax/fee/share poison reversible free, seller-scheduled mining tax 15% sticks 24h+ past sale (no pending-schedule check/cancel on transfer)");
    }

    // ---------- 停泊費率變更 ----------

    /// Docking fee hike: maxFeePerHour defense holds if set tight; headroom = extraction.
    function test_B2_09_DockingFeeHike_MaxFeeHeadroom() public {
        vm.prank(alice);
        infra.setPlanetDockingFeePerHour(planetId, 1e18);
        uint256 fleetId = fsm.createFleet(carol, 2, keccak256("b2-carol"));
        // alice hikes 1 -> 10 (protocol cap) front-running carol's dock
        vm.prank(alice);
        infra.setPlanetDockingFeePerHour(planetId, 10e18);
        vm.prank(carol);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetDocking.DockingFeeExceedsMax.selector, planetId, 10e18, 1e18)
        );
        docking.dockAtPlanet(fleetId, planetId, 10, 1e18);
        uint256 aliceBefore = fuel.balanceOf(alice);
        vm.prank(carol);
        docking.dockAtPlanet(fleetId, planetId, 10, 10e18); // frontend cap as max => pays 10x quote
        assertEq(fuel.balanceOf(alice) - aliceBefore, 100e18);
        console2.log("B2-09 PARTIAL: maxFeePerHour works if tight; instant fee hike (no timelock) extracts full headroom, prepaid lock protects only after dock");
    }

    /// Rolling dock fee: admin params INSTANT + RETROACTIVE over already-elapsed docked time.
    /// Undock settles at new rate; insufficient balance => fleet hostage.
    function test_B2_10_RollingFeeRetroactiveHike_UndockHostage() public {
        address victim = makeAddr("victim");
        fuel.mint(victim, 100e18);
        uint256 fleetId = fsm.createFleet(victim, 2, keccak256("b2-victim"));
        vm.prank(victim);
        docking.dockAtPlanet(fleetId, planetId, 0); // free dock overload
        vm.warp(block.timestamp + 8 days); // 1 day overtime at base 1e18/h
        (,, uint256 pendingBefore,,) = docking.getRollingDockInfo(fleetId);
        assertEq(pendingBefore, 24e18);
        // admin (this) instantly rewrites params: free 7d -> 0, base 1 -> 100 FUEL/h, no timelock
        docking.setRollingDockFeeParams(true, 14 days, 0, 24 hours, 100e18);
        (,, uint256 pendingAfter,,) = docking.getRollingDockInfo(fleetId);
        assertEq(pendingAfter, 45_600e18); // 72h*100 + 48h*200 + 72h*400, all retroactive
        vm.prank(victim);
        vm.expectRevert(); // cannot pay 45,600 with 100 balance
        docking.undock(fleetId);
        assertTrue(docking.isDockedAt(fleetId, planetId));
        console2.log("B2-10 KADIAN: setRollingDockFeeParams no timelock, fee recomputed retroactively 24->45600 FUEL; undock reverts, fleet hostage until paid/evicted");
    }

    /// Same fleet escapes the rolling fee entirely via permissionless self-eviction + window reset.
    /// Fee binds only honest undockers.
    function test_B2_11_RollingFeeEvasion_SelfEvictReset() public {
        address victim = makeAddr("victim2");
        fuel.mint(victim, 100e18);
        uint256 fleetId = fsm.createFleet(victim, 2, keccak256("b2-victim2"));
        vm.prank(victim);
        docking.dockAtPlanet(fleetId, planetId, 0);
        vm.warp(block.timestamp + 8 days); // overtime + idle > 7d derelict age
        (,, uint256 pending,,) = docking.getRollingDockInfo(fleetId);
        assertEq(pending, 24e18);
        uint256 balBefore = fuel.balanceOf(victim);
        vm.prank(victim);
        docking.evictExpiredFleet(planetId, fleetId); // self-evict: no rolling settlement
        assertEq(fuel.balanceOf(victim), balBefore);
        vm.warp(block.timestamp + 24 hours + 1); // resetUndockDuration
        vm.prank(victim);
        docking.dockAtPlanet(fleetId, planetId, 0); // window resets, accumulated erased
        (,, uint256 pendingAfter,,) = docking.getRollingDockInfo(fleetId);
        assertEq(pendingAfter, 0);
        assertEq(fuel.balanceOf(victim), balBefore);
        console2.log("B2-11 KADIAN: evict path skips rolling settlement; self-evict + 24h + redock erases overtime fee (honest undock pays, evader pays 0)");
    }

    // ---------- 星主稅 timelock ----------

    /// Legacy fallback bypass: before first scheduleOwnerMiningTaxBps, active mining tax =
    /// infra.planetTaxBps, which owner sets INSTANTLY, outside [500,1500] bounds.
    /// startDockedHarvest has no maxTax param; miner locks whatever rate exists at entry.
    function test_B2_12_LegacyMiningTaxBypass_InstantAndOutOfBounds() public {
        // hike leg: owner front-runs miner entry, 5% default -> 15% instantly, no 24h timelock
        vm.prank(alice);
        infra.setPlanetTaxBps(planetId, 1_500);
        assertEq(docking.getActiveOwnerMiningTaxBps(planetId), 1_500);
        uint256 fBob = fsm.createFleet(bob, 2, keccak256("b2-bob"));
        vm.startPrank(bob);
        docking.dockAtPlanet(fBob, planetId, 0);
        docking.startDockedHarvest(fBob);
        vm.stopPrank();
        assertEq(docking.fleetLockedMiningTaxBps(fBob), 1_500);

        // bait leg: 1 bp (below MIN 500) on a fresh planet; colluding miner locks ~0% forever
        uint256 pid2 = planets.mintPlanet(alice, 2, 1, 1_000_000, 2);
        vm.prank(alice);
        infra.setPlanetTaxBps(pid2, 1);
        assertEq(docking.getActiveOwnerMiningTaxBps(pid2), 1);
        uint256 fDave = fsm.createFleet(dave, 2, keccak256("b2-dave"));
        vm.startPrank(dave);
        docking.dockAtPlanet(fDave, pid2, 0);
        docking.startDockedHarvest(fDave);
        vm.stopPrank();
        assertEq(docking.fleetLockedMiningTaxBps(fDave), 1);
        console2.log("B2-12 KADIAN: uninitialized mining tax falls back to instant planetTaxBps; timelock+500..1500 bounds bypassed both ways, startDockedHarvest has no maxTaxBps");
    }

    /// Miner front-runs effectiveAt by 1s and locks low rate for an unbounded session;
    /// schedule re-issue resets the 24h clock (decrease can be postponed indefinitely).
    function test_B2_13_MiningTaxLockForever_AndScheduleResetGrief() public {
        vm.prank(alice);
        docking.scheduleOwnerMiningTaxBps(planetId, 1_500);
        vm.warp(block.timestamp + 24 hours - 1);
        uint256 fBob = fsm.createFleet(bob, 2, keccak256("b2-bob13"));
        vm.startPrank(bob);
        docking.dockAtPlanet(fBob, planetId, 0);
        docking.startDockedHarvest(fBob); // locks 500 one second before hike activates
        vm.stopPrank();
        assertEq(docking.fleetLockedMiningTaxBps(fBob), 500);
        vm.warp(block.timestamp + 90 days);
        assertEq(docking.getActiveOwnerMiningTaxBps(planetId), 1_500);
        assertEq(docking.fleetLockedMiningTaxBps(fBob), 500); // session never re-locks/expires
        // claim itself now reverts: 90d pending > default cargo cap 1000 and claimDockedHarvest
        // has no partial-amount param (bonus 卡點: long session yield unclaimable in one call)
        vm.prank(bob);
        vm.expectRevert();
        docking.claimDockedHarvest(fBob);

        // decrease postponement: schedule 500, re-schedule at 23h resets timer
        vm.prank(alice);
        docking.scheduleOwnerMiningTaxBps(planetId, 500);
        vm.warp(block.timestamp + 23 hours);
        vm.prank(alice);
        docking.scheduleOwnerMiningTaxBps(planetId, 500);
        vm.warp(block.timestamp + 23 hours);
        assertEq(docking.getActiveOwnerMiningTaxBps(planetId), 1_500); // 46h after first decrease schedule
        console2.log("B2-13 KADIAN: entry-lock has no session expiry/re-lock (90d at old rate); re-scheduling resets timelock, owner can postpone decrease indefinitely");
    }

    /// Owner-share (priority yield) has NO timelock and NO miner lock, unlike mining tax.
    /// Bait at 0%, miners enter, hike to 35% instantly. Past accrual is settled first (protected).
    function test_B2_14_OwnerShareBaitSwitch_Instant() public {
        uint256 pidB = planets.mintPlanet(alice, 2, 1, 1_000_000, 2);
        vm.startPrank(alice);
        docking.setPlanetOwnerShareBps(planetId, 0);
        docking.setPlanetOwnerShareBps(pidB, 0);
        vm.stopPrank();
        uint256 fBob = fsm.createFleet(bob, 2, keccak256("b2-bob14"));
        uint256 fDave = fsm.createFleet(dave, 2, keccak256("b2-dave14"));
        vm.startPrank(bob);
        docking.dockAtPlanet(fBob, planetId, 0);
        docking.startDockedHarvest(fBob);
        vm.stopPrank();
        vm.startPrank(dave);
        docking.dockAtPlanet(fDave, pidB, 0);
        docking.startDockedHarvest(fDave);
        vm.stopPrank();
        vm.warp(block.timestamp + 10 hours);
        (uint256 pendBob0,) = docking.pendingDockedHarvest(fBob);
        (uint256 pendDave0,) = docking.pendingDockedHarvest(fDave);
        assertEq(pendBob0, pendDave0);
        assertGt(pendBob0, 0);
        // alice hikes planetId share 0 -> 3500 instantly, front-running bob's continued mining
        vm.prank(alice);
        docking.setPlanetOwnerShareBps(planetId, 3_500);
        (uint256 pendBobAtHike,) = docking.pendingDockedHarvest(fBob);
        assertEq(pendBobAtHike, pendBob0); // past accrual protected by _updatePlanetPool
        vm.warp(block.timestamp + 10 hours);
        (uint256 pendBob1,) = docking.pendingDockedHarvest(fBob);
        (uint256 pendDave1,) = docking.pendingDockedHarvest(fDave);
        uint256 deltaBob = pendBob1 - pendBob0;
        uint256 deltaDave = pendDave1 - pendDave0;
        assertEq(deltaBob * 100, deltaDave * 65); // future yield cut 35% with zero notice
        console2.log("B2-14 KADIAN: setPlanetOwnerShareBps instant, no timelock/lock (vs mining tax); bait 0% -> 35% cuts future miner yield, only past accrual protected");
    }

    // ---------- deed 兌換 ----------

    /// Deed market tax apply front-run: same shape as planet market, seller bears it.
    function test_B2_15_DeedMarketTaxApplyFrontRun() public {
        uint256 deedId = deeds.mintDeed(alice, 1, 50_000, 2);
        vm.startPrank(alice);
        deeds.approve(address(dMarket), deedId);
        uint256 lid = dMarket.listDeed(deedId, 1_000e18);
        vm.stopPrank();
        dMarket.setTradeTaxBps(2_000);
        vm.warp(block.timestamp + 24 hours);
        dMarket.applyTradeTaxBps(); // front-runs carol buyDeed (no maxTax param)
        uint256 aliceBefore = fuel.balanceOf(alice);
        vm.prank(carol);
        dMarket.buyDeed(lid);
        assertEq(deeds.ownerOf(deedId), carol);
        assertEq(fuel.balanceOf(alice) - aliceBefore, 800e18);
        console2.log("B2-15 KADIAN: buyDeed has no maxTaxBps; admin apply 2%->20% front-run cuts seller 980->800");
    }

    /// Redeem coord squat: mintPlanetWithDeed takes plaintext coords, no commit-reveal.
    /// Attacker copies victim's mempool coords and redeems own deed there first.
    function test_B2_16_DeedRedeemCoordSquatFrontRun() public {
        uint256 victimDeed = deeds.mintDeed(carol, 1, 50_000, 2);
        uint256 attackerDeed = deeds.mintDeed(dave, 1, 50_000, 2);
        // dave front-runs carol's mintPlanetWithDeed(victimDeed, 100,200,300)
        vm.prank(dave);
        (uint256 squattedPid,) = planets.mintPlanetWithDeed(attackerDeed, 100, 200, 300);
        assertEq(planets.ownerOf(squattedPid), dave);
        vm.prank(carol);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetNFT.CoordinateAlreadyOccupied.selector, int32(100), int32(200), int32(300))
        );
        planets.mintPlanetWithDeed(victimDeed, 100, 200, 300);
        // victim deed survives (atomic revert) but the coord is leaked+squatted permanently
        assertFalse(deeds.isRedeemed(victimDeed));
        assertEq(deeds.ownerOf(victimDeed), carol);
        console2.log("B2-16 KADIAN: deed redeem plaintext coords, no commit-reveal (exploration has coordHash, deed route does not); mempool copy squats coord, victim deed intact but spot lost");
    }

    /// Listed deed is custodial: seller cannot redeem/cancel-race past a buy; cancel-first blocks buy.
    function test_B2_17_DeedCancelBuyRedeemRace() public {
        uint256 deedId = deeds.mintDeed(alice, 1, 50_000, 2);
        vm.startPrank(alice);
        deeds.approve(address(dMarket), deedId);
        uint256 lid = dMarket.listDeed(deedId, 1_000e18);
        // seller cannot redeem while listed (market is owner)
        vm.expectRevert(abi.encodeWithSelector(PlanetNFT.UnauthorizedDeedHolder.selector, deedId, alice));
        planets.mintPlanetWithDeed(deedId, 1, 2, 3);
        vm.stopPrank();
        // buyer front-runs seller cancel
        vm.prank(dave);
        dMarket.buyDeed(lid);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDeedMarket.ListingNotActive.selector, lid));
        dMarket.cancelListing(lid);
        // buyer redeems immediately
        vm.prank(dave);
        planets.mintPlanetWithDeed(deedId, 1, 2, 3);
        assertTrue(deeds.isRedeemed(deedId));

        // cancel-first variant
        uint256 deed2 = deeds.mintDeed(alice, 1, 50_000, 2);
        vm.startPrank(alice);
        deeds.approve(address(dMarket), deed2);
        uint256 lid2 = dMarket.listDeed(deed2, 1_000e18);
        dMarket.cancelListing(lid2);
        vm.stopPrank();
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(PlanetDeedMarket.ListingNotActive.selector, lid2));
        dMarket.buyDeed(lid2);
        console2.log("B2-17 OK: deed custody blocks redeem-while-listed; cancel/buy race loser reverts, no double-spend");
    }
}
