// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {GameLens} from "../src/lens/GameLens.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";

/// @title S12h_PlanetSupplyMonitorTest
/// @notice Verifies S-12h (GameLens exposes total minted planet supply only; ratios computed off-chain)
///         and S-12r3 (private planets excluded from GameLens and blocked on OrderbookMarket).
contract S12h_PlanetSupplyMonitorTest is Test {
    DeployAether deploy;
    address planetOwner = makeAddr("planetOwner");
    address seller = makeAddr("seller");
    address buyer = makeAddr("buyer");

    function setUp() public {
        deploy = new DeployAether();
        deploy.run(address(this));
        address deployer = deploy.planets().owner();
        vm.startPrank(deployer);
        deploy.planets().setMinter(address(this), true);
        deploy.tokens().setOperator(address(this), true);
        deploy.fuel().setMinter(address(this), true);
        vm.stopPrank();
    }

    function test_S12h_TotalPlanetSupplyOnlyAndPrivatePlanetExcludedFromLensAndOrderbook() public {
        GameLens lens = deploy.gameLens();
        PlanetInfra infra = deploy.infra();
        OrderbookMarket market = deploy.market();

        // 1. Total planet supply exposed purely on-chain (initially 1 = Main Planet)
        assertEq(lens.getTotalPlanetSupply(), 1);

        // Mint 2 outer planets -> totalSupply advances 1 -> 2 -> 3
        uint256 p2 = deploy.planets().mintPlanet(planetOwner, 2, 1, 10_000, 2);
        assertEq(lens.getTotalPlanetSupply(), 2);
        uint256 p3 = deploy.planets().mintPlanet(planetOwner, 2, 2, 10_000, 2);
        assertEq(lens.getTotalPlanetSupply(), 3);

        // 2. Toggle p2 to private stealth base (false)
        deploy.fuel().mint(planetOwner, 10_000e18);
        deploy.tokens().mint(planetOwner, 1, 1_000);
        deploy.tokens().mint(planetOwner, 2, 1_000);
        deploy.tokens().mint(planetOwner, 4, 1_000);
        vm.startPrank(planetOwner);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        deploy.fuel().approve(address(deploy.facilityRegistry()), type(uint256).max);
        infra.setInfraLevel(p2, 1);
        deploy.facilityRegistry().buildCommFacility(p2);
        infra.setPlanetCoordsPublic(p2, false);
        vm.stopPrank();
        assertFalse(infra.isPlanetCoordsPublic(p2));

        // GameLens.getPublicPlanetPanels strictly excludes private planet p2
        uint256[] memory ids = new uint256[](3);
        ids[0] = 1;
        ids[1] = p2;
        ids[2] = p3;
        GameLens.PlanetPanel[] memory pubPanels = lens.getPublicPlanetPanels(ids);
        assertEq(pubPanels.length, 2);
        assertEq(pubPanels[0].planetId, 1);
        assertEq(pubPanels[1].planetId, p3);

        // GameLens.getPlanetPanels omits details for private planet p2 (owner == address(0))
        GameLens.PlanetPanel[] memory allPanels = lens.getPlanetPanels(ids);
        assertEq(allPanels[1].planetId, p2);
        assertEq(allPanels[1].owner, address(0));

        // 3. OrderbookMarket blocks placeOrder on private planet p2
        deploy.fuel().mint(seller, 1_000e18);
        deploy.fuel().mint(buyer, 1_000e18);
        deploy.tokens().mint(seller, 1, 100);
        vm.prank(seller);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        vm.startPrank(buyer);
        deploy.fuel().approve(address(market), type(uint256).max);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        vm.stopPrank();

        vm.prank(seller);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.PlanetNotPublic.selector, p2));
        market.placeOrder(p2, 1, 10, 5e18, uint64(block.number + 100));

        // Re-open p2 as public port (true) -> placeOrder succeeds, then close to private -> fillOrder reverts
        vm.prank(planetOwner);
        infra.setPlanetCoordsPublic(p2, true);
        vm.prank(seller);
        uint256 orderId = market.placeOrder(p2, 1, 10, 5e18, uint64(block.number + 100));

        vm.prank(planetOwner);
        infra.setPlanetCoordsPublic(p2, false);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.PlanetNotPublic.selector, p2));
        market.fillOrder(orderId, 5, 1_000);

        // Re-open p2 -> fillOrder succeeds and p2 reappears in GameLens.getPublicPlanetPanels
        vm.prank(planetOwner);
        infra.setPlanetCoordsPublic(p2, true);
        vm.prank(buyer);
        market.fillOrder(orderId, 5, 1_000);

        GameLens.PlanetPanel[] memory pubPanelsAfter = lens.getPublicPlanetPanels(ids);
        assertEq(pubPanelsAfter.length, 3);
    }
}
