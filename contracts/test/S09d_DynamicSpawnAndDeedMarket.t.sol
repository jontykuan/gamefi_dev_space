// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {PlanetDeedNFT} from "../src/world/PlanetDeedNFT.sol";
import {PlanetDeedMarket} from "../src/world/PlanetDeedMarket.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {Poseidon2CoordHasher} from "../src/verifier/Poseidon2CoordHasher.sol";
import {DrandQuicknetBeacon} from "../src/beacon/DrandQuicknetBeacon.sol";

contract S09dDynamicSpawnAndDeedMarketTest is Test {
    Exploration exploration;
    PlanetDeedNFT deeds;
    PlanetDeedMarket deedMarket;
    PlanetNFT planets;
    FleetStateMachine fsm;
    FuelToken fuel;
    Poseidon2CoordHasher hasher;
    DrandQuicknetBeacon beacon;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address carol = address(0xCA701);

    function setUp() public {
        beacon = new DrandQuicknetBeacon("");
        hasher = new Poseidon2CoordHasher();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        planets = new PlanetNFT();
        deeds = new PlanetDeedNFT();
        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));
        deedMarket = new PlanetDeedMarket(address(deeds), address(fuel));

        fuel.setMinter(address(deedMarket), true);
        fuel.mint(bob, 1_000e18);
        vm.prank(bob);
        fuel.approve(address(deedMarket), type(uint256).max);
    }

    function test_S09d_DynamicSpawnRateFormulaAndFloor5Percent() public view {
        // max(5%, 35% / (1 + N))
        assertEq(exploration.computeDynamicSpawnRateBps(0), 3_500); // 35%
        assertEq(exploration.computeDynamicSpawnRateBps(1), 1_750); // 17.5%
        assertEq(exploration.computeDynamicSpawnRateBps(2), 1_166); // 11.66%
        assertEq(exploration.computeDynamicSpawnRateBps(5), 583);   // 5.83%
        assertEq(exploration.computeDynamicSpawnRateBps(6), 500);   // 5%
        assertEq(exploration.computeDynamicSpawnRateBps(50), 500);  // 5% floor
        assertEq(exploration.computeDynamicSpawnRateBps(1000), 500);
    }

    function test_S09d_DeedMarketListBuy2PercentBurnAtomicTransferAndCancel() public {
        uint256 deedId = deeds.mintDeed(alice, 3, 80_000, 3);

        vm.startPrank(alice);
        deeds.approve(address(deedMarket), deedId);
        uint256 listingId = deedMarket.listDeed(deedId, 500e18);
        vm.stopPrank();

        // Deed is held in escrow by market
        assertEq(deeds.ownerOf(deedId), address(deedMarket));

        uint256 supplyBefore = fuel.totalSupply();
        uint256 aliceFuelBefore = fuel.balanceOf(alice);
        uint256 bobFuelBefore = fuel.balanceOf(bob);

        // Bob buys atomically
        vm.prank(bob);
        deedMarket.buyDeed(listingId);

        // 2% of 500 = 10 FUEL burned, 490 FUEL to alice, Deed NFT to bob
        assertEq(deeds.ownerOf(deedId), bob);
        assertEq(supplyBefore - fuel.totalSupply(), 10e18);
        assertEq(fuel.balanceOf(alice) - aliceFuelBefore, 490e18);
        assertEq(bobFuelBefore - fuel.balanceOf(bob), 500e18);

        (uint256 lastP, uint256 avgP, uint256 count, uint256 taxBps) = deedMarket.getDeedValuationStats();
        assertEq(lastP, 500e18);
        assertEq(avgP, 500e18);
        assertEq(count, 1);
        assertEq(taxBps, 200);

        // Adversarial: double-buy reverts ListingNotActive
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetDeedMarket.ListingNotActive.selector, listingId));
        deedMarket.buyDeed(listingId);

        // List & cancel returns NFT cleanly; non-seller cancel reverts
        uint256 deed2 = deeds.mintDeed(alice, 1, 40_000, 2);
        vm.startPrank(alice);
        deeds.approve(address(deedMarket), deed2);
        uint256 l2 = deedMarket.listDeed(deed2, 200e18);
        vm.stopPrank();

        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(PlanetDeedMarket.UnauthorizedSeller.selector, l2));
        deedMarket.cancelListing(l2);

        vm.prank(alice);
        deedMarket.cancelListing(l2);
        assertEq(deeds.ownerOf(deed2), alice);

        // Adversarial: redeemed deed cannot be listed
        deeds.markRedeemed(deed2);
        vm.startPrank(alice);
        deeds.approve(address(deedMarket), deed2);
        vm.expectRevert(abi.encodeWithSelector(PlanetDeedMarket.DeedAlreadyRedeemed.selector, deed2));
        deedMarket.listDeed(deed2, 100e18);
        vm.stopPrank();
    }
}
