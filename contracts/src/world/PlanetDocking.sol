// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IFleetRoster} from "../interfaces/IFleetRoster.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {PlanetInfra} from "./PlanetInfra.sol";
import {FacilityRegistry} from "./FacilityRegistry.sol";

/// @title PlanetDocking
/// @notice Planet berth capacity, prepaid docking with anti-frontrunning `maxFeePerHour`, O(1) lazy eviction
///         to orbital safe zone, docked staking harvest (with R-06 A+B caps, shared vein reserve & 5%+owner tax),
///         planet vault, tow-beacon blacklist grandfathering, and R-06 Remote Recall Plan 1 (T-202, G-04a, S-02, R-06).
interface IFleetStateLockGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
}

contract PlanetDocking is Ownable {
    struct DockedHarvestSession {
        uint256 planetId;
        uint64 startedAt;
        uint64 lastClaimAt;
        bool active;
    }

    struct DockingStatus {
        uint256 planetId;
        uint64 dockedAt;
        uint64 paidUntilTimestamp;
        uint256 lockedFeePerHour;
        bool isDocked;
        bool inOrbitalSafeZone;
        uint256 orbitalSafePlanetId;
    }

    struct PlanetHarvestPool {
        uint256 accYieldPerShip;
        uint64 lastUpdateAt;
        uint256 totalStakedShips;
        uint256 ownerPendingYield;
        uint256 ownerShareBps;
        bool ownerShareCustom;
    }

    struct RemoteRecallOrder {
        uint256 fleetId;
        address owner;
        uint256 originPlanetId;
        uint256 destPlanetId;
        uint256 fuelPaid;
        uint256 axisTokensPaid;
        uint64 departedAt;
        uint64 arrivalAt;
        bool active;
        bool pendingMerge;
    }

    struct RollingDockWindow {
        uint64 windowStartAt;
        uint64 lastUndockAt;
        uint256 accumulatedSeconds;
        uint256 settledOvertimeSeconds;
    }

    struct MiningTaxSchedule {
        uint256 currentBps;
        uint256 pendingBps;
        uint64 effectiveAt;
        bool initialized;
    }

    uint256 public constant IDLE_EVICTION_AGE = 7 days;
    uint256 public constant DEFAULT_HARVEST_BASE_RATE = 10;
    uint64 public constant ORBITAL_SAFE_IMMUNITY = 24 hours;
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant ACC_PRECISION = 1e18;
    uint256 public constant MAX_OWNER_PRIORITY_BPS = 3_500; // S-09e: 35% owner priority share (adjustable downward only)
    uint256 public constant SYSTEM_TAX_BPS = 500; // 5% system tax
    uint256 public constant RECALL_FUEL_MULTIPLIER_BPS = 15_000; // 1.5x FUEL
    uint256 public constant RECALL_TIME_MULTIPLIER_BPS = 12_500; // 1.25x travel time
    uint16 public constant TOKEN_X = 10_001;
    uint16 public constant TOKEN_Y = 10_002;
    uint16 public constant TOKEN_Z = 10_003;

    uint256 public immutable maxBerthsPerPlanet;
    IFleetState public immutable fleetState;

    PlanetNFT public planets;
    ICargoLedger public cargoLedger;
    GameConfig public gameConfig;
    PlanetInfra public planetInfra;
    FuelToken public fuelToken;
    DirectionTokens public resourceTokens;
    FacilityRegistry public facilityRegistry;
    IFleetRoster public fleetRoster;

    // R-06 outer-planet staking A+B controls
    bool public outerStakingLimitsEnabled;
    uint8 public maxDispatchedMiners = 3;

    // planetId => docked fleetIds
    mapping(uint256 => uint256[]) private _planetBerths;
    // fleetId => index+1 in _planetBerths[planetId]
    mapping(uint256 => uint256) private _berthIndexPlusOne;
    // fleetId => active docked staking harvest session
    mapping(uint256 => DockedHarvestSession) public harvestSessions;
    // owner => planetId => staked fleetId (A: max 1 fleet per planet per account)
    mapping(address => mapping(uint256 => uint256)) public accountPlanetStakedFleet;
    // owner => active dispatched miners count (B: global maxDispatchedMiners = 3)
    mapping(address => uint8) public activeDispatchedMiners;
    // fleetId => S-02 prepaid docking & orbital safe zone state
    mapping(uint256 => DockingStatus) private _dockingStatus;
    // planetId => user => resourceId => escrowed vault balance (S-02 blacklist grandfathering)
    mapping(uint256 => mapping(address => mapping(uint16 => uint256))) public vaultBalance;
    // fleetId => planetId bound as tow beacon (S-02 blacklist grandfathering)
    mapping(uint256 => uint256) public boundTowBeaconPlanet;
    // planetId => whether planet is public (eligible for Remote Recall Plan 1)
    mapping(uint256 => bool) public isPublicPlanet;
    // fleetId => R-06 Remote Recall Plan 1 order & pending-merge staging
    mapping(uint256 => RemoteRecallOrder) private _remoteRecalls;
    // planetId => S-09e MasterChef crowding-share pool
    mapping(uint256 => PlanetHarvestPool) private _planetPools;
    // fleetId => S-09e MasterChef reward debt & ship-count harvest weight
    mapping(uint256 => uint256) public fleetRewardDebt;
    mapping(uint256 => uint256) public fleetPendingSaved;
    mapping(uint256 => uint256) public fleetMiningShips;
    // planetId => optional custom ship-count harvest slot cap (defaults to berthCapForPlanet when 0)
    mapping(uint256 => uint256) public planetHarvestShipSlotCap;

    // S-11b: 14-day rolling window progressive docking fee (>7d triggers progressive FUEL fee; requires 24h undocked to reset)
    bool public rollingDockFeeEnabled = true;
    uint256 public rollingWindowDuration = 14 days;
    uint256 public rollingFreeDuration = 7 days;
    uint256 public rollingResetUndockDuration = 24 hours;
    uint256 public rollingBaseFeePerHour = 1e18;
    mapping(uint256 => RollingDockWindow) private _rollingWindows;

    // S-11c: Planet owner custom mining tax (5%-15%), 24h timelock, locked at harvest session entry
    uint256 public constant MIN_OWNER_MINING_TAX_BPS = 500;
    uint256 public constant MAX_OWNER_MINING_TAX_BPS = 1_500;
    uint256 public constant DEFAULT_OWNER_MINING_TAX_BPS = 500;
    uint64 public constant MINING_TAX_TIMELOCK = 24 hours;
    mapping(uint256 => MiningTaxSchedule) public planetMiningTax;
    mapping(uint256 => uint256) public fleetLockedMiningTaxBps;
    // S-12e: Pioneer-only fleets harvest at 50% efficiency vs 100% mass-produced warships
    uint256 public pioneerMiningEfficiencyBps = 5_000;

    error UnauthorizedFleetOwner();
    error AlreadyDocked(uint256 fleetId, uint256 planetId);
    error FleetNotDocked(uint256 fleetId);
    error BerthsFullCandidateRequired(uint256 planetId);
    error CandidateNotDockedHere(uint256 candidateId, uint256 planetId);
    error CandidateStillActive(uint256 candidateId, uint256 lastActionAt);
    error HarvestModulesNotConfigured();
    error HarvestSessionAlreadyActive(uint256 fleetId);
    error HarvestSessionNotActive(uint256 fleetId);
    error PlanetStakingLimitReached(uint256 planetId, address player, uint256 existingFleetId);
    error GlobalDispatchedMinerCapReached(address player, uint8 activeCount, uint8 cap);
    error InvalidDockingDuration();
    error BlacklistedByPlanet(uint256 planetId, address user);
    error PlanetNotPublic(uint256 planetId);
    error DockingFeeExceedsMax(uint256 planetId, uint256 currentFeePerHour, uint256 maxFeePerHour);
    error BoundFuelForbiddenForDockingFee(address payer, uint256 required, uint256 unboundBalance, uint256 boundBalance);
    error FuelTokenNotConfigured();
    error ResourceTokensNotConfigured();
    error ZeroAmount();
    error InsufficientVaultBalance(uint256 planetId, address user, uint16 resourceId, uint256 available, uint256 requested);
    error VaultWithdrawLootLocked(uint256 fleetId);
    error NoBoundTowBeacon(uint256 fleetId);
    error RemoteRecallRequiresPublicPlanet(uint256 originPlanetId, uint256 destPlanetId);
    error RemoteRecallZeroDistance();
    error RemoteRecallAlreadyActive(uint256 fleetId);
    error RemoteRecallNotActive(uint256 fleetId);
    error RemoteRecallStillInTransit(uint256 fleetId, uint64 arrivalAt);
    error RemoteRecallNotPendingMerge(uint256 fleetId);
    error OwnerShareExceedsMax(uint256 requestedBps, uint256 maxBps);
    error OnlyPlanetOwner(address caller, uint256 planetId);
    error HarvestShipSlotsFull(uint256 planetId, uint256 usedSlots, uint256 fleetShips, uint256 slotCap);
    error NoOwnerPriorityYield(uint256 planetId);
    error InvalidOwnerMiningTaxBps(uint256 bps);

    event FleetDocked(uint256 indexed planetId, uint256 indexed fleetId);
    event FleetDockedPrepaid(
        uint256 indexed planetId,
        uint256 indexed fleetId,
        uint64 paidUntilTimestamp,
        uint256 feePerHour,
        uint256 totalFeePaid
    );
    event DockingExtended(
        uint256 indexed planetId,
        uint256 indexed fleetId,
        uint64 newPaidUntilTimestamp,
        uint256 feePerHour,
        uint256 totalFeePaid
    );
    event FleetUndocked(uint256 indexed planetId, uint256 indexed fleetId);
    event OwnerMiningTaxScheduled(uint256 indexed planetId, uint256 oldBps, uint256 newBps, uint64 effectiveAt);
    event ZombieFleetEvicted(uint256 indexed planetId, uint256 indexed evictedFleetId, address indexed by);
    event FleetEvictedToOrbitalSafeZone(
        uint256 indexed planetId, uint256 indexed evictedFleetId, address indexed by, uint64 immuneUntil
    );
    event DockedHarvestStarted(uint256 indexed planetId, uint256 indexed fleetId, uint64 startedAt);
    event DockedHarvestClaimed(uint256 indexed planetId, uint256 indexed fleetId, uint16 resourceId, uint256 amount);
    event OuterStakingYieldSettled(
        uint256 indexed planetId,
        uint256 indexed fleetId,
        uint16 resourceId,
        uint256 grossYield,
        uint256 systemTax,
        uint256 ownerTax,
        uint256 netYield
    );
    event DockedHarvestStopped(uint256 indexed planetId, uint256 indexed fleetId);
    event VaultDeposited(uint256 indexed planetId, address indexed user, uint16 indexed resourceId, uint256 amount);
    event VaultWithdrawn(uint256 indexed planetId, address indexed user, uint16 indexed resourceId, uint256 amount);
    event TowBeaconBound(uint256 indexed fleetId, uint256 indexed planetId);
    event TowBeaconCompletedAndUnbound(uint256 indexed fleetId, uint256 indexed planetId, bool wasBlacklisted);
    event PublicPlanetStatusUpdated(uint256 indexed planetId, bool isPublic);
    event RemoteRecallInitiated(
        uint256 indexed fleetId,
        uint256 indexed originPlanetId,
        uint256 indexed destPlanetId,
        uint256 fuelPaid,
        uint256 axisTokensPaid,
        uint64 arrivalAt
    );
    event RemoteRecallArrivedPendingMerge(uint256 indexed fleetId, uint256 indexed destPlanetId, address indexed owner);
    event RemoteRecallMerged(uint256 indexed fleetId, uint256 indexed destPlanetId, address indexed owner);
    event PlanetOwnerShareUpdated(uint256 indexed planetId, uint256 newOwnerShareBps);
    event PlanetHarvestSlotCapUpdated(uint256 indexed planetId, uint256 newSlotCap);
    event OwnerPriorityYieldClaimed(
        uint256 indexed planetId, address indexed owner, uint16 resourceId, uint256 amount
    );
    event RollingDockFeeSettled(uint256 indexed fleetId, address indexed owner, uint256 overtimeSeconds, uint256 feePaid);
    event RollingDockWindowReset(uint256 indexed fleetId, uint64 resetAt);
    event RollingDockFeeParamsUpdated(
        bool enabled, uint256 windowDuration, uint256 freeDuration, uint256 resetUndockDuration, uint256 baseFeePerHour
    );

    constructor(address _fleetState, uint256 _maxBerthsPerPlanet) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        maxBerthsPerPlanet = _maxBerthsPerPlanet;
    }

    function setPlanets(address _planets) external onlyOwner {
        planets = PlanetNFT(_planets);
    }

    function setCargoLedger(address _cargoLedger) external onlyOwner {
        cargoLedger = ICargoLedger(_cargoLedger);
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
    }

    function setPlanetInfra(address _planetInfra) external onlyOwner {
        planetInfra = PlanetInfra(_planetInfra);
    }

    function setFuelToken(address _fuelToken) external onlyOwner {
        fuelToken = FuelToken(_fuelToken);
    }

    function setResourceTokens(address _resourceTokens) external onlyOwner {
        resourceTokens = DirectionTokens(_resourceTokens);
    }

    function setFacilityRegistry(address _facilityRegistry) external onlyOwner {
        facilityRegistry = FacilityRegistry(_facilityRegistry);
    }

    function setFleetRoster(address _fleetRoster) external onlyOwner {
        fleetRoster = IFleetRoster(_fleetRoster);
    }

    function setPlanetHarvestShipSlotCap(uint256 planetId, uint256 cap) external onlyOwner {
        planetHarvestShipSlotCap[planetId] = cap;
        emit PlanetHarvestSlotCapUpdated(planetId, cap);
    }

    /// @notice S-09e: Planet owner priority share in bps (default 3500 = 35%, adjustable downward only).
    function getPlanetOwnerShareBps(uint256 planetId) public view returns (uint256) {
        PlanetHarvestPool storage pool = _planetPools[planetId];
        return pool.ownerShareCustom ? pool.ownerShareBps : MAX_OWNER_PRIORITY_BPS;
    }

    /// @notice S-09e: Planet owner can adjust priority share downward (0..3500 bps).
    function setPlanetOwnerShareBps(uint256 planetId, uint256 newBps) external {
        bool authorized = msg.sender == owner();
        if (!authorized && address(planets) != address(0)) {
            authorized = planets.ownerOf(planetId) == msg.sender;
        }
        if (!authorized) revert OnlyPlanetOwner(msg.sender, planetId);
        if (newBps > MAX_OWNER_PRIORITY_BPS) revert OwnerShareExceedsMax(newBps, MAX_OWNER_PRIORITY_BPS);

        _updatePlanetPool(planetId);
        PlanetHarvestPool storage pool = _planetPools[planetId];
        pool.ownerShareBps = newBps;
        pool.ownerShareCustom = true;
        emit PlanetOwnerShareUpdated(planetId, newBps);
    }

    /// @notice S-09e: Ship-count harvesting slot cap for a planet (defaults to berthCapForPlanet).
    function maxHarvestShipSlots(uint256 planetId) public view returns (uint256) {
        uint256 customCap = planetHarvestShipSlotCap[planetId];
        return customCap != 0 ? customCap : berthCapForPlanet(planetId);
    }

    /// @notice S-09e observable view: returns current MasterChef crowding-share pool state for `planetId`.
    function getPlanetHarvestPool(uint256 planetId) external view returns (PlanetHarvestPool memory pool) {
        pool = _planetPools[planetId];
        pool.ownerShareBps = getPlanetOwnerShareBps(planetId);
    }

    /// @notice S-09e: View of planet owner's accrued priority yield (35% default, capped by vein remaining).
    function pendingOwnerPriorityYield(uint256 planetId) public view returns (uint256 amount, uint16 resourceId) {
        if (address(planets) == address(0)) return (0, 0);
        (, uint16 rid,, uint8 maxScale) = planets.planetData(planetId);
        resourceId = rid;
        PlanetHarvestPool memory pool = _planetPools[planetId];
        amount = pool.ownerPendingYield;
        if (pool.totalStakedShips > 0 && pool.lastUpdateAt != 0 && block.timestamp > pool.lastUpdateAt) {
            uint256 grossPool = _computeGrossPoolYield(block.timestamp - uint256(pool.lastUpdateAt), maxScale);
            uint256 ownerCut = (grossPool * getPlanetOwnerShareBps(planetId)) / BPS_DENOMINATOR;
            amount += ownerCut;
        }
        if (address(facilityRegistry) != address(0)) {
            uint256 rem = facilityRegistry.getVeinRemaining(planetId, resourceId);
            if (amount > rem) amount = rem;
        }
    }

    /// @notice S-09e: Planet owner claims accrued priority share (subject to shared vein reserve).
    function claimOwnerPriorityYield(uint256 planetId) external returns (uint256 claimed) {
        if (address(planets) == address(0)) revert HarvestModulesNotConfigured();
        address pOwner = planets.ownerOf(planetId);
        if (pOwner != msg.sender) revert OnlyPlanetOwner(msg.sender, planetId);

        _updatePlanetPool(planetId);
        PlanetHarvestPool storage pool = _planetPools[planetId];
        uint256 owed = pool.ownerPendingYield;
        if (owed == 0) revert NoOwnerPriorityYield(planetId);
        pool.ownerPendingYield = 0;

        (, uint16 resourceId,,) = planets.planetData(planetId);
        if (address(facilityRegistry) != address(0)) {
            claimed = facilityRegistry.consumeVeinReserve(planetId, resourceId, owed);
        } else {
            claimed = owed;
        }
        if (claimed > 0 && address(resourceTokens) != address(0)) {
            resourceTokens.mint(pOwner, uint256(resourceId), claimed);
        }
        emit OwnerPriorityYieldClaimed(planetId, pOwner, resourceId, claimed);
    }

    function setOuterStakingLimitsEnabled(bool enabled) external onlyOwner {
        outerStakingLimitsEnabled = enabled;
    }

    function setMaxDispatchedMiners(uint8 maxMiners) external onlyOwner {
        maxDispatchedMiners = maxMiners;
    }

    function setRollingDockFeeParams(
        bool enabled,
        uint256 windowDuration,
        uint256 freeDuration,
        uint256 resetUndockDuration,
        uint256 baseFeePerHour
    ) external onlyOwner {
        rollingDockFeeEnabled = enabled;
        rollingWindowDuration = windowDuration;
        rollingFreeDuration = freeDuration;
        rollingResetUndockDuration = resetUndockDuration;
        rollingBaseFeePerHour = baseFeePerHour;
        emit RollingDockFeeParamsUpdated(enabled, windowDuration, freeDuration, resetUndockDuration, baseFeePerHour);
    }

    function quoteProgressiveOvertimeFee(uint256 fromOvertimeSec, uint256 toOvertimeSec)
        public
        view
        returns (uint256 fee)
    {
        if (!rollingDockFeeEnabled || toOvertimeSec <= fromOvertimeSec || rollingBaseFeePerHour == 0) {
            return 0;
        }
        uint256 tier1End = 72 hours;
        uint256 tier2End = 120 hours;

        if (fromOvertimeSec < tier1End) {
            uint256 end1 = toOvertimeSec < tier1End ? toOvertimeSec : tier1End;
            fee += ((end1 - fromOvertimeSec) * rollingBaseFeePerHour) / 1 hours;
        }
        if (toOvertimeSec > tier1End && fromOvertimeSec < tier2End) {
            uint256 start2 = fromOvertimeSec > tier1End ? fromOvertimeSec : tier1End;
            uint256 end2 = toOvertimeSec < tier2End ? toOvertimeSec : tier2End;
            fee += ((end2 - start2) * rollingBaseFeePerHour * 2) / 1 hours;
        }
        if (toOvertimeSec > tier2End) {
            uint256 start3 = fromOvertimeSec > tier2End ? fromOvertimeSec : tier2End;
            fee += ((toOvertimeSec - start3) * rollingBaseFeePerHour * 4) / 1 hours;
        }
    }

    function getRollingDockInfo(uint256 fleetId)
        public
        view
        returns (
            uint256 totalDockedSeconds,
            uint256 overtimeSeconds,
            uint256 pendingFeeFuel,
            uint64 lastUndockAt,
            bool canResetOnNextDock
        )
    {
        RollingDockWindow memory w = _rollingWindows[fleetId];
        DockingStatus memory st = _dockingStatus[fleetId];
        lastUndockAt = w.lastUndockAt;
        canResetOnNextDock = !st.isDocked && w.lastUndockAt > 0
            && block.timestamp >= uint256(w.lastUndockAt) + rollingResetUndockDuration;

        if (canResetOnNextDock) {
            return (0, 0, 0, lastUndockAt, true);
        }

        totalDockedSeconds = w.accumulatedSeconds;
        if (st.isDocked && st.dockedAt > 0 && block.timestamp > st.dockedAt) {
            totalDockedSeconds += block.timestamp - uint256(st.dockedAt);
        }
        if (totalDockedSeconds > rollingFreeDuration) {
            overtimeSeconds = totalDockedSeconds - rollingFreeDuration;
            pendingFeeFuel = quoteProgressiveOvertimeFee(w.settledOvertimeSeconds, overtimeSeconds);
        }
    }

    function settleRollingDockFee(uint256 fleetId) external returns (uint256 feePaid) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender && msg.sender != owner()) revert UnauthorizedFleetOwner();
        feePaid = _settleRollingDockInternal(fleetId, info.owner, false);
    }

    function setPublicPlanet(uint256 planetId, bool isPublic) external {
        bool authorized = msg.sender == owner();
        if (!authorized && address(planets) != address(0)) {
            authorized = planets.ownerOf(planetId) == msg.sender;
        }
        if (!authorized) revert UnauthorizedFleetOwner();
        isPublicPlanet[planetId] = isPublic;
        emit PublicPlanetStatusUpdated(planetId, isPublic);
    }

    function berthCapForPlanet(uint256 planetId) public view returns (uint256) {
        if (address(planetInfra) != address(0)) {
            return planetInfra.getBerthCap(planetId);
        }
        return maxBerthsPerPlanet;
    }

    function idleEvictionAge() public view returns (uint256) {
        return address(gameConfig) != address(0) ? gameConfig.derelictIdleSeconds() : IDLE_EVICTION_AGE;
    }

    function getDockedFleets(uint256 planetId) external view returns (uint256[] memory) {
        return _planetBerths[planetId];
    }

    function isDockedAt(uint256 fleetId, uint256 planetId) external view returns (bool) {
        if (planetId == 0) return false;
        return fleetState.getFleetInfo(fleetId).dockedPlanetId == planetId;
    }

    /// @notice S-08 observable view: returns true if `owner` has at least one fleet currently docked at `planetId`.
    function hasDockedFleetAt(address owner, uint256 planetId) external view returns (bool) {
        if (planetId == 0) return false;
        uint256[] memory ids = fleetState.getOwnerFleets(owner);
        for (uint256 i = 0; i < ids.length; ++i) {
            if (fleetState.getFleetInfo(ids[i]).dockedPlanetId == planetId) {
                return true;
            }
        }
        return false;
    }

    /// @notice S-02 observable view: returns full prepaid docking & orbital safe zone status for `fleetId`.
    function getDockingStatus(uint256 fleetId) external view returns (DockingStatus memory) {
        return _dockingStatus[fleetId];
    }

    /// @notice S-16 Docking Expiry (停泊期限) view for UI countdown & eviction eligibility.
    function getDockingExpiryInfo(uint256 fleetId)
        external
        view
        returns (bool isDocked, uint64 paidUntilTimestamp, bool isExpired, uint256 remainingSeconds)
    {
        DockingStatus memory st = _dockingStatus[fleetId];
        isDocked = st.isDocked;
        paidUntilTimestamp = st.paidUntilTimestamp;
        if (!isDocked) return (false, paidUntilTimestamp, false, 0);
        if (paidUntilTimestamp != 0 && block.timestamp > paidUntilTimestamp) {
            return (true, paidUntilTimestamp, true, 0);
        }
        if (paidUntilTimestamp != 0 && paidUntilTimestamp > block.timestamp) {
            return (true, paidUntilTimestamp, false, uint256(paidUntilTimestamp) - block.timestamp);
        }
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        uint256 idleAge = idleEvictionAge();
        bool idleExp = block.timestamp > info.lastActionAt && (block.timestamp - info.lastActionAt) > idleAge;
        return (true, 0, idleExp, 0);
    }

    /// @notice S-16 Permissionless Docking Eviction (停泊期限): evicts an expired or idle-zombie fleet
    ///         to the orbital safe zone (24h immunity) even when berths are not full.
    function evictExpiredFleet(uint256 planetId, uint256 candidateId) external {
        _evictToOrbitalSafeZone(planetId, candidateId);
    }

    /// @notice R-06 observable view: returns Remote Recall Plan 1 order & pending-merge staging status.
    function getRemoteRecallOrder(uint256 fleetId) external view returns (RemoteRecallOrder memory) {
        return _remoteRecalls[fleetId];
    }

    /// @notice S-02 prepaid docking (4-arg spec signature, no eviction candidate).
    function dockAtPlanet(uint256 fleetId, uint256 planetId, uint256 durationHours, uint256 maxFeePerHour) external {
        _dockPrepaid(fleetId, planetId, durationHours, maxFeePerHour, 0);
    }

    /// @notice S-02 prepaid docking with optional O(1) lazy eviction candidate when berths are full.
    function dockAtPlanet(
        uint256 fleetId,
        uint256 planetId,
        uint256 durationHours,
        uint256 maxFeePerHour,
        uint256 evictCandidateId
    ) external {
        _dockPrepaid(fleetId, planetId, durationHours, maxFeePerHour, evictCandidateId);
    }

    /// @notice Legacy 3-arg docking preserved for backwards compatibility (free / zero-hour legacy tests).
    function dockAtPlanet(uint256 fleetId, uint256 planetId, uint256 evictCandidateId) external {
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        _requirePlanetPublicOrOwner(planetId, msg.sender);
        _dockCore(fleetId, planetId, evictCandidateId, 0, 0);
    }

    /// @notice S-02: extends prepaid docking duration; blocks blacklisted users and guards against mempool fee hikes.
    function extendDocking(uint256 fleetId, uint256 additionalHours, uint256 maxFeePerHour) external {
        if (additionalHours == 0) revert InvalidDockingDuration();
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetNotDocked(fleetId);

        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }

        (uint256 feePerHour, uint256 totalFee) = _collectDockingFee(planetId, additionalHours, maxFeePerHour);

        DockingStatus storage st = _dockingStatus[fleetId];
        uint64 baseTs = st.paidUntilTimestamp > uint64(block.timestamp)
            ? st.paidUntilTimestamp
            : uint64(block.timestamp);
        uint64 newPaidUntil = uint64(uint256(baseTs) + additionalHours * 1 hours);
        st.paidUntilTimestamp = newPaidUntil;
        st.lockedFeePerHour = feePerHour;

        fleetState.touchAction(fleetId);
        emit DockingExtended(planetId, fleetId, newPaidUntil, feePerHour, totalFee);
    }

    /// @notice S-02 Planet Vault deposit: blocked for blacklisted users.
    function depositToVault(uint256 planetId, uint16 resourceId, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        if (address(resourceTokens) == address(0)) revert ResourceTokensNotConfigured();
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        resourceTokens.burn(msg.sender, uint256(resourceId), amount);
        vaultBalance[planetId][msg.sender][resourceId] += amount;
        emit VaultDeposited(planetId, msg.sender, resourceId, amount);
    }

    /// @notice S-02 Planet Vault withdrawal (Grandfathered): NEVER blocked by blacklist; blocked only if fleet is LootLocked.
    function withdrawFromVault(uint256 planetId, uint256 fleetId, uint16 resourceId, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        if (address(resourceTokens) == address(0)) revert ResourceTokensNotConfigured();
        if (fleetId != 0 && address(cargoLedger) != address(0) && cargoLedger.isLootLocked(fleetId)) {
            revert VaultWithdrawLootLocked(fleetId);
        }
        uint256 cur = vaultBalance[planetId][msg.sender][resourceId];
        if (cur < amount) {
            revert InsufficientVaultBalance(planetId, msg.sender, resourceId, cur, amount);
        }
        vaultBalance[planetId][msg.sender][resourceId] = cur - amount;
        resourceTokens.mint(msg.sender, uint256(resourceId), amount);
        emit VaultWithdrawn(planetId, msg.sender, resourceId, amount);
    }

    /// @notice S-02 Tow Beacon binding: blocked for blacklisted users.
    function bindTowBeacon(uint256 fleetId, uint256 planetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        boundTowBeaconPlanet[fleetId] = planetId;
        emit TowBeaconBound(fleetId, planetId);
    }

    /// @notice S-02 Tow Beacon completion (Grandfathered): even if caller was blacklisted after binding,
    ///         allows completing the final tow to the bound planet, then automatically unbinds the beacon.
    function completeTowToBeacon(uint256 fleetId) external returns (uint256 targetPlanetId) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        targetPlanetId = boundTowBeaconPlanet[fleetId];
        if (targetPlanetId == 0) revert NoBoundTowBeacon(fleetId);

        bool wasBlacklisted = address(planetInfra) != address(0) && planetInfra.isBlacklisted(targetPlanetId, msg.sender);
        boundTowBeaconPlanet[fleetId] = 0;

        emit TowBeaconCompletedAndUnbound(fleetId, targetPlanetId, wasBlacklisted);
    }

    /// @notice S-11c: Returns currently active owner mining tax in bps (5%-15% default 5%, respects 24h timelock).
    function getActiveOwnerMiningTaxBps(uint256 planetId) public view returns (uint256) {
        MiningTaxSchedule memory t = planetMiningTax[planetId];
        if (t.initialized) {
            if (t.pendingBps > 0 && t.effectiveAt > 0 && block.timestamp >= t.effectiveAt) {
                return t.pendingBps;
            }
            return t.currentBps;
        }
        if (address(planetInfra) != address(0)) {
            uint256 legacyTax = planetInfra.planetTaxBps(planetId);
            if (legacyTax > 0) return legacyTax;
        }
        return DEFAULT_OWNER_MINING_TAX_BPS;
    }

    /// @notice S-11c: Planet owner schedules a mining tax change (5%-15%), taking effect after 24h timelock.
    function scheduleOwnerMiningTaxBps(uint256 planetId, uint256 newTaxBps) external {
        if (address(planets) == address(0) || planets.ownerOf(planetId) != msg.sender) {
            revert OnlyPlanetOwner(msg.sender, planetId);
        }
        if (newTaxBps < MIN_OWNER_MINING_TAX_BPS || newTaxBps > MAX_OWNER_MINING_TAX_BPS) {
            revert InvalidOwnerMiningTaxBps(newTaxBps);
        }
        uint256 activeBps = getActiveOwnerMiningTaxBps(planetId);
        uint64 eff = uint64(block.timestamp + MINING_TAX_TIMELOCK);
        planetMiningTax[planetId] = MiningTaxSchedule({
            currentBps: activeBps,
            pendingBps: newTaxBps,
            effectiveAt: eff,
            initialized: true
        });
        emit OwnerMiningTaxScheduled(planetId, activeBps, newTaxBps, eff);
    }

    /// @notice Starts docked staking harvest for a physically docked fleet.
    ///         When `outerStakingLimitsEnabled` is true (R-06 A+B): enforces max 1 fleet per planet per account
    ///         and global `maxDispatchedMiners` (default 3).
    function startDockedHarvest(uint256 fleetId) external {
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        if (address(planets) == address(0) || address(cargoLedger) == address(0)) {
            revert HarvestModulesNotConfigured();
        }
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (info.dockedPlanetId == 0) revert FleetNotDocked(fleetId);
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(info.dockedPlanetId, msg.sender)) {
            revert BlacklistedByPlanet(info.dockedPlanetId, msg.sender);
        }
        if (info.state != IFleetState.FleetState.IdleExposed) {
            revert IFleetState.InvalidStateTransition(fleetId, info.state, IFleetState.FleetState.IdleExposed);
        }
        if (harvestSessions[fleetId].active) revert HarvestSessionAlreadyActive(fleetId);

        if (outerStakingLimitsEnabled) {
            uint256 existing = accountPlanetStakedFleet[msg.sender][info.dockedPlanetId];
            if (existing != 0) {
                revert PlanetStakingLimitReached(info.dockedPlanetId, msg.sender, existing);
            }
            uint8 curCount = activeDispatchedMiners[msg.sender];
            if (curCount >= maxDispatchedMiners) {
                revert GlobalDispatchedMinerCapReached(msg.sender, curCount, maxDispatchedMiners);
            }
        }

        uint256 ships = _fleetShipCount(fleetId);
        uint256 slotCap = maxHarvestShipSlots(info.dockedPlanetId);
        PlanetHarvestPool storage pool = _planetPools[info.dockedPlanetId];
        if (pool.totalStakedShips + ships > slotCap) {
            revert HarvestShipSlotsFull(info.dockedPlanetId, pool.totalStakedShips, ships, slotCap);
        }

        // S-09e MasterChef anti-sniping: settle prior pool accumulator BEFORE adding new ships
        _updatePlanetPool(info.dockedPlanetId);
        pool.totalStakedShips += ships;
        fleetMiningShips[fleetId] = ships;
        fleetRewardDebt[fleetId] = (ships * pool.accYieldPerShip) / ACC_PRECISION;
        fleetPendingSaved[fleetId] = 0;

        uint64 nowTs = uint64(block.timestamp);
        harvestSessions[fleetId] = DockedHarvestSession({
            planetId: info.dockedPlanetId,
            startedAt: nowTs,
            lastClaimAt: nowTs,
            active: true
        });
        fleetLockedMiningTaxBps[fleetId] = getActiveOwnerMiningTaxBps(info.dockedPlanetId);
        if (accountPlanetStakedFleet[msg.sender][info.dockedPlanetId] == 0) {
            accountPlanetStakedFleet[msg.sender][info.dockedPlanetId] = fleetId;
        }
        activeDispatchedMiners[msg.sender] += 1;

        fleetState.touchAction(fleetId);
        emit DockedHarvestStarted(info.dockedPlanetId, fleetId, nowTs);
    }

    /// @notice Pure lazy view of accrued MasterChef docked staking harvest for `fleetId`.
    function pendingDockedHarvest(uint256 fleetId) public view returns (uint256 amount, uint16 resourceId) {
        DockedHarvestSession memory s = harvestSessions[fleetId];
        if (!s.active || address(planets) == address(0)) return (0, 0);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.dockedPlanetId != s.planetId) return (0, 0);

        (, uint16 rid,, uint8 maxScale) = planets.planetData(s.planetId);
        resourceId = rid;

        PlanetHarvestPool memory pool = _planetPools[s.planetId];
        uint256 simAcc = pool.accYieldPerShip;
        if (pool.totalStakedShips > 0 && pool.lastUpdateAt != 0 && block.timestamp > pool.lastUpdateAt) {
            uint256 grossPool = _computeGrossPoolYield(block.timestamp - uint256(pool.lastUpdateAt), maxScale);
            uint256 ownerCut = (grossPool * getPlanetOwnerShareBps(s.planetId)) / BPS_DENOMINATOR;
            uint256 stakerPool = grossPool - ownerCut;
            simAcc += (stakerPool * ACC_PRECISION) / pool.totalStakedShips;
        }

        amount = _computePendingFleetAmount(fleetId, simAcc);

        if (address(facilityRegistry) != address(0)) {
            uint256 rem = facilityRegistry.getVeinRemaining(s.planetId, resourceId);
            if (amount > rem) amount = rem;
        }
    }

    /// @notice Claims MasterChef docked staking harvest directly into `fleetCargo[fleetId]`.
    ///         When `facilityRegistry` is wired (R-06/S-09e), deducts from shared `veinRemaining` (zero over-extraction),
    ///         burns 5% system tax, and pays planet owner tax before crediting net yield to fleet cargo.
    function claimDockedHarvest(uint256 fleetId) external returns (uint256 amount) {
        if (address(planets) == address(0) || address(cargoLedger) == address(0)) {
            revert HarvestModulesNotConfigured();
        }
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();

        DockedHarvestSession storage s = harvestSessions[fleetId];
        if (!s.active) revert HarvestSessionNotActive(fleetId);
        if (info.dockedPlanetId != s.planetId) revert FleetNotDocked(fleetId);

        amount = _settleFleetHarvestAmount(fleetId, s.planetId);

        (, uint16 resourceId,,) = planets.planetData(s.planetId);
        if (address(facilityRegistry) != address(0)) {
            uint256 rem = facilityRegistry.getVeinRemaining(s.planetId, resourceId);
            if (amount > rem) amount = rem;
        }
        s.lastClaimAt = uint64(block.timestamp);

        if (amount > 0) {
            if (address(facilityRegistry) != address(0)) {
                uint256 gross = facilityRegistry.consumeVeinReserve(s.planetId, resourceId, amount);
                uint256 sysTax = (gross * SYSTEM_TAX_BPS + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
                uint256 ownerTaxBps = fleetLockedMiningTaxBps[fleetId];
                uint256 ownerTax = ownerTaxBps > 0 ? (gross * ownerTaxBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR : 0;
                if (sysTax + ownerTax > gross) {
                    ownerTax = gross - sysTax;
                }
                uint256 netYield = gross - sysTax - ownerTax;

                if (ownerTax > 0 && address(resourceTokens) != address(0)) {
                    resourceTokens.mint(planets.ownerOf(s.planetId), uint256(resourceId), ownerTax);
                }
                if (netYield > 0) {
                    cargoLedger.creditFleetCargo(fleetId, resourceId, netYield);
                }
                amount = netYield;
                emit OuterStakingYieldSettled(s.planetId, fleetId, resourceId, gross, sysTax, ownerTax, netYield);
            } else {
                cargoLedger.creditFleetCargo(fleetId, resourceId, amount);
            }
        }
        fleetState.touchAction(fleetId);
        emit DockedHarvestClaimed(s.planetId, fleetId, resourceId, amount);
    }

    function stopDockedHarvest(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (!harvestSessions[fleetId].active) revert HarvestSessionNotActive(fleetId);
        _clearHarvestSession(fleetId);
        fleetState.touchAction(fleetId);
    }

    /// @notice Hook called on initiateMove / abandonFleet / voluntary undock (Grandfathered: never blocked by blacklist).
    function undock(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        _clearHarvestSession(fleetId);
        _undockInternal(fleetId, info.dockedPlanetId);
    }

    /// @notice R-06 Remote Recall Plan 1: remotely recalls a docked fleet between two PUBLIC planets.
    ///         Charges 1.5x FUEL (bound-first) + full axis tokens (dx/dy/dz) and applies 1.25x travel time.
    function initiateRemoteRecall(uint256 fleetId, uint256 destPlanetId, uint256 dx, uint256 dy, uint256 dz)
        external
        returns (uint64 arrivalAt, uint256 fuelPaid, uint256 axisTokensPaid)
    {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        uint256 originPlanetId = info.dockedPlanetId;
        if (originPlanetId == 0) revert FleetNotDocked(fleetId);
        if (_remoteRecalls[fleetId].active) revert RemoteRecallAlreadyActive(fleetId);
        if (!isPublicPlanet[originPlanetId] || !isPublicPlanet[destPlanetId]) {
            revert RemoteRecallRequiresPublicPlanet(originPlanetId, destPlanetId);
        }
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(destPlanetId, msg.sender)) {
            revert BlacklistedByPlanet(destPlanetId, msg.sender);
        }

        uint256 dist = dx + dy + dz;
        if (dist == 0) revert RemoteRecallZeroDistance();

        fuelPaid = (dist * 1e18 * RECALL_FUEL_MULTIPLIER_BPS) / BPS_DENOMINATOR;
        axisTokensPaid = dist;

        _burnFuelBoundFirst(msg.sender, fuelPaid);
        if (dx > 0) _burnResourceBoundFirst(msg.sender, TOKEN_X, dx);
        if (dy > 0) _burnResourceBoundFirst(msg.sender, TOKEN_Y, dy);
        if (dz > 0) _burnResourceBoundFirst(msg.sender, TOKEN_Z, dz);

        _clearHarvestSession(fleetId);
        _undockInternal(fleetId, originPlanetId);

        uint256 timeFactor = address(gameConfig) != address(0) ? gameConfig.getConfig().timeFactor : 6;
        uint256 travelSeconds = (dist * timeFactor * RECALL_TIME_MULTIPLIER_BPS) / BPS_DENOMINATOR;
        arrivalAt = uint64(block.timestamp + travelSeconds);

        fleetState.transitionState(fleetId, IFleetState.FleetState.InTransit);
        fleetState.touchAction(fleetId);

        _remoteRecalls[fleetId] = RemoteRecallOrder({
            fleetId: fleetId,
            owner: msg.sender,
            originPlanetId: originPlanetId,
            destPlanetId: destPlanetId,
            fuelPaid: fuelPaid,
            axisTokensPaid: axisTokensPaid,
            departedAt: uint64(block.timestamp),
            arrivalAt: arrivalAt,
            active: true,
            pendingMerge: false
        });

        emit RemoteRecallInitiated(fleetId, originPlanetId, destPlanetId, fuelPaid, axisTokensPaid, arrivalAt);
    }

    /// @notice Completes arrival of a Remote Recall Plan 1 flight into pending-merge staging (occupies 0 berths).
    function completeRemoteRecall(uint256 fleetId) external {
        RemoteRecallOrder storage order = _remoteRecalls[fleetId];
        if (!order.active) revert RemoteRecallNotActive(fleetId);
        if (block.timestamp < order.arrivalAt) revert RemoteRecallStillInTransit(fleetId, order.arrivalAt);

        order.active = false;
        order.pendingMerge = true;

        fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        fleetState.touchAction(fleetId);

        emit RemoteRecallArrivedPendingMerge(fleetId, order.destPlanetId, order.owner);
    }

    /// @notice Merges/claims a fleet out of pending-merge staging at its destination public planet.
    function mergeRecalledFleet(uint256 fleetId) external {
        RemoteRecallOrder storage order = _remoteRecalls[fleetId];
        if (order.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (!order.pendingMerge) revert RemoteRecallNotPendingMerge(fleetId);

        uint256 dest = order.destPlanetId;
        order.pendingMerge = false;
        fleetState.touchAction(fleetId);

        emit RemoteRecallMerged(fleetId, dest, msg.sender);
    }

    function _dockPrepaid(
        uint256 fleetId,
        uint256 planetId,
        uint256 durationHours,
        uint256 maxFeePerHour,
        uint256 evictCandidateId
    ) internal {
        if (durationHours == 0) revert InvalidDockingDuration();
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        _requirePlanetPublicOrOwner(planetId, msg.sender);

        (uint256 feePerHour, uint256 totalFee) = _collectDockingFee(planetId, durationHours, maxFeePerHour);
        uint64 paidUntil = uint64(block.timestamp + durationHours * 1 hours);

        _dockCore(fleetId, planetId, evictCandidateId, paidUntil, feePerHour);
        emit FleetDockedPrepaid(planetId, fleetId, paidUntil, feePerHour, totalFee);
    }

    function _requirePlanetPublicOrOwner(uint256 planetId, address caller) internal view {
        if (address(planetInfra) == address(0)) return;
        if (planetInfra.isPlanetCoordsPublic(planetId)) return;
        if (address(planets) != address(0)) {
            if (planets.ownerOf(planetId) == caller || planets.userOf(planetId) == caller) return;
        }
        revert PlanetNotPublic(planetId);
    }

    function _collectDockingFee(uint256 planetId, uint256 durationHours, uint256 maxFeePerHour)
        internal
        returns (uint256 feePerHour, uint256 totalFee)
    {
        bool isOwner = address(planets) != address(0) && planets.ownerOf(planetId) == msg.sender;
        if (isOwner) {
            return (0, 0);
        }
        feePerHour = address(planetInfra) != address(0) ? planetInfra.planetDockingFeePerHour(planetId) : 0;
        if (feePerHour > maxFeePerHour) {
            revert DockingFeeExceedsMax(planetId, feePerHour, maxFeePerHour);
        }
        totalFee = feePerHour * durationHours;
        if (totalFee > 0) {
            if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();
            uint256 unboundBal = fuelToken.balanceOf(msg.sender);
            if (unboundBal < totalFee && address(cargoLedger) != address(0)) {
                uint256 boundBal = cargoLedger.getBoundBalance(msg.sender, 0);
                if (boundBal > 0) {
                    revert BoundFuelForbiddenForDockingFee(msg.sender, totalFee, unboundBal, boundBal);
                }
            }
            address planetOwner = planets.ownerOf(planetId);
            fuelToken.transferFrom(msg.sender, planetOwner, totalFee);
        }
    }

    function _dockCore(
        uint256 fleetId,
        uint256 planetId,
        uint256 evictCandidateId,
        uint64 paidUntil,
        uint256 lockedFeePerHour
    ) internal {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (info.dockedPlanetId != 0) revert AlreadyDocked(fleetId, info.dockedPlanetId);

        if (info.state == IFleetState.FleetState.Stealth || info.state == IFleetState.FleetState.InTransit) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        } else if (info.state != IFleetState.FleetState.IdleExposed) {
            revert IFleetState.InvalidStateTransition(fleetId, info.state, IFleetState.FleetState.IdleExposed);
        }

        uint256[] storage berths = _planetBerths[planetId];
        if (berths.length >= berthCapForPlanet(planetId)) {
            if (evictCandidateId == 0) revert BerthsFullCandidateRequired(planetId);
            _evictToOrbitalSafeZone(planetId, evictCandidateId);
        }

        berths.push(fleetId);
        _berthIndexPlusOne[fleetId] = berths.length;
        fleetState.setDockedPlanet(fleetId, planetId);
        fleetState.touchAction(fleetId);

        RollingDockWindow storage rw = _rollingWindows[fleetId];
        if (rw.lastUndockAt > 0 && block.timestamp >= uint256(rw.lastUndockAt) + rollingResetUndockDuration) {
            rw.windowStartAt = uint64(block.timestamp);
            rw.accumulatedSeconds = 0;
            rw.settledOvertimeSeconds = 0;
            rw.lastUndockAt = 0;
            emit RollingDockWindowReset(fleetId, uint64(block.timestamp));
        } else if (rw.windowStartAt == 0) {
            rw.windowStartAt = uint64(block.timestamp);
        }

        _dockingStatus[fleetId] = DockingStatus({
            planetId: planetId,
            dockedAt: uint64(block.timestamp),
            paidUntilTimestamp: paidUntil,
            lockedFeePerHour: lockedFeePerHour,
            isDocked: true,
            inOrbitalSafeZone: false,
            orbitalSafePlanetId: 0
        });

        emit FleetDocked(planetId, fleetId);
    }

    /// @dev O(1) lazy eviction to the planet's orbital safe zone when prepaid period expired OR idle > 7 days.
    function _evictToOrbitalSafeZone(uint256 planetId, uint256 candidateId) internal {
        IFleetState.FleetInfo memory cand = fleetState.getFleetInfo(candidateId);
        if (cand.dockedPlanetId != planetId) revert CandidateNotDockedHere(candidateId, planetId);

        DockingStatus storage st = _dockingStatus[candidateId];
        bool paidExpired = st.paidUntilTimestamp != 0 && block.timestamp > st.paidUntilTimestamp;
        bool idleExpired = block.timestamp - cand.lastActionAt > idleEvictionAge();
        if (!paidExpired && !idleExpired) {
            revert CandidateStillActive(candidateId, cand.lastActionAt);
        }

        _clearHarvestSession(candidateId);
        _removeFromBerth(planetId, candidateId);
        fleetState.setDockedPlanet(candidateId, 0);

        uint64 targetImmune = uint64(block.timestamp + ORBITAL_SAFE_IMMUNITY);
        uint64 finalImmune = cand.immuneUntil > targetImmune ? cand.immuneUntil : targetImmune;
        fleetState.setImmunity(candidateId, finalImmune);

        // S-16: Record rolling dock accumulation & undock timestamp on eviction (non-reverting)
        RollingDockWindow storage rw = _rollingWindows[candidateId];
        if (st.isDocked && st.dockedAt > 0 && block.timestamp > st.dockedAt) {
            rw.accumulatedSeconds += block.timestamp - uint256(st.dockedAt);
        }
        rw.lastUndockAt = uint64(block.timestamp);

        st.planetId = 0;
        st.isDocked = false;
        st.inOrbitalSafeZone = true;
        st.orbitalSafePlanetId = planetId;

        emit ZombieFleetEvicted(planetId, candidateId, msg.sender);
        emit FleetEvictedToOrbitalSafeZone(planetId, candidateId, msg.sender, finalImmune);
    }

    function _clearHarvestSession(uint256 fleetId) internal {
        DockedHarvestSession storage s = harvestSessions[fleetId];
        if (!s.active) return;
        uint256 pid = s.planetId;

        _updatePlanetPool(pid);
        PlanetHarvestPool storage pool = _planetPools[pid];
        uint256 ships = fleetMiningShips[fleetId];
        if (ships == 0) ships = 1;
        if (pool.totalStakedShips >= ships) {
            pool.totalStakedShips -= ships;
        } else {
            pool.totalStakedShips = 0;
        }
        delete fleetMiningShips[fleetId];
        delete fleetRewardDebt[fleetId];
        delete fleetPendingSaved[fleetId];

        address fleetOwner = fleetState.getFleetInfo(fleetId).owner;
        if (accountPlanetStakedFleet[fleetOwner][pid] == fleetId) {
            delete accountPlanetStakedFleet[fleetOwner][pid];
        }
        if (activeDispatchedMiners[fleetOwner] > 0) {
            activeDispatchedMiners[fleetOwner] -= 1;
        }
        delete fleetLockedMiningTaxBps[fleetId];
        delete harvestSessions[fleetId];
        emit DockedHarvestStopped(pid, fleetId);
    }

    function _computePendingFleetAmount(uint256 fleetId, uint256 simAcc) internal view returns (uint256) {
        uint256 ships = fleetMiningShips[fleetId];
        if (ships == 0) ships = 1;
        uint256 accumulated = (ships * simAcc) / ACC_PRECISION;
        uint256 debt = fleetRewardDebt[fleetId];
        uint256 raw = fleetPendingSaved[fleetId] + (accumulated > debt ? accumulated - debt : 0);
        return (raw * getFleetHarvestEfficiencyBps(fleetId)) / BPS_DENOMINATOR;
    }

    function _settleFleetHarvestAmount(uint256 fleetId, uint256 planetId) internal returns (uint256 amount) {
        _updatePlanetPool(planetId);
        uint256 ships = fleetMiningShips[fleetId];
        if (ships == 0) ships = 1;
        uint256 accumulated = (ships * _planetPools[planetId].accYieldPerShip) / ACC_PRECISION;
        uint256 debt = fleetRewardDebt[fleetId];
        uint256 raw = fleetPendingSaved[fleetId] + (accumulated > debt ? accumulated - debt : 0);
        fleetPendingSaved[fleetId] = 0;
        fleetRewardDebt[fleetId] = accumulated;
        amount = (raw * getFleetHarvestEfficiencyBps(fleetId)) / BPS_DENOMINATOR;
    }

    function _updatePlanetPool(uint256 planetId) internal {
        if (address(planets) == address(0)) return;
        PlanetHarvestPool storage pool = _planetPools[planetId];
        uint64 nowTs = uint64(block.timestamp);
        if (pool.lastUpdateAt == 0 || pool.totalStakedShips == 0) {
            pool.lastUpdateAt = nowTs;
            return;
        }
        if (nowTs <= pool.lastUpdateAt) return;

        (,,, uint8 maxScale) = planets.planetData(planetId);
        uint256 grossPool = _computeGrossPoolYield(uint256(nowTs - pool.lastUpdateAt), maxScale);
        uint256 ownerCut = (grossPool * getPlanetOwnerShareBps(planetId)) / BPS_DENOMINATOR;
        uint256 stakerPool = grossPool - ownerCut;

        pool.ownerPendingYield += ownerCut;
        pool.accYieldPerShip += (stakerPool * ACC_PRECISION) / pool.totalStakedShips;
        pool.lastUpdateAt = nowTs;
    }

    function _computeGrossPoolYield(uint256 elapsedSeconds, uint8 maxScale) internal view returns (uint256) {
        uint256 scale = maxScale == 0 ? 1 : uint256(maxScale);
        uint256 baseRate = address(gameConfig) != address(0)
            ? gameConfig.getConfig().extractorBaseRatePerHour
            : DEFAULT_HARVEST_BASE_RATE;
        return (elapsedSeconds * baseRate * scale) / 1 hours;
    }

    /// @notice S-12e: Returns harvest efficiency bps for `fleetId` (5000 bps if Pioneer-only, 10000 bps with mass-produced ships).
    function getFleetHarvestEfficiencyBps(uint256 fleetId) public view returns (uint256) {
        if (address(fleetRoster) == address(0)) return BPS_DENOMINATOR;
        try fleetRoster.getFleetRoster(fleetId) returns (CombatMath.ShipUnit[] memory units) {
            if (units.length == 0) return BPS_DENOMINATOR;
            for (uint256 i = 0; i < units.length; ++i) {
                if (units[i].shipClass != IFleetState.ShipClass.Civilian) {
                    return BPS_DENOMINATOR;
                }
            }
            return pioneerMiningEfficiencyBps;
        } catch {
            return BPS_DENOMINATOR;
        }
    }

    function _fleetShipCount(uint256 fleetId) internal view returns (uint256) {
        if (address(fleetRoster) == address(0)) return 1;
        try fleetRoster.getFleetRoster(fleetId) returns (CombatMath.ShipUnit[] memory units) {
            return units.length > 0 ? units.length : 1;
        } catch {
            return 1;
        }
    }

    function _settleRollingDockInternal(uint256 fleetId, address fleetOwner, bool isUndocking)
        internal
        returns (uint256 feePaid)
    {
        DockingStatus storage st = _dockingStatus[fleetId];
        RollingDockWindow storage rw = _rollingWindows[fleetId];
        if (st.isDocked && st.dockedAt > 0 && block.timestamp > st.dockedAt) {
            rw.accumulatedSeconds += block.timestamp - uint256(st.dockedAt);
            st.dockedAt = uint64(block.timestamp);
        }
        if (rw.accumulatedSeconds > rollingFreeDuration) {
            uint256 overtime = rw.accumulatedSeconds - rollingFreeDuration;
            if (overtime > rw.settledOvertimeSeconds) {
                uint256 feeDue = quoteProgressiveOvertimeFee(rw.settledOvertimeSeconds, overtime);
                rw.settledOvertimeSeconds = overtime;
                if (feeDue > 0 && (address(fuelToken) != address(0) || address(cargoLedger) != address(0))) {
                    _burnFuelBoundFirst(fleetOwner, feeDue);
                    feePaid = feeDue;
                    emit RollingDockFeeSettled(fleetId, fleetOwner, overtime, feeDue);
                }
            }
        }
        if (isUndocking) {
            rw.lastUndockAt = uint64(block.timestamp);
        }
    }

    function _undockInternal(uint256 fleetId, uint256 planetId) internal {
        if (planetId == 0) return;
        address fleetOwner = fleetState.getFleetInfo(fleetId).owner;
        _settleRollingDockInternal(fleetId, fleetOwner, true);
        _removeFromBerth(planetId, fleetId);
        fleetState.setDockedPlanet(fleetId, 0);
        DockingStatus storage st = _dockingStatus[fleetId];
        st.planetId = 0;
        st.isDocked = false;
        st.paidUntilTimestamp = 0;
        st.lockedFeePerHour = 0;
        emit FleetUndocked(planetId, fleetId);
    }

    function _removeFromBerth(uint256 planetId, uint256 fleetId) internal {
        uint256 idxPlusOne = _berthIndexPlusOne[fleetId];
        if (idxPlusOne == 0) return;
        uint256 idx = idxPlusOne - 1;
        uint256[] storage berths = _planetBerths[planetId];
        uint256 lastIdx = berths.length - 1;
        if (idx != lastIdx) {
            uint256 movedId = berths[lastIdx];
            berths[idx] = movedId;
            _berthIndexPlusOne[movedId] = idx + 1;
        }
        berths.pop();
        delete _berthIndexPlusOne[fleetId];
    }

    function _burnFuelBoundFirst(address user, uint256 amount) internal {
        if (amount == 0) return;
        if (address(cargoLedger) != address(0)) {
            cargoLedger.consumeAssetBoundFirst(user, 0, amount);
        } else {
            if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();
            fuelToken.burnFrom(user, amount);
        }
    }

    function _burnResourceBoundFirst(address user, uint16 resourceId, uint256 amount) internal {
        if (amount == 0) return;
        if (address(cargoLedger) != address(0)) {
            cargoLedger.consumeAssetBoundFirst(user, resourceId, amount);
        } else {
            if (address(resourceTokens) == address(0)) revert ResourceTokensNotConfigured();
            resourceTokens.burn(user, uint256(resourceId), amount);
        }
    }
}
