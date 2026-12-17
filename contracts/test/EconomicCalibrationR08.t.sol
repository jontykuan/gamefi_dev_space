// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {Extractor} from "../src/world/Extractor.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";

/// @title EconomicCalibrationR08Test
/// @notice Verifies all 6 S-08 revised economic calibration rules & DoD invariants via real `DeployAether` wiring.
contract EconomicCalibrationR08Test is Test {
    DeployAether public d;
    GameConfig public gameConfig;
    FuelToken public fuel;
    DirectionTokens public tokens;
    FleetStateMachine public fsm;
    CargoLedger public ledger;
    PioneerShipNFT public pioneerShip;
    RecipeEngine public recipeEngine;
    PlanetNFT public planets;
    PlanetInfra public infra;
    FacilityRegistry public facilities;
    Extractor public extractor;
    PlanetDocking public docking;
    MainPlanetPool public mainPool;
    OrderbookMarket public market;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public planetOwner = address(0x0AEE);
    address public deployer;

    uint256 public mainPlanetId;
    uint256 public outerPlanetId;

    function setUp() public {
        d = new DeployAether();
        d.run(address(this));

        gameConfig = d.gameConfig();
        fuel = d.fuel();
        tokens = d.tokens();
        fsm = d.fsm();
        ledger = d.ledger();
        pioneerShip = d.pioneerShip();
        recipeEngine = d.recipeEngine();
        planets = d.planets();
        infra = d.infra();
        facilities = d.facilityRegistry();
        extractor = d.extractor();
        docking = d.docking();
        mainPool = d.mainPool();
        market = d.market();
        deployer = planets.owner();

        // Main Planet #1 is already minted by DeployAether (Infra Lv.3, Public); build 1 CommRelay so market quota is active
        mainPlanetId = 1;
        vm.startPrank(deployer);
        fuel.mint(deployer, 100e18);
        tokens.mint(deployer, 4, 20); // 20 Hex Steel for CommRelay #1
        facilities.buildCommFacility(mainPlanetId);

        // Mint Outer Planet #2 (maxScale = 1, Silicon Iron vein) + build CommRelay #1
        outerPlanetId = planets.mintPlanet(planetOwner, 2, 1, 10_000, 1);
        fuel.mint(planetOwner, 100e18);
        tokens.mint(planetOwner, 4, 20);
        vm.stopPrank();
        assertEq(outerPlanetId, 2);

        vm.startPrank(planetOwner);
        infra.setInfraLevel(outerPlanetId, 2);
        infra.setPlanetTaxBps(outerPlanetId, 200); // 2% planet tax
        facilities.buildCommFacility(outerPlanetId);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // 1. Vein Block-Delta Lazy Regeneration (Fuzz + Live Integration)
    // -------------------------------------------------------------------------

    /// @notice DoD Fuzz: vein regeneration NEVER overflows and NEVER exceeds `cap` for any uint256 inputs.
    function testFuzz_R08_VeinRegenNoOverflowAndNeverExceedsCap(
        uint256 stored,
        uint256 cap,
        uint256 deltaBlocks,
        uint256 ratePerHour,
        uint256 regenBps
    ) public view {
        uint256 result = facilities.computeRegeneratedVein(stored, cap, deltaBlocks, ratePerHour, regenBps);
        assertLe(result, cap);
        if (cap == 0) {
            assertEq(result, 0);
        } else if (stored >= cap) {
            assertEq(result, cap);
        } else {
            assertGe(result, stored);
        }
    }

    /// @notice Live planet vein lazy block-delta regen = 15% of extraction rate (Base 2s/block), strictly capped at cap.
    function test_R08_VeinBlockDeltaLazyRegenAndCapOnLivePlanet() public {
        assertEq(gameConfig.veinRegenBps(), 1_500);
        assertEq(facilities.BLOCKS_PER_HOUR(), 1_800);

        // Set outerPlanetId vein to 100 (cap = 100), build Lv.1 EXT_SILICON (rate = 10/hr)
        vm.prank(deployer);
        facilities.setPlanetVein(outerPlanetId, 1, 100);
        vm.prank(planetOwner);
        uint256 instId = facilities.buildExtractor(outerPlanetId, 1, 1);

        // Extract for 4h (max duty cycle) => 40 extracted, 60 remaining at current block
        vm.warp(block.timestamp + 4 hours);
        vm.prank(tokens.owner());
        tokens.setOperator(address(this), true);
        tokens.mint(planetOwner, 1, 100);
        vm.prank(fuel.owner());
        fuel.mint(planetOwner, 100e18);
        vm.prank(planetOwner);
        uint256 claimed = facilities.claimExtractorOutput(instId);
        assertEq(claimed, 40);
        assertEq(facilities.getVeinRemaining(outerPlanetId, 1), 60);

        // Roll forward 10 hours in blocks (10 * 1,800 = 18,000 blocks):
        // regen = floor(18,000 * 10 * 1,500 / 18,000,000) = 15 => 60 + 15 = 75
        vm.roll(block.number + 18_000);
        assertEq(facilities.getVeinRemaining(outerPlanetId, 1), 73); // S-11c: 13% effective regen after 40/300 extracted

        // Roll forward 10,000,000 blocks: strictly capped at initial cap (100), never exceeds cap
        vm.roll(block.number + 10_000_000);
        assertEq(facilities.getVeinRemaining(outerPlanetId, 1), 100);

        // Claim 2h (20) to persist cap=100 -> 80 and sync veinLastUpdateBlock, then set veinRegenBps=0
        vm.prank(planetOwner);
        facilities.maintainExtractor(instId);
        vm.warp(block.timestamp + 2 hours);
        vm.prank(planetOwner);
        uint256 claimed2 = facilities.claimExtractorOutput(instId);
        assertEq(claimed2, 20);
        assertEq(facilities.getVeinRemaining(outerPlanetId, 1), 80);
        assertEq(facilities.veinLastUpdateBlock(outerPlanetId, 1), block.number);

        vm.prank(deployer);
        gameConfig.setVeinRegenBps(0);
        vm.roll(block.number + 50_000);
        assertEq(facilities.getVeinRemaining(outerPlanetId, 1), 80);
    }

    // -------------------------------------------------------------------------
    // 2. MainPlanetPool Docked-Interval Accrual & Single-Ship Guard
    // -------------------------------------------------------------------------

    /// @notice DoD: MainPlanetPool accrues ONLY while Pioneer fleet is docked at Main Planet;
    ///         outer-planet stay does NOT accrue, brief return cannot claim away time, and a 2nd ship at Main Planet cannot proxy-claim.
    function test_R08_MainPoolDockingCheckAndOuterPlanetNonAccrual() public {
        vm.prank(mainPool.owner());
        mainPool.setNewbieOrbitEnabled(false);
        vm.startPrank(alice);
        pioneerShip.claimStarterPack();
        (, uint256 fPioneer) = pioneerShip.mintPioneerShip(0, keccak256("alice_pioneer_r08"));

        // Undocked startMining reverts FleetNotDockedAtMainPlanet
        vm.expectRevert(
            abi.encodeWithSelector(MainPlanetPool.FleetNotDockedAtMainPlanet.selector, fPioneer, 0, mainPlanetId)
        );
        mainPool.startMining(fPioneer);
        vm.stopPrank();

        // Dock Pioneer fleet at Main Planet #1 and start mining
        vm.prank(deployer);
        fsm.setDockedPlanet(fPioneer, mainPlanetId);
        vm.prank(alice);
        mainPool.startMining(fPioneer);

        // Stay docked at Main Planet for 1 hour => 18e18 pool units accrued
        vm.warp(block.timestamp + 1 hours);
        uint256 pendingAfter1h = mainPool.pendingMainPoolReward(alice);
        assertEq(pendingAfter1h, 18e18);

        // Depart Main Planet and dock Pioneer fleet at Outer Planet #2 (hook freezes accrual)
        vm.prank(deployer);
        fsm.setDockedPlanet(fPioneer, outerPlanetId);

        // Create a 2nd fleet for Alice and dock it at Main Planet #1: it CANNOT claim on behalf of the away Pioneer fleet!
        vm.startPrank(deployer);
        uint256 fSecond = fsm.createFleet(alice, 0, keccak256("alice_second_at_main"));
        fsm.setDockedPlanet(fSecond, mainPlanetId);
        vm.stopPrank();

        // Stay docked at Outer Planet #2 for 10 hours: pending reward MUST NOT grow even though 2nd fleet is at Main Planet
        vm.warp(block.timestamp + 10 hours);
        assertEq(mainPool.pendingMainPoolReward(alice), pendingAfter1h);

        // Claiming while Pioneer fleet is at Outer Planet #2 reverts FleetNotDockedAtMainPlanet (2nd fleet cannot proxy-claim)
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                MainPlanetPool.FleetNotDockedAtMainPlanet.selector, fPioneer, outerPlanetId, mainPlanetId
            )
        );
        mainPool.claimMainPoolReward();

        // Brief return of Pioneer fleet to Main Planet #1 cannot claim the 10h away period
        vm.prank(deployer);
        fsm.setDockedPlanet(fPioneer, mainPlanetId);
        assertEq(mainPool.pendingMainPoolReward(alice), pendingAfter1h);

        // Mine 1 more hour at Main Planet => total claimed = 2h (36e18), NOT 12h
        vm.warp(block.timestamp + 1 hours);
        vm.prank(alice);
        uint256 claimed = mainPool.claimMainPoolReward();
        assertEq(claimed, 36e18);
    }

    // -------------------------------------------------------------------------
    // 3. Single-Side Calibration: Extraction 10x Lower (10/hr), REC-04 Stays 10 FUEL
    // -------------------------------------------------------------------------

    function test_R08_ExtractionTenFoldAndRec04StaysTenFuel() public {
        assertEq(gameConfig.getConfig().extractorBaseRatePerHour, 10);
        assertEq(facilities.DEFAULT_BASE_RATE_PER_HOUR(), 10);
        assertEq(extractor.DEFAULT_BASE_RATE_PER_HOUR(), 10);
        assertEq(docking.DEFAULT_HARVEST_BASE_RATE(), 10);

        // S-08 #3: REC-04 remains 1 Essence -> 10 FUEL (NOT reduced 10x)
        uint16 rec4Id = recipeEngine.REC_ESSENCE_TO_FUEL();
        RecipeEngine.Recipe memory rec4 = recipeEngine.getRecipe(rec4Id);
        assertEq(rec4.outputAssetId, 0);
        assertEq(rec4.outputAmount, 10e18);

        // Craft 5 batches of REC-04 (5 Subspace Essence -> 50 FUEL)
        vm.startPrank(deployer);
        uint256 fAlice = fsm.createFleet(alice, 0, keccak256("alice_rec04"));
        fsm.setDockedPlanet(fAlice, mainPlanetId);
        tokens.mint(alice, 3, 5);
        tokens.mint(alice, 1, 1);
        facilities.setPlanetVein(mainPlanetId, 3, 10_000);
        facilities.buildExtractor(mainPlanetId, facilities.EXT_SUBSPACE(), 1);
        vm.stopPrank();

        uint256 fuelBefore = fuel.balanceOf(alice);
        vm.prank(alice);
        (uint256 totalOut, bool outBound) = recipeEngine.craft(rec4Id, fAlice, 5, false);
        assertEq(totalOut, 50e18);
        assertFalse(outBound);
        assertEq(fuel.balanceOf(alice) - fuelBefore, 50e18);
    }

    // -------------------------------------------------------------------------
    // 4 & 6. Base Market Trade Tax (2% Burned) + Bound-First Listing Fee
    // -------------------------------------------------------------------------

    function test_R08_MarketBaseTax2PercentBurnAndBoundListingFee() public {
        assertEq(gameConfig.marketBaseTaxBps(), 200);

        // Alice has ONLY bound FUEL (from starter pack) and tradable Silicon Iron
        vm.prank(alice);
        pioneerShip.claimStarterPack(); // 100e18 bound FUEL, 0 unbound FUEL
        vm.prank(deployer);
        tokens.mint(alice, 1, 100);

        // Req 6: Alice pays 5e18 listing fee from bound FUEL seamlessly (bound-first)
        vm.prank(alice);
        uint256 orderId = market.placeOrder(outerPlanetId, 1, 100, 1e18, uint64(block.number + 100));
        assertEq(ledger.getBoundBalance(alice, 0), 95e18);
        assertEq(fuel.balanceOf(alice), 0);

        // Bob fills 100 units at 1 FUEL = 100e18 gross FUEL
        // Ordering: base tax 2% (2e18 burned), planet tax 2% seller + 2% buyer (4e18 to planetOwner), seller net = 96e18
        vm.prank(deployer);
        fuel.mint(bob, 200e18);
        uint256 supplyBefore = fuel.totalSupply();
        uint256 ownerFuelBefore = fuel.balanceOf(planetOwner);

        vm.startPrank(bob);
        fuel.approve(address(market), type(uint256).max);
        vm.expectEmit(true, true, true, true);
        emit OrderbookMarket.OrderSettledTaxes(
            orderId, alice, bob, outerPlanetId, 1, 100, 100, 100e18, 2e18, 4e18, 0, false
        );
        market.fillOrder(orderId, 100, 500);
        vm.stopPrank();

        assertEq(supplyBefore - fuel.totalSupply(), 2e18); // Exact 2% base tax burned
        assertEq(fuel.balanceOf(alice), 96e18);
        assertEq(fuel.balanceOf(planetOwner) - ownerFuelBefore, 4e18);
        assertEq(tokens.balanceOf(bob, 1), 100);
    }

    // -------------------------------------------------------------------------
    // 5. Main-Planet High-Tax Bound Trading (S-08 Revised Full DoD)
    // -------------------------------------------------------------------------

    function test_R08_MainPlanetHighTaxBoundTradeOnOffDockingSingleTaxAndEvents() public {
        assertTrue(gameConfig.mainPlanetTradeEnabled());
        assertEq(gameConfig.mainPlanetTradeTaxBps(), 7_000);

        // Onboard Alice & Bob with Pioneer ships
        vm.startPrank(alice);
        pioneerShip.claimStarterPack();
        (, uint256 fAlice) = pioneerShip.mintPioneerShip(0, keccak256("alice_mp_pioneer"));
        vm.stopPrank();

        vm.startPrank(bob);
        pioneerShip.claimStarterPack();
        (, uint256 fBob) = pioneerShip.mintPioneerShip(0, keccak256("bob_mp_pioneer"));
        vm.stopPrank();

        // Give Alice 400 bound Silicon Iron & extra bound FUEL
        vm.startPrank(deployer);
        ledger.creditBound(alice, 0, 100e18);
        ledger.creditBound(alice, 1, 400);
        vm.stopPrank();

        // A. Location guard on placeOrder: Alice NOT docked at Main Planet -> reverts PartyNotDockedAtMainPlanet
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(OrderbookMarket.PartyNotDockedAtMainPlanet.selector, alice, mainPlanetId)
        );
        market.placeOrder(mainPlanetId, 1, 100, 1e18, uint64(block.number + 100));

        // Dock Alice at Main Planet #1 via PlanetDocking -> placeOrder succeeds (listing fee bound-first)
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, mainPlanetId, 4, 10e18);
        assertTrue(docking.isDockedAt(fAlice, mainPlanetId));

        vm.prank(alice);
        uint256 orderId = market.placeOrder(mainPlanetId, 1, 100, 1e18, uint64(block.number + 100));
        assertEq(ledger.getBoundBalance(alice, 1), 300);

        // B. Location guard on fillOrder: Bob NOT docked at Main Planet -> reverts PartyNotDockedAtMainPlanet
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.PartyNotDockedAtMainPlanet.selector, bob, mainPlanetId));
        market.fillOrder(orderId, 100, 500);

        // Dock Bob at Main Planet #1, then Alice UNDOCKS -> fillOrder reverts PartyNotDockedAtMainPlanet(alice)
        vm.prank(bob);
        docking.dockAtPlanet(fBob, mainPlanetId, 4, 10e18);
        vm.prank(alice);
        docking.undock(fAlice);
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(OrderbookMarket.PartyNotDockedAtMainPlanet.selector, alice, mainPlanetId)
        );
        market.fillOrder(orderId, 100, 500);

        // Re-dock Alice at Main Planet #1
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, mainPlanetId, 4, 10e18);

        // C. Bound-FUEL payment guard: Bob has 80e18 bound FUEL and 0 tradable FUEL -> reverts BoundAssetForbiddenForPayment
        vm.startPrank(bob);
        fuel.approve(address(market), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BoundAssetForbiddenForPayment.selector, bob, 0));
        market.fillOrder(orderId, 100, 500);
        vm.stopPrank();

        // D. Single-side 70% goods tax + 2% base tax on 30*price:
        //    100 bound Silicon -> 70 burned, Bob receives 30 tradable Silicon
        //    Bob pays 30e18 tradable FUEL -> 2% base tax (0.6e18) burned, Alice receives 29.4e18 tradable FUEL
        vm.prank(deployer);
        fuel.mint(bob, 100e18);
        uint256 supplyBefore = fuel.totalSupply();
        uint256 bobFuelBefore = fuel.balanceOf(bob);

        vm.prank(bob);
        vm.expectEmit(true, true, true, true);
        emit OrderbookMarket.OrderSettledTaxes(
            orderId, alice, bob, mainPlanetId, 1, 100, 30, 30e18, 0.6e18, 0, 70, true
        );
        market.fillOrder(orderId, 100, 500);

        assertEq(tokens.balanceOf(bob, 1), 30); // 100 - 70% = 30 tradable
        assertEq(bobFuelBefore - fuel.balanceOf(bob), 30e18); // Buyer paid 30 * 1e18 (NOT 100 * 1e18)
        assertEq(supplyBefore - fuel.totalSupply(), 0.6e18); // 2% base tax of 30e18 burned
        assertEq(fuel.balanceOf(alice), 29.4e18); // Seller received 30e18 - 0.6e18 tradable FUEL

        // E. Self-trade allowed & observable in OrderSettledTaxes (buyer == seller == alice)
        vm.prank(deployer);
        fuel.mint(alice, 50e18);
        vm.startPrank(alice);
        fuel.approve(address(market), type(uint256).max);
        uint256 selfOrderId = market.placeOrder(mainPlanetId, 1, 100, 1e18, uint64(block.number + 100));
        vm.expectEmit(true, true, true, true);
        emit OrderbookMarket.OrderSettledTaxes(
            selfOrderId, alice, alice, mainPlanetId, 1, 100, 30, 30e18, 0.6e18, 0, 70, true
        );
        market.fillOrder(selfOrderId, 100, 500);
        vm.stopPrank();
        assertEq(tokens.balanceOf(alice, 1), 30);

        // F. Toggle OFF: new placeOrder reverts, existing bound fillOrder reverts, cancelOrder refunds to BOUND balance
        vm.prank(alice);
        uint256 openBoundOrderId = market.placeOrder(mainPlanetId, 1, 50, 1e18, uint64(block.number + 100));

        vm.prank(deployer);
        gameConfig.setMainPlanetTradeEnabled(false);

        // Request 50 (> 30 tradable balance from self-trade) so it requires bound balance -> reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BoundAssetForbiddenForOrder.selector, alice, 1));
        market.placeOrder(mainPlanetId, 1, 50, 1e18, uint64(block.number + 100));

        vm.prank(bob);
        vm.expectRevert(OrderbookMarket.MainPlanetTradeDisabled.selector);
        market.fillOrder(openBoundOrderId, 10, 500);

        uint256 aliceBoundBeforeCancel = ledger.getBoundBalance(alice, 1);
        uint256 aliceUnboundBeforeCancel = tokens.balanceOf(alice, 1);
        vm.prank(alice);
        market.cancelOrder(openBoundOrderId);
        assertEq(ledger.getBoundBalance(alice, 1), aliceBoundBeforeCancel + 50); // Refunded as BOUND
        assertEq(tokens.balanceOf(alice, 1), aliceUnboundBeforeCancel); // Zero laundering to tradable
    }
}
