// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {Shipyard} from "../src/core/Shipyard.sol";

/// @notice S-12a deployment smoke test: runs real DeployAether.run() with zero manual permission fixes,
///         then executes Pro Shipyard construction -> ship build -> secondary listing -> settlement -> 3% tax burn,
///         locking approve & tax-rate regressions.
contract S12a_DeployShipyardSmokeTest is Test {
    DeployAether deployed;
    address seller = makeAddr("s12a_seller");
    address buyer = makeAddr("s12a_buyer");
    address rewardPool = makeAddr("s12a_rewardPool");

    function setUp() public {
        vm.warp(1_700_000_000);
        deployed = new DeployAether();
        deployed.run(rewardPool);
    }

    function test_S12a_RealDeployFullShipyardTradeChainAndApproveTaxRegression() public {
        // Verify DeployAether wired shipyard.fuelToken cleanly
        assertEq(address(deployed.shipyard().fuelToken()), address(deployed.fuel()));
        assertEq(deployed.shipyard().shipTradeTaxBps(), 300); // 3% universal low tax

        // Seed seller & buyer balances using deployer broadcast owner (msg.sender of DeployAether.run is tx.origin / default)
        vm.startPrank(deployed.fuel().owner());
        deployed.fuel().mint(seller, 20_000e18);
        deployed.fuel().mint(buyer, 5_000e18);
        vm.stopPrank();

        vm.startPrank(deployed.tokens().owner());
        deployed.tokens().setOperator(address(this), true);
        vm.stopPrank();
        deployed.tokens().mint(seller, 1, 2_000);
        deployed.tokens().mint(seller, 2, 1_000);
        deployed.tokens().mint(seller, 4, 1_000);

        vm.startPrank(deployed.planets().owner());
        uint256 mainPlanetId = deployed.planets().mintPlanet(seller, 2, 1, 10_000, 2);
        vm.stopPrank();
        vm.startPrank(seller);
        deployed.infra().setInfraLevel(mainPlanetId, 2);
        deployed.fuel().approve(address(deployed.ledger()), type(uint256).max);
        deployed.planetVaultAndRepairBay().buildOrUpgradeRepairBay(mainPlanetId);
        vm.stopPrank();

        // Create fleets for seller & buyer
        vm.startPrank(deployed.fsm().owner());
        uint256 fSeller = deployed.fsm().createFleet(seller, 1, keccak256("s12a_seller_f"));
        uint256 fBuyer = deployed.fsm().createFleet(buyer, 1, keccak256("s12a_buyer_f"));
        vm.stopPrank();

        // Approve regression check: seller approves ledger & shipyard; buyer intentionally skips approve first
        vm.startPrank(seller);
        deployed.fuel().approve(address(deployed.ledger()), type(uint256).max);
        deployed.fuel().approve(address(deployed.shipyard()), type(uint256).max);
        LegacyDockAlign.align(vm, deployed.planets(), deployed.fsm(), fSeller, mainPlanetId);
        deployed.docking().dockAtPlanet(fSeller, mainPlanetId, 168, type(uint256).max);

        // 1. Build Pro Shipyard -> 2. Build Assault T1 warship at 35% discount (97.5 FUEL) -> 3. List for 1,000 FUEL
        deployed.shipyard().buildProShipyard(mainPlanetId);
        uint256 sellerFuelBeforeBuild = deployed.fuel().balanceOf(seller);
        deployed.shipyard().buildShip(fSeller, 101);
        assertEq(sellerFuelBeforeBuild - deployed.fuel().balanceOf(seller), 97.5e18);

        uint256 listingId = deployed.shipyard().listShipForSale(fSeller, 0, 1_000e18);
        vm.stopPrank();

        // Buyer docks at main planet
        vm.startPrank(buyer);
        LegacyDockAlign.align(vm, deployed.planets(), deployed.fsm(), fBuyer, mainPlanetId);
        deployed.docking().dockAtPlanet(fBuyer, mainPlanetId, 168, type(uint256).max);

        // Approve regression guard: buying without ERC20 approve MUST revert
        Shipyard sy = deployed.shipyard();
        vm.expectRevert();
        sy.buyListedShip(listingId, fBuyer);
        vm.stopPrank();

        // Buyer approves shipyard & settles -> exact 3% tax burned (30 FUEL), 970 FUEL to seller, first purchase bound
        uint256 sellerBefore = deployed.fuel().balanceOf(seller);
        uint256 supplyBefore = deployed.fuel().totalSupply();
        vm.startPrank(buyer);
        deployed.fuel().approve(address(deployed.shipyard()), 1_000e18);
        (uint256 taxBurned, bool boundFirst) = deployed.shipyard().buyListedShip(listingId, fBuyer);
        vm.stopPrank();

        assertEq(taxBurned, 30e18);
        assertTrue(boundFirst);
        assertEq(deployed.fuel().balanceOf(seller), sellerBefore + 970e18);
        assertEq(deployed.fuel().totalSupply(), supplyBefore - 30e18);
        assertTrue(deployed.roster().isFirstPurchaseBoundShip(fBuyer, 0));
    }
}
