// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "../interfaces/IFleetState.sol";
import {IFleetRoster} from "../interfaces/IFleetRoster.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {IPlanetDockingTypes, IFleetStateLockGuard} from "../interfaces/IPlanetDockingTypes.sol";
import {CombatMath} from "./CombatMath.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetNFT} from "../world/PlanetNFT.sol";
import {PlanetInfra} from "../world/PlanetInfra.sol";
import {FacilityRegistry} from "../world/FacilityRegistry.sol";

/// @title PlanetDockingHarvestLib
/// @notice External linked library extracted from PlanetDocking to keep all contracts strictly under EIP-170 (24,576B).
library PlanetDockingHarvestLib {
    error FleetNotDerelict(uint256 fleetId);
    uint256 internal constant DEFAULT_HARVEST_BASE_RATE = 10;
    uint256 internal constant BPS_DENOMINATOR = 10_000;
    uint256 internal constant ACC_PRECISION = 1e18;
    uint256 internal constant MAX_OWNER_PRIORITY_BPS = 3_500;
    uint256 internal constant SYSTEM_TAX_BPS = 500;
    uint256 internal constant MIN_OWNER_MINING_TAX_BPS = 500;
    uint256 internal constant MAX_OWNER_MINING_TAX_BPS = 1_500;
    uint256 internal constant DEFAULT_OWNER_MINING_TAX_BPS = 500;
    uint64 internal constant MINING_TAX_TIMELOCK = 24 hours;
    uint256 internal constant RECALL_FUEL_MULTIPLIER_BPS = 15_000;
    uint256 internal constant RECALL_TIME_MULTIPLIER_BPS = 12_500;
    uint16 internal constant TOKEN_X = 10_001;
    uint16 internal constant TOKEN_Y = 10_002;
    uint16 internal constant TOKEN_Z = 10_003;

    struct Deps {
        IFleetState fleetState;
        PlanetNFT planets;
        ICargoLedger cargoLedger;
        GameConfig gameConfig;
        PlanetInfra planetInfra;
        FuelToken fuelToken;
        DirectionTokens resourceTokens;
        FacilityRegistry facilityRegistry;
        IFleetRoster fleetRoster;
        address contractOwner;
        bool outerStakingLimitsEnabled;
        uint8 maxDispatchedMiners;
        uint256 pioneerMiningEfficiencyBps;
    }

    struct ExtStorage {
        mapping(uint256 => IPlanetDockingTypes.DockedHarvestSession) harvestSessions;
        mapping(address => mapping(uint256 => uint256)) accountPlanetStakedFleet;
        mapping(address => uint8) activeDispatchedMiners;
        mapping(uint256 => IPlanetDockingTypes.RemoteRecallOrder) remoteRecalls;
        mapping(uint256 => IPlanetDockingTypes.PlanetHarvestPool) planetPools;
        mapping(uint256 => uint256) fleetRewardDebt;
        mapping(uint256 => uint256) fleetPendingSaved;
        mapping(uint256 => uint256) fleetMiningShips;
        mapping(uint256 => IPlanetDockingTypes.MiningTaxSchedule) planetMiningTax;
        mapping(uint256 => uint256) fleetLockedMiningTaxBps;
        mapping(uint256 => uint64) mainPaidDockExpiry;
        mapping(uint256 => uint64) fleetLockedFreeDuration;
        mapping(uint256 => uint8) fleetLockedRollingMode;
    }

    error InvalidRollingDockParams();

    struct RollingCfg {
        bool enabled;
        uint256 freeDuration;
        uint256 baseFeePerHour;
    }

    error UnauthorizedFleetOwner();
    error FleetNotDocked(uint256 fleetId);
    error HarvestModulesNotConfigured();
    error HarvestSessionAlreadyActive(uint256 fleetId);
    error HarvestSessionNotActive(uint256 fleetId);
    error PlanetStakingLimitReached(uint256 planetId, address player, uint256 existingFleetId);
    error GlobalDispatchedMinerCapReached(address player, uint8 activeCount, uint8 cap);
    error BlacklistedByPlanet(uint256 planetId, address user);
    error FuelTokenNotConfigured();
    error ResourceTokensNotConfigured();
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
    error FleetNotAtPlanetCoord(uint256 fleetId, uint256 planetId, bytes32 fleetCoordHash, bytes32 planetCoordHash);
    error FleetNotAtPlanetSector(uint256 fleetId, uint256 planetId, uint32 fleetSectorId, uint32 planetSectorId);

    event OwnerMiningTaxScheduled(uint256 indexed planetId, uint256 oldBps, uint256 newBps, uint64 effectiveAt);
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
    event OwnerPriorityYieldClaimed(
        uint256 indexed planetId, address indexed owner, uint16 resourceId, uint256 amount
    );
    event RollingDockFeeSettled(uint256 indexed fleetId, address indexed owner, uint256 overtimeSeconds, uint256 feePaid);

    function getPlanetOwnerShareBps(ExtStorage storage s, uint256 planetId) public view returns (uint256) {
        IPlanetDockingTypes.PlanetHarvestPool storage pool = s.planetPools[planetId];
        return pool.ownerShareCustom ? pool.ownerShareBps : MAX_OWNER_PRIORITY_BPS;
    }

    function setPlanetOwnerShareBps(ExtStorage storage s, Deps memory d, uint256 planetId, uint256 newBps) external {
        bool authorized = msg.sender == d.contractOwner;
        if (!authorized && address(d.planets) != address(0)) {
            authorized = d.planets.ownerOf(planetId) == msg.sender;
        }
        if (!authorized) revert OnlyPlanetOwner(msg.sender, planetId);
        if (newBps > MAX_OWNER_PRIORITY_BPS) revert OwnerShareExceedsMax(newBps, MAX_OWNER_PRIORITY_BPS);

        _updatePlanetPool(s, d, planetId);
        IPlanetDockingTypes.PlanetHarvestPool storage pool = s.planetPools[planetId];
        pool.ownerShareBps = newBps;
        pool.ownerShareCustom = true;
        emit PlanetOwnerShareUpdated(planetId, newBps);
    }

    function pendingOwnerPriorityYield(ExtStorage storage s, Deps memory d, uint256 planetId)
        external
        view
        returns (uint256 amount, uint16 resourceId)
    {
        if (address(d.planets) == address(0)) return (0, 0);
        (, uint16 rid,, uint8 maxScale) = d.planets.planetData(planetId);
        resourceId = rid;
        IPlanetDockingTypes.PlanetHarvestPool memory pool = s.planetPools[planetId];
        amount = pool.ownerPendingYield;
        if (pool.totalStakedShips > 0 && pool.lastUpdateAt != 0 && block.timestamp > pool.lastUpdateAt) {
            uint256 grossPool = _computeGrossPoolYield(d, block.timestamp - uint256(pool.lastUpdateAt), maxScale);
            uint256 ownerCut = (grossPool * getPlanetOwnerShareBps(s, planetId)) / BPS_DENOMINATOR;
            amount += ownerCut;
        }
        if (address(d.facilityRegistry) != address(0)) {
            uint256 rem = d.facilityRegistry.getVeinRemaining(planetId, resourceId);
            if (amount > rem) amount = rem;
        }
    }

    function claimOwnerPriorityYield(ExtStorage storage s, Deps memory d, uint256 planetId)
        external
        returns (uint256 claimed)
    {
        if (address(d.planets) == address(0)) revert HarvestModulesNotConfigured();
        address pOwner = d.planets.ownerOf(planetId);
        if (pOwner != msg.sender) revert OnlyPlanetOwner(msg.sender, planetId);

        _updatePlanetPool(s, d, planetId);
        IPlanetDockingTypes.PlanetHarvestPool storage pool = s.planetPools[planetId];
        uint256 owed = pool.ownerPendingYield;
        if (owed == 0) revert NoOwnerPriorityYield(planetId);
        pool.ownerPendingYield = 0;

        (, uint16 resourceId,,) = d.planets.planetData(planetId);
        if (address(d.facilityRegistry) != address(0)) {
            claimed = d.facilityRegistry.consumeVeinReserve(planetId, resourceId, owed);
        } else {
            claimed = owed;
        }
        if (claimed > 0 && address(d.resourceTokens) != address(0)) {
            d.resourceTokens.mint(pOwner, uint256(resourceId), claimed);
        }
        emit OwnerPriorityYieldClaimed(planetId, pOwner, resourceId, claimed);
    }

    function getActiveOwnerMiningTaxBps(ExtStorage storage s, Deps memory /* d */, uint256 planetId)
        public
        view
        returns (uint256)
    {
        IPlanetDockingTypes.MiningTaxSchedule memory t = s.planetMiningTax[planetId];
        if (t.initialized) {
            if (t.pendingBps > 0 && t.effectiveAt > 0 && block.timestamp >= t.effectiveAt) {
                return t.pendingBps;
            }
            return t.currentBps;
        }
        return DEFAULT_OWNER_MINING_TAX_BPS;
    }

    function scheduleOwnerMiningTaxBps(ExtStorage storage s, Deps memory d, uint256 planetId, uint256 newTaxBps)
        external
    {
        if (address(d.planets) == address(0) || d.planets.ownerOf(planetId) != msg.sender) {
            revert OnlyPlanetOwner(msg.sender, planetId);
        }
        if (newTaxBps < MIN_OWNER_MINING_TAX_BPS || newTaxBps > MAX_OWNER_MINING_TAX_BPS) {
            revert InvalidOwnerMiningTaxBps(newTaxBps);
        }
        uint256 activeBps = getActiveOwnerMiningTaxBps(s, d, planetId);
        uint64 eff = uint64(block.timestamp + MINING_TAX_TIMELOCK);
        s.planetMiningTax[planetId] = IPlanetDockingTypes.MiningTaxSchedule({
            currentBps: activeBps,
            pendingBps: newTaxBps,
            effectiveAt: eff,
            initialized: true
        });
        emit OwnerMiningTaxScheduled(planetId, activeBps, newTaxBps, eff);
    }

    function startDockedHarvest(ExtStorage storage s, Deps memory d, uint256 fleetId, uint256 slotCap) external {
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(fleetId);
        if (address(d.planets) == address(0) || address(d.cargoLedger) == address(0)) {
            revert HarvestModulesNotConfigured();
        }
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (info.dockedPlanetId == 0) revert FleetNotDocked(fleetId);
        if (info.dockedPlanetId == 1) revert MainPlanetHarvestDisabled();
        if (address(d.planetInfra) != address(0) && d.planetInfra.isBlacklisted(info.dockedPlanetId, msg.sender)) {
            revert BlacklistedByPlanet(info.dockedPlanetId, msg.sender);
        }
        if (info.state != IFleetState.FleetState.IdleExposed) {
            revert IFleetState.InvalidStateTransition(fleetId, info.state, IFleetState.FleetState.IdleExposed);
        }
        if (s.harvestSessions[fleetId].active) revert HarvestSessionAlreadyActive(fleetId);

        if (d.outerStakingLimitsEnabled) {
            uint256 existing = s.accountPlanetStakedFleet[msg.sender][info.dockedPlanetId];
            if (existing != 0) {
                revert PlanetStakingLimitReached(info.dockedPlanetId, msg.sender, existing);
            }
            uint8 curCount = s.activeDispatchedMiners[msg.sender];
            if (curCount >= d.maxDispatchedMiners) {
                revert GlobalDispatchedMinerCapReached(msg.sender, curCount, d.maxDispatchedMiners);
            }
        }

        uint256 ships = _fleetShipCount(d, fleetId);
        if (ships == 0) revert EmptyFleet(fleetId);
        IPlanetDockingTypes.PlanetHarvestPool storage pool = s.planetPools[info.dockedPlanetId];
        if (pool.totalStakedShips + ships > slotCap) {
            revert HarvestShipSlotsFull(info.dockedPlanetId, pool.totalStakedShips, ships, slotCap);
        }

        _updatePlanetPool(s, d, info.dockedPlanetId);
        pool.totalStakedShips += ships;
        s.fleetMiningShips[fleetId] = ships;
        s.fleetRewardDebt[fleetId] = (ships * pool.accYieldPerShip) / ACC_PRECISION;
        s.fleetPendingSaved[fleetId] = 0;

        uint64 nowTs = uint64(block.timestamp);
        s.harvestSessions[fleetId] = IPlanetDockingTypes.DockedHarvestSession({
            planetId: info.dockedPlanetId,
            startedAt: nowTs,
            lastClaimAt: nowTs,
            active: true
        });
        s.fleetLockedMiningTaxBps[fleetId] = getActiveOwnerMiningTaxBps(s, d, info.dockedPlanetId);
        if (s.accountPlanetStakedFleet[msg.sender][info.dockedPlanetId] == 0) {
            s.accountPlanetStakedFleet[msg.sender][info.dockedPlanetId] = fleetId;
        }
        s.activeDispatchedMiners[msg.sender] += 1;

        d.fleetState.touchAction(fleetId);
        emit DockedHarvestStarted(info.dockedPlanetId, fleetId, nowTs);
    }

    function pendingDockedHarvest(ExtStorage storage s, Deps memory d, uint256 fleetId)
        external
        view
        returns (uint256 amount, uint16 resourceId)
    {
        IPlanetDockingTypes.DockedHarvestSession memory hs = s.harvestSessions[fleetId];
        if (!hs.active || address(d.planets) == address(0)) return (0, 0);

        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(fleetId);
        if (info.dockedPlanetId != hs.planetId) return (0, 0);

        (, uint16 rid,, uint8 maxScale) = d.planets.planetData(hs.planetId);
        resourceId = rid;

        IPlanetDockingTypes.PlanetHarvestPool memory pool = s.planetPools[hs.planetId];
        uint256 simAcc = pool.accYieldPerShip;
        if (pool.totalStakedShips > 0 && pool.lastUpdateAt != 0 && block.timestamp > pool.lastUpdateAt) {
            uint256 grossPool = _computeGrossPoolYield(d, block.timestamp - uint256(pool.lastUpdateAt), maxScale);
            uint256 ownerCut = (grossPool * getPlanetOwnerShareBps(s, hs.planetId)) / BPS_DENOMINATOR;
            uint256 stakerPool = grossPool - ownerCut;
            simAcc += (stakerPool * ACC_PRECISION) / pool.totalStakedShips;
        }

        amount = _computePendingFleetAmount(s, d, fleetId, simAcc);

        if (address(d.facilityRegistry) != address(0)) {
            uint256 rem = d.facilityRegistry.getVeinRemaining(hs.planetId, resourceId);
            if (amount > rem) amount = rem;
        }
    }

    function claimDockedHarvest(ExtStorage storage s, Deps memory d, uint256 fleetId)
        external
        returns (uint256 amount)
    {
        if (address(d.planets) == address(0) || address(d.cargoLedger) == address(0)) {
            revert HarvestModulesNotConfigured();
        }
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(fleetId);

        IPlanetDockingTypes.DockedHarvestSession storage hs = s.harvestSessions[fleetId];
        if (!hs.active) revert HarvestSessionNotActive(fleetId);
        if (info.dockedPlanetId != hs.planetId) revert FleetNotDocked(fleetId);
        if (hs.planetId == 1) revert MainPlanetHarvestDisabled();
        if (_fleetShipCount(d, fleetId) == 0) revert EmptyFleet(fleetId);

        uint16 resourceId;
        (amount, resourceId) = _settleAndCreditHarvest(s, d, fleetId, info.owner, hs, false);
        d.fleetState.touchAction(fleetId);
        emit DockedHarvestClaimed(hs.planetId, fleetId, resourceId, amount);
    }

    function _settleAndCreditHarvest(
        ExtStorage storage s,
        Deps memory d,
        uint256 fleetId,
        address fleetOwner,
        IPlanetDockingTypes.DockedHarvestSession storage hs,
        bool clampCargo
    ) internal returns (uint256 amount, uint16 resourceId) {
        amount = _settleFleetHarvestAmount(s, d, fleetId, hs.planetId);
        (, resourceId,,) = d.planets.planetData(hs.planetId);
        if (address(d.facilityRegistry) != address(0)) {
            uint256 rem = d.facilityRegistry.getVeinRemaining(hs.planetId, resourceId);
            if (amount > rem) amount = rem;
        }
        hs.lastClaimAt = uint64(block.timestamp);
        if (amount == 0) return (0, resourceId);

        bool boundP = d.planets.isBoundPlanet(hs.planetId);
        if (address(d.facilityRegistry) != address(0)) {
            uint256 gross = d.facilityRegistry.consumeVeinReserve(hs.planetId, resourceId, amount);
            uint256 sysTax = (gross * SYSTEM_TAX_BPS + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
            uint256 ownerTaxBps = s.fleetLockedMiningTaxBps[fleetId];
            uint256 ownerTax = ownerTaxBps > 0 ? (gross * ownerTaxBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR : 0;
            if (sysTax + ownerTax > gross) ownerTax = gross - sysTax;
            uint256 netYield = gross - sysTax - ownerTax;

            if (ownerTax > 0) {
                if (boundP) {
                    d.cargoLedger.creditBound(d.planets.ownerOf(hs.planetId), resourceId, ownerTax);
                } else if (address(d.resourceTokens) != address(0)) {
                    d.resourceTokens.mint(d.planets.ownerOf(hs.planetId), uint256(resourceId), ownerTax);
                }
            }
            if (netYield > 0) {
                netYield = _creditFleetHarvest(d, fleetId, fleetOwner, resourceId, netYield, boundP, clampCargo);
            }
            amount = netYield;
            emit OuterStakingYieldSettled(hs.planetId, fleetId, resourceId, gross, sysTax, ownerTax, netYield);
        } else {
            amount = _creditFleetHarvest(d, fleetId, fleetOwner, resourceId, amount, boundP, clampCargo);
        }
    }

    function _creditFleetHarvest(
        Deps memory d,
        uint256 fleetId,
        address fleetOwner,
        uint16 resourceId,
        uint256 amt,
        bool boundP,
        bool clampCargo
    ) internal returns (uint256 credited) {
        if (boundP) {
            d.cargoLedger.creditBound(fleetOwner, resourceId, amt);
            return amt;
        }
        if (clampCargo) {
            (,, uint256 usedCap, uint256 maxCap) = d.cargoLedger.getCargoUsage(fleetId);
            uint256 freeCap = maxCap > usedCap ? maxCap - usedCap : 0;
            if (amt > freeCap) amt = freeCap;
            if (amt == 0) return 0;
        }
        d.cargoLedger.creditFleetCargo(fleetId, resourceId, amt);
        return amt;
    }

    error CandidateNotDockedHere(uint256 candidateId, uint256 planetId);
    error CandidateStillActive(uint256 candidateId, uint256 lastActionAt);
    error EmptyFleet(uint256 fleetId);
    error MainPlanetHarvestDisabled();
    error RemoteRecallCoordMismatch(uint256 originPlanetId, uint256 destPlanetId);

    struct EvictConfig {
        uint256 maxIdleAge;
        uint256 orbitalSafeImmunity;
        bool rollingEnabled;
        uint256 rollingFreeDuration;
        uint256 rollingBaseFeePerHour;
    }

    function _effectiveRollingCfg(ExtStorage storage s, uint256 fleetId, RollingCfg memory rcfg)
        internal
        view
        returns (RollingCfg memory)
    {
        uint8 mode = s.fleetLockedRollingMode[fleetId];
        if (mode != 0) {
            rcfg.enabled = (mode == 2);
            rcfg.freeDuration = uint256(s.fleetLockedFreeDuration[fleetId]);
        }
        return rcfg;
    }

    function _settleRollingDockEvict(
        ExtStorage storage s,
        IPlanetDockingTypes.RollingDockWindow storage rw,
        IPlanetDockingTypes.DockingStatus storage st,
        Deps memory d,
        uint256 fleetId,
        address fleetOwner,
        EvictConfig memory cfg
    ) internal {
        _settleRollingDock(
            rw, st, d, fleetId, fleetOwner, true, true,
            _effectiveRollingCfg(s, fleetId, RollingCfg(cfg.rollingEnabled, cfg.rollingFreeDuration, cfg.rollingBaseFeePerHour))
        );
    }

    function evictToOrbitalSafeZone(
        ExtStorage storage s,
        Deps memory d,
        IPlanetDockingTypes.DockingStatus storage st,
        IPlanetDockingTypes.RollingDockWindow storage rw,
        mapping(uint256 => uint256[]) storage planetBerths,
        mapping(uint256 => uint256) storage berthIndexPlusOne,
        uint256 planetId,
        uint256 candidateId,
        EvictConfig memory cfg
    ) external returns (uint64 finalImmune) {
        IFleetState.FleetInfo memory cand = d.fleetState.getFleetInfo(candidateId);
        if (cand.dockedPlanetId != planetId) revert CandidateNotDockedHere(candidateId, planetId);
        IFleetStateLockGuard(address(d.fleetState)).requireNotLockedOrImpounded(candidateId);

        {
            bool paidExpired = st.paidUntilTimestamp != 0 && block.timestamp > st.paidUntilTimestamp;
            bool idleExpired = block.timestamp - cand.lastActionAt > cfg.maxIdleAge;
            bool mainCapExpired = (planetId == 1 && s.mainPaidDockExpiry[candidateId] != 0 && block.timestamp > s.mainPaidDockExpiry[candidateId]);
            if (!paidExpired && !idleExpired && !mainCapExpired) {
                revert CandidateStillActive(candidateId, cand.lastActionAt);
            }
        }

        clearHarvestSession(s, d, candidateId);
        delete s.mainPaidDockExpiry[candidateId];
        removeFromBerth(planetBerths, berthIndexPlusOne, planetId, candidateId);
        d.fleetState.setDockedPlanet(candidateId, 0);

        {
            uint64 targetImmune = uint64(block.timestamp + cfg.orbitalSafeImmunity);
            finalImmune = cand.immuneUntil > targetImmune ? cand.immuneUntil : targetImmune;
            d.fleetState.setImmunity(candidateId, finalImmune);
        }

        _settleRollingDockEvict(s, rw, st, d, candidateId, cand.owner, cfg);

        st.planetId = 0;
        st.isDocked = false;
        st.inOrbitalSafeZone = true;
        st.orbitalSafePlanetId = planetId;
    }

    function removeFromBerth(
        mapping(uint256 => uint256[]) storage planetBerths,
        mapping(uint256 => uint256) storage berthIndexPlusOne,
        uint256 planetId,
        uint256 fleetId
    ) public {
        uint256 idxPlusOne = berthIndexPlusOne[fleetId];
        if (idxPlusOne == 0) return;
        uint256 idx = idxPlusOne - 1;
        uint256[] storage berths = planetBerths[planetId];
        uint256 lastIdx = berths.length - 1;
        if (idx != lastIdx) {
            uint256 movedId = berths[lastIdx];
            berths[idx] = movedId;
            berthIndexPlusOne[movedId] = idx + 1;
        }
        berths.pop();
        delete berthIndexPlusOne[fleetId];
    }

    function releaseDerelictBerth(
        ExtStorage storage s,
        Deps memory d,
        IPlanetDockingTypes.DockingStatus storage st,
        IPlanetDockingTypes.RollingDockWindow storage rw,
        mapping(uint256 => uint256[]) storage planetBerths,
        mapping(uint256 => uint256) storage berthIndexPlusOne,
        uint256 fleetId,
        RollingCfg memory rcfg
    ) external returns (uint256 pid, bool released) {
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(fleetId);
        if (info.state != IFleetState.FleetState.Derelict) {
            revert FleetNotDerelict(fleetId);
        }
        pid = st.planetId != 0 ? st.planetId : info.dockedPlanetId;
        uint256 idxPlusOne = berthIndexPlusOne[fleetId];
        if (pid == 0 && idxPlusOne == 0) return (0, false);

        clearHarvestSession(s, d, fleetId);
        rcfg = _effectiveRollingCfg(s, fleetId, rcfg);
        _settleRollingDock(rw, st, d, fleetId, info.owner, true, true, rcfg);
        if (rw.unpaidFeeFuel > 0) {
            if (address(d.cargoLedger) != address(0)) d.cargoLedger.clearFleetCargo(fleetId);
            rw.unpaidFeeFuel = 0;
        }
        delete s.mainPaidDockExpiry[fleetId];

        if (pid != 0 && idxPlusOne != 0) {
            removeFromBerth(planetBerths, berthIndexPlusOne, pid, fleetId);
        }
        if (info.dockedPlanetId != 0) d.fleetState.setDockedPlanet(fleetId, 0);
        st.planetId = 0;
        st.isDocked = false;
        st.paidUntilTimestamp = 0;
        st.lockedFeePerHour = 0;
        return (pid, true);
    }

    function initDockRollingAndCap(
        ExtStorage storage s,
        IPlanetDockingTypes.RollingDockWindow storage rw,
        uint256 fleetId,
        uint256 planetId,
        address fleetOwner,
        address mainPlanetPool,
        bool rollingDockFeeEnabled,
        uint256 rollingFreeDuration,
        uint256 rollingResetUndockDuration,
        uint256 rollingBaseFeePerHour
    ) external returns (bool didReset) {
        if (rw.lastUndockAt > 0 && block.timestamp >= uint256(rw.lastUndockAt) + rollingResetUndockDuration) {
            rw.windowStartAt = uint64(block.timestamp);
            rw.accumulatedSeconds = 0;
            rw.settledOvertimeSeconds = 0;
            rw.lastUndockAt = 0;
            rw.lockedBaseFeePerHour = rollingBaseFeePerHour;
            rw.hasLockedBaseFee = true;
            s.fleetLockedFreeDuration[fleetId] = uint64(rollingFreeDuration);
            s.fleetLockedRollingMode[fleetId] = rollingDockFeeEnabled ? 2 : 1;
            didReset = true;
        } else if (rw.windowStartAt == 0) {
            rw.windowStartAt = uint64(block.timestamp);
            rw.lockedBaseFeePerHour = rollingBaseFeePerHour;
            rw.hasLockedBaseFee = true;
            s.fleetLockedFreeDuration[fleetId] = uint64(rollingFreeDuration);
            s.fleetLockedRollingMode[fleetId] = rollingDockFeeEnabled ? 2 : 1;
        }
        if (planetId == 1) {
            bool newbie = false;
            if (mainPlanetPool != address(0)) {
                (bool ok, bytes memory ret) = mainPlanetPool.staticcall(abi.encodeWithSignature("isInNewbieOrbit(address)", fleetOwner));
                if (ok && ret.length >= 32) newbie = abi.decode(ret, (bool));
            }
            s.mainPaidDockExpiry[fleetId] = newbie ? 0 : uint64(block.timestamp + 7 days);
        } else {
            s.mainPaidDockExpiry[fleetId] = 0;
        }
    }

    function prepareUndock(ExtStorage storage, Deps memory d, uint256 fleetId) external view returns (uint256 dockedPlanetId) {
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(fleetId);
        return info.dockedPlanetId;
    }

    function clearHarvestSession(ExtStorage storage s, Deps memory d, uint256 fleetId) public {
        IPlanetDockingTypes.DockedHarvestSession storage hs = s.harvestSessions[fleetId];
        if (!hs.active) return;
        uint256 pid = hs.planetId;
        address fleetOwnerEarly = d.fleetState.getFleetInfo(fleetId).owner;

        if (pid != 1 && address(d.planets) != address(0) && address(d.cargoLedger) != address(0) && _fleetShipCount(d, fleetId) > 0) {
            (uint256 settled, uint16 resId) = _settleAndCreditHarvest(s, d, fleetId, fleetOwnerEarly, hs, true);
            if (settled > 0) emit DockedHarvestClaimed(pid, fleetId, resId, settled);
        } else {
            _updatePlanetPool(s, d, pid);
        }
        IPlanetDockingTypes.PlanetHarvestPool storage pool = s.planetPools[pid];
        uint256 ships = s.fleetMiningShips[fleetId];
        if (ships == 0) ships = 1;
        if (pool.totalStakedShips >= ships) {
            pool.totalStakedShips -= ships;
        } else {
            pool.totalStakedShips = 0;
        }
        delete s.fleetMiningShips[fleetId];
        delete s.fleetRewardDebt[fleetId];
        delete s.fleetPendingSaved[fleetId];

        address fleetOwner = d.fleetState.getFleetInfo(fleetId).owner;
        if (s.accountPlanetStakedFleet[fleetOwner][pid] == fleetId) {
            delete s.accountPlanetStakedFleet[fleetOwner][pid];
        }
        if (s.activeDispatchedMiners[fleetOwner] > 0) {
            s.activeDispatchedMiners[fleetOwner] -= 1;
        }
        delete s.fleetLockedMiningTaxBps[fleetId];
        delete s.harvestSessions[fleetId];
        emit DockedHarvestStopped(pid, fleetId);
    }

    function getFleetHarvestEfficiencyBps(Deps memory d, uint256 fleetId) public view returns (uint256) {
        if (address(d.fleetRoster) == address(0)) return BPS_DENOMINATOR;
        try d.fleetRoster.getFleetRoster(fleetId) returns (CombatMath.ShipUnit[] memory units) {
            if (units.length == 0) return 0;
            for (uint256 i = 0; i < units.length; ++i) {
                if (units[i].shipClass != IFleetState.ShipClass.Civilian) {
                    return BPS_DENOMINATOR;
                }
            }
            return d.pioneerMiningEfficiencyBps;
        } catch {
            return BPS_DENOMINATOR;
        }
    }

    struct RecallArgs {
        uint256 fleetId;
        uint256 destPlanetId;
        uint256 dx;
        uint256 dy;
        uint256 dz;
    }

    function _verifyRecallCoords(Deps memory d, uint256 originPlanetId, RecallArgs memory a) internal view {
        if (address(d.planets) == address(0)) return;
        (int32 ox, int32 oy, int32 oz,, bool oHas) = d.planets.planetCoord(originPlanetId);
        (int32 txP, int32 tyP, int32 tzP,, bool dHas) = d.planets.planetCoord(a.destPlanetId);
        if (!oHas && originPlanetId == 1) oHas = true;
        if (!dHas && a.destPlanetId == 1) dHas = true;
        if (!oHas || !dHas) revert RemoteRecallCoordMismatch(originPlanetId, a.destPlanetId);
        uint256 rDx = ox >= txP ? uint256(int256(ox) - int256(txP)) : uint256(int256(txP) - int256(ox));
        uint256 rDy = oy >= tyP ? uint256(int256(oy) - int256(tyP)) : uint256(int256(tyP) - int256(oy));
        uint256 rDz = oz >= tzP ? uint256(int256(oz) - int256(tzP)) : uint256(int256(tzP) - int256(oz));
        if (a.dx != rDx || a.dy != rDy || a.dz != rDz) {
            revert RemoteRecallCoordMismatch(originPlanetId, a.destPlanetId);
        }
    }

    function initiateRemoteRecallPrecheckAndCharge(
        ExtStorage storage s,
        Deps memory d,
        mapping(uint256 => bool) storage isPublicPlanet,
        RecallArgs memory a
    ) external returns (uint256 originPlanetId, uint64 arrivalAt, uint256 fuelPaid, uint256 axisTokensPaid) {
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(a.fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(a.fleetId);
        originPlanetId = info.dockedPlanetId;
        if (originPlanetId == 0) revert FleetNotDocked(a.fleetId);
        if (s.remoteRecalls[a.fleetId].active) revert RemoteRecallAlreadyActive(a.fleetId);
        if (!isPublicPlanet[originPlanetId] || !isPublicPlanet[a.destPlanetId]) {
            revert RemoteRecallRequiresPublicPlanet(originPlanetId, a.destPlanetId);
        }
        if (address(d.planetInfra) != address(0) && d.planetInfra.isBlacklisted(a.destPlanetId, msg.sender)) {
            revert BlacklistedByPlanet(a.destPlanetId, msg.sender);
        }

        _verifyRecallCoords(d, originPlanetId, a);
        uint256 dist = a.dx + a.dy + a.dz;
        if (dist == 0) revert RemoteRecallZeroDistance();

        fuelPaid = (dist * 1e18 * RECALL_FUEL_MULTIPLIER_BPS) / BPS_DENOMINATOR;
        axisTokensPaid = dist;

        _burnFuelBoundFirst(d, msg.sender, fuelPaid);
        if (a.dx > 0) _burnResourceBoundFirst(d, msg.sender, TOKEN_X, a.dx);
        if (a.dy > 0) _burnResourceBoundFirst(d, msg.sender, TOKEN_Y, a.dy);
        if (a.dz > 0) _burnResourceBoundFirst(d, msg.sender, TOKEN_Z, a.dz);

        uint256 timeFactor = address(d.gameConfig) != address(0) ? d.gameConfig.getConfig().timeFactor : 6;
        uint256 travelSeconds = (dist * timeFactor * RECALL_TIME_MULTIPLIER_BPS) / BPS_DENOMINATOR;
        arrivalAt = uint64(block.timestamp + travelSeconds);

        IPlanetDockingTypes.RemoteRecallOrder storage order = s.remoteRecalls[a.fleetId];
        order.fleetId = a.fleetId;
        order.owner = msg.sender;
        order.originPlanetId = originPlanetId;
        order.destPlanetId = a.destPlanetId;
        order.fuelPaid = fuelPaid;
        order.axisTokensPaid = axisTokensPaid;
        order.departedAt = uint64(block.timestamp);
        order.arrivalAt = arrivalAt;
        order.active = true;
        order.pendingMerge = false;

        emit RemoteRecallInitiated(a.fleetId, originPlanetId, a.destPlanetId, fuelPaid, axisTokensPaid, arrivalAt);
    }

    function completeRemoteRecall(ExtStorage storage s, Deps memory d, uint256 fleetId) external {
        IPlanetDockingTypes.RemoteRecallOrder storage order = s.remoteRecalls[fleetId];
        if (!order.active) revert RemoteRecallNotActive(fleetId);
        if (msg.sender != order.owner && msg.sender != d.contractOwner) revert UnauthorizedFleetOwner();
        if (block.timestamp < order.arrivalAt) revert RemoteRecallStillInTransit(fleetId, order.arrivalAt);
        IFleetState.FleetState curState = d.fleetState.getFleetState(fleetId);
        if (curState != IFleetState.FleetState.InTransit) {
            revert IFleetState.InvalidStateTransition(fleetId, curState, IFleetState.FleetState.IdleExposed);
        }

        order.active = false;
        order.pendingMerge = true;

        d.fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        if (address(d.planets) != address(0)) {
            (,,, uint32 dSec, bool dHas) = d.planets.planetCoord(order.destPlanetId);
            bytes32 dHash = d.planets.planetCoordHash(order.destPlanetId);
            if (dHas && dHash != bytes32(0)) {
                IFleetState.FleetInfo memory fi = d.fleetState.getFleetInfo(fleetId);
                d.fleetState.setStealthCoord(fleetId, dSec, dHash, fi.moveNonce + 1);
            }
        }
        d.fleetState.touchAction(fleetId);

        emit RemoteRecallArrivedPendingMerge(fleetId, order.destPlanetId, order.owner);
    }

    function mergeRecalledFleet(ExtStorage storage s, Deps memory d, uint256 fleetId) external {
        IPlanetDockingTypes.RemoteRecallOrder storage order = s.remoteRecalls[fleetId];
        if (order.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (!order.pendingMerge) revert RemoteRecallNotPendingMerge(fleetId);
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(fleetId);

        uint256 dest = order.destPlanetId;
        order.pendingMerge = false;
        d.fleetState.touchAction(fleetId);

        emit RemoteRecallMerged(fleetId, dest, msg.sender);
    }

    function _computePendingFleetAmount(ExtStorage storage s, Deps memory d, uint256 fleetId, uint256 simAcc)
        internal
        view
        returns (uint256)
    {
        uint256 ships = s.fleetMiningShips[fleetId];
        uint256 curShips = _fleetShipCount(d, fleetId);
        if (ships == 0 || curShips == 0) return 0;
        uint256 accumulated = (ships * simAcc) / ACC_PRECISION;
        uint256 debt = s.fleetRewardDebt[fleetId];
        uint256 delta = accumulated > debt ? accumulated - debt : 0;
        if (curShips < ships) {
            delta = (delta * curShips) / ships;
        }
        uint256 raw = s.fleetPendingSaved[fleetId] + delta;
        return (raw * getFleetHarvestEfficiencyBps(d, fleetId)) / BPS_DENOMINATOR;
    }

    function _settleFleetHarvestAmount(ExtStorage storage s, Deps memory d, uint256 fleetId, uint256 planetId)
        internal
        returns (uint256 amount)
    {
        _updatePlanetPool(s, d, planetId);
        uint256 ships = s.fleetMiningShips[fleetId];
        uint256 curShips = _fleetShipCount(d, fleetId);
        if (ships == 0 || curShips == 0) return 0;
        uint256 acc = s.planetPools[planetId].accYieldPerShip;
        uint256 accumulated = (ships * acc) / ACC_PRECISION;
        uint256 debt = s.fleetRewardDebt[fleetId];
        uint256 delta = accumulated > debt ? accumulated - debt : 0;
        if (curShips < ships) {
            delta = (delta * curShips) / ships;
            IPlanetDockingTypes.PlanetHarvestPool storage pool = s.planetPools[planetId];
            uint256 diff = ships - curShips;
            pool.totalStakedShips = pool.totalStakedShips > diff ? pool.totalStakedShips - diff : 0;
            s.fleetMiningShips[fleetId] = curShips;
            s.fleetRewardDebt[fleetId] = (curShips * acc) / ACC_PRECISION;
        } else {
            s.fleetRewardDebt[fleetId] = accumulated;
        }
        uint256 raw = s.fleetPendingSaved[fleetId] + delta;
        s.fleetPendingSaved[fleetId] = 0;
        amount = (raw * getFleetHarvestEfficiencyBps(d, fleetId)) / BPS_DENOMINATOR;
    }

    function _updatePlanetPool(ExtStorage storage s, Deps memory d, uint256 planetId) internal {
        if (address(d.planets) == address(0)) return;
        IPlanetDockingTypes.PlanetHarvestPool storage pool = s.planetPools[planetId];
        uint64 nowTs = uint64(block.timestamp);
        if (pool.lastUpdateAt == 0 || pool.totalStakedShips == 0) {
            pool.lastUpdateAt = nowTs;
            return;
        }
        if (nowTs <= pool.lastUpdateAt) return;

        (,,, uint8 maxScale) = d.planets.planetData(planetId);
        uint256 grossPool = _computeGrossPoolYield(d, uint256(nowTs - pool.lastUpdateAt), maxScale);
        uint256 ownerCut = (grossPool * getPlanetOwnerShareBps(s, planetId)) / BPS_DENOMINATOR;
        uint256 stakerPool = grossPool - ownerCut;

        pool.ownerPendingYield += ownerCut;
        pool.accYieldPerShip += (stakerPool * ACC_PRECISION) / pool.totalStakedShips;
        pool.lastUpdateAt = nowTs;
    }

    function _computeGrossPoolYield(Deps memory d, uint256 elapsedSeconds, uint8 maxScale)
        internal
        view
        returns (uint256)
    {
        uint256 scale = maxScale == 0 ? 1 : uint256(maxScale);
        uint256 baseRate = address(d.gameConfig) != address(0)
            ? d.gameConfig.getConfig().extractorBaseRatePerHour
            : DEFAULT_HARVEST_BASE_RATE;
        return (elapsedSeconds * baseRate * scale) / 1 hours;
    }

    function _fleetShipCount(Deps memory d, uint256 fleetId) internal view returns (uint256) {
        if (address(d.fleetRoster) == address(0)) return 1;
        try d.fleetRoster.getFleetRoster(fleetId) returns (CombatMath.ShipUnit[] memory units) {
            if (units.length > 0) return units.length;
        } catch {}
        if (address(d.cargoLedger) != address(0)) {
            try d.cargoLedger.hasFleetHullModel(fleetId) returns (bool hasHull) {
                if (hasHull) return 1;
            } catch {}
        }
        return 0;
    }

    function _burnFuelBoundFirst(Deps memory d, address user, uint256 amount) internal {
        if (amount == 0) return;
        if (address(d.cargoLedger) != address(0)) {
            d.cargoLedger.consumeAssetBoundFirst(user, 0, amount);
        } else {
            if (address(d.fuelToken) == address(0)) revert FuelTokenNotConfigured();
            d.fuelToken.burnFrom(user, amount);
        }
    }

    function _burnResourceBoundFirst(Deps memory d, address user, uint16 resourceId, uint256 amount) internal {
        if (amount == 0) return;
        if (address(d.cargoLedger) != address(0)) {
            d.cargoLedger.consumeAssetBoundFirst(user, resourceId, amount);
        } else {
            if (address(d.resourceTokens) == address(0)) revert ResourceTokensNotConfigured();
            d.resourceTokens.burn(user, uint256(resourceId), amount);
        }
    }

    function quoteProgressiveOvertimeFee(
        bool rollingDockFeeEnabled,
        uint256 fromOvertimeSec,
        uint256 toOvertimeSec,
        uint256 rollingBaseFeePerHour
    ) public pure returns (uint256 fee) {
        if (!rollingDockFeeEnabled || toOvertimeSec <= fromOvertimeSec || rollingBaseFeePerHour == 0) return 0;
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

    function getRollingDockInfo(
        IPlanetDockingTypes.RollingDockWindow storage w,
        IPlanetDockingTypes.DockingStatus storage st,
        bool rollingDockFeeEnabled,
        uint256 rollingFreeDuration,
        uint256 rollingResetUndockDuration,
        uint256 rollingBaseFeePerHour
    )
        external
        view
        returns (
            uint256 totalDockedSeconds,
            uint256 overtimeSeconds,
            uint256 pendingFeeFuel,
            uint64 lastUndockAt,
            bool canResetOnNextDock
        )
    {
        lastUndockAt = w.lastUndockAt;
        canResetOnNextDock = !st.isDocked && w.unpaidFeeFuel == 0 && w.lastUndockAt > 0
            && block.timestamp >= uint256(w.lastUndockAt) + rollingResetUndockDuration;

        if (canResetOnNextDock) {
            return (0, 0, 0, lastUndockAt, true);
        }

        totalDockedSeconds = w.accumulatedSeconds;
        if (st.isDocked && st.dockedAt > 0 && block.timestamp > st.dockedAt) {
            totalDockedSeconds += block.timestamp - uint256(st.dockedAt);
        }
        pendingFeeFuel = w.unpaidFeeFuel;
        if (totalDockedSeconds > rollingFreeDuration) {
            overtimeSeconds = totalDockedSeconds - rollingFreeDuration;
            uint256 effBaseFee = w.hasLockedBaseFee ? w.lockedBaseFeePerHour : rollingBaseFeePerHour;
            pendingFeeFuel += quoteProgressiveOvertimeFee(rollingDockFeeEnabled, w.settledOvertimeSeconds, overtimeSeconds, effBaseFee);
        }
    }

    function settleRollingDock(
        ExtStorage storage s,
        IPlanetDockingTypes.RollingDockWindow storage rw,
        IPlanetDockingTypes.DockingStatus storage st,
        Deps memory d,
        uint256 fleetId,
        address fleetOwner,
        bool isUndocking,
        RollingCfg memory rcfg
    ) external returns (uint256 feePaid) {
        rcfg = _effectiveRollingCfg(s, fleetId, rcfg);
        return _settleRollingDock(rw, st, d, fleetId, fleetOwner, isUndocking, false, rcfg);
    }

    function _settleRollingDock(
        IPlanetDockingTypes.RollingDockWindow storage rw,
        IPlanetDockingTypes.DockingStatus storage st,
        Deps memory d,
        uint256 fleetId,
        address fleetOwner,
        bool isUndocking,
        bool allowDebt,
        RollingCfg memory rcfg
    ) internal returns (uint256 feePaid) {
        if (st.isDocked && st.dockedAt > 0 && block.timestamp > st.dockedAt) {
            rw.accumulatedSeconds += block.timestamp - uint256(st.dockedAt);
            st.dockedAt = uint64(block.timestamp);
        }
        uint256 overtime = rw.accumulatedSeconds > rcfg.freeDuration ? rw.accumulatedSeconds - rcfg.freeDuration : 0;
        uint256 feeDue = rw.unpaidFeeFuel;
        if (overtime > rw.settledOvertimeSeconds) {
            feeDue += quoteProgressiveOvertimeFee(
                rcfg.enabled,
                rw.settledOvertimeSeconds,
                overtime,
                rw.hasLockedBaseFee ? rw.lockedBaseFeePerHour : rcfg.baseFeePerHour
            );
            rw.settledOvertimeSeconds = overtime;
        }
        if (feeDue > 0 && (address(d.fuelToken) != address(0) || address(d.cargoLedger) != address(0))) {
            if (!allowDebt) {
                rw.unpaidFeeFuel = 0;
                _burnFuelBoundFirst(d, fleetOwner, feeDue);
                feePaid = feeDue;
            } else {
                uint256 avail = 0;
                if (address(d.cargoLedger) != address(0)) {
                    avail += d.cargoLedger.getBoundBalance(fleetOwner, 0);
                }
                if (address(d.fuelToken) != address(0)) {
                    uint256 bal = d.fuelToken.balanceOf(fleetOwner);
                    address spender = address(d.cargoLedger) != address(0) ? address(d.cargoLedger) : address(this);
                    uint256 allowAmt = d.fuelToken.allowance(fleetOwner, spender);
                    avail += bal < allowAmt ? bal : allowAmt;
                }
                uint256 collect = avail < feeDue ? avail : feeDue;
                if (collect > 0) {
                    _burnFuelBoundFirst(d, fleetOwner, collect);
                    feePaid = collect;
                }
                rw.unpaidFeeFuel = feeDue - collect;
            }
            if (feePaid > 0) {
                emit RollingDockFeeSettled(fleetId, fleetOwner, overtime, feePaid);
            }
        }
        if (isUndocking) {
            rw.lastUndockAt = uint64(block.timestamp);
        }
    }

    function verifyDockCoords(
        PlanetNFT planets,
        uint256 fleetId,
        uint256 planetId,
        bytes32 fleetCoordHash,
        uint32 fleetSectorId
    ) external view {
        if (address(planets) == address(0)) return;
        bytes32 pHash = planets.planetCoordHash(planetId);
        // S-25a: Fail-closed whenever a planet lacks a locked coordHash (blocks legacy mintPlanet & zero-hash teleport)
        if (pHash == bytes32(0) || fleetCoordHash != pHash) {
            revert FleetNotAtPlanetCoord(fleetId, planetId, fleetCoordHash, pHash);
        }
        (,,, uint32 pSectorId,) = planets.planetCoord(planetId);
        if (fleetSectorId != pSectorId) {
            revert FleetNotAtPlanetSector(fleetId, planetId, fleetSectorId, pSectorId);
        }
    }
}
