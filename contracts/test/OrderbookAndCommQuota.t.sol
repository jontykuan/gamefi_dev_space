// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";

contract OrderbookAndCommQuotaTest is Test {
    GameConfig public config;
    FuelToken public fuel;
    DirectionTokens public tokens;
    PlanetNFT public planets;
    PlanetInfra public infra;
    OrderbookMarket public market;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public carol = address(0xCA201);

    uint256 public planetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));

        infra.setGameConfig(address(config));
        infra.setAuthorizedMarket(address(market), true);
        infra.setMainPlanetCommFloor(1, 0);
        tokens.setOperator(address(market), true);
        fuel.setMinter(address(market), true);

        planets.mintPlanet(address(0xdead), 1, 1, 100_000, 3);
        planetId = planets.mintPlanet(alice, 1, 1, 100_000, 3);

        fuel.mint(alice, 10_000e18);
        fuel.mint(bob, 10_000e18);
        fuel.mint(carol, 10_000e18);
        tokens.mint(bob, 1, 30_000);
        tokens.mint(carol, 1, 30_000);
    }

    /// @notice Comm radii [50,100,500,1200] & daily quotas [0,1000,5000,25000] read from GameConfig;
    ///         getRemainingDailyQuota tracks usage, reverts on overflow, and lazily resets next day.
    function test_G06a_CommRadiiAndDailyQuotaOverflowAndLazyNextDayReset() public {
        assertEq(infra.getCommRadius(planetId), 50);
        assertEq(infra.getRemainingDailyQuota(planetId, bob), 0);

        vm.prank(alice);
        infra.setInfraLevel(planetId, 1);
        assertEq(infra.getCommRadius(planetId), 100);
        assertEq(infra.getRemainingDailyQuota(planetId, bob), 1_000);

        vm.prank(alice);
        infra.setInfraLevel(planetId, 2);
        assertEq(infra.getCommRadius(planetId), 500);
        assertEq(infra.getRemainingDailyQuota(planetId, bob), 5_000);

        vm.prank(alice);
        infra.setInfraLevel(planetId, 3);
        assertEq(infra.getCommRadius(planetId), 1_200);
        assertEq(infra.getRemainingDailyQuota(planetId, bob), 25_000);

        // Downgrade to Lv.1 (1,000 limit) to test quota consumption and overflow
        vm.prank(alice);
        infra.setInfraLevel(planetId, 1);

        vm.startPrank(bob);
        fuel.approve(address(market), 100e18);
        market.placeOrder(planetId, 1, 600, 1e18, uint64(block.number + 100));
        assertEq(infra.getRemainingDailyQuota(planetId, bob), 400);

        // 401 exceeds remaining 400 -> reverts DailyCargoQuotaExceeded
        vm.expectRevert(
            abi.encodeWithSelector(PlanetInfra.DailyCargoQuotaExceeded.selector, planetId, bob, 1_001, 1_000)
        );
        market.placeOrder(planetId, 1, 401, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        // Fast-forward 1 day -> quota lazily resets to 1,000
        vm.warp(block.timestamp + 1 days);
        assertEq(infra.getRemainingDailyQuota(planetId, bob), 1_000);
    }

    /// @notice A-03: maxBuyerTaxBps blocks front-running tax hike by planet owner.
    function test_G06a_A03_MaxBuyerTaxBpsBlocksFrontRunningTaxHike() public {
        vm.startPrank(alice);
        infra.setInfraLevel(planetId, 1);
        infra.setPlanetTaxBps(planetId, 200); // 2%
        vm.stopPrank();

        vm.startPrank(bob);
        fuel.approve(address(market), 100e18);
        uint256 orderId = market.placeOrder(planetId, 1, 100, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        // Alice front-runs buyer by hiking planet tax from 2% to 15%
        vm.prank(alice);
        infra.setPlanetTaxBps(planetId, 1_500);

        // Carol submits fillOrder with maxBuyerTaxBps = 500 (5%) -> reverts!
        vm.startPrank(carol);
        fuel.approve(address(market), 200e18);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BuyerTaxExceedsMax.selector, 1_500, 500));
        market.fillOrder(orderId, 100, 500);

        // If Carol explicitly accepts 1500 bps, fill succeeds and seller still only pays snapshot 2% tax
        uint256 bobFuelBefore = fuel.balanceOf(bob);
        market.fillOrder(orderId, 100, 1_500);
        assertEq(fuel.balanceOf(bob) - bobFuelBefore, 96e18); // 100 - 2% snapshot seller tax - 2% R-08 base burn
        vm.stopPrank();
    }

    /// @notice A-04: Blacklisted user can still cancelOrder (unconditional exit) but cannot placeOrder;
    ///         transferring Lv.3 PlanetNFT increments blacklistEpoch and clears blacklist O(1).
    function test_G06a_A04_BlacklistAllowsCancelBlocksPlaceAndClearsOnTransfer() public {
        vm.prank(alice);
        infra.setInfraLevel(planetId, 3);

        // Bob places an order before being blacklisted
        vm.startPrank(bob);
        fuel.approve(address(market), 100e18);
        uint256 orderId = market.placeOrder(planetId, 1, 500, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        // Alice blacklists Bob at Lv.3
        vm.prank(alice);
        infra.setBlacklisted(planetId, bob, true);
        assertTrue(infra.isBlacklisted(planetId, bob));

        // Blacklisted Bob CANNOT place a new order
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BlacklistedByPlanet.selector, planetId, bob));
        market.placeOrder(planetId, 1, 100, 1e18, uint64(block.number + 100));

        // Blacklisted Bob CAN still cancelOrder and recover escrowed tokens + same-day quota
        uint256 bobTokBefore = tokens.balanceOf(bob, 1);
        market.cancelOrder(orderId);
        assertEq(tokens.balanceOf(bob, 1) - bobTokBefore, 500);
        assertEq(infra.getRemainingDailyQuota(planetId, bob), 25_000);
        vm.stopPrank();

        // Alice transfers PlanetNFT to Carol -> blacklistEpoch increments, Bob's blacklist immediately expires
        uint256 epochBefore = planets.blacklistEpoch(planetId);
        vm.prank(alice);
        planets.transferFrom(alice, carol, planetId);
        assertEq(planets.blacklistEpoch(planetId), epochBefore + 1);
        assertFalse(infra.isBlacklisted(planetId, bob));

        // Bob can now place orders again
        vm.prank(bob);
        uint256 newOrderId = market.placeOrder(planetId, 1, 100, 1e18, uint64(block.number + 100));
        assertEq(newOrderId, 2);
    }
}
