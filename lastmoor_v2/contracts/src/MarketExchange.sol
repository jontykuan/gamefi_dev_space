// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IWorldCore, IFleetRegistry, IPlanetManager, LastmoorKeys} from "./interfaces/ILastmoorV2.sol";

/// @title MarketExchange
/// @notice Dual-track trading (zero trade-specific ZK circuits):
///         1) Harmless Sector Market matching `sectorId` (or Manhattan <= 1 via COMM relay) with dynamic trade tax.
///         2) High-risk Deep-Space P2P Stall disclosing plaintext `(x,y,z)` and locking maker to `P2P_LOCKED`.
contract MarketExchange {
    struct SectorOrder {
        address maker;
        uint256 makerFleetId;
        uint64 sectorId;
        uint256 sellResourceId;
        uint256 sellAmount;
        uint256 buyResourceId;
        uint256 buyAmount;
        bool open;
    }

    struct DeepSpaceOrder {
        address maker;
        uint256 makerFleetId;
        bytes32 makerCoordHash;
        uint32[3] plaintextCoords; // Disclosed publicly on-chain when stalling in deep space
        uint256 sellResourceId;
        uint256 sellAmount;
        uint256 buyResourceId;
        uint256 buyAmount;
        bool open;
    }

    IWorldCore public immutable worldCore;

    uint16 public baseTradeTaxBps = 200; // 2% base
    uint16 public maxTradeTaxBps = 1000; // 10% dynamic cap
    mapping(uint64 => uint32) public hourlyTradeCount; // key: gameTime() / 3600

    uint256 public nextSectorOrderId = 1;
    uint256 public nextDeepSpaceOrderId = 1;
    mapping(uint256 => SectorOrder) public sectorOrders;
    mapping(uint256 => DeepSpaceOrder) public deepSpaceOrders;

    error GamePaused();
    error NotFleetOwner();
    error NotOrderMaker();
    error OrderNotOpen();
    error InvalidAmount();
    error SectorOutOfRange();
    error FleetCannotCreateP2P();
    error DeepSpaceP2PForbiddenInMainSector();
    error CoordHashMismatch();

    event SectorOrderCreated(
        uint256 indexed orderId,
        address indexed maker,
        uint64 indexed sectorId,
        uint256 sellResourceId,
        uint256 sellAmount,
        uint256 buyResourceId,
        uint256 buyAmount
    );
    event SectorOrderFilled(uint256 indexed orderId, address indexed taker, uint16 appliedTaxBps);
    event SectorOrderCancelled(uint256 indexed orderId);

    event DeepSpaceOrderCreated(
        uint256 indexed orderId,
        address indexed maker,
        uint256 indexed makerFleetId,
        uint32[3] plaintextCoords,
        bytes32 coordHash
    );
    event DeepSpaceOrderCancelled(uint256 indexed orderId, uint256 indexed makerFleetId);
    event DeepSpaceOrderFilled(uint256 indexed orderId, uint256 indexed makerFleetId, uint256 indexed takerFleetId);

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
    }

    // ─── Track 1: Sector Market ───

    function createSectorOrder(
        uint256 makerFleetId,
        uint256 sellResourceId,
        uint256 sellAmount,
        uint256 buyResourceId,
        uint256 buyAmount
    ) external whenNotPaused returns (uint256 orderId) {
        if (sellAmount == 0 || buyAmount == 0) revert InvalidAmount();
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(makerFleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();

        orderId = nextSectorOrderId++;
        sectorOrders[orderId] = SectorOrder({
            maker: msg.sender,
            makerFleetId: makerFleetId,
            sectorId: f.sectorId,
            sellResourceId: sellResourceId,
            sellAmount: sellAmount,
            buyResourceId: buyResourceId,
            buyAmount: buyAmount,
            open: true
        });
        fleets.touchActivity(makerFleetId);
        emit SectorOrderCreated(orderId, msg.sender, f.sectorId, sellResourceId, sellAmount, buyResourceId, buyAmount);
    }

    function fillSectorOrder(uint256 orderId, uint256 takerFleetId) external whenNotPaused returns (uint16 appliedTaxBps) {
        SectorOrder storage o = sectorOrders[orderId];
        if (!o.open) revert OrderNotOpen();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory taker = fleets.getFleet(takerFleetId);
        if (taker.owner != msg.sender) revert NotFleetOwner();

        if (taker.sectorId != o.sectorId) {
            bool relayed = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER))
                .hasAdjacentCommRelay(o.sectorId, taker.sectorId);
            if (!relayed) revert SectorOutOfRange();
        }

        uint64 hourBucket = worldCore.gameTime() / 3600;
        uint32 density = hourlyTradeCount[hourBucket];
        hourlyTradeCount[hourBucket] = density + 1;
        appliedTaxBps = currentDynamicTaxBps(density);

        o.open = false;
        fleets.touchActivity(takerFleetId);
        emit SectorOrderFilled(orderId, msg.sender, appliedTaxBps);
    }

    function cancelSectorOrder(uint256 orderId) external whenNotPaused {
        SectorOrder storage o = sectorOrders[orderId];
        if (!o.open) revert OrderNotOpen();
        if (o.maker != msg.sender) revert NotOrderMaker();
        o.open = false;
        emit SectorOrderCancelled(orderId);
    }

    // ─── Track 2: Deep-Space P2P Stall ───

    /// @notice Opens a deep-space P2P stall, publicly disclosing `(x,y,z)` and locking the maker to `P2P_LOCKED`.
    function createDeepSpaceOrder(
        uint256 fleetId,
        uint32[3] calldata plaintextCoords,
        uint256 sellResourceId,
        uint256 sellAmount,
        uint256 buyResourceId,
        uint256 buyAmount
    ) external whenNotPaused returns (uint256 orderId) {
        if (sellAmount == 0 || buyAmount == 0) revert InvalidAmount();
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.sectorId == LastmoorKeys.MAIN_SECTOR_ID) revert DeepSpaceP2PForbiddenInMainSector();
        if (f.status != LastmoorKeys.STATUS_ACTIVE && f.status != LastmoorKeys.STATUS_DISABLED) {
            revert FleetCannotCreateP2P();
        }

        // Lock maker fleet in place (cannot initiateMove until order is filled or cancelled)
        fleets.setFleetStatus(fleetId, LastmoorKeys.STATUS_P2P_LOCKED);

        orderId = nextDeepSpaceOrderId++;
        deepSpaceOrders[orderId] = DeepSpaceOrder({
            maker: msg.sender,
            makerFleetId: fleetId,
            makerCoordHash: f.coordHash,
            plaintextCoords: plaintextCoords,
            sellResourceId: sellResourceId,
            sellAmount: sellAmount,
            buyResourceId: buyResourceId,
            buyAmount: buyAmount,
            open: true
        });

        emit DeepSpaceOrderCreated(orderId, msg.sender, fleetId, plaintextCoords, f.coordHash);
    }

    /// @notice Cancels an open deep-space stall and unlocks the maker fleet back to ACTIVE.
    function cancelDeepSpaceOrder(uint256 orderId) external whenNotPaused {
        DeepSpaceOrder storage o = deepSpaceOrders[orderId];
        if (!o.open) revert OrderNotOpen();
        if (o.maker != msg.sender) revert NotOrderMaker();

        o.open = false;
        IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY))
            .setFleetStatus(o.makerFleetId, LastmoorKeys.STATUS_ACTIVE);
        emit DeepSpaceOrderCancelled(orderId, o.makerFleetId);
    }

    /// @notice Fills a deep-space P2P stall after verifying `taker.coordHash == maker.coordHash`.
    function fillDeepSpaceOrder(uint256 orderId, uint256 takerFleetId) external whenNotPaused {
        DeepSpaceOrder storage o = deepSpaceOrders[orderId];
        if (!o.open) revert OrderNotOpen();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory taker = fleets.getFleet(takerFleetId);
        if (taker.owner != msg.sender) revert NotFleetOwner();
        if (taker.coordHash != o.makerCoordHash) revert CoordHashMismatch();

        o.open = false;
        fleets.setFleetStatus(o.makerFleetId, LastmoorKeys.STATUS_ACTIVE);
        fleets.touchActivity(takerFleetId);
        emit DeepSpaceOrderFilled(orderId, o.makerFleetId, takerFleetId);
    }

    function currentDynamicTaxBps(uint32 hourlyDensity) public view returns (uint16) {
        uint256 extra = uint256(hourlyDensity) * 10; // +0.1% per trade in the same hour
        uint256 total = uint256(baseTradeTaxBps) + extra;
        return total > maxTradeTaxBps ? maxTradeTaxBps : uint16(total);
    }
}
