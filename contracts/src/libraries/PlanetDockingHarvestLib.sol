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
interface ICargoMaxUnits {
    function maxCreditableUnits(uint256 fleetId, uint16 resourceId) external view returns (uint256);
}

library PlanetDockingHarvestLib {
    error FleetNotDerelict(uint256 fleetId);
    error MainBerthRedockCooldownActive(address owner, uint64 availableAt);
    error BerthsFullCandidateRequired(uint256 planetId);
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

    struct EvictedHarvestEscrow {
        uint16 resourceId;
        uint256 amount;
        uint256 lockedOwnerTaxBps;
        bool isBoundPlanet;
        bool veinReserved;
    }

    struct PrepaidSegment {
        uint64 startAt;
        uint64 endAt;
        uint256 remainingFuel;
        uint256 remainingBound;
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
        mapping(address => mapping(uint256 => uint64)) freeOuterRedockAvailableAt;
        mapping(uint256 => bool) fleetHadFreeOuterStay;
        mapping(uint256 => uint64) fleetLockedIdleEvictionAge;
        mapping(address => uint256) mainPhysicalBerthCount;
        uint256 maxMainBerthsPerAccount;
        mapping(uint256 => mapping(uint256 => EvictedHarvestEscrow[])) evictedHarvestPending;
        mapping(uint256 => PrepaidSegment[]) prepaidSegments;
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
    event EvictedHarvestRetained(uint256 indexed planetId, uint256 indexed fleetId, uint16 resourceId, uint256 retainedAmount);
    event HarvestVeinClamped(uint256 indexed planetId, uint256 indexed fleetId, uint16 resourceId, uint256 claimedAmount, uint256 retainedExcess);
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
            uint256 grossPool = _computeGrossPoolYield(d, pool.lastUpdateAt, uint64(block.timestamp), maxScale);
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

        (, uint16 resourceId,,) = d.planets.planetData(planetId);
        if (address(d.facilityRegistry) != address(0)) {
            uint256 rem = d.facilityRegistry.getVeinRemaining(planetId, resourceId);
            uint256 toClaim = owed < rem ? owed : rem;
            claimed = toClaim > 0
                ? d.facilityRegistry.consumeVeinReserve(planetId, resourceId, toClaim)
                : 0;
        } else {
            claimed = owed;
        }
        pool.ownerPendingYield = owed - claimed;
        if (claimed > 0) {
            if (d.planets.isBoundPlanet(planetId)) {
                if (address(d.cargoLedger) == address(0)) revert HarvestModulesNotConfigured();
                d.cargoLedger.creditBound(pOwner, resourceId, claimed);
            } else if (address(d.resourceTokens) != address(0)) {
                d.resourceTokens.mint(pOwner, uint256(resourceId), claimed);
            }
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
            uint256 grossPool = _computeGrossPoolYield(d, pool.lastUpdateAt, uint64(block.timestamp), maxScale);
            uint256 ownerCut = (grossPool * getPlanetOwnerShareBps(s, hs.planetId)) / BPS_DENOMINATOR;
            uint256 stakerPool = grossPool - ownerCut;
            simAcc += (stakerPool * ACC_PRECISION) / pool.totalStakedShips;
        }

        uint256 saved = s.fleetPendingSaved[fleetId];
        uint256 effDelta = _computePendingFleetDelta(s, d, fleetId, simAcc);
        if (address(d.facilityRegistry) != address(0)) {
            uint256 rem = d.facilityRegistry.getVeinRemaining(hs.planetId, resourceId);
            if (effDelta > rem) effDelta = rem;
        }
        amount = saved + effDelta;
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
        (uint256 saved, uint256 fresh) = _settleFleetHarvestParts(s, d, fleetId, hs.planetId);
        (, resourceId,,) = d.planets.planetData(hs.planetId);
        if (address(d.facilityRegistry) != address(0)) {
            uint256 rem = d.facilityRegistry.getVeinRemaining(hs.planetId, resourceId);
            if (fresh > rem) {
                uint256 excess = fresh - rem;
                emit HarvestVeinClamped(hs.planetId, fleetId, resourceId, rem, excess);
                fresh = rem;
            }
        }
        hs.lastClaimAt = uint64(block.timestamp);
        amount = saved + fresh;
        if (amount == 0) return (0, resourceId);

        if (address(d.facilityRegistry) != address(0)) {
            amount = _settleFacilityHarvest(s, d, fleetId, fleetOwner, hs.planetId, resourceId, saved, fresh, clampCargo);
        } else {
            bool boundP = d.planets.isBoundPlanet(hs.planetId);
            if (!boundP) {
                uint256 maxNet = ICargoMaxUnits(address(d.cargoLedger)).maxCreditableUnits(fleetId, resourceId);
                if (amount > maxNet) {
                    uint256 uncredited = amount - maxNet;
                    if (!clampCargo) {
                        s.fleetPendingSaved[fleetId] += uncredited;
                    } else {
                        _storeEvictedPendingAuto(s, d, fleetId, hs.planetId, resourceId, uncredited);
                    }
                    amount = maxNet;
                    if (amount == 0) return (0, resourceId);
                }
            }
            amount = _creditFleetHarvest(d, fleetId, fleetOwner, resourceId, amount, boundP);
        }
    }

    function _splitHarvestTaxes(uint256 gross, uint256 ownerTaxBps)
        internal
        pure
        returns (uint256 sysTax, uint256 ownerTax, uint256 netYield)
    {
        sysTax = (gross * SYSTEM_TAX_BPS + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
        ownerTax = ownerTaxBps > 0 ? (gross * ownerTaxBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR : 0;
        if (sysTax + ownerTax > gross) ownerTax = gross - sysTax;
        netYield = gross - sysTax - ownerTax;
    }

    function _capGrossForMaxNet(uint256 gross, uint256 ownerTaxBps, uint256 maxNet) internal pure returns (uint256) {
        if (maxNet == 0) return 0;
        (,, uint256 fullNet) = _splitHarvestTaxes(gross, ownerTaxBps);
        if (fullNet <= maxNet) return gross;
        uint256 keepBps = BPS_DENOMINATOR > SYSTEM_TAX_BPS + ownerTaxBps
            ? BPS_DENOMINATOR - SYSTEM_TAX_BPS - ownerTaxBps
            : 1;
        uint256 g = (maxNet * BPS_DENOMINATOR) / keepBps + 2;
        if (g > gross) g = gross;
        while (g > 0) {
            (,, uint256 n) = _splitHarvestTaxes(g, ownerTaxBps);
            if (n <= maxNet) return g;
            --g;
        }
        return 0;
    }

    struct CapReserveCtx {
        uint256 fleetId;
        uint256 planetId;
        uint16 resourceId;
        uint256 saved;
        uint256 fresh;
        bool clampCargo;
    }

    function _applyCargoCapAndReserve(ExtStorage storage s, Deps memory d, CapReserveCtx memory c)
        internal
        returns (uint256 usedSaved, uint256 usedFresh)
    {
        uint256 total = c.saved + c.fresh;
        uint256 capped = _capGrossForMaxNet(
            total,
            s.fleetLockedMiningTaxBps[c.fleetId],
            ICargoMaxUnits(address(d.cargoLedger)).maxCreditableUnits(c.fleetId, c.resourceId)
        );
        if (capped >= total) return (c.saved, c.fresh);
        uint256 uncredited = total - capped;
        uint256 reSaved = uncredited < c.saved ? uncredited : c.saved;
        usedSaved = c.saved - reSaved;
        usedFresh = c.fresh - (uncredited - reSaved);
        if (uncredited > reSaved) {
            reSaved += d.facilityRegistry.consumeVeinReserve(c.planetId, c.resourceId, uncredited - reSaved);
        }
        if (reSaved > 0) {
            if (!c.clampCargo) {
                s.fleetPendingSaved[c.fleetId] += reSaved;
            } else {
                _storeEvictedPending(
                    s, c.fleetId, c.planetId, c.resourceId, reSaved, s.fleetLockedMiningTaxBps[c.fleetId], false, true
                );
            }
        }
    }

    function _settleFacilityHarvest(
        ExtStorage storage s,
        Deps memory d,
        uint256 fleetId,
        address fleetOwner,
        uint256 planetId,
        uint16 resourceId,
        uint256 saved,
        uint256 fresh,
        bool clampCargo
    ) internal returns (uint256 netYield) {
        bool boundP = d.planets.isBoundPlanet(planetId);
        uint256 ownerTaxBps = s.fleetLockedMiningTaxBps[fleetId];
        if (!boundP) {
            (saved, fresh) = _applyCargoCapAndReserve(
                s,
                d,
                CapReserveCtx({
                    fleetId: fleetId,
                    planetId: planetId,
                    resourceId: resourceId,
                    saved: saved,
                    fresh: fresh,
                    clampCargo: clampCargo
                })
            );
            if (saved + fresh == 0) return 0;
        }
        uint256 gross = saved;
        if (fresh > 0) {
            gross += d.facilityRegistry.consumeVeinReserve(planetId, resourceId, fresh);
        }
        uint256 sysTax;
        uint256 ownerTax;
        (sysTax, ownerTax, netYield) = _splitHarvestTaxes(gross, ownerTaxBps);

        if (ownerTax > 0) {
            if (boundP) {
                d.cargoLedger.creditBound(d.planets.ownerOf(planetId), resourceId, ownerTax);
            } else if (address(d.resourceTokens) != address(0)) {
                d.resourceTokens.mint(d.planets.ownerOf(planetId), uint256(resourceId), ownerTax);
            }
        }
        if (netYield > 0) {
            netYield = _creditFleetHarvest(d, fleetId, fleetOwner, resourceId, netYield, boundP);
        }
        emit OuterStakingYieldSettled(planetId, fleetId, resourceId, gross, sysTax, ownerTax, netYield);
    }

    function _creditFleetHarvest(
        Deps memory d,
        uint256 fleetId,
        address fleetOwner,
        uint16 resourceId,
        uint256 amt,
        bool boundP
    ) internal returns (uint256 credited) {
        if (boundP) {
            d.cargoLedger.creditBound(fleetOwner, resourceId, amt);
            return amt;
        }
        return d.cargoLedger.creditFleetCargoSafe(fleetId, resourceId, amt);
    }

    error CandidateNotDockedHere(uint256 candidateId, uint256 planetId);
    error CandidateStillActive(uint256 candidateId, uint256 lastActionAt);
    error EmptyFleet(uint256 fleetId);
    error MainPlanetHarvestDisabled();
    error RemoteRecallCoordMismatch(uint256 originPlanetId, uint256 destPlanetId);
    error InsufficientVeinReserveForIOU(uint256 planetId, uint16 resourceId, uint256 requested, uint256 available);

    struct EvictConfig {
        uint256 maxIdleAge;
        uint256 orbitalSafeImmunity;
        address mainPlanetPool;
    }

    function _storeEvictedPendingAuto(
        ExtStorage storage s,
        Deps memory d,
        uint256 fleetId,
        uint256 planetId,
        uint16 resourceId,
        uint256 uncredited
    ) internal {
        _storeEvictedPending(
            s, fleetId, planetId, resourceId, uncredited, s.fleetLockedMiningTaxBps[fleetId], d.planets.isBoundPlanet(planetId), false
        );
    }

    function _storeEvictedPending(
        ExtStorage storage s,
        uint256 fleetId,
        uint256 planetId,
        uint16 resourceId,
        uint256 uncredited,
        uint256 ownerTaxBps,
        bool boundP,
        bool veinReserved
    ) internal {
        if (uncredited == 0) return;
        EvictedHarvestEscrow[] storage buckets = s.evictedHarvestPending[fleetId][planetId];
        uint256 len = buckets.length;
        for (uint256 i = 0; i < len; ++i) {
            EvictedHarvestEscrow storage b = buckets[i];
            if (
                b.resourceId == resourceId && b.lockedOwnerTaxBps == ownerTaxBps && b.isBoundPlanet == boundP
                    && b.veinReserved == veinReserved
            ) {
                b.amount += uncredited;
                emit EvictedHarvestRetained(planetId, fleetId, resourceId, uncredited);
                return;
            }
        }
        buckets.push(
            EvictedHarvestEscrow({
                resourceId: resourceId,
                amount: uncredited,
                lockedOwnerTaxBps: ownerTaxBps,
                isBoundPlanet: boundP,
                veinReserved: veinReserved
            })
        );
        emit EvictedHarvestRetained(planetId, fleetId, resourceId, uncredited);
    }

    function getEvictedHarvestPending(ExtStorage storage s, uint256 fleetId, uint256 planetId)
        external
        view
        returns (uint256 amount, uint16 resourceId)
    {
        EvictedHarvestEscrow[] storage buckets = s.evictedHarvestPending[fleetId][planetId];
        uint256 len = buckets.length;
        for (uint256 i = 0; i < len; ++i) {
            if (buckets[i].amount > 0) {
                amount += buckets[i].amount;
                if (resourceId == 0) resourceId = buckets[i].resourceId;
            }
        }
    }

    function claimEvictedHarvestPending(ExtStorage storage s, Deps memory d, uint256 fleetId, uint256 planetId)
        external
        returns (uint256 credited)
    {
        if (address(d.planets) == address(0) || address(d.cargoLedger) == address(0)) {
            revert HarvestModulesNotConfigured();
        }
        if (d.fleetState.getFleetInfo(fleetId).owner != msg.sender) revert UnauthorizedFleetOwner();
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(fleetId);

        EvictedHarvestEscrow[] storage buckets = s.evictedHarvestPending[fleetId][planetId];
        if (buckets.length == 0) return 0;

        bool anyClaimed;
        uint16 blockedRid;
        uint256 blockedAvail;
        uint256 i;
        while (i < buckets.length) {
            EvictedHarvestEscrow storage e = buckets[i];
            uint256 avail = e.amount;
            if (avail == 0) {
                buckets[i] = buckets[buckets.length - 1];
                buckets.pop();
                continue;
            }
            uint16 rid = e.resourceId;
            uint256 bucketCredited;
            if (address(d.facilityRegistry) != address(0)) {
                uint256 claimGross = avail;
                if (!e.veinReserved) {
                    uint256 remVein = d.facilityRegistry.getVeinRemaining(planetId, rid);
                    if (remVein == 0) {
                        if (blockedAvail == 0) {
                            blockedRid = rid;
                            blockedAvail = avail;
                        }
                        ++i;
                        continue;
                    }
                    if (claimGross > remVein) claimGross = remVein;
                }
                if (!e.isBoundPlanet) {
                    uint256 maxNet = ICargoMaxUnits(address(d.cargoLedger)).maxCreditableUnits(fleetId, rid);
                    claimGross = _capGrossForMaxNet(claimGross, e.lockedOwnerTaxBps, maxNet);
                }
                e.amount = avail - claimGross;
                if (claimGross > 0) {
                    anyClaimed = true;
                    bucketCredited = _payoutEvictedFacility(d, e, fleetId, planetId, claimGross);
                    credited += bucketCredited;
                    emit DockedHarvestClaimed(planetId, fleetId, rid, bucketCredited);
                }
            } else {
                uint256 take = avail;
                if (!e.isBoundPlanet) {
                    uint256 maxNet = ICargoMaxUnits(address(d.cargoLedger)).maxCreditableUnits(fleetId, rid);
                    if (take > maxNet) take = maxNet;
                }
                e.amount = avail - take;
                if (take > 0) {
                    anyClaimed = true;
                    bucketCredited = _creditFleetHarvest(d, fleetId, msg.sender, rid, take, e.isBoundPlanet);
                    credited += bucketCredited;
                    emit DockedHarvestClaimed(planetId, fleetId, rid, bucketCredited);
                }
            }
            if (e.amount == 0) {
                buckets[i] = buckets[buckets.length - 1];
                buckets.pop();
            } else {
                ++i;
            }
        }

        if (!anyClaimed && blockedAvail > 0) {
            revert InsufficientVeinReserveForIOU(planetId, blockedRid, blockedAvail, 0);
        }
        if (anyClaimed) {
            d.fleetState.touchAction(fleetId);
        }
    }

    function _payoutEvictedFacility(
        Deps memory d,
        EvictedHarvestEscrow storage e,
        uint256 fleetId,
        uint256 planetId,
        uint256 claimGross
    ) internal returns (uint256 credited) {
        uint16 rid = e.resourceId;
        uint256 gross = e.veinReserved ? claimGross : d.facilityRegistry.consumeVeinReserve(planetId, rid, claimGross);
        (uint256 sysTax, uint256 ownerTax, uint256 netYield) = _splitHarvestTaxes(gross, e.lockedOwnerTaxBps);
        if (ownerTax > 0) {
            address pOwner = d.planets.ownerOf(planetId);
            if (e.isBoundPlanet) {
                d.cargoLedger.creditBound(pOwner, rid, ownerTax);
            } else if (address(d.resourceTokens) != address(0)) {
                d.resourceTokens.mint(pOwner, uint256(rid), ownerTax);
            }
        }
        if (netYield > 0) {
            credited = _creditFleetHarvest(d, fleetId, msg.sender, rid, netYield, e.isBoundPlanet);
        }
        emit OuterStakingYieldSettled(planetId, fleetId, rid, gross, sysTax, ownerTax, credited);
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

    function _computePendingFleetDelta(ExtStorage storage s, Deps memory d, uint256 fleetId, uint256 simAcc)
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
        return (delta * getFleetHarvestEfficiencyBps(d, fleetId)) / BPS_DENOMINATOR;
    }

    function _settleFleetHarvestParts(ExtStorage storage s, Deps memory d, uint256 fleetId, uint256 planetId)
        internal
        returns (uint256 saved, uint256 effDelta)
    {
        _updatePlanetPool(s, d, planetId);
        uint256 ships = s.fleetMiningShips[fleetId];
        uint256 curShips = _fleetShipCount(d, fleetId);
        if (ships == 0 || curShips == 0) return (0, 0);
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
        saved = s.fleetPendingSaved[fleetId];
        s.fleetPendingSaved[fleetId] = 0;
        effDelta = (delta * getFleetHarvestEfficiencyBps(d, fleetId)) / BPS_DENOMINATOR;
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
        uint256 grossPool = _computeGrossPoolYield(d, pool.lastUpdateAt, nowTs, maxScale);
        uint256 ownerCut = (grossPool * getPlanetOwnerShareBps(s, planetId)) / BPS_DENOMINATOR;
        uint256 stakerPool = grossPool - ownerCut;

        pool.ownerPendingYield += ownerCut;
        pool.accYieldPerShip += (stakerPool * ACC_PRECISION) / pool.totalStakedShips;
        pool.lastUpdateAt = nowTs;
    }

    function _computeGrossPoolYield(Deps memory d, uint64 fromTs, uint64 toTs, uint8 maxScale)
        internal
        view
        returns (uint256)
    {
        if (toTs <= fromTs) return 0;
        uint256 scale = maxScale == 0 ? 1 : uint256(maxScale);
        uint256 rateSec = address(d.gameConfig) != address(0)
            ? d.gameConfig.integrateExtractorBaseRate(fromTs, toTs)
            : uint256(toTs - fromTs) * DEFAULT_HARVEST_BASE_RATE;
        return (rateSec * scale) / 1 hours;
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

}
