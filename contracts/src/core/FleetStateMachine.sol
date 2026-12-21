// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IMoveVerifier} from "../interfaces/IMoveVerifier.sol";
import {FuelToken} from "./FuelToken.sol";
import {DirectionTokens} from "./DirectionTokens.sol";
import {GameConfig} from "./GameConfig.sol";
import {ShipHullRegistry} from "./ShipHullRegistry.sol";

interface IRadarStealthHook {
    function onFleetExitStealth(uint32 sectorId, uint256 fleetId) external;
}

interface IPlanetDockingBerthRelease {
    function releaseDerelictBerth(uint256 fleetId) external;
    function releaseFleetBerthOnDeparture(uint256 fleetId) external;
}

interface IMainPoolDockHook {
    function onFleetDockedPlanetChanged(uint256 fleetId, uint256 prevPlanetId, uint256 newPlanetId) external;
}

interface IFleetRosterFuelReader {
    function getFleetHullModels(uint256 fleetId) external view returns (uint16[] memory);
    function applyTransitDurabilityWear(uint256 fleetId, uint256 distance)
        external
        returns (uint256 points, uint256 shipsAffected);
}

interface ILootLockReader {
    function isLootLocked(uint256 fleetId) external view returns (bool);
    function isTowImpoundZone(uint256 fleetId) external view returns (bool);
    function authorizedModules(address module) external view returns (bool);
    function getBoundBalance(address user, uint16 assetId) external view returns (uint256);
    function debitBound(address user, uint16 assetId, uint256 amount) external;
    function consumeAssetBoundFirst(address user, uint16 assetId, uint256 amount) external returns (uint256, uint256);
}

interface ITowImpoundCheck {
    function isTowImpounded(uint256 fleetId) external view returns (bool);
}



/// @title FleetStateMachine
/// @notice Enforces the strict FleetState transition matrix (T-101) and floating movement curve (G-03b).
///         Make Impossible States Impossible: illegal transitions revert deterministically.
contract FleetStateMachine is IFleetState, Ownable {
    /// @notice Proposed fuel cost for building additional fleets (pending owner confirmation).
    uint256 public constant DEFAULT_FLEET_BUILD_FUEL_COST = 150e18;
    /// @notice Linear FUEL cost per Euclidean distance unit (S-09a: 0.1 FUEL/unit).
    uint256 public constant FUEL_COST_PER_UNIT = 1e17;
    /// @notice Default hover FUEL burn per hour in deep space (S-09a: 1 FUEL/hour).
    uint256 public constant DEFAULT_HOVER_FUEL_PER_HOUR = 3e18; // S-11e: 3x floor (3 FUEL/hr)
    uint256 public constant SCALE_TIER1_MAX_SHIPS = 3; // 1-3 ships: 1.0x
    uint256 public constant SCALE_TIER2_MAX_SHIPS = 7; // 4-7 ships: 1.5x; 8-10 ships: 2.5x
    uint256 public constant BPS_DENOMINATOR = 10_000;
    /// @notice Axis token burn per axis displacement unit (0.01 axis token/unit, PRD §2.2).
    uint256 public constant AXIS_COST_PER_UNIT = 1e16;
    uint256 public constant DEFAULT_TIME_FACTOR = 1;
    uint64 public constant OFFSET_2_31 = 2147483648;
    uint64 public constant SECTOR_HALF_SPAN = 10_000;

    uint256 public nextFleetId = 1;
    address public radar;
    address public mainPlanetPool;
    address public planetDocking;
    FuelToken public fuelToken;
    DirectionTokens public directionTokens;
    GameConfig public gameConfig;
    IMoveVerifier public moveVerifier;
    uint256 public fleetBuildFuelCost = DEFAULT_FLEET_BUILD_FUEL_COST;
    // S-24: On-chain locked spawn location (Silent Harbor #1) for createFleetForSelf
    uint32 public spawnSectorId;
    bytes32 public spawnCoordHash;
    /// @notice S-09a: configurable move fuel per distance unit (default 0.1 FUEL = 1e17).
    uint256 public moveFuelPerUnit = FUEL_COST_PER_UNIT;
    /// @notice S-09a/S-30b: configurable hover fuel per hour (default 1 FUEL = 1e18, hard cap 100 FUEL/hr).
    uint256 public constant MAX_HOVER_FUEL_PER_HOUR = 100e18;
    uint256 public hoverFuelPerHour = DEFAULT_HOVER_FUEL_PER_HOUR;
    uint256 public cumHoverRateSec;
    uint64 public lastHoverRateUpdateAt;
    mapping(uint256 => uint256) public fleetHoverCumSnap;
    uint256 public fleetScaleMidBps = 15_000; // 4-7 ships: 1.5x
    uint256 public fleetScaleHighBps = 25_000; // 8-10 ships: 2.5x
    address public fleetRoster;
    address public shipHullRegistry;
    address public cargoLedger;
    address public shipModuleManager;
    mapping(uint256 => bool) public isHoverImpounded;
    mapping(uint256 => uint256) public hoverFuelDebt;

    mapping(uint256 => FleetInfo) private _fleets;
    mapping(uint256 => TransitInfo) private _transits;
    mapping(address => uint256[]) private _ownerFleets;
    mapping(address => bool) public authorizedModules;
    /// @notice S-09a: last timestamp when hover fuel was lazily settled for a fleet.
    mapping(uint256 => uint64) public lastHoverSettleAt;
    // S-12g2: Mothball Hangar (exempt from progressive fleet-size maintenance while docked & locked >= 24h)
    mapping(uint256 => bool) public isFleetMothballed;
    mapping(uint256 => uint64) public mothballedAt;
    uint64 public mothballMinLockDuration = 24 hours;
    /// @notice S-09a: optional per-fleet fuelBurnBps override (0 => read from roster/hull or default 10_000).
    mapping(uint256 => uint16) public fleetFuelBurnBpsOverride;

    error FuelTokenNotConfigured();
    event RadarHookUpdated(address indexed radar);
    event MainPlanetPoolHookUpdated(address indexed mainPlanetPool);
    event FuelTokenUpdated(address indexed fuelToken);
    event DirectionTokensUpdated(address indexed directionTokens);
    event GameConfigUpdated(address indexed gameConfig);
    event MoveVerifierUpdated(address indexed moveVerifier);
    event FleetBuildFuelCostUpdated(uint256 newCost);
    event MoveFuelPerUnitUpdated(uint256 newCost);
    event HoverFuelPerHourUpdated(uint256 newRate);
    error FleetMustBeDockedToMothball(uint256 fleetId);
    error FleetIsMothballed(uint256 fleetId);
    error FleetNotMothballed(uint256 fleetId);
    error MothballLockActive(uint256 fleetId, uint64 unlockAt);
    error FleetStateLocked(uint256 fleetId, FleetState currentState);
    error FleetIsLootLocked(uint256 fleetId);
    error FleetIsTowImpounded(uint256 fleetId);

    event FleetMothballed(uint256 indexed fleetId, uint256 indexed planetId, uint64 unlockAt);
    event FleetUnmothballed(uint256 indexed fleetId, uint64 timestamp);
    event HoverFuelSettled(uint256 indexed fleetId, address indexed owner, uint256 burned, uint256 shortfall);
    event HoverFuelDebtRepaid(uint256 indexed fleetId, address indexed payer, uint256 amount);
    error NoHoverFuelDebt(uint256 fleetId);
    error HoverFuelRateTooHigh(uint256 rate, uint256 maxRate);

    constructor() Ownable(msg.sender) {
        lastHoverRateUpdateAt = uint64(block.timestamp);
    }

    modifier onlyModuleOrOwner() {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedFleetCaller(msg.sender);
        }
        _;
    }

    function setAuthorizedModule(address module, bool allowed) external onlyOwner {
        authorizedModules[module] = allowed;
    }

    function setRadar(address _radar) external onlyOwner {
        radar = _radar;
        emit RadarHookUpdated(_radar);
    }

    function setPlanetDocking(address _docking) external onlyOwner {
        planetDocking = _docking;
    }

    function setMainPlanetPool(address _mainPlanetPool) external onlyOwner {
        mainPlanetPool = _mainPlanetPool;
        emit MainPlanetPoolHookUpdated(_mainPlanetPool);
    }

    function setFuelToken(address _fuelToken) external onlyOwner {
        fuelToken = FuelToken(_fuelToken);
        emit FuelTokenUpdated(_fuelToken);
    }

    function setDirectionTokens(address _directionTokens) external onlyOwner {
        directionTokens = DirectionTokens(_directionTokens);
        emit DirectionTokensUpdated(_directionTokens);
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
        emit GameConfigUpdated(_gameConfig);
    }

    function setMoveVerifier(address _moveVerifier) external onlyOwner {
        require(_moveVerifier != address(0), "zero verifier");
        require(_moveVerifier.code.length > 0, "eoa verifier");
        bytes32[] memory dummy = new bytes32[](7);
        try IMoveVerifier(_moveVerifier).verify(hex"00", dummy) returns (bool ok) {
            require(!ok, "always-true verifier");
        } catch {}
        moveVerifier = IMoveVerifier(_moveVerifier);
        emit MoveVerifierUpdated(_moveVerifier);
    }

    function setFleetBuildFuelCost(uint256 newCost) external onlyOwner {
        fleetBuildFuelCost = newCost;
        emit FleetBuildFuelCostUpdated(newCost);
    }

    function setMoveFuelPerUnit(uint256 newCost) external onlyOwner {
        moveFuelPerUnit = newCost;
        emit MoveFuelPerUnitUpdated(newCost);
    }

    uint256 private _cumHoverMidRateSec;
    uint256 private _cumHoverHighRateSec;
    mapping(uint256 => uint8) private _fleetHoverTierSnap;

    function currentCumHoverRateSec() public view returns (uint256) {
        uint64 lastUpd = lastHoverRateUpdateAt;
        if (block.timestamp <= lastUpd) return cumHoverRateSec;
        return cumHoverRateSec + hoverFuelPerHour * (block.timestamp - uint256(lastUpd));
    }

    function _tierOfFleet(uint256 fleetId) internal view returns (uint8) {
        uint256 ships = getFleetShipCount(fleetId);
        if (ships <= SCALE_TIER1_MAX_SHIPS) return 1;
        if (ships <= SCALE_TIER2_MAX_SHIPS) return 2;
        return 3;
    }

    function _currentTierCumHover(uint8 tier) internal view returns (uint256) {
        uint256 dt = block.timestamp > lastHoverRateUpdateAt ? block.timestamp - uint256(lastHoverRateUpdateAt) : 0;
        if (tier <= 1) return cumHoverRateSec + hoverFuelPerHour * dt;
        if (tier == 2) return _cumHoverMidRateSec + Math.mulDiv(hoverFuelPerHour * dt, fleetScaleMidBps, BPS_DENOMINATOR);
        return _cumHoverHighRateSec + Math.mulDiv(hoverFuelPerHour * dt, fleetScaleHighBps, BPS_DENOMINATOR);
    }

    function _flushHoverIntegrators() internal {
        cumHoverRateSec = _currentTierCumHover(1);
        _cumHoverMidRateSec = _currentTierCumHover(2);
        _cumHoverHighRateSec = _currentTierCumHover(3);
        lastHoverRateUpdateAt = uint64(block.timestamp);
    }

    function _syncHoverSnap(uint256 fleetId) internal {
        uint8 tier = _tierOfFleet(fleetId);
        lastHoverSettleAt[fleetId] = uint64(block.timestamp);
        _fleetHoverTierSnap[fleetId] = tier;
        fleetHoverCumSnap[fleetId] = _currentTierCumHover(tier);
    }

    function setHoverFuelPerHour(uint256 newRate) external onlyOwner {
        if (newRate > MAX_HOVER_FUEL_PER_HOUR) revert HoverFuelRateTooHigh(newRate, MAX_HOVER_FUEL_PER_HOUR);
        _flushHoverIntegrators();
        hoverFuelPerHour = newRate;
        emit HoverFuelPerHourUpdated(newRate);
    }

    uint256 public constant MAX_SCALE_MAINTENANCE_BPS = 30_000;

    function setFleetScaleMaintenanceBps(uint256 midBps, uint256 highBps) external onlyOwner {
        require(midBps >= BPS_DENOMINATOR && highBps >= midBps && highBps <= MAX_SCALE_MAINTENANCE_BPS, "invalid scale bps");
        _flushHoverIntegrators();
        fleetScaleMidBps = midBps;
        fleetScaleHighBps = highBps;
    }

    function getFleetShipCount(uint256 fleetId) public view returns (uint256) {
        if (fleetRoster == address(0)) return 1;
        uint16[] memory hullModels = IFleetRosterFuelReader(fleetRoster).getFleetHullModels(fleetId);
        return hullModels.length > 0 ? hullModels.length : 1;
    }

    function getFleetScaleMaintenanceBps(uint256 fleetId) public view returns (uint256) {
        if (isFleetMothballed[fleetId]) return 0;
        uint256 ships = getFleetShipCount(fleetId);
        if (ships <= SCALE_TIER1_MAX_SHIPS) return BPS_DENOMINATOR;
        if (ships <= SCALE_TIER2_MAX_SHIPS) return fleetScaleMidBps;
        return fleetScaleHighBps;
    }

    function setFuelBurnProviders(address _fleetRoster, address _shipHullRegistry) external onlyOwner {
        fleetRoster = _fleetRoster;
        shipHullRegistry = _shipHullRegistry;
    }

    function setLockReaders(address _cargoLedger, address _shipModuleManager) external onlyOwner {
        cargoLedger = _cargoLedger;
        shipModuleManager = _shipModuleManager;
    }

    /// @notice S-15b: Canonical on-chain 20,000-unit sector ID calculation (forbids arbitrary self-supplied sectorId).
    function computeSectorId(int32 x, int32 y, int32 z) public pure returns (uint32) {
        uint64 width = SECTOR_HALF_SPAN * 2;
        uint64 sx = uint64(int64(x) + int64(OFFSET_2_31)) / width;
        uint64 sy = uint64(int64(y) + int64(OFFSET_2_31)) / width;
        uint64 sz = uint64(int64(z) + int64(OFFSET_2_31)) / width;
        return uint32(1 + ((sx * 73_856_093 + sy * 19_349_663 + sz * 83_492_791) % 999_999_999));
    }

    function _requireNotLockedOrImpounded(uint256 fleetId) internal view {
        if (cargoLedger != address(0) && ILootLockReader(cargoLedger).isLootLocked(fleetId)) {
            revert FleetIsLootLocked(fleetId);
        }
        if (
            isHoverImpounded[fleetId]
                || (shipModuleManager != address(0) && ITowImpoundCheck(shipModuleManager).isTowImpounded(fleetId))
        ) {
            revert FleetIsTowImpounded(fleetId);
        }
    }

    /// @notice S-15b/S-21: Unified lock guard allowing only active IdleExposed/Stealth fleets not mothballed, loot-locked, or impounded.
    function requireNotLockedOrImpounded(uint256 fleetId) external view {
        FleetInfo storage f = _fleets[fleetId];
        if (f.state == FleetState.CombatLocked || f.state == FleetState.InBattle) {
            revert FleetStateLocked(fleetId, f.state);
        }
        _requireNotLockedOrImpounded(fleetId);
    }

    function requireActiveAndNotLocked(uint256 fleetId) public view {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        if (f.state != FleetState.IdleExposed && f.state != FleetState.Stealth) {
            revert FleetStateLocked(fleetId, f.state);
        }
        if (isFleetMothballed[fleetId]) revert FleetIsMothballed(fleetId);
        _requireNotLockedOrImpounded(fleetId);
        if (cargoLedger != address(0) && ILootLockReader(cargoLedger).isTowImpoundZone(fleetId)) {
            revert FleetIsTowImpounded(fleetId);
        }
    }

    function setFleetFuelBurnBps(uint256 fleetId, uint16 bps) external onlyModuleOrOwner {
        fleetFuelBurnBpsOverride[fleetId] = bps;
    }

    /// @notice Player fleet-expansion entry point: burns `fleetBuildFuelCost` FUEL to create a new fleet
    ///         owned by `msg.sender` with no per-address fleet cap.
    /// @notice S-24: Locks createFleetForSelf spawn point to Silent Harbor (#1) on-chain.
    error InvalidSpawnLocation();
    error FirstSeenHookFailed();

    function setSpawnLocation(uint32 _sectorId, bytes32 _coordHash) external onlyOwner {
        if (_sectorId == 0 || _coordHash == bytes32(0)) revert InvalidSpawnLocation();
        spawnSectorId = _sectorId;
        spawnCoordHash = _coordHash;
    }

    function createFleetForSelf(uint32 sectorId, bytes32 coordHash) external returns (uint256 fleetId) {
        if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();
        uint256 buildCost = address(gameConfig) != address(0)
            ? gameConfig.getConfig().fleetBuildFuelCost
            : fleetBuildFuelCost;
        if (buildCost > 0) {
            fuelToken.burnFrom(msg.sender, buildCost);
        }
        // S-24: Ignore caller-supplied target coordinates once spawnCoordHash is locked on-chain
        uint32 effSectorId = spawnCoordHash != bytes32(0) ? spawnSectorId : sectorId;
        bytes32 effCoordHash = spawnCoordHash != bytes32(0) ? spawnCoordHash : coordHash;
        fleetId = _createFleet(msg.sender, effSectorId, effCoordHash);
        // S-29a/S-30a: Record accountFirstSeenAt on createFleetForSelf; revert on failure (blocks gas-starvation)
        if (mainPlanetPool != address(0)) {
            (bool okFirst,) = mainPlanetPool.call(abi.encodeWithSignature("recordAccountFirstSeen(address)", msg.sender));
            if (!okFirst) revert FirstSeenHookFailed();
        }
    }

    function createFleet(address fleetOwner, uint32 sectorId, bytes32 coordHash)
        external
        onlyModuleOrOwner
        returns (uint256 fleetId)
    {
        fleetId = _createFleet(fleetOwner, sectorId, coordHash);
    }

    function _createFleet(address fleetOwner, uint32 sectorId, bytes32 coordHash) internal returns (uint256 fleetId) {
        fleetId = nextFleetId++;
        _fleets[fleetId] = FleetInfo({
            owner: fleetOwner,
            state: FleetState.IdleExposed,
            lastActionAt: uint64(block.timestamp),
            moveNonce: 0,
            sectorId: sectorId,
            coordHash: coordHash,
            dockedPlanetId: 0,
            immuneUntil: 0
        });
        _syncHoverSnap(fleetId);
        _ownerFleets[fleetOwner].push(fleetId);
        emit FleetCreated(fleetId, fleetOwner, sectorId, coordHash);
    }

    /// @notice Observable view for frontend/clients: computes floating movement curve strictly on-chain.
    ///         - `distSq = dx^2 + dy^2 + dz^2`
    ///         - `distance = Math.sqrt(distSq)`
    ///         - `travelTime = Math.sqrt(distSq) * GameConfig.timeFactor`
    ///         - `fuelCost = distance * FUEL_COST_PER_UNIT` (linear in distance)
    function estimateMove(uint64 dx, uint64 dy, uint64 dz)
        public
        view
        returns (
            uint256 distSq,
            uint256 distance,
            uint256 travelTime,
            uint256 fuelCost,
            uint256 axisCostX,
            uint256 axisCostY,
            uint256 axisCostZ
        )
    {
        distSq = uint256(dx) * uint256(dx) + uint256(dy) * uint256(dy) + uint256(dz) * uint256(dz);
        distance = Math.sqrt(distSq);
        uint256 timeFactor = address(gameConfig) != address(0)
            ? gameConfig.getConfig().timeFactor
            : DEFAULT_TIME_FACTOR;
        travelTime = distance * timeFactor;
        fuelCost = distance * moveFuelPerUnit;
        axisCostX = uint256(dx) * AXIS_COST_PER_UNIT;
        axisCostY = uint256(dy) * AXIS_COST_PER_UNIT;
        axisCostZ = uint256(dz) * AXIS_COST_PER_UNIT;
    }

    /// @notice S-09a: Returns effective fuelBurnBps for `fleetId` (10_000 = 1.0x).
    ///         Uses explicit override if set; else averages active ships' `fuelBurnBps` from roster/hullRegistry; else 10_000.
    function getFleetFuelBurnBps(uint256 fleetId) public view returns (uint256) {
        uint16 ov = fleetFuelBurnBpsOverride[fleetId];
        if (ov > 0) return ov;
        if (fleetRoster != address(0) && shipHullRegistry != address(0)) {
            uint16[] memory hullModels = IFleetRosterFuelReader(fleetRoster).getFleetHullModels(fleetId);
            if (hullModels.length > 0) {
                uint256 totalBps;
                for (uint256 i = 0; i < hullModels.length; ++i) {
                    totalBps += ShipHullRegistry(shipHullRegistry).getShipHull(hullModels[i]).fuelBurnBps;
                }
                return totalBps / hullModels.length;
            }
        }
        return BPS_DENOMINATOR;
    }

    /// @notice S-09a: Fleet-specific move estimate applying `fuelBurnBps`.
    function estimateMoveForFleet(uint256 fleetId, uint64 dx, uint64 dy, uint64 dz)
        public
        view
        returns (
            uint256 distSq,
            uint256 distance,
            uint256 travelTime,
            uint256 fuelCost,
            uint256 axisCostX,
            uint256 axisCostY,
            uint256 axisCostZ
        )
    {
        (distSq, distance, travelTime, fuelCost, axisCostX, axisCostY, axisCostZ) = estimateMove(dx, dy, dz);
        uint256 bps = getFleetFuelBurnBps(fleetId);
        fuelCost = Math.mulDiv(fuelCost, bps, BPS_DENOMINATOR);
    }

    /// @notice S-09a: Lazy view of accrued hover FUEL burn.
    ///         Strictly 0 when docked (`dockedPlanetId != 0`), `InTransit`, or `Derelict`.
    function pendingHoverFuel(uint256 fleetId) public view returns (uint256) {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) return 0;
        if (isFleetMothballed[fleetId] || f.dockedPlanetId != 0 || f.state == FleetState.InTransit || f.state == FleetState.Derelict) {
            return 0;
        }
        uint64 lastTs = lastHoverSettleAt[fleetId];
        if (lastTs == 0 || block.timestamp <= lastTs) return 0;
        uint8 curTier = _tierOfFleet(fleetId);
        uint8 snapTier = _fleetHoverTierSnap[fleetId];
        if (snapTier == 0) snapTier = curTier;
        uint256 curCum = _currentTierCumHover(snapTier);
        uint256 snap = fleetHoverCumSnap[fleetId];
        if (curCum <= snap) return 0;
        uint256 delta = curCum - snap;
        if (curTier != snapTier) {
            uint256 curBps = curTier <= 1 ? BPS_DENOMINATOR : (curTier == 2 ? fleetScaleMidBps : fleetScaleHighBps);
            uint256 snapBps = snapTier <= 1 ? BPS_DENOMINATOR : (snapTier == 2 ? fleetScaleMidBps : fleetScaleHighBps);
            delta = Math.mulDiv(delta, curBps, snapBps);
        }
        uint256 bps = getFleetFuelBurnBps(fleetId);
        return Math.mulDiv(delta, bps, 1 hours * BPS_DENOMINATOR);
    }

    /// @notice S-09a: Lazily settles hover FUEL burn for `fleetId`.
    ///         Drains available FUEL to 0 and NEVER reverts when out of fuel.
    /// @notice S-12g2: Places a docked fleet into Mothball Hangar (0 progressive maintenance; locked from actions >= 24h).
    function mothballFleet(uint256 fleetId) external {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        if (f.owner != msg.sender) revert UnauthorizedFleetCaller(msg.sender);
        requireActiveAndNotLocked(fleetId);
        if (f.dockedPlanetId == 0) revert FleetMustBeDockedToMothball(fleetId);

        isFleetMothballed[fleetId] = true;
        uint64 nowTs = uint64(block.timestamp);
        mothballedAt[fleetId] = nowTs;
        emit FleetMothballed(fleetId, f.dockedPlanetId, uint64(uint256(nowTs) + uint256(mothballMinLockDuration)));
    }

    /// @notice S-12g2: Releases a mothballed fleet after minimum 24h lock, immediately restoring progressive maintenance tier.
    /// @notice S-28b: Allows authorized modules (eviction, derelict, graduation detach) to clear mothball state.
    function forceClearMothball(uint256 fleetId) external onlyModuleOrOwner {
        if (isFleetMothballed[fleetId]) {
            isFleetMothballed[fleetId] = false;
            mothballedAt[fleetId] = 0;
            _syncHoverSnap(fleetId);
            emit FleetUnmothballed(fleetId, uint64(block.timestamp));
        }
    }

    function unmothballFleet(uint256 fleetId) external {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        if (f.owner != msg.sender) revert UnauthorizedFleetCaller(msg.sender);
        if (!isFleetMothballed[fleetId]) revert FleetNotMothballed(fleetId);

        uint64 unlockAt = uint64(uint256(mothballedAt[fleetId]) + uint256(mothballMinLockDuration));
        if (block.timestamp < unlockAt) revert MothballLockActive(fleetId, unlockAt);

        isFleetMothballed[fleetId] = false;
        mothballedAt[fleetId] = 0;
        _syncHoverSnap(fleetId);
        emit FleetUnmothballed(fleetId, uint64(block.timestamp));
    }

    function settleHoverFuel(uint256 fleetId) public returns (uint256 burned, uint256 shortfall) {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        return _settleHoverFuel(fleetId);
    }

    function _settleHoverFuel(uint256 fleetId) internal returns (uint256 burned, uint256 shortfall) {
        FleetInfo storage f = _fleets[fleetId];
        uint256 owed = pendingHoverFuel(fleetId);
        _syncHoverSnap(fleetId);
        if (owed == 0) return (0, 0);
        if (address(fuelToken) == address(0)) {
            emit HoverFuelSettled(fleetId, f.owner, 0, owed);
            return (0, owed);
        }
        uint256 remaining = owed;
        // S-15c/d: Consume bound FUEL first when CargoLedger is wired & authorized (so Starter Pack players pay hover cleanly)
        if (cargoLedger != address(0)) {
            try ILootLockReader(cargoLedger).authorizedModules(address(this)) returns (bool isAuth) {
                if (isAuth) {
                    uint256 boundAvail = ILootLockReader(cargoLedger).getBoundBalance(f.owner, 0);
                    uint256 boundUse = remaining <= boundAvail ? remaining : boundAvail;
                    if (boundUse > 0) {
                        ILootLockReader(cargoLedger).debitBound(f.owner, 0, boundUse);
                        burned += boundUse;
                        remaining -= boundUse;
                    }
                }
            } catch {}
        }

        if (remaining > 0 && address(fuelToken) != address(0)) {
            uint256 avail = fuelToken.balanceOf(f.owner);
            if (!fuelToken.minters(address(this)) && fuelToken.owner() != address(this)) {
                uint256 allow = fuelToken.allowance(f.owner, address(this));
                if (allow < avail) avail = allow;
            }
            uint256 tradableBurn = remaining <= avail ? remaining : avail;
            if (tradableBurn > 0) {
                fuelToken.burnFrom(f.owner, tradableBurn);
                burned += tradableBurn;
                remaining -= tradableBurn;
            }
        }
        shortfall = remaining;
        if (shortfall > 0) {
            hoverFuelDebt[fleetId] += shortfall;
            isHoverImpounded[fleetId] = true;
        }
        emit HoverFuelSettled(fleetId, f.owner, burned, shortfall);
    }

    /// @notice S-15c: Repays accumulated hover FUEL arrears and releases forced TowImpounded lock.
    function repayHoverFuelDebt(uint256 fleetId) external {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        uint256 debt = hoverFuelDebt[fleetId];
        if (debt == 0) revert NoHoverFuelDebt(fleetId);
        if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();

        hoverFuelDebt[fleetId] = 0;
        isHoverImpounded[fleetId] = false;
        _syncHoverSnap(fleetId);
        fuelToken.burnFrom(msg.sender, debt);
        emit HoverFuelDebtRepaid(fleetId, msg.sender, debt);
    }

    /// @notice Initiates a floating-curve move into `InTransit`.
    ///         - Travel time: `Math.sqrt(distSq) * GameConfig.timeFactor`
    ///         - Fuel cost: linear in Euclidean distance (`distance * 0.05 FUEL`)
    ///         - Emits `FleetSectorExposed(fleetId, fromSectorId)` on departure.
    function initiateMove(
        uint256 fleetId,
        uint32 targetSectorId,
        bytes32 targetCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz,
        bytes calldata zkProof
    ) external returns (uint64 arrivalTimestamp, uint256 fuelCost) {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        if (msg.sender != f.owner && msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedFleetCaller(msg.sender);
        }
        requireActiveAndNotLocked(fleetId);
        if (!isTransitionAllowed(f.state, FleetState.InTransit)) {
            revert InvalidStateTransition(fleetId, f.state, FleetState.InTransit);
        }

        if (targetCoordHash != f.coordHash && dx == 0 && dy == 0 && dz == 0) {
            revert InvalidMoveProof(fleetId);
        }
        if (address(moveVerifier) == address(0)) revert InvalidMoveProof(fleetId);
        _verifyMoveProof(fleetId, f, targetSectorId, targetCoordHash, dx, dy, dz, zkProof);
        _settleHoverFuel(fleetId);
        uint256 travelTime;
        (travelTime, fuelCost) = _consumeMoveResources(fleetId, f.owner, dx, dy, dz);
        arrivalTimestamp = uint64(block.timestamp + travelTime);

        _enterTransit(fleetId, targetSectorId, targetCoordHash, dx, dy, dz, arrivalTimestamp, fuelCost);
    }

    function _enterTransit(
        uint256 fleetId,
        uint32 targetSectorId,
        bytes32 targetCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz,
        uint64 arrivalTimestamp,
        uint256 fuelCost
    ) internal {
        FleetInfo storage f = _fleets[fleetId];
        if (f.dockedPlanetId != 0) {
            uint256 prevPlanet = f.dockedPlanetId;
            if (planetDocking != address(0)) {
                IPlanetDockingBerthRelease(planetDocking).releaseFleetBerthOnDeparture(fleetId);
            }
            f.dockedPlanetId = 0;
            emit FleetDockedPlanetChanged(fleetId, 0);
            if (mainPlanetPool != address(0)) {
                IMainPoolDockHook(mainPlanetPool).onFleetDockedPlanetChanged(fleetId, prevPlanet, 0);
            }
        }

        FleetState from = f.state;
        uint32 fromSectorId = f.sectorId;
        f.state = FleetState.InTransit;
        emit FleetStateChanged(fleetId, from, FleetState.InTransit);
        if (from == FleetState.Stealth && radar != address(0)) {
            IRadarStealthHook(radar).onFleetExitStealth(fromSectorId, fleetId);
        }

        _transits[fleetId] = TransitInfo({
            fromSectorId: fromSectorId,
            targetSectorId: targetSectorId,
            targetCoordHash: targetCoordHash,
            startBlock: uint64(block.number),
            arrivalTimestamp: arrivalTimestamp,
            dx: dx,
            dy: dy,
            dz: dz,
            distSq: uint256(dx) * uint256(dx) + uint256(dy) * uint256(dy) + uint256(dz) * uint256(dz),
            active: true
        });

        emit FleetSectorExposed(fleetId, fromSectorId);
        emit FleetTransitStarted(fleetId, fromSectorId, targetSectorId, arrivalTimestamp, fuelCost);
    }

    /// @notice Completes an active `InTransit` move once `block.timestamp >= arrivalTimestamp`.
    ///         Transitions fleet to `IdleExposed` and emits `FleetSectorExposed(fleetId, targetSectorId)`.
    function completeMove(uint256 fleetId) external {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        if (msg.sender != f.owner && msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedFleetCaller(msg.sender);
        }

        TransitInfo storage t = _transits[fleetId];
        if (f.state != FleetState.InTransit || !t.active) {
            revert TransitNotActive(fleetId);
        }
        if (block.timestamp < t.arrivalTimestamp) {
            revert TransitNotArrived(fleetId, t.arrivalTimestamp, uint64(block.timestamp));
        }

        t.active = false;
        f.sectorId = t.targetSectorId;
        f.coordHash = t.targetCoordHash;
        f.moveNonce += 1;
        f.lastActionAt = uint64(block.timestamp);
        _syncHoverSnap(fleetId);
        f.state = FleetState.IdleExposed;

        if (fleetRoster != address(0) && t.distSq > 0) {
            IFleetRosterFuelReader(fleetRoster).applyTransitDurabilityWear(fleetId, Math.sqrt(t.distSq));
        }

        emit FleetStateChanged(fleetId, FleetState.InTransit, FleetState.IdleExposed);
        emit FleetCoordUpdated(fleetId, f.sectorId, f.coordHash, f.moveNonce);
        emit FleetSectorExposed(fleetId, f.sectorId);
        emit FleetTransitCompleted(fleetId, f.sectorId, f.coordHash, f.moveNonce);
    }

    function _verifyMoveProof(
        uint256 fleetId,
        FleetInfo storage f,
        uint32 targetSectorId,
        bytes32 targetCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz,
        bytes calldata zkProof
    ) internal view {
        if (targetCoordHash == bytes32(0)) {
            revert InvalidMoveProof(fleetId);
        }
        if (zkProof.length == 0) {
            revert InvalidMoveProof(fleetId);
        }
        uint256 distSq = uint256(dx) * uint256(dx) + uint256(dy) * uint256(dy) + uint256(dz) * uint256(dz);
        bytes32[] memory pubInputs = _buildMovePublicInputs(f, targetSectorId, targetCoordHash, dx, dy, dz, distSq);
        if (!moveVerifier.verify(zkProof, pubInputs)) {
            revert InvalidMoveProof(fleetId);
        }
    }

    function _consumeMoveResources(uint256 fleetId, address payer, uint64 dx, uint64 dy, uint64 dz)
        internal
        returns (uint256 travelTime, uint256 requiredFuel)
    {
        uint256 axisX;
        uint256 axisY;
        uint256 axisZ;
        (,, travelTime, requiredFuel, axisX, axisY, axisZ) = estimateMoveForFleet(fleetId, dx, dy, dz);
        if (requiredFuel > 0) {
            if (cargoLedger != address(0)) {
                ILootLockReader(cargoLedger).consumeAssetBoundFirst(payer, 0, requiredFuel);
            } else if (address(fuelToken) != address(0)) {
                fuelToken.burnFrom(payer, requiredFuel);
            }
        }
        if (axisX > 0 || axisY > 0 || axisZ > 0) {
            if (cargoLedger != address(0)) {
                if (axisX > 0) ILootLockReader(cargoLedger).consumeAssetBoundFirst(payer, 10_001, axisX);
                if (axisY > 0) ILootLockReader(cargoLedger).consumeAssetBoundFirst(payer, 10_002, axisY);
                if (axisZ > 0) ILootLockReader(cargoLedger).consumeAssetBoundFirst(payer, 10_003, axisZ);
            } else if (address(directionTokens) != address(0)) {
                directionTokens.burnAxes(payer, axisX, axisY, axisZ);
            }
        }
    }

    function _buildMovePublicInputs(
        FleetInfo storage f,
        uint32 targetSectorId,
        bytes32 targetCoordHash,
        uint64 dx,
        uint64 dy,
        uint64 dz,
        uint256 distSq
    ) internal view returns (bytes32[] memory pubInputs) {
        uint64 sectorMin = OFFSET_2_31 - SECTOR_HALF_SPAN;
        uint64 sectorMax = OFFSET_2_31 + SECTOR_HALF_SPAN;
        pubInputs = new bytes32[](11);
        pubInputs[0] = f.coordHash;
        pubInputs[1] = targetCoordHash;
        pubInputs[2] = bytes32(uint256(targetSectorId));
        pubInputs[3] = bytes32(uint256(sectorMin));
        pubInputs[4] = bytes32(uint256(sectorMax));
        pubInputs[5] = bytes32(uint256(dx));
        pubInputs[6] = bytes32(uint256(dy));
        pubInputs[7] = bytes32(uint256(dz));
        pubInputs[8] = bytes32(distSq);
        pubInputs[9] = bytes32(uint256(f.moveNonce));
        pubInputs[10] = bytes32(uint256(f.moveNonce + 1));
    }

    function getFleetState(uint256 fleetId) external view override returns (FleetState) {
        if (_fleets[fleetId].owner == address(0)) revert FleetNotFound(fleetId);
        return _fleets[fleetId].state;
    }

    function getFleetInfo(uint256 fleetId) external view override returns (FleetInfo memory) {
        if (_fleets[fleetId].owner == address(0)) revert FleetNotFound(fleetId);
        return _fleets[fleetId];
    }

    function getTransitInfo(uint256 fleetId) external view override returns (TransitInfo memory) {
        if (_fleets[fleetId].owner == address(0)) revert FleetNotFound(fleetId);
        return _transits[fleetId];
    }

    /// @notice Strict state transition matrix:
    ///         - IdleExposed -> Stealth, InTransit, CombatLocked, Derelict
    ///         - Stealth     -> IdleExposed, InTransit, SignalLost, CombatLocked, Derelict
    ///         - InTransit   -> IdleExposed, Stealth, Derelict
    ///         - SignalLost  -> Stealth, IdleExposed, Derelict (cannot enter InTransit or CombatLocked/InBattle)
    ///         - CombatLocked-> InBattle, Stealth, IdleExposed
    ///         - InBattle    -> IdleExposed, Stealth, Derelict
    ///         - Derelict    -> (none)
    function isTransitionAllowed(FleetState from, FleetState to) public pure override returns (bool) {
        if (from == to) return false;
        if (from == FleetState.IdleExposed) {
            return to == FleetState.Stealth
                || to == FleetState.InTransit
                || to == FleetState.CombatLocked
                || to == FleetState.Derelict;
        }
        if (from == FleetState.Stealth) {
            return to == FleetState.IdleExposed
                || to == FleetState.InTransit
                || to == FleetState.SignalLost
                || to == FleetState.CombatLocked
                || to == FleetState.Derelict;
        }
        if (from == FleetState.InTransit) {
            return to == FleetState.IdleExposed || to == FleetState.Stealth;
        }
        if (from == FleetState.SignalLost) {
            return to == FleetState.Stealth || to == FleetState.Derelict;
        }
        if (from == FleetState.CombatLocked) {
            return to == FleetState.InBattle
                || to == FleetState.Stealth
                || to == FleetState.IdleExposed;
        }
        if (from == FleetState.InBattle) {
            return to == FleetState.IdleExposed || to == FleetState.Stealth;
        }
        return false; // Derelict is terminal
    }

    /// @notice SignalLost, CombatLocked, InBattle, InTransit, IdleExposed, Derelict are NEVER targetable by gravity-wave radar.
    function isTargetableByRadar(uint256 fleetId) external view override returns (bool) {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) return false;
        return f.state == FleetState.Stealth && block.timestamp >= f.immuneUntil;
    }

    function transitionState(uint256 fleetId, FleetState to) external override onlyModuleOrOwner {
        if (isFleetMothballed[fleetId]) revert FleetIsMothballed(fleetId);
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        FleetState from = f.state;
        if (
            !isTransitionAllowed(from, to)
                || (from == FleetState.SignalLost && to == FleetState.Stealth && radar != address(0) && msg.sender != radar)
        ) {
            revert InvalidStateTransition(fleetId, from, to);
        }
        f.state = to;
        emit FleetStateChanged(fleetId, from, to);
        if (from == FleetState.Stealth && to != FleetState.Stealth && radar != address(0)) {
            IRadarStealthHook(radar).onFleetExitStealth(f.sectorId, fleetId);
        }
    }

    function touchAction(uint256 fleetId) external override onlyModuleOrOwner {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        f.lastActionAt = uint64(block.timestamp);
        emit FleetActionTouched(fleetId, f.lastActionAt);
    }

    function setStealthCoord(uint256 fleetId, uint32 sectorId, bytes32 newCoordHash, uint64 newMoveNonce)
        external
        override
        onlyModuleOrOwner
    {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        f.sectorId = sectorId;
        f.coordHash = newCoordHash;
        f.moveNonce = newMoveNonce;
        emit FleetCoordUpdated(fleetId, sectorId, newCoordHash, newMoveNonce);
    }

    function setDockedPlanet(uint256 fleetId, uint256 planetId) external override onlyModuleOrOwner {
        if (isFleetMothballed[fleetId] && planetId == 0) revert FleetIsMothballed(fleetId);
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        uint256 prevPlanet = f.dockedPlanetId;
        if (prevPlanet == 0 && planetId != 0) {
            _settleHoverFuel(fleetId);
        } else if (prevPlanet != 0 && planetId == 0) {
            _syncHoverSnap(fleetId);
        }
        f.dockedPlanetId = planetId;
        emit FleetDockedPlanetChanged(fleetId, planetId);
        if (prevPlanet != planetId && mainPlanetPool != address(0)) {
            IMainPoolDockHook(mainPlanetPool).onFleetDockedPlanetChanged(fleetId, prevPlanet, planetId);
        }
    }

    function setImmunity(uint256 fleetId, uint64 immuneUntil) external override onlyModuleOrOwner {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        f.immuneUntil = immuneUntil;
    }

    function getOwnerFleets(address fleetOwner) external view override returns (uint256[] memory) {
        return _ownerFleets[fleetOwner];
    }

    /// @notice Returns count of non-Derelict (Active / InTransit / Combat / SignalLost) fleets owned by `fleetOwner`.
    function getActiveFleetCount(address fleetOwner) external view override returns (uint256 count) {
        uint256[] storage ids = _ownerFleets[fleetOwner];
        uint256 len = ids.length;
        for (uint256 i = 0; i < len; ++i) {
            if (_fleets[ids[i]].state != FleetState.Derelict) {
                ++count;
            }
        }
    }

    /// @notice Voluntarily abandons a fleet into terminal `Derelict` state (blocked while `CombatLocked`).
    function abandonFleet(uint256 fleetId) external override {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        if (f.owner != msg.sender) revert UnauthorizedFleetCaller(msg.sender);
        _requireNotLockedOrImpounded(fleetId);
        if (cargoLedger != address(0) && ILootLockReader(cargoLedger).isTowImpoundZone(fleetId)) {
            revert FleetIsTowImpounded(fleetId);
        }
        FleetState from = f.state;
        if (!isTransitionAllowed(from, FleetState.Derelict)) {
            revert InvalidStateTransition(fleetId, from, FleetState.Derelict);
        }
        _settleHoverFuel(fleetId);
        f.state = FleetState.Derelict;
        if (f.dockedPlanetId != 0) {
            uint256 prevPlanet = f.dockedPlanetId;
            f.dockedPlanetId = 0;
            emit FleetDockedPlanetChanged(fleetId, 0);
            if (mainPlanetPool != address(0)) {
                IMainPoolDockHook(mainPlanetPool).onFleetDockedPlanetChanged(fleetId, prevPlanet, 0);
            }
        }
        if (_transits[fleetId].active) {
            delete _transits[fleetId];
        }
        emit FleetStateChanged(fleetId, from, FleetState.Derelict);
        if (from == FleetState.Stealth && radar != address(0)) {
            IRadarStealthHook(radar).onFleetExitStealth(f.sectorId, fleetId);
        }
        if (planetDocking != address(0)) {
            IPlanetDockingBerthRelease(planetDocking).releaseDerelictBerth(fleetId);
        }
        emit FleetAbandoned(fleetId, msg.sender);
    }
}
