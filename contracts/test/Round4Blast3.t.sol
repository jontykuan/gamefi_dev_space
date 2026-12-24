// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, console2} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";

/// @notice Round4 Blast 3/5: dust-splitting vs tax / minimum / ceil rounding.
///         Market (Orderbook), refining (REC-04), loot (min-1), maintenance (claim fee).
///         Assertions encode ACTUAL behaviour; console logs quantify each split delta.
contract Round4Blast3Test is Test {
    GameConfig config;
    FuelToken fuel;
    DirectionTokens tokens;
    PlanetNFT planets;
    PlanetInfra infra;
    OrderbookMarket market;
    FleetStateMachine fsm;
    CargoLedger ledger;
    PlanetDocking docking;
    RecipeEngine engine;
    FacilityRegistry facilities;
    SnapshotCombat combat;

    address planetOwner = makeAddr("planetOwner");
    uint256 planetId; // 1 = main planet, silicon vein, maxScale 3

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));
        fsm = new FleetStateMachine();
        ledger = new CargoLedger(address(fsm), address(tokens));
        docking = new PlanetDocking(address(fsm), 8);
        engine = new RecipeEngine(address(fsm), address(ledger), address(fuel), address(tokens), address(infra));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        combat = new SnapshotCombat(address(fsm), address(0xBEEF), address(ledger), address(fuel));

        infra.setAuthorizedMarket(address(market), true);
        tokens.setOperator(address(market), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(engine), true);
        tokens.setOperator(address(facilities), true);
        fuel.setMinter(address(market), true);
        fuel.setMinter(address(engine), true);
        fuel.setMinter(address(facilities), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(this), true);
        ledger.setAuthorizedModule(address(engine), true);
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(engine), true);
        docking.setPlanets(address(planets));
        facilities.setGameConfig(address(config));

        planetId = planets.mintPlanet(planetOwner, 77, 1, 1_000_000, 3);
        vm.prank(planetOwner);
        infra.setInfraLevel(planetId, 2);
    }

    function _fundTrader(address who, uint256 fuelAmt, uint256 silAmt) internal {
        fuel.mint(who, fuelAmt);
        tokens.mint(who, 1, silAmt);
        vm.prank(who);
        fuel.approve(address(market), type(uint256).max);
    }

    // ------------------------------------------------------------------ MARKET

    /// Splitting a fill into min-size dust fills multiplies ceil base tax 10x (never bypasses).
    function test_Market_SplitFillMultipliesCeilTax() public {
        address sellerA = makeAddr("sellerA");
        address sellerB = makeAddr("sellerB");
        address buyerA = makeAddr("buyerA");
        address buyerB = makeAddr("buyerB");
        _fundTrader(sellerA, 100e18, 100);
        _fundTrader(sellerB, 100e18, 100);
        _fundTrader(buyerA, 100e18, 0);
        _fundTrader(buyerB, 100e18, 0);

        vm.prank(sellerA);
        uint256 lumpOrder = market.placeOrder(planetId, 1, 100, 1, uint64(block.number + 1000)); // 1 wei/unit
        vm.prank(sellerB);
        uint256 splitOrder = market.placeOrder(planetId, 1, 100, 1, uint64(block.number + 1000));

        uint256 sellerABefore = fuel.balanceOf(sellerA);
        vm.prank(buyerA);
        market.fillOrder(lumpOrder, 100, 0); // gross 100 wei, base tax ceil(100*2%)=2
        uint256 lumpSellerNet = fuel.balanceOf(sellerA) - sellerABefore;

        uint256 sellerBBefore = fuel.balanceOf(sellerB);
        for (uint256 i = 0; i < 20; ++i) {
            vm.prank(buyerB);
            market.fillOrder(splitOrder, 5, 0); // gross 5 wei, base tax ceil(5*2%)=1 each
        }
        uint256 splitSellerNet = fuel.balanceOf(sellerB) - sellerBBefore;

        console2.log("market lump sellerNet(wei)", lumpSellerNet, "split sellerNet(wei)", splitSellerNet);
        assertEq(lumpSellerNet, 98);
        assertEq(splitSellerNet, 80); // tax 20 vs 2: splitting is strictly punished, no zero-tax dust
        assertEq(tokens.balanceOf(buyerA, 1), 100);
        assertEq(tokens.balanceOf(buyerB, 1), 100);
    }

    /// Min-fill 5 strands a 1..4 remainder: unfillable forever, only cancel/prune recovers it.
    function test_Market_MinFillStrandsDustRemainder() public {
        address seller = makeAddr("seller");
        address buyer = makeAddr("buyer");
        _fundTrader(seller, 100e18, 9);
        _fundTrader(buyer, 100e18, 0);

        vm.prank(seller);
        uint256 orderId = market.placeOrder(planetId, 1, 9, 10, uint64(block.number + 1000));
        vm.prank(buyer);
        market.fillOrder(orderId, 5, 0);

        (, , , uint256 remaining, , , , , , bool active, ) = market.orders(orderId);
        assertEq(remaining, 4);
        assertTrue(active);

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.OrderAmountBelowMin.selector, 4, 5));
        market.fillOrder(orderId, 4, 0); // exact remainder below min
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.InsufficientOrderAmount.selector, 4, 5));
        market.fillOrder(orderId, 5, 0); // min-size exceeds remainder

        vm.prank(seller);
        market.cancelOrder(orderId); // only exit
        assertEq(tokens.balanceOf(seller, 1), 4);
        console2.log("market remainder 4 stranded: fill4=min-revert fill5=insufficient cancel-only");
    }

    /// Dust price + max planet tax: three ceils stack to 60% effective on a 5-wei fill; self-fill allowed.
    function test_Market_DustCeilStackAndSelfFill() public {
        vm.prank(planetOwner);
        infra.setPlanetTaxBps(planetId, 1_500); // 15% cap
        address seller = makeAddr("sellerSelf");
        _fundTrader(seller, 100e18, 5);

        vm.prank(seller);
        uint256 orderId = market.placeOrder(planetId, 1, 5, 1, uint64(block.number + 1000));

        uint256 sellerBefore = fuel.balanceOf(seller);
        uint256 ownerBefore = fuel.balanceOf(planetOwner);
        vm.prank(seller); // no self-trade guard
        market.fillOrder(orderId, 5, 1_500);

        // gross 5; base ceil=1 burned, sellerTax ceil=1, buyerTax ceil=1 -> owner +2, seller net -3
        assertEq(fuel.balanceOf(planetOwner) - ownerBefore, 2);
        assertEq(sellerBefore - fuel.balanceOf(seller), 3);
        assertEq(tokens.balanceOf(seller, 1), 5); // goods round-trip
        console2.log("market dust 5wei: nominal 2+15+15=32% actual tax 3/5=60% selfFill=allowed");
    }

    /// Extreme config: base tax 100% + planet 15%+15%. Burn happens before clamp, but
    /// conservation still holds: buyer pays exactly gross + buyerTax, seller gets 0.
    function test_Market_MaxBaseTaxClampConservation() public {
        market.setGameConfig(address(config));
        config.setMarketBaseTaxBps(10_000);
        vm.warp(block.timestamp + 24 hours);
        config.applyMarketBaseTaxBps();
        vm.prank(planetOwner);
        infra.setPlanetTaxBps(planetId, 1_500);

        address seller = makeAddr("sellerMax");
        address buyer = makeAddr("buyerMax");
        _fundTrader(seller, 100e18, 5);
        _fundTrader(buyer, 100e18, 0);
        vm.prank(seller);
        uint256 orderId = market.placeOrder(planetId, 1, 5, 1, uint64(block.number + 1000));

        uint256 buyerBefore = fuel.balanceOf(buyer);
        uint256 sellerBefore = fuel.balanceOf(seller);
        uint256 ownerBefore = fuel.balanceOf(planetOwner);
        vm.prank(buyer);
        market.fillOrder(orderId, 5, 1_500);

        assertEq(buyerBefore - fuel.balanceOf(buyer), 6); // gross 5 + buyerTax 1, no overdraw
        assertEq(fuel.balanceOf(seller) - sellerBefore, 0); // sellerTax clamped away, net 0
        assertEq(fuel.balanceOf(planetOwner) - ownerBefore, 1); // buyerTax only
        console2.log("market base100%+planet15/15: buyerOut=6 sellerNet=0 owner=1 burn=5 conserved");
    }

    /// Splitting listings multiplies the flat 5 FUEL listing burn (anti-dust by design).
    function test_Market_SplitListingMultipliesFlatFee() public {
        address lumpSeller = makeAddr("lumpSeller");
        address splitSeller = makeAddr("splitSeller");
        _fundTrader(lumpSeller, 1_000e18, 100);
        _fundTrader(splitSeller, 1_000e18, 100);

        vm.prank(lumpSeller);
        market.placeOrder(planetId, 1, 100, 1, uint64(block.number + 1000));
        for (uint256 i = 0; i < 20; ++i) {
            vm.prank(splitSeller);
            market.placeOrder(planetId, 1, 5, 1, uint64(block.number + 1000));
        }
        assertEq(1_000e18 - fuel.balanceOf(lumpSeller), 5e18);
        assertEq(1_000e18 - fuel.balanceOf(splitSeller), 100e18);
        console2.log("market listing fee lump=5 FUEL split20x5=100 FUEL");
    }

    // ---------------------------------------------------------------- REFINING

    /// REC-04 silicon fee is ceil(batches*15/100): splitting 100 -> 100x1 raises fee 15 -> 100.
    function test_Refine_Rec04CeilPunishesSplitting() public view {
        assertEq(engine.computeRec04SiliconFee(0), 0);
        assertEq(engine.computeRec04SiliconFee(1), 1);
        assertEq(engine.computeRec04SiliconFee(6), 1); // ceil(0.90)
        assertEq(engine.computeRec04SiliconFee(7), 2); // ceil(1.05) boundary
        assertEq(engine.computeRec04SiliconFee(13), 2); // ceil(1.95)
        assertEq(engine.computeRec04SiliconFee(14), 3);
        assertEq(engine.computeRec04SiliconFee(100), 15);
        uint256 splitFee;
        for (uint256 i = 0; i < 100; ++i) splitFee += engine.computeRec04SiliconFee(1);
        assertEq(splitFee, 100);
        console2.log("refine REC04 fee lump100=15 split100x1=100 (6.67x)");
    }

    /// 1 bound essence dust contaminates a whole 100-batch output; splitting isolates it:
    /// lump = 1000 FUEL bound, split 1+99 = 10 bound + 990 tradable. Splitting is the
    /// only defence against boolean bound-contamination (bound part itself never launders).
    function test_Refine_BoundDustContaminationIsolationBySplitting() public {
        address alice = makeAddr("aliceLump");
        address bob = makeAddr("bobSplit");
        uint256 fleetA = fsm.createFleet(alice, 0, keccak256("fa"));
        uint256 fleetB = fsm.createFleet(bob, 0, keccak256("fb"));
        vm.prank(alice);
        docking.dockAtPlanet(fleetA, planetId, 0);
        vm.prank(bob);
        docking.dockAtPlanet(fleetB, planetId, 0);

        // each: 1 bound essence (id 3) + 99 tradable essence + 20 silicon for REC-04 fee
        ledger.creditBound(alice, 3, 1);
        ledger.creditBound(bob, 3, 1);
        tokens.mint(alice, 3, 99);
        tokens.mint(bob, 3, 99);
        tokens.mint(alice, 1, 20);
        tokens.mint(bob, 1, 20);

        vm.prank(alice);
        (uint256 outA, bool boundA) = engine.craft(4, fleetA, 100, false);
        assertEq(outA, 1_000e18);
        assertTrue(boundA);
        assertEq(ledger.getBoundBalance(alice, 0), 1_000e18);
        assertEq(fuel.balanceOf(alice), 0);

        vm.startPrank(bob);
        (uint256 outB1, bool boundB1) = engine.craft(4, fleetB, 1, false); // eats the bound dust
        (uint256 outB2, bool boundB2) = engine.craft(4, fleetB, 99, false);
        vm.stopPrank();
        assertEq(outB1, 10e18);
        assertTrue(boundB1);
        assertEq(outB2, 990e18);
        assertFalse(boundB2);
        assertEq(ledger.getBoundBalance(bob, 0), 10e18);
        assertEq(fuel.balanceOf(bob), 990e18);
        console2.log("refine bound dust 1 essence: lump boundFuel=1000 split bound=10 tradable=990");
    }

    // -------------------------------------------------------------------- LOOT

    /// Min-1 loot floor amplifies under stack splitting: 16 stacks x1 at 10% ratio lose
    /// 100%; one stack of 16 loses 1 (6.25%). Floor rounding alone favours consolidation.
    function test_Loot_MinOneAmplifiesStackSplitting() public view {
        assertEq(combat.computeLootAmount(16, 1_000), 1); // floor(1.6)
        uint256 splitLoot;
        for (uint256 i = 0; i < 16; ++i) splitLoot += combat.computeLootAmount(1, 1_000);
        assertEq(splitLoot, 16); // min-1 per stack: 100% of cargo
        assertEq(combat.computeLootAmount(9, 1_000), 1); // 11.1% > 10% ratio
        assertEq(combat.computeLootAmount(19, 1_000), 1); // 5.26% < 10% ratio
        assertEq(combat.computeLootAmount(99, 1_000), 9);
        uint256 split99;
        for (uint256 i = 0; i < 11; ++i) split99 += combat.computeLootAmount(9, 1_000);
        assertEq(split99, 11); // 99 as 11x9 loses 11 vs 9 consolidated
        assertEq(combat.computeLootAmount(1, 5_000), 1); // 50% cap still takes the last unit
        console2.log("loot 10%: stack16->1, 16x1->16 (100%), 99->9, 11x9->11");
    }

    /// Loot ratio clamps to [10%,50%] even when the attacker is wiped out: a 0-HP
    /// attacker still loots 10% (min-1 then applies per stack on top).
    function test_Loot_RatioFloorEvenWhenAttackerWiped() public view {
        assertEq(combat.computeLootRatioBps(0, 100, 100, 100), 1_000); // attacker annihilated
        assertEq(combat.computeLootRatioBps(50, 100, 50, 100), 1_000); // draw
        assertEq(combat.computeLootRatioBps(100, 100, 0, 100), 5_000); // cap
        console2.log("loot ratio wiped-attacker=1000bps draw=1000bps perfect=5000bps");
    }

    // ------------------------------------------------------------- MAINTENANCE

    /// Claim fee ceils: splitting claims multiplies the FUEL leg (whole-FUEL units).
    function test_Maint_ClaimFeeCeilPunishesSplitClaims() public view {
        (uint256 silLump, uint256 fuelLump) = facilities.computeClaimMaintenanceFee(10_000);
        assertEq(silLump, 200);
        assertEq(fuelLump, 50e18);
        uint256 silSplit;
        uint256 fuelSplit;
        for (uint256 i = 0; i < 100; ++i) {
            (uint256 s, uint256 f) = facilities.computeClaimMaintenanceFee(100);
            silSplit += s;
            fuelSplit += f;
        }
        assertEq(silSplit, 200); // silicon leg exact at this size
        assertEq(fuelSplit, 100e18); // ceil(0.5)=1 whole FUEL per claim: 2x
        (uint256 sil1, uint256 fuel1) = facilities.computeClaimMaintenanceFee(1);
        assertEq(sil1, 1); // 100% of a 1-unit silicon yield
        assertEq(fuel1, 1e18);
        console2.log("maint claimFee 10000 lump=(200sil,50F) 100x100=(200sil,100F) yield1=(1sil,1F)");
    }

    /// FINDING: demolishExtractor settles with chargeClaimFee=false and rebuild is free
    /// (non-supercond build cost 0, cooldown 1h already elapsed after a 24h cycle), so the
    /// 2% silicon + 0.5% FUEL claim fee is bypassable every cycle for a flat 20 FUEL.
    function test_Maint_DemolishBypassesClaimFeeAndRebuildFree() public {
        fuel.mint(planetOwner, 100e18);
        vm.prank(planetOwner);
        uint256 inst = facilities.buildExtractor(planetId, 1, 3); // Lv3 silicon, rate 90/h, duty 24h
        vm.warp(block.timestamp + 24 hours);
        assertEq(facilities.computedPendingOutput(inst), 2_160);

        (uint256 silFee, uint256 fuelFee) = facilities.computeClaimMaintenanceFee(2_160);
        assertEq(silFee, 44); // ceil(43.2)
        assertEq(fuelFee, 11e18);

        vm.prank(planetOwner);
        uint256 settled = facilities.demolishExtractor(inst);
        assertEq(settled, 2_160);
        assertEq(tokens.balanceOf(planetOwner, 1), 2_160); // zero silicon fee burned
        assertEq(fuel.balanceOf(planetOwner), 80e18); // only flat 20 FUEL demolish burn

        // Rebuild immediately (cooldown measured from build, 24h ago) at zero build cost, repeat.
        vm.prank(planetOwner);
        uint256 inst2 = facilities.buildExtractor(planetId, 1, 3);
        assertEq(fuel.balanceOf(planetOwner), 80e18);
        vm.warp(block.timestamp + 24 hours);
        vm.prank(planetOwner);
        assertEq(facilities.demolishExtractor(inst2), 2_160);
        assertEq(tokens.balanceOf(planetOwner, 1), 4_320);
        assertEq(fuel.balanceOf(planetOwner), 60e18);
        console2.log("maint demolish cycle: yield2160 claimFee=(44sil,11F) demolish=(0sil,20F) rebuild=free repeatable");
    }

    /// Free maintainExtractor snapshots floor(elapsed*rate/3600) and advances lastClaimAt:
    /// maintaining every 119s at 30/h destroys ~0.99 unit each time; 30 calls erase 29 units.
    /// payMaintenance shares the same snapshot code path.
    function test_Maint_FrequentMaintainDestroysFractionalYield() public {
        facilities.setBuildCooldownSeconds(0);
        vm.startPrank(planetOwner);
        uint256 instA = facilities.buildExtractor(planetId, 1, 1); // Lv1 rate 30/h
        uint256 instB = facilities.buildExtractor(planetId, 1, 1);
        vm.stopPrank();

        for (uint256 i = 0; i < 30; ++i) {
            vm.warp(block.timestamp + 119); // floor(119*30/3600)=0 per interval
            vm.prank(planetOwner);
            facilities.maintainExtractor(instA);
        }
        assertEq(facilities.computedPendingOutput(instA), 0);
        assertEq(facilities.computedPendingOutput(instB), 29); // floor(3570*30/3600)
        console2.log("maint dust-maintain 30x119s: maintained pending=0 untouched pending=29");
    }

    /// Daily maintenance cost floors per-day before multiplying by numDays, and the
    /// multiplier itself truncates: 31_999 bps (3.1999x) still charges 15 silicon/day.
    function test_Maint_MultiplierFloorTruncation() public {
        facilities.setMaintenanceMultiplierBps(31_999);
        (, , , uint256 dailySil, uint256 dailyFuel) = facilities.getMaintenanceStatus(0);
        assertEq(dailySil, 15); // floor(5*3.1999)=15, ~6.25% silicon discount vs exact 15.9995
        assertEq(dailyFuel, 31_999e15);
        facilities.setMaintenanceMultiplierBps(39_999);
        (, , , dailySil, dailyFuel) = facilities.getMaintenanceStatus(0);
        assertEq(dailySil, 19); // floor(19.9995), not 20
        assertEq(dailyFuel, 39_999e15);
        console2.log("maint multiplier 31999bps dailySil=15 39999bps dailySil=19 (floor truncation)");
    }
}
