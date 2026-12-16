// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {FuelToken} from "../core/FuelToken.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetInfra} from "./PlanetInfra.sol";
import {PlanetNFT} from "./PlanetNFT.sol";

/// @title OrderbookMarket
/// @notice Anti-frontrunning escrowed orderbook with dual-track tax engine (T-205).
///         - Partial fills, expiryBlock, 5 $FUEL burn listing fee
///         - snapshotSellerTaxBps & maxBuyerTaxBps front-run protection
///         - Blacklisted users cannot place orders, but can unconditionally cancelOrder.
contract OrderbookMarket {
    uint256 public constant LISTING_FEE_BURN = 5e18;
    uint256 public constant BPS_DENOM = 10_000;

    FuelToken public immutable fuel;
    DirectionTokens public immutable resourceTokens;
    PlanetInfra public immutable infra;
    PlanetNFT public immutable planets;

    struct Order {
        address seller;
        uint256 planetId;
        uint16 resourceId;
        uint256 remainingAmount;
        uint256 pricePerUnitFuel; // WAD
        uint64 expiryBlock;
        uint16 snapshotSellerTaxBps;
        bool active;
    }

    uint256 public nextOrderId = 1;
    mapping(uint256 => Order) public orders;

    error BlacklistedByPlanet(uint256 planetId, address user);
    error OrderInactiveOrExpired(uint256 orderId);
    error BuyerTaxExceedsMax(uint16 currentTaxBps, uint16 maxBuyerTaxBps);
    error InsufficientOrderAmount(uint256 remaining, uint256 requested);
    error UnauthorizedOrderCancel();
    error InvalidOrderParams();

    event OrderPlaced(uint256 indexed orderId, address indexed seller, uint256 indexed planetId, uint16 resourceId, uint256 amount, uint256 pricePerUnit);
    event OrderFilled(uint256 indexed orderId, address indexed buyer, uint256 fillAmount, uint256 totalFuel, uint256 taxPaid);
    event OrderCancelled(uint256 indexed orderId);

    constructor(address _fuel, address _resourceTokens, address _infra, address _planets) {
        fuel = FuelToken(_fuel);
        resourceTokens = DirectionTokens(_resourceTokens);
        infra = PlanetInfra(_infra);
        planets = PlanetNFT(_planets);
    }

    function placeOrder(
        uint256 planetId,
        uint16 resourceId,
        uint256 amount,
        uint256 pricePerUnitFuel,
        uint64 expiryBlock
    ) external returns (uint256 orderId) {
        if (amount == 0 || pricePerUnitFuel == 0 || expiryBlock <= block.number) revert InvalidOrderParams();
        if (infra.isBlacklisted(planetId, msg.sender)) revert BlacklistedByPlanet(planetId, msg.sender);

        // Burn 5 $FUEL listing fee
        fuel.burnFrom(msg.sender, LISTING_FEE_BURN);

        // Escrow resources
        resourceTokens.burn(msg.sender, uint256(resourceId), amount);

        orderId = nextOrderId++;
        orders[orderId] = Order({
            seller: msg.sender,
            planetId: planetId,
            resourceId: resourceId,
            remainingAmount: amount,
            pricePerUnitFuel: pricePerUnitFuel,
            expiryBlock: expiryBlock,
            snapshotSellerTaxBps: infra.planetTaxBps(planetId),
            active: true
        });

        emit OrderPlaced(orderId, msg.sender, planetId, resourceId, amount, pricePerUnitFuel);
    }

    function fillOrder(uint256 orderId, uint256 fillAmount, uint16 maxBuyerTaxBps) external {
        Order storage o = orders[orderId];
        if (!o.active || block.number > o.expiryBlock) revert OrderInactiveOrExpired(orderId);
        if (fillAmount == 0 || fillAmount > o.remainingAmount) {
            revert InsufficientOrderAmount(o.remainingAmount, fillAmount);
        }

        uint16 currentTaxBps = infra.planetTaxBps(o.planetId);
        if (currentTaxBps > maxBuyerTaxBps) {
            revert BuyerTaxExceedsMax(currentTaxBps, maxBuyerTaxBps);
        }

        o.remainingAmount -= fillAmount;
        if (o.remainingAmount == 0) {
            o.active = false;
        }

        uint256 grossFuel = fillAmount * o.pricePerUnitFuel;
        uint256 sellerTax = (grossFuel * o.snapshotSellerTaxBps) / BPS_DENOM;
        uint256 buyerTax = (grossFuel * currentTaxBps) / BPS_DENOM;

        address planetOwner = planets.ownerOf(o.planetId);
        fuel.transferFrom(msg.sender, o.seller, grossFuel - sellerTax);
        if (sellerTax + buyerTax > 0) {
            fuel.transferFrom(msg.sender, planetOwner, sellerTax + buyerTax);
        }

        resourceTokens.mint(msg.sender, uint256(o.resourceId), fillAmount);
        emit OrderFilled(orderId, msg.sender, fillAmount, grossFuel, sellerTax + buyerTax);
    }

    /// @notice Unconditional cancellation: even blacklisted addresses can always cancel & reclaim escrowed cargo.
    function cancelOrder(uint256 orderId) external {
        Order storage o = orders[orderId];
        if (o.seller != msg.sender) revert UnauthorizedOrderCancel();
        if (!o.active) revert OrderInactiveOrExpired(orderId);

        uint256 rem = o.remainingAmount;
        o.remainingAmount = 0;
        o.active = false;
        resourceTokens.mint(msg.sender, uint256(o.resourceId), rem);
        emit OrderCancelled(orderId);
    }
}
