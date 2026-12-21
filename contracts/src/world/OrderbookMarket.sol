// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {FuelToken} from "../core/FuelToken.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetInfra} from "./PlanetInfra.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {CargoLedger} from "../core/CargoLedger.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {PlanetDocking} from "./PlanetDocking.sol";
import {PioneerShipNFT} from "../core/PioneerShipNFT.sol";

/// @title OrderbookMarket
/// @notice Anti-frontrunning escrowed orderbook with dual-track tax engine & unit-weighted daily quota (T-204, T-205).
contract OrderbookMarket {
    uint256 public constant LISTING_FEE_BURN = 5e18;
    uint256 public constant BPS_DENOM = 10_000;
    uint256 public minOrderFillAmount = 5;
    uint256 public constant DEFAULT_BASE_TAX_BPS = 200; // R-08: 2% burned
    uint256 public constant DEFAULT_MAIN_PLANET_TAX_BPS = 7_000; // R-08: 70% burned

    FuelToken public immutable fuel;
    DirectionTokens public immutable resourceTokens;
    PlanetInfra public immutable infra;
    PlanetNFT public immutable planets;
    address public immutable admin;
    CargoLedger public cargoLedger;
    GameConfig public gameConfig;
    PlanetDocking public planetDocking;
    PioneerShipNFT public pioneerShip;
    uint256 public mainPlanetId = 1;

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
        bool isBoundOrder;
    }

    uint256 public nextOrderId = 1;
    mapping(uint256 => Order) public orders;

    error BlacklistedByPlanet(uint256 planetId, address user);
    error PlanetNotPublic(uint256 planetId);
    error OrderInactiveOrExpired(uint256 orderId);
    error OrderNotExpiredYet(uint256 orderId, uint64 expiryBlock);
    error BuyerTaxExceedsMax(uint16 currentTaxBps, uint16 maxBuyerTaxBps);
    error InsufficientOrderAmount(uint256 remaining, uint256 requested);
    error OrderAmountBelowMin(uint256 amount, uint256 minAmount);
    error UnauthorizedOrderCancel();
    error CargoLedgerNotConfigured();
    error InvalidOrderParams();
    error BoundAssetForbiddenForOrder(address user, uint16 assetId);
    error BoundAssetForbiddenForPayment(address buyer, uint16 assetId);
    error MainPlanetTradeDisabled();
    error PartyNotDockedAtMainPlanet(address party, uint256 mainPlanetId);

    event OrderPlaced(uint256 indexed orderId, address indexed seller, uint256 indexed planetId, uint16 resourceId, uint256 amount, uint256 pricePerUnit);
    event OrderFilled(uint256 indexed orderId, address indexed buyer, uint256 fillAmount, uint256 totalFuel, uint256 taxPaid);
    event OrderCancelled(uint256 indexed orderId);
    event OrderPruned(uint256 indexed orderId, address indexed seller, uint256 refundedAmount, address indexed pruner);
    event OrderTaxBurned(uint256 indexed orderId, uint256 fuelBurned, uint256 resourceBurned, bool isBoundOrder);
    event OrderSettledTaxes(
        uint256 indexed orderId,
        address indexed seller,
        address indexed buyer,
        uint256 planetId,
        uint16 resourceId,
        uint256 grossAmount,
        uint256 netDeliveredAmount,
        uint256 grossFuel,
        uint256 baseTaxBurn,
        uint256 planetTax,
        uint256 mainPlanetHighTaxBurn,
        bool isBoundOrder
    );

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

    function setGameConfig(address _gameConfig) external {
        require(msg.sender == admin, "only admin");
        gameConfig = GameConfig(_gameConfig);
    }

    function setMainPlanetId(uint256 _mainPlanetId) external {
        require(msg.sender == admin, "only admin");
        require(_mainPlanetId == 1, "invalid mainPlanetId");
        mainPlanetId = _mainPlanetId;
    }

    function setPlanetDocking(address _planetDocking) external {
        require(msg.sender == admin, "only admin");
        planetDocking = PlanetDocking(_planetDocking);
    }

    function setPioneerShip(address _pioneerShip) external {
        require(msg.sender == admin, "only admin");
        pioneerShip = PioneerShipNFT(_pioneerShip);
    }

    function placeOrder(
        uint256 planetId,
        uint16 resourceId,
        uint256 amount,
        uint256 pricePerUnitFuel,
        uint64 expiryBlock
    ) external returns (uint256 orderId) {
        if (amount < minOrderFillAmount) revert OrderAmountBelowMin(amount, minOrderFillAmount);
        if (amount == 0 || pricePerUnitFuel == 0 || expiryBlock <= block.number) revert InvalidOrderParams();
        if (infra.isBlacklisted(planetId, msg.sender)) revert BlacklistedByPlanet(planetId, msg.sender);
        if (!infra.isPlanetCoordsPublic(planetId)) revert PlanetNotPublic(planetId);

        uint256 unitW = infra.getUnitWeight(resourceId);
        (, uint256 placedDay) = infra.consumeDailyQuota(planetId, msg.sender, resourceId, amount);

        // R-08 Req 6: Listing fee can be paid with bound FUEL (bound-first).
        if (address(cargoLedger) != address(0)) {
            cargoLedger.consumeAssetBoundFirst(msg.sender, 0, LISTING_FEE_BURN);
        } else {
            fuel.burnFrom(msg.sender, LISTING_FEE_BURN);
        }

        // S-08 #5: Bound assets may be listed ONLY at main planet when mainPlanetTradeEnabled is true
        //          AND seller's staked/active fleet is physically docked at main planet in PlanetDocking.
        // S-20: bound orderbook 70% conversion channel permanently disabled; only tradable ERC-1155 may be listed.
        bool isBoundOrder = false;
        if (resourceTokens.balanceOf(msg.sender, uint256(resourceId)) >= amount) {
            resourceTokens.burn(msg.sender, uint256(resourceId), amount);
        } else if (address(cargoLedger) != address(0) && cargoLedger.getBoundBalance(msg.sender, resourceId) > 0) {
            revert BoundAssetForbiddenForOrder(msg.sender, resourceId);
        } else {
            resourceTokens.burn(msg.sender, uint256(resourceId), amount);
        }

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
            active: true,
            isBoundOrder: isBoundOrder
        });

        emit OrderPlaced(orderId, msg.sender, planetId, resourceId, amount, pricePerUnitFuel);
    }

    function fillOrder(uint256 orderId, uint256 fillAmount, uint16 maxBuyerTaxBps) external {
        Order storage o = orders[orderId];
        if (!o.active || block.number > o.expiryBlock) revert OrderInactiveOrExpired(orderId);
        if (infra.isBlacklisted(o.planetId, msg.sender)) revert BlacklistedByPlanet(o.planetId, msg.sender);
        if (!infra.isPlanetCoordsPublic(o.planetId)) revert PlanetNotPublic(o.planetId);
        if (fillAmount < minOrderFillAmount) revert OrderAmountBelowMin(fillAmount, minOrderFillAmount);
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

        _settleFill(orderId, o, fillAmount, currentTaxBps);
    }

    struct FillReceipt {
        uint256 orderId;
        uint256 fillAmount;
        uint256 deliveredAmount;
        uint256 grossFuel;
        uint256 baseTaxBurn;
        uint256 sellerTax;
        uint256 buyerTax;
        uint256 mainPlanetAssetTaxBurn;
    }

    function _settleFill(uint256 orderId, Order storage o, uint256 fillAmount, uint16 currentTaxBps) internal {
        FillReceipt memory r;
        r.orderId = orderId;
        r.fillAmount = fillAmount;
        r.deliveredAmount = fillAmount;

        if (o.isBoundOrder) {
            if (!_isMainPlanetTradeEnabled()) revert MainPlanetTradeDisabled();
            _requireDockedAtMainPlanet(o.seller);
            _requireDockedAtMainPlanet(msg.sender);

            // S-08 #5 / S-15c: Ceil-rounded 70% high tax burned on GOODS quantity only (anti-dust)
            uint256 mainBps = _mainPlanetTradeTaxBps();
            r.mainPlanetAssetTaxBurn = mainBps > 0 ? (fillAmount * mainBps + BPS_DENOM - 1) / BPS_DENOM : 0;
            r.deliveredAmount = fillAmount > r.mainPlanetAssetTaxBurn ? fillAmount - r.mainPlanetAssetTaxBurn : 0;
        }

        // S-08 #4 & #5 / S-15c: Ceil-rounded market base tax & planet taxes to block dust-split zero-tax arbitrage
        r.grossFuel = r.deliveredAmount * o.pricePerUnitFuel;
        uint256 baseBps = _marketBaseTaxBps();
        r.baseTaxBurn = (r.grossFuel > 0 && baseBps > 0) ? (r.grossFuel * baseBps + BPS_DENOM - 1) / BPS_DENOM : 0;
        r.sellerTax = (r.grossFuel > 0 && o.snapshotSellerTaxBps > 0)
            ? (r.grossFuel * o.snapshotSellerTaxBps + BPS_DENOM - 1) / BPS_DENOM
            : 0;
        r.buyerTax = (r.grossFuel > 0 && currentTaxBps > 0)
            ? (r.grossFuel * currentTaxBps + BPS_DENOM - 1) / BPS_DENOM
            : 0;

        if (
            fuel.balanceOf(msg.sender) < r.grossFuel + r.buyerTax && address(cargoLedger) != address(0)
                && cargoLedger.getBoundBalance(msg.sender, 0) > 0
        ) {
            revert BoundAssetForbiddenForPayment(msg.sender, 0);
        }

        if (r.baseTaxBurn > 0) {
            fuel.burnFrom(msg.sender, r.baseTaxBurn);
        }
        // S-16 Tri-split conservation under ceil rounding: baseTaxBurn + sellerTax + sellerNetFuel == grossFuel
        if (r.baseTaxBurn > r.grossFuel) r.baseTaxBurn = r.grossFuel;
        if (r.baseTaxBurn + r.sellerTax > r.grossFuel) {
            r.sellerTax = r.grossFuel - r.baseTaxBurn;
        }
        uint256 sellerNetFuel = r.grossFuel - r.baseTaxBurn - r.sellerTax;
        if (sellerNetFuel > 0) {
            fuel.transferFrom(msg.sender, o.seller, sellerNetFuel);
        }
        uint256 planetTax = r.sellerTax + r.buyerTax;
        if (planetTax > 0) {
            address pOwner = planets.ownerOf(o.planetId);
            if (planets.isBoundPlanet(o.planetId)) {
                if (address(cargoLedger) == address(0)) revert CargoLedgerNotConfigured();
                fuel.burnFrom(msg.sender, planetTax);
                cargoLedger.creditBound(pOwner, 0, planetTax);
            } else {
                fuel.transferFrom(msg.sender, pOwner, planetTax);
            }
        }
        if (r.deliveredAmount > 0) {
            resourceTokens.mint(msg.sender, uint256(o.resourceId), r.deliveredAmount);
        }

        _emitFillEvents(o, r, planetTax);
    }

    function _emitFillEvents(Order storage o, FillReceipt memory r, uint256 planetTax) internal {
        emit OrderTaxBurned(r.orderId, r.baseTaxBurn, r.mainPlanetAssetTaxBurn, o.isBoundOrder);
        emit OrderSettledTaxes(
            r.orderId,
            o.seller,
            msg.sender,
            o.planetId,
            o.resourceId,
            r.fillAmount,
            r.deliveredAmount,
            r.grossFuel,
            r.baseTaxBurn,
            planetTax,
            r.mainPlanetAssetTaxBurn,
            o.isBoundOrder
        );
        emit OrderFilled(r.orderId, msg.sender, r.deliveredAmount, r.grossFuel, r.baseTaxBurn + planetTax);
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

        if (o.isBoundOrder && address(cargoLedger) != address(0)) {
            cargoLedger.creditBound(msg.sender, o.resourceId, rem);
        } else {
            resourceTokens.mint(msg.sender, uint256(o.resourceId), rem);
        }
        emit OrderCancelled(orderId);
    }

    /// @notice S-16 Zombie Listing Cleanup (廢棄單退回): permissionlessly closes an expired order with zero resurrection path
    ///         and refunds remaining escrowed cargo back to `o.seller`.
    function pruneExpiredOrder(uint256 orderId) external {
        Order storage o = orders[orderId];
        if (!o.active) revert OrderInactiveOrExpired(orderId);
        if (block.number <= o.expiryBlock) revert OrderNotExpiredYet(orderId, o.expiryBlock);

        uint256 rem = o.remainingAmount;
        o.remainingAmount = 0;
        o.active = false;

        if (rem > 0) {
            if (o.isBoundOrder && address(cargoLedger) != address(0)) {
                cargoLedger.creditBound(o.seller, o.resourceId, rem);
            } else {
                resourceTokens.mint(o.seller, uint256(o.resourceId), rem);
            }
        }
        emit OrderPruned(orderId, o.seller, rem, msg.sender);
    }

    /// @notice S-12f: Quotes regional outer-planet orderbook tax vs main-planet high tax.
    ///         Outer-planet regional orderbooks avoid the 70% main-planet high tax completely.
    function quoteRegionalOrderTax(uint256 planetId, bool isBoundOrder)
        external
        view
        returns (
            uint256 baseTaxBps,
            uint256 planetTaxBps,
            uint256 mainPlanetHighTaxBps,
            bool avoidsMainPlanetHighTax
        )
    {
        baseTaxBps = _marketBaseTaxBps();
        planetTaxBps = infra.planetTaxBps(planetId);
        if (planetId == mainPlanetId && isBoundOrder && _isMainPlanetTradeEnabled()) {
            mainPlanetHighTaxBps = _mainPlanetTradeTaxBps();
            avoidsMainPlanetHighTax = false;
        } else {
            mainPlanetHighTaxBps = 0;
            avoidsMainPlanetHighTax = planetId != mainPlanetId;
        }
    }

    function _marketBaseTaxBps() internal view returns (uint256) {
        return address(gameConfig) != address(0) ? gameConfig.marketBaseTaxBps() : DEFAULT_BASE_TAX_BPS;
    }

    function _mainPlanetTradeTaxBps() internal view returns (uint256) {
        return address(gameConfig) != address(0) ? gameConfig.mainPlanetTradeTaxBps() : DEFAULT_MAIN_PLANET_TAX_BPS;
    }

    function _isMainPlanetTradeEnabled() internal view returns (bool) {
        return address(gameConfig) != address(0) ? gameConfig.mainPlanetTradeEnabled() : true;
    }

    function _requireDockedAtMainPlanet(address party) internal view {
        if (address(planetDocking) == address(0)) {
            revert PartyNotDockedAtMainPlanet(party, mainPlanetId);
        }
        if (address(pioneerShip) != address(0)) {
            uint256 pioneerFleet = pioneerShip.pioneerFleetOf(party);
            if (pioneerFleet != 0) {
                if (!planetDocking.isDockedAt(pioneerFleet, mainPlanetId)) {
                    revert PartyNotDockedAtMainPlanet(party, mainPlanetId);
                }
                return;
            }
        }
        if (!planetDocking.hasDockedFleetAt(party, mainPlanetId)) {
            revert PartyNotDockedAtMainPlanet(party, mainPlanetId);
        }
    }
}
