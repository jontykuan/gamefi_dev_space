// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICoordHasher} from "../interfaces/ICoordHasher.sol";
import {DirectionTokens} from "./DirectionTokens.sol";
import {FuelToken} from "./FuelToken.sol";
import {GameConfig} from "./GameConfig.sol";
import {ResourceRegistry} from "./ResourceRegistry.sol";
import {ShipHullRegistry} from "./ShipHullRegistry.sol";

interface IRosterCapacityReader {
    function getTotalCargoCapacity(uint256 fleetId) external view returns (uint256);
}

/// @title CargoLedger
/// @notice Separates internal deep-space `fleetCargo` ledger from external ERC-1155/ERC-20 wallet balances (T-103 / G-03d).
///         - Dual cargo caps: max 16 distinct lootable resource types + total hull capacity (default 1,000 via GameConfig).
///         - `LootLocked` blocks outbound `unloadCargo` and tow rescue, while still allowing inbound `creditFleetCargo`.
///         - Rescue options: paid tow back to default home planet (50 FUEL via GameConfig) or free public distress signal.
interface IFleetStateMutatorGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
}

interface IPlanetDockingDepartureRelease {
    function releaseFleetBerthOnDeparture(uint256 fleetId) external;
    function dockTowedFleetAtDefaultPlanet(uint256 fleetId, uint256 planetId) external;
}

contract CargoLedger is ICargoLedger, Ownable {
    uint256 public constant override MAX_RESOURCE_SLOTS = 16;
    uint256 public constant DEFAULT_CARGO_CAPACITY = 1_000;
    uint256 public constant DEFAULT_TOW_COST_FUEL = 50e18;
    uint16 public constant ASSET_FUEL = 0;

    IFleetState public immutable fleetState;
    DirectionTokens public immutable resourceTokens;

    GameConfig public gameConfig;
    address public planetDocking;
    FuelToken public fuelToken;
    ICoordHasher public coordHasher;
    ResourceRegistry public resourceRegistry;
    ShipHullRegistry public shipHullRegistry;
    IRosterCapacityReader public fleetRoster;

    uint256 public defaultHomePlanetId = 1;
    uint32 public defaultHomeSectorId = 0;
    bytes32 public defaultHomeCoordHash = keccak256("AETHER_DEFAULT_HOME_PLANET_1");

    mapping(address => bool) public authorizedModules;
    mapping(uint256 => bool) private _lootLocked;
    mapping(uint256 => bool) public isTowImpoundZone;

    // fleetId => resourceId => balance
    mapping(uint256 => mapping(uint16 => uint256)) private _fleetCargo;
    // fleetId => active lootable resourceId list (max 16)
    mapping(uint256 => uint16[]) private _fleetResourceIds;
    // fleetId => active non-lootable resourceId list (e.g. axis tokens 10001..10003; does NOT consume 16 lootable slots)
    mapping(uint256 => uint16[]) private _fleetNonLootableIds;
    // fleetId => sum of all cargo units currently aboard
    mapping(uint256 => uint256) private _fleetTotalCargo;
    // fleetId => custom hull capacity override (0 => use ShipHullRegistry / GameConfig / DEFAULT_CARGO_CAPACITY)
    mapping(uint256 => uint256) private _fleetCapacityOverride;
    // fleetId => assigned hullModelId (R-02)
    mapping(uint256 => uint16) public fleetHullModel;
    mapping(uint256 => bool) public hasFleetHullModel;
    // fleetId => active public distress signal
    mapping(uint256 => DistressSignal) private _distressSignals;
    // S-01: account-bound starter & main-pool asset ledger (user => assetId => balance; assetId 0 = FUEL)
    // Strictly excluded from fleetCargo loot snapshots, salvage pools, transfers, orders, fake trades, governance, and treasury.
    mapping(address => mapping(uint16 => uint256)) public boundBalance;

    // S-11e/S-30b: Parameterized storage decay switch (default OFF) + non-retroactive enable timestamp
    bool public storageDecayEnabled = false;
    uint64 public storageDecayEnabledAt;
    uint256 public storageDecayBpsPerDay = 100; // 1% / day when enabled
    // S-12f: Planet vault drastically reduces storage decay (80% reduction by default)
    uint256 public planetVaultDecayReductionBps = 8_000;
    mapping(uint256 => mapping(uint16 => uint64)) public lastCargoDecayAt;

    event GameConfigUpdated(address indexed gameConfig);
    event FuelTokenUpdated(address indexed fuelToken);
    event CoordHasherUpdated(address indexed coordHasher);
    event ResourceRegistryUpdated(address indexed resourceRegistry);
    event DefaultHomePlanetUpdated(uint256 indexed planetId, uint32 sectorId, bytes32 coordHash);
    event ShipHullRegistryUpdated(address indexed shipHullRegistry);
    event FleetRosterUpdated(address indexed fleetRoster);
    event FleetHullModelUpdated(uint256 indexed fleetId, uint16 indexed hullModelId);
    event FleetCapacityUpdated(uint256 indexed fleetId, uint256 maxCapacity);
    event BoundAssetCredited(address indexed user, uint16 indexed assetId, uint256 amount);
    event BoundAssetDebited(address indexed user, uint16 indexed assetId, uint256 amount);
    event BoundPriorityConsumed(address indexed user, uint16 indexed assetId, uint256 usedBound, uint256 usedUnbound);
    event FleetCargoTransferred(uint256 indexed fromFleetId, uint256 indexed toFleetId, uint32 indexed sectorId, uint16 resourceId, uint256 amount);
    event StorageDecayParamsUpdated(bool enabled, uint256 bpsPerDay);
    event StorageDecaySettled(uint256 indexed fleetId, uint16 indexed resourceId, uint256 decayedAmount);
    event BoundAssetTransferredAtMainPlanet(
        address indexed from,
        address indexed to,
        uint256 indexed fleetId,
        uint16 assetId,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 taxBurned
    );

    error InsufficientBoundBalance(address user, uint16 assetId, uint256 available, uint256 required);
    error BoundAssetNonTransferable(address user, uint16 assetId);
    error BoundAssetForbiddenForAction(address user, uint16 assetId, string action);
    error InvalidTransferRecipient();
    error CargoTransferForbiddenInMainSector(uint32 sectorId);
    error CargoTransferSectorMismatch(uint32 fromSector, uint32 toSector);

    constructor(address _fleetState, address _resourceTokens) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        resourceTokens = DirectionTokens(_resourceTokens);
    }

    modifier onlyAuthorized() {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedLedgerCaller(msg.sender);
        }
        _;
    }

    function setAuthorizedModule(address module, bool allowed) external onlyOwner {
        authorizedModules[module] = allowed;
    }

    function setPlanetDocking(address _planetDocking) external onlyOwner {
        planetDocking = _planetDocking;
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
        emit GameConfigUpdated(_gameConfig);
    }

    function setFuelToken(address _fuelToken) external onlyOwner {
        fuelToken = FuelToken(_fuelToken);
        emit FuelTokenUpdated(_fuelToken);
    }

    function setCoordHasher(address _coordHasher) external onlyOwner {
        coordHasher = ICoordHasher(_coordHasher);
        emit CoordHasherUpdated(_coordHasher);
    }

    function setResourceRegistry(address _resourceRegistry) external onlyOwner {
        resourceRegistry = ResourceRegistry(_resourceRegistry);
        emit ResourceRegistryUpdated(_resourceRegistry);
    }

    function setShipHullRegistry(address _shipHullRegistry) external onlyOwner {
        shipHullRegistry = ShipHullRegistry(_shipHullRegistry);
        emit ShipHullRegistryUpdated(_shipHullRegistry);
    }

    function setFleetRoster(address _fleetRoster) external onlyOwner {
        fleetRoster = IRosterCapacityReader(_fleetRoster);
        emit FleetRosterUpdated(_fleetRoster);
    }

    function setFleetHullModel(uint256 fleetId, uint16 hullModelId) external onlyAuthorized {
        if (address(shipHullRegistry) != address(0)) {
            ShipHullRegistry.ShipHull memory hull = shipHullRegistry.getShipHull(hullModelId);
            if (!hull.enabled) revert ShipHullRegistry.HullModelDisabled(hullModelId);
        }
        fleetHullModel[fleetId] = hullModelId;
        hasFleetHullModel[fleetId] = true;
        emit FleetHullModelUpdated(fleetId, hullModelId);
    }

    function setDefaultHomePlanet(uint256 planetId, uint32 sectorId, bytes32 coordHash) external onlyOwner {
        defaultHomePlanetId = planetId;
        defaultHomeSectorId = sectorId;
        defaultHomeCoordHash = coordHash;
        emit DefaultHomePlanetUpdated(planetId, sectorId, coordHash);
    }

    function setFleetCapacity(uint256 fleetId, uint256 maxCapacity) external onlyAuthorized {
        _fleetCapacityOverride[fleetId] = maxCapacity;
        emit FleetCapacityUpdated(fleetId, maxCapacity);
    }

    /// @notice Loads cargo from external wallet into `fleetCargo[fleetId]`.
    ///         Requires the fleet to be docked at `planetId` (`dockedPlanetId == planetId`).
    function loadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (isTowImpoundZone[fleetId]) revert FleetIsTowImpounded(fleetId);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedLedgerCaller(msg.sender);
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        if (planetId == 0 || info.dockedPlanetId != planetId) {
            revert OutOfPlanetCommRadius(fleetId, planetId);
        }

        resourceTokens.burn(msg.sender, uint256(resourceId), amount);
        _credit(fleetId, resourceId, amount);
        emit CargoLoaded(fleetId, planetId, resourceId, amount);
    }

    /// @notice Unloads cargo from `fleetCargo[fleetId]` (falling back to player `boundBalance` when
    ///         fleet cargo is insufficient, e.g. newbie MainPlanetPool tri-split output) to external wallet.
    ///         Reverts if `LootLocked` is active or fleet is not docked at `planetId`.
    function unloadCargo(uint256 fleetId, uint256 planetId, uint16 resourceId, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (_lootLocked[fleetId]) revert CargoLootLocked(fleetId);
        if (isTowImpoundZone[fleetId]) revert FleetIsTowImpounded(fleetId);
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedLedgerCaller(msg.sender);
        if (planetId == 0 || info.dockedPlanetId != planetId) {
            revert OutOfPlanetCommRadius(fleetId, planetId);
        }

        // S-20: unloadCargo strictly debits tradable fleetCargo only; boundBalance cannot be laundered to ERC-1155.
        _debit(fleetId, resourceId, amount);
        resourceTokens.mint(msg.sender, uint256(resourceId), amount);
        emit CargoUnloaded(fleetId, planetId, resourceId, amount);
    }

    /// @notice Paid tow rescue: burns `GameConfig.towCostFuel` (default 50 FUEL) to tow a stranded fleet
    ///         back to `defaultHomePlanetId` (auto-exposed and docked). Blocked while LootLocked/Combat/InTransit/Derelict.
    function towFleetToDefaultPlanet(uint256 fleetId) external {
        if (_lootLocked[fleetId]) revert CargoLootLocked(fleetId);
        if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedLedgerCaller(msg.sender);
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);

        uint256 towCost = address(gameConfig) != address(0) ? gameConfig.towCostFuel() : DEFAULT_TOW_COST_FUEL;
        if (towCost > 0) {
            _consumeAssetBoundFirst(msg.sender, ASSET_FUEL, towCost);
        }

        if (info.dockedPlanetId != 0 && planetDocking != address(0)) {
            IPlanetDockingDepartureRelease(planetDocking).releaseFleetBerthOnDeparture(fleetId);
        }
        if (info.state != IFleetState.FleetState.IdleExposed) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        }
        fleetState.setStealthCoord(fleetId, defaultHomeSectorId, defaultHomeCoordHash, info.moveNonce + 1);
        isTowImpoundZone[fleetId] = true;
        if (planetDocking != address(0)) {
            IPlanetDockingDepartureRelease(planetDocking).dockTowedFleetAtDefaultPlanet(fleetId, defaultHomePlanetId);
        } else {
            fleetState.setDockedPlanet(fleetId, defaultHomePlanetId);
        }
        fleetState.touchAction(fleetId);

        if (_distressSignals[fleetId].active) {
            delete _distressSignals[fleetId];
            emit DistressSignalCleared(fleetId);
        }

        emit FleetTowedToHome(fleetId, msg.sender, defaultHomePlanetId, defaultHomeSectorId, towCost);
    }

    function releaseFromTowImpoundZone(uint256 fleetId) external onlyAuthorized {
        isTowImpoundZone[fleetId] = false;
    }

    uint256 public towImpoundReleaseFee = 25e18;
    error FleetNotInTowImpoundZone(uint256 fleetId);
    error FleetIsTowImpounded(uint256 fleetId);
    event TowImpoundZoneReleased(uint256 indexed fleetId, address indexed owner, uint256 feePaid);

    /// @notice S-28b: Player self-pay redemption entry to exit tow impound zone (bound-first FUEL).
    function redeemTowImpoundZone(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedLedgerCaller(msg.sender);
        if (!isTowImpoundZone[fleetId]) revert FleetNotInTowImpoundZone(fleetId);
        isTowImpoundZone[fleetId] = false;
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        uint256 fee = towImpoundReleaseFee;
        if (fee > 0) {
            _consumeAssetBoundFirst(msg.sender, ASSET_FUEL, fee);
        }
        fleetState.touchAction(fleetId);
        emit TowImpoundZoneReleased(fleetId, msg.sender, fee);
    }

    /// @notice Free rescue option: voluntarily reveals plaintext coordinates & exposes sector for rescue.
    function broadcastDistressSignal(uint256 fleetId, int32 x, int32 y, int32 z, bytes32 salt) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedLedgerCaller(msg.sender);
        if (
            info.state == IFleetState.FleetState.InTransit || info.state == IFleetState.FleetState.CombatLocked
                || info.state == IFleetState.FleetState.InBattle || info.state == IFleetState.FleetState.Derelict
        ) {
            revert FleetCannotBeTowed(fleetId, info.state);
        }

        if (address(coordHasher) != address(0)) {
            if (coordHasher.hashCoord(x, y, z, salt) != info.coordHash) {
                revert InvalidDistressCoordHash();
            }
        }

        if (info.state == IFleetState.FleetState.Stealth) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        }

        _distressSignals[fleetId] = DistressSignal({
            active: true,
            sectorId: info.sectorId,
            x: x,
            y: y,
            z: z,
            timestamp: uint64(block.timestamp)
        });
        emit DistressSignalBroadcast(fleetId, msg.sender, info.sectorId, x, y, z);
    }

    function cancelDistressSignal(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (msg.sender != info.owner) revert UnauthorizedLedgerCaller(msg.sender);
        if (_distressSignals[fleetId].active) {
            delete _distressSignals[fleetId];
            emit DistressSignalCleared(fleetId);
        }
    }

    /// @notice Credits internal fleet cargo (e.g., mining/combat loot). Allowed even when `LootLocked` is true.
    function creditFleetCargo(uint256 fleetId, uint16 resourceId, uint256 amount) external override onlyAuthorized {
        if (amount == 0) revert ZeroAmount();
        _credit(fleetId, resourceId, amount);
        emit FleetCargoCredited(fleetId, resourceId, amount);
    }

    /// @notice S-27d: View returning max units of `resourceId` that can currently fit in `fleetId` cargo hold.
    function maxCreditableUnits(uint256 fleetId, uint16 resourceId) public view returns (uint256) {
        if (
            _fleetCargo[fleetId][resourceId] == 0 && _isLootable(resourceId)
                && _fleetResourceIds[fleetId].length >= MAX_RESOURCE_SLOTS
        ) {
            return 0;
        }
        uint256 w = _unitWeightFor(resourceId);
        if (w == 0) w = 1;
        uint256 maxCap = _maxCapacityFor(fleetId);
        uint256 curTotal = _fleetTotalCargo[fleetId];
        uint256 freeCap = maxCap > curTotal ? maxCap - curTotal : 0;
        return freeCap / w;
    }

    /// @notice S-26b: Weight-clamped, 16-slot-safe cargo credit that degrades gracefully to 0/partial instead of reverting.
    function creditFleetCargoSafe(uint256 fleetId, uint16 resourceId, uint256 amount)
        external
        override
        onlyAuthorized
        returns (uint256 credited)
    {
        if (amount == 0) return 0;
        uint256 w = _unitWeightFor(resourceId);
        if (w == 0) w = 1;
        uint256 maxCap = _maxCapacityFor(fleetId);
        uint256 curTotal = _fleetTotalCargo[fleetId];
        uint256 freeCap = maxCap > curTotal ? maxCap - curTotal : 0;
        uint256 maxUnits = freeCap / w;
        if (maxUnits == 0) return 0;
        if (
            _fleetCargo[fleetId][resourceId] == 0 && _isLootable(resourceId)
                && _fleetResourceIds[fleetId].length >= MAX_RESOURCE_SLOTS
        ) {
            return 0;
        }
        credited = amount > maxUnits ? maxUnits : amount;
        _credit(fleetId, resourceId, credited);
        emit FleetCargoCredited(fleetId, resourceId, credited);
    }

    /// @notice Debits internal fleet cargo for combat loot settlement.
    function debitFleetCargoForCombat(uint256 fleetId, uint16 resourceId, uint256 amount)
        external
        override
        onlyAuthorized
    {
        if (amount == 0) revert ZeroAmount();
        _debit(fleetId, resourceId, amount);
        emit FleetCargoDebited(fleetId, resourceId, amount);
    }

    /// @notice Clears all internal cargo slots of a fleet (used on abandon/reset).
    function clearFleetCargo(uint256 fleetId) external override onlyAuthorized {
        uint16[] storage ids = _fleetResourceIds[fleetId];
        uint256 len = ids.length;
        for (uint256 i = 0; i < len; ++i) {
            delete _fleetCargo[fleetId][ids[i]];
        }
        delete _fleetResourceIds[fleetId];

        uint16[] storage nonLootIds = _fleetNonLootableIds[fleetId];
        uint256 nLen = nonLootIds.length;
        for (uint256 i = 0; i < nLen; ++i) {
            delete _fleetCargo[fleetId][nonLootIds[i]];
        }
        delete _fleetNonLootableIds[fleetId];

        _fleetTotalCargo[fleetId] = 0;
    }

    function setLootLocked(uint256 fleetId, bool locked) external override onlyAuthorized {
        _lootLocked[fleetId] = locked;
        emit LootLockUpdated(fleetId, locked);
    }

    function isLootLocked(uint256 fleetId) external view override returns (bool) {
        return _lootLocked[fleetId];
    }

    function getFleetCargo(uint256 fleetId, uint16 resourceId) external view override returns (uint256) {
        return _fleetCargo[fleetId][resourceId];
    }

    function getFleetResourceIds(uint256 fleetId) external view override returns (uint16[] memory) {
        return _fleetResourceIds[fleetId];
    }

    function getCargoUsage(uint256 fleetId)
        external
        view
        override
        returns (uint256 usedSlots, uint256 maxSlots, uint256 usedCapacity, uint256 maxCapacity)
    {
        usedSlots = _fleetResourceIds[fleetId].length;
        maxSlots = MAX_RESOURCE_SLOTS;
        usedCapacity = _fleetTotalCargo[fleetId];
        maxCapacity = _maxCapacityFor(fleetId);
    }

    /// @notice S-01 observable view: returns account-bound balance for `user` and `assetId` (0 = FUEL).
    function getBoundBalance(address user, uint16 assetId) external view override returns (uint256) {
        return boundBalance[user][assetId];
    }

    /// @notice S-01: Credits account-bound starter / main-pool / refund assets.
    function creditBound(address user, uint16 assetId, uint256 amount) external onlyAuthorized {
        if (amount == 0) revert ZeroAmount();
        boundBalance[user][assetId] += amount;
        emit BoundAssetCredited(user, assetId, amount);
    }

    /// @notice S-01: Debits account-bound assets directly.
    function debitBound(address user, uint16 assetId, uint256 amount) external onlyAuthorized {
        if (amount == 0) revert ZeroAmount();
        uint256 cur = boundBalance[user][assetId];
        if (cur < amount) revert InsufficientBoundBalance(user, assetId, cur, amount);
        boundBalance[user][assetId] = cur - amount;
        emit BoundAssetDebited(user, assetId, amount);
    }

    /// @notice S-01 priority deduction: ALWAYS consumes `boundBalance[user][assetId]` FIRST,
    ///         then burns any remainder from unbound `FuelToken` (assetId 0) or `DirectionTokens` (assetId > 0).
    function consumeAssetBoundFirst(address user, uint16 assetId, uint256 amount)
        external
        override
        onlyAuthorized
        returns (uint256 usedBound, uint256 usedUnbound)
    {
        return _consumeAssetBoundFirst(user, assetId, amount);
    }

    function _consumeAssetBoundFirst(address user, uint16 assetId, uint256 amount)
        internal
        returns (uint256 usedBound, uint256 usedUnbound)
    {
        if (amount == 0) return (0, 0);
        uint256 curBound = boundBalance[user][assetId];
        usedBound = curBound >= amount ? amount : curBound;
        if (usedBound > 0) {
            boundBalance[user][assetId] = curBound - usedBound;
            emit BoundAssetDebited(user, assetId, usedBound);
        }
        usedUnbound = amount - usedBound;
        if (usedUnbound > 0) {
            if (assetId == ASSET_FUEL) {
                if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();
                fuelToken.burnFrom(user, usedUnbound);
            } else {
                resourceTokens.burn(user, uint256(assetId), usedUnbound);
            }
        }
        emit BoundPriorityConsumed(user, assetId, usedBound, usedUnbound);
    }

    /// @notice S-09c: Fleet-to-fleet cargo transfer in deep space; STRICTLY forbidden in Main Planet sector (`defaultHomeSectorId`).
    function transferFleetCargo(uint256 fromFleetId, uint256 toFleetId, uint16 resourceId, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        if (fromFleetId == toFleetId) revert InvalidTransferRecipient();
        if (_lootLocked[fromFleetId]) revert CargoLootLocked(fromFleetId);
        if (_lootLocked[toFleetId]) revert CargoLootLocked(toFleetId);

        IFleetState.FleetInfo memory fromInfo = fleetState.getFleetInfo(fromFleetId);
        if (fromInfo.owner != msg.sender) revert UnauthorizedLedgerCaller(msg.sender);
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(fromFleetId);
        IFleetStateMutatorGuard(address(fleetState)).requireActiveAndNotLocked(toFleetId);
        IFleetState.FleetInfo memory toInfo = fleetState.getFleetInfo(toFleetId);

        if (fromInfo.sectorId == defaultHomeSectorId) {
            revert CargoTransferForbiddenInMainSector(fromInfo.sectorId);
        }
        if (fromInfo.sectorId != toInfo.sectorId) {
            revert CargoTransferSectorMismatch(fromInfo.sectorId, toInfo.sectorId);
        }
        if (
            fromInfo.state == IFleetState.FleetState.InTransit || fromInfo.state == IFleetState.FleetState.Derelict
                || toInfo.state == IFleetState.FleetState.InTransit || toInfo.state == IFleetState.FleetState.Derelict
        ) {
            revert FleetCannotBeTowed(fromFleetId, fromInfo.state);
        }

        _debit(fromFleetId, resourceId, amount);
        _credit(toFleetId, resourceId, amount);
        emit FleetCargoTransferred(fromFleetId, toFleetId, fromInfo.sectorId, resourceId, amount);
    }

    /// @notice S-01 anti-laundering guard: generic peer-to-peer bound transfers are forbidden.
    function transferBound(address, uint16 assetId, uint256) external view {
        revert BoundAssetNonTransferable(msg.sender, assetId);
    }

    /// @notice R-08 Main-Planet high-tax peer-to-peer bound transfer (toggleable via `GameConfig.mainPlanetTradeEnabled`).
    ///         Requires caller's fleet within main planet scope, burns `mainPlanetTradeTaxBps` (default 70%),
    ///         and credits post-tax tradable asset to `to`.
    function transferBoundAtMainPlanet(uint256, address, uint16 assetId, uint256)
        external
        view
        returns (uint256, uint256)
    {
        // S-20: 70% bound-to-tradable conversion channel permanently disabled to prevent sybil laundering.
        revert BoundAssetNonTransferable(msg.sender, assetId);
    }

    /// @notice S-01 anti-laundering guard: bound assets can NEVER be deposited into any treasury.
    function depositBoundToTreasury(uint16 assetId, uint256) external view {
        revert BoundAssetForbiddenForAction(msg.sender, assetId, "TREASURY_DEPOSIT");
    }

    function getDistressSignal(uint256 fleetId) external view override returns (DistressSignal memory) {
        return _distressSignals[fleetId];
    }

    function getFleetCargoSnapshot(uint256 fleetId)
        external
        view
        override
        returns (uint16[] memory resourceIds, uint256[] memory amounts)
    {
        uint16[] storage ids = _fleetResourceIds[fleetId];
        uint256 len = ids.length;
        resourceIds = new uint16[](len);
        amounts = new uint256[](len);
        for (uint256 i = 0; i < len; ++i) {
            uint16 rid = ids[i];
            resourceIds[i] = rid;
            amounts[i] = _fleetCargo[fleetId][rid];
        }
    }

    function _maxCapacityFor(uint256 fleetId) internal view returns (uint256) {
        uint256 overrideCap = _fleetCapacityOverride[fleetId];
        if (overrideCap != 0) return overrideCap;
        if (address(fleetRoster) != address(0)) {
            uint256 rosterCap = fleetRoster.getTotalCargoCapacity(fleetId);
            if (rosterCap > 0) return rosterCap;
        }
        if (address(shipHullRegistry) != address(0) && hasFleetHullModel[fleetId]) {
            return shipHullRegistry.getCargoCapacity(fleetHullModel[fleetId]);
        }
        return address(gameConfig) != address(0) ? gameConfig.defaultCargoCapacity() : DEFAULT_CARGO_CAPACITY;
    }

    function _unitWeightFor(uint16 resourceId) internal view returns (uint256) {
        if (address(resourceRegistry) == address(0)) return 1;
        return resourceRegistry.getUnitWeight(resourceId);
    }

    function _isLootable(uint16 resourceId) internal view returns (bool) {
        if (resourceId >= 10_001 && resourceId <= 10_003) {
            return false;
        }
        if (address(resourceRegistry) == address(0)) return true;
        return resourceRegistry.isLootableResource(resourceId);
    }

    function _credit(uint256 fleetId, uint16 resourceId, uint256 amount) internal {
        uint256 maxCap = _maxCapacityFor(fleetId);
        uint256 curTotal = _fleetTotalCargo[fleetId];
        uint256 addedWeight = amount * _unitWeightFor(resourceId);
        if (curTotal + addedWeight > maxCap) {
            revert CargoCapacityExceeded(fleetId, curTotal, addedWeight, maxCap);
        }

        uint256 prev = _fleetCargo[fleetId][resourceId];
        if (prev == 0) {
            if (_isLootable(resourceId)) {
                uint16[] storage ids = _fleetResourceIds[fleetId];
                if (ids.length >= MAX_RESOURCE_SLOTS) {
                    revert CargoSlotLimitExceeded(fleetId, resourceId);
                }
                ids.push(resourceId);
            } else {
                _fleetNonLootableIds[fleetId].push(resourceId);
            }
        }
        _fleetCargo[fleetId][resourceId] = prev + amount;
        _fleetTotalCargo[fleetId] = curTotal + addedWeight;
    }

    function _debit(uint256 fleetId, uint16 resourceId, uint256 amount) internal {
        uint256 prev = _fleetCargo[fleetId][resourceId];
        if (prev < amount) {
            revert InsufficientFleetCargo(fleetId, resourceId, prev, amount);
        }
        uint256 next = prev - amount;
        uint256 removedWeight = amount * _unitWeightFor(resourceId);
        _fleetCargo[fleetId][resourceId] = next;
        _fleetTotalCargo[fleetId] = _fleetTotalCargo[fleetId] > removedWeight
            ? _fleetTotalCargo[fleetId] - removedWeight
            : 0;
        if (next == 0) {
            if (_isLootable(resourceId)) {
                _removeIdFromList(_fleetResourceIds[fleetId], resourceId);
            } else {
                _removeIdFromList(_fleetNonLootableIds[fleetId], resourceId);
            }
        }
    }

    function _removeIdFromList(uint16[] storage ids, uint16 resourceId) internal {
        uint256 len = ids.length;
        for (uint256 i = 0; i < len; ++i) {
            if (ids[i] == resourceId) {
                ids[i] = ids[len - 1];
                ids.pop();
                break;
            }
        }
    }

    error ParamLocked();
    bool public storageDecayLocked;
    bool public vaultDecayLocked;
    uint256 public cumStorageDecayBpsSec;
    uint64 public lastStorageDecayUpdateAt;
    mapping(uint256 => mapping(uint16 => uint256)) public cargoDecayCumSnap;
    mapping(uint256 => mapping(uint16 => bool)) private _cargoDecaySnapInit;

    function currentCumStorageDecayBpsSec() public view returns (uint256) {
        if (!storageDecayEnabled || storageDecayBpsPerDay == 0 || block.timestamp <= lastStorageDecayUpdateAt) {
            return cumStorageDecayBpsSec;
        }
        return cumStorageDecayBpsSec + storageDecayBpsPerDay * (block.timestamp - uint256(lastStorageDecayUpdateAt));
    }

    /// @notice S-11e / S-33a: Non-retroactive storage decay configuration via cumulative bps-second integrator.
    function setStorageDecayParams(bool enabled, uint256 bpsPerDay) external onlyOwner {
        if (storageDecayLocked) revert ParamLocked();
        require(bpsPerDay < 10_000, "invalid decay bps");
        storageDecayLocked = true;
        cumStorageDecayBpsSec = currentCumStorageDecayBpsSec();
        lastStorageDecayUpdateAt = uint64(block.timestamp);
        if (enabled && !storageDecayEnabled) {
            storageDecayEnabledAt = uint64(block.timestamp);
        }
        storageDecayEnabled = enabled;
        storageDecayBpsPerDay = bpsPerDay;
        emit StorageDecayParamsUpdated(enabled, bpsPerDay);
    }

    /// @notice S-11e: Stamps initial decay clock for a cargo slot (called when enabling or tracking storage decay).
    function touchStorageDecayTimestamp(uint256 fleetId, uint16 resourceId) external onlyAuthorized {
        lastCargoDecayAt[fleetId][resourceId] = uint64(block.timestamp);
        cargoDecayCumSnap[fleetId][resourceId] = currentCumStorageDecayBpsSec();
        _cargoDecaySnapInit[fleetId][resourceId] = true;
    }

    /// @notice S-11e / S-33a: Pure view of pending cargo decay using non-retroactive cumulative bps-seconds.
    function pendingStorageDecay(uint256 fleetId, uint16 resourceId) public view returns (uint256) {
        if (!storageDecayEnabled) return 0;
        uint256 bal = _fleetCargo[fleetId][resourceId];
        if (bal == 0) return 0;
        uint64 lastTs = lastCargoDecayAt[fleetId][resourceId];
        if (lastTs == 0) return 0;
        uint256 curCum = currentCumStorageDecayBpsSec();
        uint256 snap = _cargoDecaySnapInit[fleetId][resourceId] ? cargoDecayCumSnap[fleetId][resourceId] : 0;
        if (curCum <= snap) return 0;
        uint256 decayed = (bal * (curCum - snap)) / (10_000 * 1 days);
        return decayed > bal ? bal : decayed;
    }

    /// @notice S-11e: Settles accrued storage decay on a cargo slot (no-op when `storageDecayEnabled == false`).
    /// @notice S-12f: Owner updates planet vault storage decay reduction in bps (50%-95%, default 80%).
    function setPlanetVaultDecayReductionBps(uint256 reductionBps) external onlyOwner {
        if (vaultDecayLocked) revert ParamLocked();
        require(reductionBps >= 5_000 && reductionBps <= 9_500, "invalid vault reduction bps");
        vaultDecayLocked = true;
        planetVaultDecayReductionBps = reductionBps;
    }

    /// @notice S-12f: Quotes storage decay for open fleet cargo vs planet vault over `elapsedSeconds`.
    /// @notice S-12f: Effective planet-vault decay reduction bps; strictly 0 when `storageDecayEnabled == false` (zero push force).
    function effectiveVaultDecayReductionBps() external view returns (uint256) {
        if (!storageDecayEnabled || storageDecayBpsPerDay == 0) return 0;
        return planetVaultDecayReductionBps;
    }

    function computeVaultStorageDecay(uint256 balance, uint256 elapsedSeconds) public view returns (uint256) {
        if (!storageDecayEnabled || storageDecayBpsPerDay == 0 || balance == 0 || elapsedSeconds == 0) return 0;
        uint256 effectiveBps = (storageDecayBpsPerDay * (10_000 - planetVaultDecayReductionBps)) / 10_000;
        uint256 decayed = (balance * effectiveBps * elapsedSeconds) / (10_000 * 1 days);
        return decayed > balance ? balance : decayed;
    }

    function settleStorageDecay(uint256 fleetId, uint16 resourceId) external returns (uint256 decayed) {
        if (!storageDecayEnabled) return 0;
        uint64 lastTs = lastCargoDecayAt[fleetId][resourceId];
        if (lastTs == 0) {
            lastCargoDecayAt[fleetId][resourceId] = uint64(block.timestamp);
        cargoDecayCumSnap[fleetId][resourceId] = currentCumStorageDecayBpsSec();
        _cargoDecaySnapInit[fleetId][resourceId] = true;
            return 0;
        }
        decayed = pendingStorageDecay(fleetId, resourceId);
        lastCargoDecayAt[fleetId][resourceId] = uint64(block.timestamp);
        cargoDecayCumSnap[fleetId][resourceId] = currentCumStorageDecayBpsSec();
        _cargoDecaySnapInit[fleetId][resourceId] = true;
        if (decayed > 0) {
            _debit(fleetId, resourceId, decayed);
            emit StorageDecaySettled(fleetId, resourceId, decayed);
        }
    }
}
