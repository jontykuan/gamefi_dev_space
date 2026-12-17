// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {FuelToken} from "../core/FuelToken.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetInfra} from "./PlanetInfra.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {CargoLedger} from "../core/CargoLedger.sol";

/// @title OrderbookMarket
/// @notice Anti-frontrunning escrowed orderbook with dual-track tax engine & unit-weighted daily quota (T-204, T-205).
contract OrderbookMarket {
    uint256 public constant LISTING_FEE_BURN = 5e18;
    uint256 public constant BPS_DENOM = 10_000;

    FuelToken public immutable fuel;
    DirectionTokens public immutable resourceTokens;
    PlanetInfra public immutable infra;
    PlanetNFT public immutable planets;
    address public immutable admin;
    CargoLedger public cargoLedger;

    struct Order {
        address seller;
        uint256 planetId;
        uint16 resourceId;
        uint256 remainingAmount;
        uint256 pricePerUnitFuel; // WAD
        uint64 expiryBlock;
        uint16 snapshotSellerTaxBps;
        uint256 placedDay;
        uint256 unitWeight;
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
    error BoundAssetForbiddenForOrder(address user, uint16 assetId);

    event OrderPlaced(uint256 indexed orderId, address indexed seller, uint256 indexed planetId, uint16 resourceId, uint256 amount, uint256 pricePerUnit);
    event OrderFilled(uint256 indexed orderId, address indexed buyer, uint256 fillAmount, uint256 totalFuel, uint256 taxPaid);
    event OrderCancelled(uint256 indexed orderId);

    constructor(address _fuel, address _resourceTokens, address _infra, address _planets) {
        fuel = FuelToken(_fuel);
        resourceTokens = DirectionTokens(_resourceTokens);
        infra = PlanetInfra(_infra);
        planets = PlanetNFT(_planets);
        admin = msg.sender;
    }

    function setCargoLedger(address _cargoLedger) external {
        require(msg.sender == admin, "only admin");
        cargoLedger = CargoLedger(_cargoLedger);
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

        uint256 unitW = infra.getUnitWeight(resourceId);
        (, uint256 placedDay) = infra.consumeDailyQuota(planetId, msg.sender, resourceId, amount);

        if (address(cargoLedger) != address(0)) {
            if (fuel.balanceOf(msg.sender) < LISTING_FEE_BURN && cargoLedger.getBoundBalance(msg.sender, 0) > 0) {
                revert BoundAssetForbiddenForOrder(msg.sender, 0);
            }
            if (
                resourceTokens.balanceOf(msg.sender, uint256(resourceId)) < amount
                    && cargoLedger.getBoundBalance(msg.sender, resourceId) > 0
            ) {
                revert BoundAssetForbiddenForOrder(msg.sender, resourceId);
            }
        }
        fuel.burnFrom(msg.sender, LISTING_FEE_BURN);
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
            placedDay: placedDay,
            unitWeight: unitW,
            active: true
        });

        emit OrderPlaced(orderId, msg.sender, planetId, resourceId, amount, pricePerUnitFuel);
    }

    function fillOrder(uint256 orderId, uint256 fillAmount, uint16 maxBuyerTaxBps) external {
        Order storage o = orders[orderId];
        if (!o.active || block.number > o.expiryBlock) revert OrderInactiveOrExpired(orderId);
        if (infra.isBlacklisted(o.planetId, msg.sender)) revert BlacklistedByPlanet(o.planetId, msg.sender);
        if (fillAmount == 0 || fillAmount > o.remainingAmount) {
            revert InsufficientOrderAmount(o.remainingAmount, fillAmount);
        }

        uint16 currentTaxBps = infra.planetTaxBps(o.planetId);
        if (currentTaxBps > maxBuyerTaxBps) {
            revert BuyerTaxExceedsMax(currentTaxBps, maxBuyerTaxBps);
        }

        infra.consumeDailyQuota(o.planetId, msg.sender, o.resourceId, fillAmount);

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

    /// @notice Unconditional cancellation: refunds escrowed cargo and same-day unused daily quota.
    function cancelOrder(uint256 orderId) external {
        Order storage o = orders[orderId];
        if (o.seller != msg.sender) revert UnauthorizedOrderCancel();
        if (!o.active) revert OrderInactiveOrExpired(orderId);

        uint256 rem = o.remainingAmount;
        o.remainingAmount = 0;
        o.active = false;

        if (block.timestamp / 1 days == o.placedDay) {
            infra.refundDailyQuota(o.planetId, msg.sender, o.placedDay, rem * o.unitWeight);
        }

        resourceTokens.mint(msg.sender, uint256(o.resourceId), rem);
        emit OrderCancelled(orderId);
    }
}
