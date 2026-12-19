// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IFleetRoster} from "../interfaces/IFleetRoster.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {IPlanetDockingTypes, IFleetStateLockGuard} from "../interfaces/IPlanetDockingTypes.sol";
import {PlanetDockingHarvestLib} from "../libraries/PlanetDockingHarvestLib.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {PlanetInfra} from "./PlanetInfra.sol";
import {FacilityRegistry} from "./FacilityRegistry.sol";

/// @title PlanetDocking
/// @notice Planet berth capacity, prepaid docking with anti-frontrunning `maxFeePerHour`, O(1) lazy eviction
///         to orbital safe zone, docked staking harvest (delegated to PlanetDockingHarvestLib for EIP-170 compliance),
///         planet vault, tow-beacon blacklist grandfathering, and R-06 Remote Recall Plan 1.
contract PlanetDocking is Ownable, IPlanetDockingTypes {
    uint256 public constant IDLE_EVICTION_AGE = 7 days;
    uint256 public constant DEFAULT_HARVEST_BASE_RATE = 10;
    uint64 public constant ORBITAL_SAFE_IMMUNITY = 24 hours;
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant ACC_PRECISION = 1e18;
    uint256 public constant MAX_OWNER_PRIORITY_BPS = 3_500;
    uint256 public constant SYSTEM_TAX_BPS = 500;
    uint256 public constant RECALL_FUEL_MULTIPLIER_BPS = 15_000;
    uint256 public constant RECALL_TIME_MULTIPLIER_BPS = 12_500;
    uint16 public constant TOKEN_X = 10_001;
    uint16 public constant TOKEN_Y = 10_002;
    uint16 public constant TOKEN_Z = 10_003;
    uint256 public constant MIN_OWNER_MINING_TAX_BPS = 500;
    uint256 public constant MAX_OWNER_MINING_TAX_BPS = 1_500;
    uint256 public constant DEFAULT_OWNER_MINING_TAX_BPS = 500;
    uint64 public constant MINING_TAX_TIMELOCK = 24 hours;
    uint64 public constant MAIN_BERTH_REDOCK_COOLDOWN = 6 hours;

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
    address public mainPlanetPool;
    uint256 public rollingFeeEpoch;

    bool public outerStakingLimitsEnabled;
    uint8 public maxDispatchedMiners = 3;

    mapping(uint256 => uint256[]) private _planetBerths;
    mapping(uint256 => uint256) private _berthIndexPlusOne;
    mapping(uint256 => DockingStatus) private _dockingStatus;
    mapping(uint256 => mapping(address => mapping(uint16 => uint256))) public vaultBalance;
    mapping(uint256 => uint256) public boundTowBeaconPlanet;
    mapping(uint256 => bool) public isPublicPlanet;
    mapping(uint256 => uint256) public planetHarvestShipSlotCap;
    mapping(address => uint64) public mainBerthRedockAvailableAt;

    struct PrepaidEscrow {
        uint256 remainingFuel;
        uint256 remainingBound;
        uint64 paidStartAt;
        uint64 paidUntilAt;
        address payer;
        address planetOwner;
        bool isBoundPlanet;
    }
    mapping(uint256 => PrepaidEscrow) public prepaidEscrows;

    bool public rollingDockFeeEnabled = true;
    uint256 public rollingWindowDuration = 14 days;
    uint256 public rollingFreeDuration = 7 days;
    uint256 public rollingResetUndockDuration = 24 hours;
    uint256 public rollingBaseFeePerHour = 1e18;
    mapping(uint256 => RollingDockWindow) private _rollingWindows;

    uint256 public pioneerMiningEfficiencyBps = 5_000;
    PlanetDockingHarvestLib.ExtStorage private _ext;

    error UnauthorizedFleetOwner();
    error AlreadyDocked(uint256 fleetId, uint256 planetId);
    error FleetNotDocked(uint256 fleetId);
    error FleetNotAtPlanetCoord(uint256 fleetId, uint256 planetId, bytes32 fleetCoordHash, bytes32 planetCoordHash);
    error FleetNotAtPlanetSector(uint256 fleetId, uint256 planetId, uint32 fleetSectorId, uint32 planetSectorId);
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
    error MainBerthRedockCooldownActive(address player, uint64 availableAt);

    event FleetDocked(uint256 indexed planetId, uint256 indexed fleetId);
    event FleetDockedPrepaid(
        uint256 indexed planetId,
        uint256 indexed fleetId,
        uint64 paidUntilTimestamp,
        uint256 feePerHour,
        uint256 totalFeePaid
    );
    event PrepaidDockingSettled(
        uint256 indexed planetId,
        uint256 indexed fleetId,
        uint256 ownerEarned,
        uint256 payerRefunded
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

    function _deps() internal view returns (PlanetDockingHarvestLib.Deps memory) {
        return PlanetDockingHarvestLib.Deps({
            fleetState: fleetState,
            planets: planets,
            cargoLedger: cargoLedger,
            gameConfig: gameConfig,
            planetInfra: planetInfra,
            fuelToken: fuelToken,
            resourceTokens: resourceTokens,
            facilityRegistry: facilityRegistry,
            fleetRoster: fleetRoster,
            contractOwner: owner(),
            outerStakingLimitsEnabled: outerStakingLimitsEnabled,
            maxDispatchedMiners: maxDispatchedMiners,
            pioneerMiningEfficiencyBps: pioneerMiningEfficiencyBps
        });
    }

    // --- Backwards-compatible public state getters for _ext mappings ---
    function harvestSessions(uint256 fleetId)
        external
        view
        returns (uint256 planetId, uint64 startedAt, uint64 lastClaimAt, bool active)
    {
        DockedHarvestSession storage s = _ext.harvestSessions[fleetId];
        return (s.planetId, s.startedAt, s.lastClaimAt, s.active);
    }

    function accountPlanetStakedFleet(address user, uint256 planetId) external view returns (uint256) {
        return _ext.accountPlanetStakedFleet[user][planetId];
    }

    function activeDispatchedMiners(address user) external view returns (uint8) {
        return _ext.activeDispatchedMiners[user];
    }

    function fleetRewardDebt(uint256 fleetId) external view returns (uint256) {
        return _ext.fleetRewardDebt[fleetId];
    }

    function fleetPendingSaved(uint256 fleetId) external view returns (uint256) {
        return _ext.fleetPendingSaved[fleetId];
    }

    function fleetMiningShips(uint256 fleetId) external view returns (uint256) {
        return _ext.fleetMiningShips[fleetId];
    }

    function planetMiningTax(uint256 planetId)
        external
        view
        returns (uint256 currentBps, uint256 pendingBps, uint64 effectiveAt, bool initialized)
    {
        MiningTaxSchedule storage t = _ext.planetMiningTax[planetId];
        return (t.currentBps, t.pendingBps, t.effectiveAt, t.initialized);
    }

    function fleetLockedMiningTaxBps(uint256 fleetId) external view returns (uint256) {
        return _ext.fleetLockedMiningTaxBps[fleetId];
    }

    // --- Admin setters ---
    function setPlanets(address _planets) external onlyOwner { planets = PlanetNFT(_planets); }
    function setCargoLedger(address _cargoLedger) external onlyOwner { cargoLedger = ICargoLedger(_cargoLedger); }
    function setGameConfig(address _gameConfig) external onlyOwner { gameConfig = GameConfig(_gameConfig); }
    function setPlanetInfra(address _planetInfra) external onlyOwner { planetInfra = PlanetInfra(_planetInfra); }
    function setFuelToken(address _fuelToken) external onlyOwner { fuelToken = FuelToken(_fuelToken); }
    function setResourceTokens(address _resourceTokens) external onlyOwner { resourceTokens = DirectionTokens(_resourceTokens); }
    function setFacilityRegistry(address _facilityRegistry) external onlyOwner { facilityRegistry = FacilityRegistry(_facilityRegistry); }
    function setFleetRoster(address _fleetRoster) external onlyOwner { fleetRoster = IFleetRoster(_fleetRoster); }
    function setMainPlanetPool(address _mpp) external onlyOwner { mainPlanetPool = _mpp; }
    function mainPaidDockExpiry(uint256 fleetId) external view returns (uint64) { return _ext.mainPaidDockExpiry[fleetId]; }
    function setOuterStakingLimitsEnabled(bool enabled) external onlyOwner { outerStakingLimitsEnabled = enabled; }
    function setMaxDispatchedMiners(uint8 maxMiners) external onlyOwner { maxDispatchedMiners = maxMiners; }

    function setPlanetHarvestShipSlotCap(uint256 planetId, uint256 cap) external onlyOwner {
        planetHarvestShipSlotCap[planetId] = cap;
        emit PlanetHarvestSlotCapUpdated(planetId, cap);
    }

    // --- Delegated Harvest, MasterChef & Owner Priority Yield ---
    function getPlanetOwnerShareBps(uint256 planetId) public view returns (uint256) {
        return PlanetDockingHarvestLib.getPlanetOwnerShareBps(_ext, planetId);
    }

    function setPlanetOwnerShareBps(uint256 planetId, uint256 newBps) external {
        PlanetDockingHarvestLib.setPlanetOwnerShareBps(_ext, _deps(), planetId, newBps);
    }

    function maxHarvestShipSlots(uint256 planetId) public view returns (uint256) {
        uint256 customCap = planetHarvestShipSlotCap[planetId];
        return customCap != 0 ? customCap : berthCapForPlanet(planetId);
    }

    function getPlanetHarvestPool(uint256 planetId) external view returns (PlanetHarvestPool memory pool) {
        pool = _ext.planetPools[planetId];
        pool.ownerShareBps = getPlanetOwnerShareBps(planetId);
    }

    function pendingOwnerPriorityYield(uint256 planetId) public view returns (uint256 amount, uint16 resourceId) {
        return PlanetDockingHarvestLib.pendingOwnerPriorityYield(_ext, _deps(), planetId);
    }

    function claimOwnerPriorityYield(uint256 planetId) external returns (uint256 claimed) {
        return PlanetDockingHarvestLib.claimOwnerPriorityYield(_ext, _deps(), planetId);
    }

    function getActiveOwnerMiningTaxBps(uint256 planetId) public view returns (uint256) {
        return PlanetDockingHarvestLib.getActiveOwnerMiningTaxBps(_ext, _deps(), planetId);
    }

    function scheduleOwnerMiningTaxBps(uint256 planetId, uint256 newTaxBps) external {
        PlanetDockingHarvestLib.scheduleOwnerMiningTaxBps(_ext, _deps(), planetId, newTaxBps);
    }

    function startDockedHarvest(uint256 fleetId) external {
        uint256 pid = fleetState.getFleetInfo(fleetId).dockedPlanetId;
        PlanetDockingHarvestLib.startDockedHarvest(_ext, _deps(), fleetId, maxHarvestShipSlots(pid));
    }

    function pendingDockedHarvest(uint256 fleetId) public view returns (uint256 amount, uint16 resourceId) {
        return PlanetDockingHarvestLib.pendingDockedHarvest(_ext, _deps(), fleetId);
    }

    function claimDockedHarvest(uint256 fleetId) external returns (uint256 amount) {
        return PlanetDockingHarvestLib.claimDockedHarvest(_ext, _deps(), fleetId);
    }

    function stopDockedHarvest(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (!_ext.harvestSessions[fleetId].active) revert HarvestSessionNotActive(fleetId);
        PlanetDockingHarvestLib.clearHarvestSession(_ext, _deps(), fleetId);
        fleetState.touchAction(fleetId);
    }

    function getFleetHarvestEfficiencyBps(uint256 fleetId) public view returns (uint256) {
        return PlanetDockingHarvestLib.getFleetHarvestEfficiencyBps(_deps(), fleetId);
    }

    // --- Rolling Dock Fee ---
    function setRollingDockFeeParams(
        bool enabled,
        uint256 windowDuration,
        uint256 freeDuration,
        uint256 resetUndockDuration,
        uint256 baseFeePerHour
    ) external onlyOwner {
        if (
            windowDuration < 1 hours || windowDuration > 30 days
                || freeDuration > windowDuration
                || resetUndockDuration < 1 hours || resetUndockDuration > 30 days
                || baseFeePerHour > 100e18
                || (enabled && baseFeePerHour == 0)
        ) {
            revert PlanetDockingHarvestLib.InvalidRollingDockParams();
        }
        rollingDockFeeEnabled = enabled;
        rollingWindowDuration = windowDuration;
        rollingFreeDuration = freeDuration;
        rollingResetUndockDuration = resetUndockDuration;
        rollingBaseFeePerHour = baseFeePerHour;
        rollingFeeEpoch += 1;
        emit RollingDockFeeParamsUpdated(enabled, windowDuration, freeDuration, resetUndockDuration, baseFeePerHour);
    }

    function quoteProgressiveOvertimeFee(uint256 fromOvertimeSec, uint256 toOvertimeSec)
        public
        view
        returns (uint256 fee)
    {
        return PlanetDockingHarvestLib.quoteProgressiveOvertimeFee(
            rollingDockFeeEnabled, fromOvertimeSec, toOvertimeSec, rollingBaseFeePerHour
        );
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
        return PlanetDockingHarvestLib.getRollingDockInfo(
            _rollingWindows[fleetId],
            _dockingStatus[fleetId],
            rollingDockFeeEnabled,
            rollingFreeDuration,
            rollingResetUndockDuration,
            rollingBaseFeePerHour
        );
    }

    function settleRollingDockFee(uint256 fleetId) external returns (uint256 feePaid) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender && msg.sender != owner()) revert UnauthorizedFleetOwner();
        feePaid = _settleRollingDockInternal(fleetId, info.owner, false);
    }

    // --- Docking, Berths, Expiry & Vault ---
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

    function hasDockedFleetAt(address ownerAddr, uint256 planetId) external view returns (bool) {
        if (planetId == 0) return false;
        uint256[] memory ids = fleetState.getOwnerFleets(ownerAddr);
        for (uint256 i = 0; i < ids.length; ++i) {
            if (fleetState.getFleetInfo(ids[i]).dockedPlanetId == planetId) {
                return true;
            }
        }
        return false;
    }

    function getDockingStatus(uint256 fleetId) external view returns (DockingStatus memory) {
        return _dockingStatus[fleetId];
    }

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

    function evictExpiredFleet(uint256 planetId, uint256 candidateId) external {
        _evictToOrbitalSafeZone(planetId, candidateId);
    }

    function getRemoteRecallOrder(uint256 fleetId) external view returns (RemoteRecallOrder memory) {
        return _ext.remoteRecalls[fleetId];
    }

    function dockAtPlanet(uint256 fleetId, uint256 planetId, uint256 durationHours, uint256 maxFeePerHour) external {
        _dockPrepaid(fleetId, planetId, durationHours, maxFeePerHour, 0);
    }

    function dockAtPlanet(
        uint256 fleetId,
        uint256 planetId,
        uint256 durationHours,
        uint256 maxFeePerHour,
        uint256 evictCandidateId
    ) external {
        _dockPrepaid(fleetId, planetId, durationHours, maxFeePerHour, evictCandidateId);
    }

    function extendDocking(uint256 fleetId, uint256 additionalHours, uint256 maxFeePerHour) external {
        if (additionalHours == 0) revert InvalidDockingDuration();
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetNotDocked(fleetId);

        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }

        _settleRollingDockInternal(fleetId, info.owner, false);
        _settlePrepaidEscrow(fleetId, planetId, false);

        DockingStatus storage st = _dockingStatus[fleetId];
        uint64 baseTs = st.paidUntilTimestamp > uint64(block.timestamp)
            ? st.paidUntilTimestamp
            : uint64(block.timestamp);
        uint64 newPaidUntil = uint64(uint256(baseTs) + additionalHours * 1 hours);
        (uint256 feePerHour, uint256 totalFee) = _collectDockingFee(fleetId, planetId, additionalHours, maxFeePerHour, newPaidUntil);

        RollingDockWindow storage rw = _rollingWindows[fleetId];
        rw.lockedBaseFeePerHour = rollingBaseFeePerHour;
        rw.hasLockedBaseFee = true;

        st.paidUntilTimestamp = newPaidUntil;
        st.lockedFeePerHour = feePerHour;

        fleetState.touchAction(fleetId);
        emit DockingExtended(planetId, fleetId, newPaidUntil, feePerHour, totalFee);
    }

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

    function bindTowBeacon(uint256 fleetId, uint256 planetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        boundTowBeaconPlanet[fleetId] = planetId;
        emit TowBeaconBound(fleetId, planetId);
    }

    function completeTowToBeacon(uint256 fleetId) external returns (uint256 targetPlanetId) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        targetPlanetId = boundTowBeaconPlanet[fleetId];
        if (targetPlanetId == 0) revert NoBoundTowBeacon(fleetId);

        bool wasBlacklisted = address(planetInfra) != address(0) && planetInfra.isBlacklisted(targetPlanetId, msg.sender);
        boundTowBeaconPlanet[fleetId] = 0;

        emit TowBeaconCompletedAndUnbound(fleetId, targetPlanetId, wasBlacklisted);
    }

    function undock(uint256 fleetId) external {
        uint256 dockedPlanetId = PlanetDockingHarvestLib.prepareUndock(_ext, _deps(), fleetId);
        _undockInternal(fleetId, dockedPlanetId);
    }

    // --- Delegated Remote Recall ---
    function initiateRemoteRecall(uint256 fleetId, uint256 destPlanetId, uint256 dx, uint256 dy, uint256 dz)
        external
        returns (uint64 arrivalAt, uint256 fuelPaid, uint256 axisTokensPaid)
    {
        uint256 originPlanetId;
        (originPlanetId, arrivalAt, fuelPaid, axisTokensPaid) = PlanetDockingHarvestLib
            .initiateRemoteRecallPrecheckAndCharge(_ext, _deps(), isPublicPlanet, PlanetDockingHarvestLib.RecallArgs(fleetId, destPlanetId, dx, dy, dz));

        _undockInternal(fleetId, originPlanetId);

        fleetState.transitionState(fleetId, IFleetState.FleetState.InTransit);
        fleetState.touchAction(fleetId);
    }

    function completeRemoteRecall(uint256 fleetId) external {
        PlanetDockingHarvestLib.completeRemoteRecall(_ext, _deps(), fleetId);
    }

    function mergeRecalledFleet(uint256 fleetId) external {
        PlanetDockingHarvestLib.mergeRecalledFleet(_ext, _deps(), fleetId);
    }

    // --- Internal Docking Helpers ---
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

        uint64 paidUntil = uint64(block.timestamp + durationHours * 1 hours);
        (uint256 feePerHour, uint256 totalFee) = _collectDockingFee(fleetId, planetId, durationHours, maxFeePerHour, paidUntil);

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

    function _collectDockingFee(
        uint256 fleetId,
        uint256 planetId,
        uint256 durationHours,
        uint256 maxFeePerHour,
        uint64 paidUntil
    )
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
            address planetOwner = planets.ownerOf(planetId);
            uint256 usedBound = 0;
            uint256 usedUnbound = totalFee;
            if (address(cargoLedger) != address(0)) {
                uint256 boundBal = cargoLedger.getBoundBalance(msg.sender, 0);
                if (planetId == 1) {
                    usedBound = boundBal < totalFee ? boundBal : totalFee;
                    if (usedBound > 0) {
                        cargoLedger.consumeAssetBoundFirst(msg.sender, 0, usedBound);
                        usedUnbound = totalFee - usedBound;
                    }
                } else if (boundBal > 0) {
                    uint256 unboundBal = fuelToken.balanceOf(msg.sender);
                    if (unboundBal < totalFee) {
                        revert BoundFuelForbiddenForDockingFee(msg.sender, totalFee, unboundBal, boundBal);
                    }
                }
            }
            if (usedUnbound > 0) {
                fuelToken.transferFrom(msg.sender, address(this), usedUnbound);
            }
            PrepaidEscrow storage esc = prepaidEscrows[fleetId];
            esc.remainingFuel += usedUnbound;
            esc.remainingBound += usedBound;
            esc.paidStartAt = uint64(block.timestamp);
            esc.paidUntilAt = paidUntil;
            esc.payer = msg.sender;
            esc.planetOwner = planetOwner;
            esc.isBoundPlanet = address(planets) != address(0) && planets.isBoundPlanet(planetId);
        }
    }

    function _settlePrepaidEscrow(uint256 fleetId, uint256 planetId, bool refundUnused) internal {
        PrepaidEscrow memory esc = prepaidEscrows[fleetId];
        if (esc.remainingFuel == 0 && esc.remainingBound == 0) return;

        uint256 earnedFuel = esc.remainingFuel;
        uint256 earnedBound = esc.remainingBound;
        if (esc.paidUntilAt > esc.paidStartAt && block.timestamp < esc.paidUntilAt) {
            uint256 elapsed = block.timestamp > esc.paidStartAt ? block.timestamp - uint256(esc.paidStartAt) : 0;
            uint256 dur = uint256(esc.paidUntilAt - esc.paidStartAt);
            earnedFuel = (esc.remainingFuel * elapsed) / dur;
            earnedBound = (esc.remainingBound * elapsed) / dur;
        }
        uint256 refundFuel = esc.remainingFuel - earnedFuel;
        uint256 refundBound = esc.remainingBound - earnedBound;

        if (refundUnused) {
            delete prepaidEscrows[fleetId];
        } else {
            PrepaidEscrow storage escS = prepaidEscrows[fleetId];
            escS.remainingFuel = refundFuel;
            escS.remainingBound = refundBound;
            escS.paidStartAt = uint64(block.timestamp);
        }

        if (earnedFuel > 0) {
            if (esc.isBoundPlanet && address(cargoLedger) != address(0)) {
                fuelToken.burn(earnedFuel);
                cargoLedger.creditBound(esc.planetOwner, 0, earnedFuel);
            } else {
                fuelToken.transfer(esc.planetOwner, earnedFuel);
            }
        }
        if (refundUnused) {
            if (refundFuel > 0) {
                fuelToken.transfer(esc.payer, refundFuel);
            }
            if (refundBound > 0 && address(cargoLedger) != address(0)) {
                cargoLedger.creditBound(esc.payer, 0, refundBound);
            }
            emit PrepaidDockingSettled(planetId, fleetId, earnedFuel + earnedBound, refundFuel + refundBound);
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
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        if (info.dockedPlanetId != 0) revert AlreadyDocked(fleetId, info.dockedPlanetId);
        if (planetId == 1 && mainBerthRedockAvailableAt[info.owner] > block.timestamp) {
            revert MainBerthRedockCooldownActive(info.owner, mainBerthRedockAvailableAt[info.owner]);
        }
        PlanetDockingHarvestLib.verifyDockCoords(planets, fleetId, planetId, info.coordHash, info.sectorId);

        if (info.state == IFleetState.FleetState.Stealth) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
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
        if (rw.unpaidFeeFuel > 0) {
            _settleRollingDockInternal(fleetId, info.owner, false);
        }
        if (
            PlanetDockingHarvestLib.initDockRollingAndCap(
                _ext, rw, fleetId, planetId, info.owner, mainPlanetPool,
                rollingDockFeeEnabled, rollingFreeDuration, rollingResetUndockDuration, rollingBaseFeePerHour
            )
        ) {
            emit RollingDockWindowReset(fleetId, uint64(block.timestamp));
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

    function _evictToOrbitalSafeZone(uint256 planetId, uint256 candidateId) internal {
        address candidateOwner = fleetState.getFleetInfo(candidateId).owner;
        uint64 finalImmune = PlanetDockingHarvestLib.evictToOrbitalSafeZone(
            _ext,
            _deps(),
            _dockingStatus[candidateId],
            _rollingWindows[candidateId],
            _planetBerths,
            _berthIndexPlusOne,
            planetId,
            candidateId,
            PlanetDockingHarvestLib.EvictConfig({
                maxIdleAge: idleEvictionAge(),
                orbitalSafeImmunity: ORBITAL_SAFE_IMMUNITY,
                rollingEnabled: rollingDockFeeEnabled,
                rollingFreeDuration: rollingFreeDuration,
                rollingBaseFeePerHour: rollingBaseFeePerHour
            })
        );
        _settlePrepaidEscrow(candidateId, planetId, true);
        if (planetId == 1) {
            mainBerthRedockAvailableAt[candidateOwner] = uint64(block.timestamp) + MAIN_BERTH_REDOCK_COOLDOWN;
        }
        emit ZombieFleetEvicted(planetId, candidateId, msg.sender);
        emit FleetEvictedToOrbitalSafeZone(planetId, candidateId, msg.sender, finalImmune);
    }

    function _settleRollingDockInternal(uint256 fleetId, address fleetOwner, bool isUndocking)
        internal
        returns (uint256 feePaid)
    {
        return PlanetDockingHarvestLib.settleRollingDock(
            _ext,
            _rollingWindows[fleetId],
            _dockingStatus[fleetId],
            _deps(),
            fleetId,
            fleetOwner,
            isUndocking,
            PlanetDockingHarvestLib.RollingCfg(rollingDockFeeEnabled, rollingFreeDuration, rollingBaseFeePerHour)
        );
    }

    function _undockInternal(uint256 fleetId, uint256 planetId) internal {
        if (planetId == 0) return;
        PlanetDockingHarvestLib.clearHarvestSession(_ext, _deps(), fleetId);
        address fleetOwner = fleetState.getFleetInfo(fleetId).owner;
        _settlePrepaidEscrow(fleetId, planetId, true);
        _settleRollingDockInternal(fleetId, fleetOwner, true);
        _removeFromBerth(planetId, fleetId);
        fleetState.setDockedPlanet(fleetId, 0);
        DockingStatus storage st = _dockingStatus[fleetId];
        st.planetId = 0;
        st.isDocked = false;
        st.paidUntilTimestamp = 0;
        st.lockedFeePerHour = 0;
        if (planetId == 1 && _ext.mainPaidDockExpiry[fleetId] != 0 && block.timestamp >= _ext.mainPaidDockExpiry[fleetId]) {
            mainBerthRedockAvailableAt[fleetOwner] = uint64(block.timestamp) + MAIN_BERTH_REDOCK_COOLDOWN;
        }
        delete _ext.mainPaidDockExpiry[fleetId];
        emit FleetUndocked(planetId, fleetId);
    }

    /// @notice S-25b2: Settles harvest & releases berth when a fleet departs via initiateMove or tow.
    function releaseFleetBerthOnDeparture(uint256 fleetId) external {
        if (msg.sender != address(fleetState) && msg.sender != address(cargoLedger)) revert UnauthorizedFleetOwner();
        if (_dockingStatus[fleetId].isDocked) _undockInternal(fleetId, _dockingStatus[fleetId].planetId);
    }

    /// @notice Releases a berth leaked by a `Derelict` (abandoned/reset) fleet.
    function releaseDerelictBerth(uint256 fleetId) external {
        (uint256 pid, bool released) = PlanetDockingHarvestLib.releaseDerelictBerth(
            _ext, _deps(), _dockingStatus[fleetId], _rollingWindows[fleetId], _planetBerths, _berthIndexPlusOne,
            fleetId, PlanetDockingHarvestLib.RollingCfg(rollingDockFeeEnabled, rollingFreeDuration, rollingBaseFeePerHour)
        );
        if (released) {
            _settlePrepaidEscrow(fleetId, pid, true);
            emit FleetUndocked(pid, fleetId);
        }
    }

    function _removeFromBerth(uint256 planetId, uint256 fleetId) internal {
        PlanetDockingHarvestLib.removeFromBerth(_planetBerths, _berthIndexPlusOne, planetId, fleetId);
    }

}
