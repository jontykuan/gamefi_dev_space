// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FuelToken} from "../../src/core/FuelToken.sol";
import {DirectionTokens} from "../../src/core/DirectionTokens.sol";
import {PlanetNFT} from "../../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../../src/world/OrderbookMarket.sol";

/// @notice Attack1000 Suite 4 (S-15c part 2): Orderbook Ceil Tax + Min Fill Anti-Dust + Clamped Legacy Tax (2 vectors)
contract Attack1000_04_MarketAndTaxTest is Test {
    FuelToken fuel;
    DirectionTokens tokens;
    PlanetNFT planets;
    PlanetInfra infra;
    OrderbookMarket market;

    address owner = address(0x0A01);
    address seller = address(0x5E11);
    address buyer = address(0xB011);
    uint256 planetId;

    function setUp() public {
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));

        infra.setAuthorizedMarket(address(market), true);
        tokens.setOperator(address(market), true);
        fuel.setMinter(address(market), true);

        planetId = planets.mintPlanet(owner, 1, 1, 100_000, 3);
        vm.prank(owner);
        infra.setInfraLevel(planetId, 1);
        fuel.mint(seller, 1000e18);
        fuel.mint(buyer, 1000e18);
        tokens.mint(seller, 1, 500);
        vm.prank(seller);
        fuel.approve(address(market), type(uint256).max);
        vm.prank(buyer);
        fuel.approve(address(market), type(uint256).max);
    }

    /// @notice Vector 11: Orderbook enforces minOrderFillAmount anti-dust AND ceil-rounds base/planet taxes.
    function test_Attack11_OrderbookCeilTaxAndMinOrderAntiDust() public {
        // 1) Dust order (amount = 1 < minOrderFillAmount = 5) MUST revert
        vm.prank(seller);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.OrderAmountBelowMin.selector, 1, 5));
        market.placeOrder(planetId, 1, 1, 10, uint64(block.number + 100));

        // 2) Valid order with small pricePerUnitFuel = 1 wei so grossFuel = 5 wei (floor(5*200/10000)=0, ceil=1!)
        vm.prank(owner);
        infra.setPlanetTaxBps(planetId, 200); // 2%

        vm.prank(seller);
        uint256 orderId = market.placeOrder(planetId, 1, 10, 1, uint64(block.number + 100));

        // Dust partial fill (fillAmount = 1 < 5) MUST revert
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.OrderAmountBelowMin.selector, 1, 5));
        market.fillOrder(orderId, 1, 500);

        // Fill 5 units at 1 wei each => grossFuel = 5 wei. With ceil rounding:
        // baseTaxBurn = ceil(5 * 200 / 10000) = 1 wei, sellerTax = 1 wei, buyerTax = 1 wei (ZERO zero-tax bypass!)
        uint256 buyerBefore = fuel.balanceOf(buyer);
        uint256 ownerBefore = fuel.balanceOf(owner);
        vm.prank(buyer);
        market.fillOrder(orderId, 5, 500);

        assertEq(fuel.balanceOf(owner) - ownerBefore, 2, "planet sellerTax + buyerTax must ceil-round to 1+1=2 wei");
        assertEq(buyerBefore - fuel.balanceOf(buyer), 6, "buyer pays gross(5) + ceil buyerTax(1) = 6 wei");
    }

    /// @notice Vector 13: Legacy PlanetInfra.setPlanetTaxBps is clamped to 15% (1,500 bps), rejecting 50% abuse.
    function test_Attack13_LegacySetPlanetTaxBpsClampedTo15Pct() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(PlanetInfra.TaxTooHigh.selector, uint16(1_501)));
        infra.setPlanetTaxBps(planetId, 1_501);

        vm.prank(owner);
        infra.setPlanetTaxBps(planetId, 1_500);
        assertEq(infra.planetTaxBps(planetId), 1_500);
    }
}
