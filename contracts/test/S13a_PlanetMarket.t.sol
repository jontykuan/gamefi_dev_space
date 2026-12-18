// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {PlanetMarket} from "../src/world/PlanetMarket.sol";
import {GameLens} from "../src/lens/GameLens.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";

/// @title S13a_PlanetMarketTest
/// @notice Adversarial & lifecycle tests for S-13a non-custodial PlanetNFT secondary market:
///         - Non-custodial approve listing, main planet & private planet guards, 2% FUEL tax burn.
///         - Zombie listing atomic revert + permissionless pruneListing + GameLens live filtering.
///         - New owner overwrites stale listing directly via listPlanet.
///         - Toggle private after listing blocks buyPlanet atomically.
///         - Anti-frontrun facility stripping guard (`minShipyardLevel`, `minActiveFacilities`).
contract S13a_PlanetMarketTest is Test {
    DeployAether deploy;
    PlanetMarket pMarket;
    GameLens lens;

    address seller = makeAddr("seller");
    address buyer = makeAddr("buyer");
    address newOwner = makeAddr("newOwner");
    address stranger = makeAddr("stranger");

    uint256 planetId;

    function setUp() public {
        deploy = new DeployAether();
        deploy.run(address(this));
        pMarket = deploy.planetMarket();
        lens = deploy.gameLens();

        address deployer = deploy.planets().owner();
        vm.startPrank(deployer);
        deploy.planets().setMinter(address(this), true);
        deploy.fuel().setMinter(address(this), true);
        deploy.tokens().setOperator(address(this), true);
        vm.stopPrank();

        // Mint outer planet #2 to seller (public by default)
        planetId = deploy.planets().mintPlanet(seller, 2, 1, 50_000, 2);

        // Fund seller & buyer
        deploy.fuel().mint(seller, 20_000e18);
        deploy.fuel().mint(buyer, 20_000e18);
        deploy.tokens().mint(seller, 1, 2_000);
        deploy.tokens().mint(seller, 2, 2_000);
        deploy.tokens().mint(seller, 4, 2_000);

        vm.startPrank(seller);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        deploy.fuel().approve(address(deploy.shipyard()), type(uint256).max);
        deploy.fuel().approve(address(deploy.facilityRegistry()), type(uint256).max);
        deploy.infra().setInfraLevel(planetId, 2);
        vm.stopPrank();

        vm.startPrank(buyer);
        deploy.fuel().approve(address(pMarket), type(uint256).max);
        vm.stopPrank();
    }

    /// @notice Adversarial: Main planet & private planet cannot be listed; toggling private after listing
    ///         reverts buyPlanet atomically, filters out of GameLens, and allows permissionless pruneListing.
    function test_S13a_AdversarialMainPlanetPrivateListingAndTogglePrivateAfterList() public {
        // 1. Main planet (#1) cannot be listed
        address mainOwner = deploy.planets().ownerOf(1);
        vm.startPrank(mainOwner);
        deploy.planets().approve(address(pMarket), 1);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.MainPlanetNotListable.selector, 1));
        pMarket.listPlanet(1, 1_000e18);
        vm.stopPrank();

        // 2. Private planet cannot be listed
        vm.startPrank(seller);
        deploy.infra().setPlanetCoordsPublic(planetId, false);
        deploy.planets().approve(address(pMarket), planetId);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.PlanetNotPublic.selector, planetId));
        pMarket.listPlanet(planetId, 1_000e18);

        // 3. Open public -> non-custodial list succeeds and ownerOf stays seller
        deploy.infra().setPlanetCoordsPublic(planetId, true);
        uint256 lid = pMarket.listPlanet(planetId, 1_000e18);
        assertEq(deploy.planets().ownerOf(planetId), seller);
        vm.stopPrank();

        // Valid listing cannot be pruned
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.ListingStillValid.selector, lid));
        pMarket.pruneListing(lid);

        uint256[] memory ids = new uint256[](1);
        ids[0] = lid;
        assertEq(lens.getPlanetListings(ids).length, 1);

        // 4. Seller toggles planet private AFTER listing -> buyPlanet reverts atomically (state stays active until pruned)
        vm.startPrank(seller);
        deploy.infra().setPlanetCoordsPublic(planetId, false);
        vm.stopPrank();

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.PlanetNotPublic.selector, planetId));
        pMarket.buyPlanet(lid, 0);

        // GameLens live-filters out the stale private listing
        assertEq(lens.getPlanetListings(ids).length, 0);

        // Permissionless pruneListing cleans up the zombie listing
        vm.prank(stranger);
        pMarket.pruneListing(lid);
        (,,,,, bool activeAfter) = pMarket.listings(lid);
        assertFalse(activeAfter);
    }

    /// @notice Adversarial: Zombie listing (owner transferred or approval revoked) can be pruned by anyone,
    ///         and a new owner can directly overwrite a stale zombie listing via listPlanet.
    function test_S13a_AdversarialZombiePruneAndNewOwnerOverwriteListing() public {
        vm.startPrank(seller);
        deploy.planets().approve(address(pMarket), planetId);
        uint256 lid1 = pMarket.listPlanet(planetId, 1_000e18);

        // Case A: Seller revokes approval -> buyPlanet reverts atomically, GameLens filters, stranger prunes
        deploy.planets().approve(address(0), planetId);
        vm.stopPrank();

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.MarketNotApproved.selector, planetId, seller));
        pMarket.buyPlanet(lid1, 0);

        uint256[] memory ids = new uint256[](1);
        ids[0] = lid1;
        assertEq(lens.getPlanetListings(ids).length, 0);

        vm.prank(stranger);
        pMarket.pruneListing(lid1);

        // Case B: Seller re-lists, then transfers planet directly to newOwner WITHOUT cancelling/pruning
        vm.startPrank(seller);
        deploy.planets().approve(address(pMarket), planetId);
        uint256 lid2 = pMarket.listPlanet(planetId, 1_500e18);
        deploy.planets().transferFrom(seller, newOwner, planetId);
        vm.stopPrank();

        // Buyer attempting old listing reverts SellerNoLongerOwner
        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetMarket.SellerNoLongerOwner.selector, planetId, seller, newOwner)
        );
        pMarket.buyPlanet(lid2, 0);

        // newOwner approves and calls listPlanet directly -> overwrites zombie lid2 cleanly!
        vm.startPrank(newOwner);
        deploy.planets().approve(address(pMarket), planetId);
        uint256 lid3 = pMarket.listPlanet(planetId, 2_000e18);
        vm.stopPrank();

        assertGt(lid3, lid2);
        (,,,,, bool lid2Active) = pMarket.listings(lid2);
        assertFalse(lid2Active);
        assertEq(pMarket.activeListingByPlanet(planetId), lid3);

        uint256[] memory ids2 = new uint256[](2);
        ids2[0] = lid2;
        ids2[1] = lid3;
        GameLens.PlanetListingView[] memory live = lens.getPlanetListings(ids2);
        assertEq(live.length, 1);
        assertEq(live[0].listingId, lid3);
        assertEq(live[0].seller, newOwner);
    }

    /// @notice Adversarial: Seller front-runs buyer by demolishing extractor before buyPlanet -> reverts;
    ///         valid purchase burns 2% FUEL tax, pays 98% to seller, and transfers planet + Pro Shipyard intact.
    function test_S13a_AdversarialFrontrunFacilityStripAndDevelopedPlanetSaleWith2PercentBurn() public {
        // Seller builds Lv.1 Pro Shipyard + 1 Silicon Extractor on planetId
        vm.startPrank(seller);
        deploy.shipyard().buildOrUpgradeProShipyard(planetId, 1);
        uint256 extId = deploy.facilityRegistry().buildExtractor(planetId, 1, 1);
        deploy.planets().approve(address(pMarket), planetId);
        uint256 lid = pMarket.listPlanet(planetId, 5_000e18);
        vm.stopPrank();

        // GameLens exposes shipyardLevel == 1 and activeFacilityCount == 1
        uint256[] memory ids = new uint256[](1);
        ids[0] = lid;
        GameLens.PlanetListingView[] memory views = lens.getPlanetListings(ids);
        assertEq(views.length, 1);
        assertEq(views[0].shipyardLevel, 1);
        assertEq(views[0].activeFacilityCount, 1);

        // Adversarial front-run: seller demolishes extractor before buyer's tx lands
        vm.startPrank(seller);
        deploy.facilityRegistry().demolishExtractor(extId);
        vm.stopPrank();

        // Buyer's tx with minShipyardLevel=1, minActiveFacilities=1 reverts ActiveFacilitiesBelowMin!
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.ActiveFacilitiesBelowMin.selector, planetId, 0, 1));
        pMarket.buyPlanet(lid, 1, 1);

        // Buyer also protected against higher minShipyardLevel
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(PlanetMarket.ShipyardLevelBelowMin.selector, planetId, 1, 2));
        pMarket.buyPlanet(lid, 2, 0);

        // Buyer accepts current state (minShipyardLevel=1, minActiveFacilities=0) -> atomic settlement + 2% tax burn
        uint256 supplyBefore = deploy.fuel().totalSupply();
        uint256 sellerBefore = deploy.fuel().balanceOf(seller);
        uint256 buyerBefore = deploy.fuel().balanceOf(buyer);

        vm.prank(buyer);
        pMarket.buyPlanet(lid, 1, 0);

        // 2% of 5,000 FUEL = 100 FUEL burned; 4,900 FUEL to seller
        assertEq(supplyBefore - deploy.fuel().totalSupply(), 100e18);
        assertEq(deploy.fuel().balanceOf(seller) - sellerBefore, 4_900e18);
        assertEq(buyerBefore - deploy.fuel().balanceOf(buyer), 5_000e18);
        assertEq(deploy.planets().ownerOf(planetId), buyer);
        // Developed Pro Shipyard follows PlanetNFT ownership automatically (S-12b)
        assertEq(deploy.shipyard().getProShipyardOwner(planetId), buyer);
    }
}
