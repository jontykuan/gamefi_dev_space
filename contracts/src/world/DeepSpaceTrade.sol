// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {CargoLedger} from "../core/CargoLedger.sol";

/// @title DeepSpaceTrade
/// @notice Live same-sector P2P cargo trading & fake-trade signaling (G-06b, PRD v5.7.2).
///         - Both fleets MUST be non-InTransit and share the exact same live Storage `sectorId` at settlement.
///         - Fake trade burns `GameConfig.fakeTradeCost` (default 10 FUEL), sets `isFakeTrader[msg.sender] = true`,
///           and emits `FakeTradeExecuted`.
contract DeepSpaceTrade is Ownable {
    struct TradeOffer {
        address seller;
        address buyer;
        uint256 sellerFleetId;
        uint256 buyerFleetId;
        uint16 resourceId;
        uint256 amount;
        uint256 fuelPrice;
        uint64 expiryTimestamp;
        bool active;
    }

    IFleetState public immutable fleetState;
    ICargoLedger public immutable cargoLedger;
    FuelToken public immutable fuel;
    GameConfig public immutable gameConfig;

    uint256 public nextOfferId = 1;
    /// @notice S-09c: Main Planet sector (default 0) forbids deep-space P2P trades.
    uint32 public mainPlanetSectorId = 0;
    mapping(uint256 => TradeOffer) public offers;
    mapping(address => bool) public isFakeTrader;
    mapping(address => uint256) public fakeTradeCount;

    error UnauthorizedFleetOwner(uint256 fleetId);
    error InvalidTradeParams();
    error OfferNotActiveOrExpired(uint256 offerId);
    error FleetInTransitCannotTrade(uint256 fleetId);
    error FleetStateCannotTrade(uint256 fleetId, IFleetState.FleetState currentState);
    error SectorMismatchForTrade(uint32 sellerSector, uint32 buyerSector);
    error CargoLockedForTrade(uint256 fleetId);
    error BoundAssetForbiddenForFakeTrade(address trader);
    error DeepSpaceTradeForbiddenInMainSector(uint32 sectorId);

    event DeepSpaceOfferCreated(
        uint256 indexed offerId,
        uint256 indexed sellerFleetId,
        uint256 indexed buyerFleetId,
        uint32 sectorId,
        uint16 resourceId,
        uint256 amount,
        uint256 fuelPrice
    );
    event DeepSpaceTradeSettled(
        uint256 indexed offerId,
        uint256 indexed sellerFleetId,
        uint256 indexed buyerFleetId,
        uint32 sectorId,
        uint16 resourceId,
        uint256 amount,
        uint256 fuelPrice
    );
    event DeepSpaceOfferCancelled(uint256 indexed offerId);
    event FakeTradeExecuted(address indexed trader, uint256 indexed fleetId, uint32 indexed sectorId, uint256 fuelCost);

    function setMainPlanetSectorId(uint32 _sectorId) external onlyOwner {
        mainPlanetSectorId = _sectorId;
    }

    constructor(address _fleetState, address _cargoLedger, address _fuel, address _gameConfig) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        cargoLedger = ICargoLedger(_cargoLedger);
        fuel = FuelToken(_fuel);
        gameConfig = GameConfig(_gameConfig);
    }

    function createTradeOffer(
        uint256 sellerFleetId,
        uint256 buyerFleetId,
        uint16 resourceId,
        uint256 amount,
        uint256 fuelPrice,
        uint64 expiryTimestamp
    ) external returns (uint256 offerId) {
        if (sellerFleetId == buyerFleetId || amount == 0 || expiryTimestamp <= block.timestamp) {
            revert InvalidTradeParams();
        }
        IFleetState.FleetInfo memory sInfo = fleetState.getFleetInfo(sellerFleetId);
        if (sInfo.owner != msg.sender) revert UnauthorizedFleetOwner(sellerFleetId);

        if (cargoLedger.isLootLocked(sellerFleetId)) revert CargoLockedForTrade(sellerFleetId);

        IFleetState.FleetInfo memory bInfo = fleetState.getFleetInfo(buyerFleetId);
        _requireTradableSameSector(sellerFleetId, sInfo, buyerFleetId, bInfo);

        offerId = nextOfferId++;
        offers[offerId] = TradeOffer({
            seller: msg.sender,
            buyer: bInfo.owner,
            sellerFleetId: sellerFleetId,
            buyerFleetId: buyerFleetId,
            resourceId: resourceId,
            amount: amount,
            fuelPrice: fuelPrice,
            expiryTimestamp: expiryTimestamp,
            active: true
        });

        emit DeepSpaceOfferCreated(offerId, sellerFleetId, buyerFleetId, sInfo.sectorId, resourceId, amount, fuelPrice);
    }

    /// @notice Settles a deep-space trade after re-verifying live Storage `sectorId` and non-InTransit state for both fleets.
    function settleTradeOffer(uint256 offerId) external {
        TradeOffer storage o = offers[offerId];
        if (!o.active || block.timestamp > o.expiryTimestamp) revert OfferNotActiveOrExpired(offerId);

        IFleetState.FleetInfo memory sInfo = fleetState.getFleetInfo(o.sellerFleetId);
        IFleetState.FleetInfo memory bInfo = fleetState.getFleetInfo(o.buyerFleetId);
        if (bInfo.owner != msg.sender) revert UnauthorizedFleetOwner(o.buyerFleetId);

        // Live Storage check (never stale cache): both non-InTransit and exact same sectorId
        _requireTradableSameSector(o.sellerFleetId, sInfo, o.buyerFleetId, bInfo);

        if (cargoLedger.isLootLocked(o.sellerFleetId)) revert CargoLockedForTrade(o.sellerFleetId);
        if (cargoLedger.isLootLocked(o.buyerFleetId)) revert CargoLockedForTrade(o.buyerFleetId);

        o.active = false;

        if (o.fuelPrice > 0) {
            fuel.transferFrom(msg.sender, o.seller, o.fuelPrice);
        }
        cargoLedger.debitFleetCargoForCombat(o.sellerFleetId, o.resourceId, o.amount);
        cargoLedger.creditFleetCargo(o.buyerFleetId, o.resourceId, o.amount);

        fleetState.touchAction(o.sellerFleetId);
        fleetState.touchAction(o.buyerFleetId);

        emit DeepSpaceTradeSettled(
            offerId, o.sellerFleetId, o.buyerFleetId, sInfo.sectorId, o.resourceId, o.amount, o.fuelPrice
        );
    }

    function cancelTradeOffer(uint256 offerId) external {
        TradeOffer storage o = offers[offerId];
        if (!o.active) revert OfferNotActiveOrExpired(offerId);
        if (o.seller != msg.sender) revert UnauthorizedFleetOwner(o.sellerFleetId);
        o.active = false;
        emit DeepSpaceOfferCancelled(offerId);
    }

    /// @notice Executes a public fake-trade signal: burns `GameConfig.fakeTradeCost` (10 FUEL),
    ///         marks `isFakeTrader[msg.sender] = true`, and emits `FakeTradeExecuted`.
    function executeFakeTrade(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        _requireTradableState(fleetId, info.state);

        uint256 cost = gameConfig.getConfig().fakeTradeCost;
        if (cost > 0) {
            if (
                fuel.balanceOf(msg.sender) < cost
                    && CargoLedger(address(cargoLedger)).getBoundBalance(msg.sender, 0) > 0
            ) {
                revert BoundAssetForbiddenForFakeTrade(msg.sender);
            }
            fuel.burnFrom(msg.sender, cost);
        }

        isFakeTrader[msg.sender] = true;
        fakeTradeCount[msg.sender] += 1;
        fleetState.touchAction(fleetId);

        emit FakeTradeExecuted(msg.sender, fleetId, info.sectorId, cost);
    }

    function _requireTradableSameSector(
        uint256 sellerFleetId,
        IFleetState.FleetInfo memory sInfo,
        uint256 buyerFleetId,
        IFleetState.FleetInfo memory bInfo
    ) internal view {
        _requireTradableState(sellerFleetId, sInfo.state);
        _requireTradableState(buyerFleetId, bInfo.state);
        if (sInfo.sectorId != bInfo.sectorId) {
            revert SectorMismatchForTrade(sInfo.sectorId, bInfo.sectorId);
        }
        if (sInfo.sectorId == mainPlanetSectorId) {
            revert DeepSpaceTradeForbiddenInMainSector(sInfo.sectorId);
        }
    }

    function _requireTradableState(uint256 fleetId, IFleetState.FleetState state) internal pure {
        if (state == IFleetState.FleetState.InTransit) {
            revert FleetInTransitCannotTrade(fleetId);
        }
        if (
            state == IFleetState.FleetState.CombatLocked || state == IFleetState.FleetState.InBattle
                || state == IFleetState.FleetState.Derelict
        ) {
            revert FleetStateCannotTrade(fleetId, state);
        }
    }
}
