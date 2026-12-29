// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC1155Holder} from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";
import {
    IWorldCore,
    IResourceVault,
    IFleetRegistry,
    IPlanetManager,
    ICombatRadar,
    LastmoorKeys,
    IPoseidon2Hasher
} from "./interfaces/ILastmoorV2.sol";

/// @title MarketExchange
/// @notice Hardened v2.3.1 Dual-track atomic trading:
///         1) Sector Market: docked-only, pair-deduped & min-volume gated dynamic tax (anti-wash griefing).
///         2) Deep-Space P2P Stall: non-planet coordToSector verified + 100 bps ceil protocol burn tax.
contract MarketExchange is ERC1155Holder {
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
        uint32[3] plaintextCoords;
        uint256 sellResourceId;
        uint256 sellAmount;
        uint256 buyResourceId;
        uint256 buyAmount;
        uint8 previousStatus;
        bool open;
    }

    IWorldCore public immutable worldCore;

    uint16 public baseTradeTaxBps = 200;
    uint16 public maxTradeTaxBps = 1000;
    uint16 public constant DEEP_SPACE_TAX_BPS = 100;
    uint256 public constant MIN_DENSITY_VOLUME = 250e18;
    uint32 public constant MAX_HOURLY_DENSITY_BUMP = 5;

    mapping(uint64 => mapping(uint64 => uint32)) public hourlyTradeCount;
    mapping(uint64 => mapping(uint64 => mapping(bytes32 => bool))) public pairCountedInHour;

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
    error FleetSpatiallyLocked();
    error DeepSpaceP2PForbiddenInMainSector();
    error CoordHashMismatch();
    error SelfTradeForbidden();
    error MustBeDockedAtPlanet();
    error CannotP2POnPlanetCoord();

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

    function createSectorOrder(
        uint256 makerFleetId,
        uint256 sellResourceId,
        uint256 sellAmount,
        uint256 buyResourceId,
        uint256 buyAmount
    ) external whenNotPaused returns (uint256 orderId) {
        if (sellAmount == 0 || buyAmount == 0 || sellResourceId == buyResourceId) revert InvalidAmount();
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(makerFleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status != LastmoorKeys.STATUS_DOCKED) revert MustBeDockedAtPlanet();

        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).transferResource(msg.sender, address(this), sellResourceId, sellAmount);
        }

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

    function fillSectorOrder(uint256 orderId, uint256 takerFleetId)
        external
        whenNotPaused
        returns (uint16 appliedTaxBps)
    {
        SectorOrder storage o = sectorOrders[orderId];
        if (!o.open) revert OrderNotOpen();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory taker = fleets.getFleet(takerFleetId);
        if (taker.owner != msg.sender) revert NotFleetOwner();
        if (o.maker == msg.sender) revert SelfTradeForbidden();
        if (taker.status != LastmoorKeys.STATUS_DOCKED) revert MustBeDockedAtPlanet();

        IFleetRegistry.Fleet memory makerFleet = fleets.getFleet(o.makerFleetId);
        if (makerFleet.status != LastmoorKeys.STATUS_DOCKED || makerFleet.sectorId != o.sectorId) {
            revert MustBeDockedAtPlanet();
        }

        if (taker.sectorId != o.sectorId) {
            bool relayed = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER))
                .hasAdjacentCommRelay(o.sectorId, taker.sectorId);
            if (!relayed) revert SectorOutOfRange();
        }

        uint64 gt = worldCore.gameTime();
        uint64 hourBucket = gt / 3600;
        uint32 density = hourlyTradeCount[o.sectorId][hourBucket];
        // Anti-sybil wash tax: pair-dedup + 250e18 min volume + 24h taker age + hourly bump cap
        if (o.buyAmount >= MIN_DENSITY_VOLUME && density < MAX_HOURLY_DENSITY_BUMP && gt >= taker.firstSeenAt + 1 days) {
            bytes32 pairHash = o.maker < msg.sender
                ? keccak256(abi.encode(o.maker, msg.sender))
                : keccak256(abi.encode(msg.sender, o.maker));
            if (!pairCountedInHour[o.sectorId][hourBucket][pairHash]) {
                pairCountedInHour[o.sectorId][hourBucket][pairHash] = true;
                hourlyTradeCount[o.sectorId][hourBucket] = density + 1;
            }
        }
        appliedTaxBps = currentDynamicTaxBps(density);

        o.open = false;

        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            uint256 tax = (o.buyAmount * appliedTaxBps + 9_999) / 10_000;
            uint256 makerNet = o.buyAmount - tax;
            IResourceVault(vault).transferResource(msg.sender, o.maker, o.buyResourceId, makerNet);
            if (tax > 0) {
                IResourceVault(vault).burnResource(msg.sender, o.buyResourceId, tax);
            }
            IResourceVault(vault).transferResource(address(this), msg.sender, o.sellResourceId, o.sellAmount);
        }

        fleets.touchActivity(takerFleetId);
        emit SectorOrderFilled(orderId, msg.sender, appliedTaxBps);
    }

    event GMOrderCancelled(uint256 indexed orderId, bool isDeepSpace, address indexed maker);

    /// @notice GM rescue: unlocks a stuck sector market order and returns escrowed assets to maker.
    function gmForceCancelSectorOrder(uint256 orderId) external {
        if (!worldCore.isGM(msg.sender)) revert NotOrderMaker();
        SectorOrder storage o = sectorOrders[orderId];
        if (!o.open) revert OrderNotOpen();
        o.open = false;
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).transferResource(address(this), o.maker, o.sellResourceId, o.sellAmount);
        }
        emit SectorOrderCancelled(orderId);
        emit GMOrderCancelled(orderId, false, o.maker);
    }

    /// @notice GM rescue: unlocks a stuck deep-space P2P order, returns escrow, and restores fleet status.
    function gmForceCancelDeepSpaceOrder(uint256 orderId) external {
        if (!worldCore.isGM(msg.sender)) revert NotOrderMaker();
        DeepSpaceOrder storage o = deepSpaceOrders[orderId];
        if (!o.open) revert OrderNotOpen();
        o.open = false;
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).transferResource(address(this), o.maker, o.sellResourceId, o.sellAmount);
        }
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory makerFleet = fleets.getFleet(o.makerFleetId);
        if (makerFleet.status == LastmoorKeys.STATUS_P2P_LOCKED) {
            fleets.setFleetStatus(o.makerFleetId, o.previousStatus);
        }
        emit DeepSpaceOrderCancelled(orderId, o.makerFleetId);
        emit GMOrderCancelled(orderId, true, o.maker);
    }

    function cancelSectorOrder(uint256 orderId) external {
        SectorOrder storage o = sectorOrders[orderId];
        if (!o.open) revert OrderNotOpen();
        if (o.maker != msg.sender) revert NotOrderMaker();
        o.open = false;
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).transferResource(address(this), o.maker, o.sellResourceId, o.sellAmount);
        }
        emit SectorOrderCancelled(orderId);
    }

    function _validateAndLockDeepSpaceMaker(
        uint256 fleetId,
        uint32[3] calldata plaintextCoords,
        bytes32 makerSalt
    ) internal returns (bytes32 coordHash, uint8 prevStatus) {
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory f = fleets.getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.sectorId == LastmoorKeys.MAIN_SECTOR_ID) revert DeepSpaceP2PForbiddenInMainSector();
        // v2.3.4: Verify exact Poseidon2 coordHash preimage + sector membership (prevents fake-coord spoofing)
        address hasher = worldCore.modules(LastmoorKeys.POSEIDON2_HASHER);
        if (
            LastmoorKeys.coordToSector(plaintextCoords) != f.sectorId
                || hasher == address(0)
                || IPoseidon2Hasher(hasher).hashCoord(plaintextCoords, makerSalt) != f.coordHash
        ) {
            revert CoordHashMismatch();
        }
        address pm = worldCore.modules(LastmoorKeys.PLANET_MANAGER);
        if (pm != address(0) && IPlanetManager(pm).isPlanetCoord(f.coordHash)) revert CannotP2POnPlanetCoord();
        if (f.status != LastmoorKeys.STATUS_ACTIVE && f.status != LastmoorKeys.STATUS_DISABLED) {
            revert FleetCannotCreateP2P();
        }
        address radar = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fleetId)) {
            revert FleetSpatiallyLocked();
        }
        coordHash = f.coordHash;
        prevStatus = f.status;
        fleets.setFleetStatus(fleetId, LastmoorKeys.STATUS_P2P_LOCKED);
    }

    function createDeepSpaceOrder(
        uint256 fleetId,
        uint32[3] calldata plaintextCoords,
        bytes32 makerSalt,
        uint256 sellResourceId,
        uint256 sellAmount,
        uint256 buyResourceId,
        uint256 buyAmount
    ) external whenNotPaused returns (uint256 orderId) {
        if (sellAmount == 0 || buyAmount == 0 || sellResourceId == buyResourceId) revert InvalidAmount();
        (bytes32 makerCoordHash, uint8 prevStatus) = _validateAndLockDeepSpaceMaker(fleetId, plaintextCoords, makerSalt);

        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).transferResource(msg.sender, address(this), sellResourceId, sellAmount);
        }

        orderId = nextDeepSpaceOrderId++;
        deepSpaceOrders[orderId] = DeepSpaceOrder({
            maker: msg.sender,
            makerFleetId: fleetId,
            makerCoordHash: makerCoordHash,
            plaintextCoords: plaintextCoords,
            sellResourceId: sellResourceId,
            sellAmount: sellAmount,
            buyResourceId: buyResourceId,
            buyAmount: buyAmount,
            previousStatus: prevStatus,
            open: true
        });

        emit DeepSpaceOrderCreated(orderId, msg.sender, fleetId, plaintextCoords, makerCoordHash);
    }

    function cancelDeepSpaceOrder(uint256 orderId) external {
        DeepSpaceOrder storage o = deepSpaceOrders[orderId];
        if (!o.open) revert OrderNotOpen();
        if (o.maker != msg.sender) revert NotOrderMaker();

        o.open = false;
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).transferResource(address(this), o.maker, o.sellResourceId, o.sellAmount);
        }
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory makerFleet = fleets.getFleet(o.makerFleetId);
        if (makerFleet.status == LastmoorKeys.STATUS_P2P_LOCKED) {
            fleets.setFleetStatus(o.makerFleetId, o.previousStatus);
        }
        emit DeepSpaceOrderCancelled(orderId, o.makerFleetId);
    }

    function fillDeepSpaceOrder(uint256 orderId, uint256 takerFleetId) external whenNotPaused {
        DeepSpaceOrder storage o = deepSpaceOrders[orderId];
        if (!o.open) revert OrderNotOpen();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        IFleetRegistry.Fleet memory taker = fleets.getFleet(takerFleetId);
        if (taker.owner != msg.sender) revert NotFleetOwner();
        if (o.maker == msg.sender) revert SelfTradeForbidden();
        if (taker.status != LastmoorKeys.STATUS_ACTIVE && taker.status != LastmoorKeys.STATUS_DISABLED) {
            revert CannotP2POnPlanetCoord();
        }
        if (taker.coordHash != o.makerCoordHash) revert CoordHashMismatch();
        address pm = worldCore.modules(LastmoorKeys.PLANET_MANAGER);
        if (pm != address(0) && IPlanetManager(pm).isPlanetCoord(taker.coordHash)) revert CannotP2POnPlanetCoord();

        o.open = false;
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            uint256 tax = (o.buyAmount * DEEP_SPACE_TAX_BPS + 9_999) / 10_000;
            uint256 makerNet = o.buyAmount - tax;
            IResourceVault(vault).transferResource(msg.sender, o.maker, o.buyResourceId, makerNet);
            if (tax > 0) {
                IResourceVault(vault).burnResource(msg.sender, o.buyResourceId, tax);
            }
            IResourceVault(vault).transferResource(address(this), msg.sender, o.sellResourceId, o.sellAmount);
        }

        IFleetRegistry.Fleet memory makerFleet = fleets.getFleet(o.makerFleetId);
        if (makerFleet.status == LastmoorKeys.STATUS_P2P_LOCKED) {
            fleets.setFleetStatus(o.makerFleetId, o.previousStatus);
        }
        fleets.touchActivity(takerFleetId);
        emit DeepSpaceOrderFilled(orderId, o.makerFleetId, takerFleetId);
    }

    function currentDynamicTaxBps(uint32 hourlyDensity) public view returns (uint16) {
        uint256 extra = uint256(hourlyDensity) * 10;
        uint256 total = uint256(baseTradeTaxBps) + extra;
        return total > maxTradeTaxBps ? maxTradeTaxBps : uint16(total);
    }
}
