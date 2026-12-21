// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "../interfaces/IFleetState.sol";
import {IPlanetDockingTypes, IFleetStateLockGuard} from "../interfaces/IPlanetDockingTypes.sol";
import {PlanetNFT} from "../world/PlanetNFT.sol";
import {PlanetDockingHarvestLib} from "./PlanetDockingHarvestLib.sol";

/// @title PlanetDockingBerthLib
/// @notice S-27a: External linked library extracted from PlanetDocking & PlanetDockingHarvestLib
///         for berth management, rolling dock fees, prepaid escrow, eviction, and remote recall.
library PlanetDockingBerthLib {
    uint256 internal constant BPS_DENOMINATOR = 10_000;
    uint256 internal constant RECALL_FUEL_MULTIPLIER_BPS = 15_000;
    uint256 internal constant RECALL_TIME_MULTIPLIER_BPS = 12_500;
    uint16 internal constant TOKEN_X = 10_001;
    uint256 internal constant MAX_PREPAID_SEGMENTS = 32;
    error PrepaidSegmentCapExceeded(uint256 fleetId, uint256 maxSegments);
    uint16 internal constant TOKEN_Y = 10_002;
    uint16 internal constant TOKEN_Z = 10_003;

    error DockingFeeExceedsMax(uint256 planetId, uint256 currentFeePerHour, uint256 maxFeePerHour);
    error BoundFuelForbiddenForDockingFee(address payer, uint256 required, uint256 unboundBalance, uint256 boundBalance);
    error CargoLedgerNotConfigured();
    error AccountMainBerthCapReached(address owner, uint256 cap);
    error ZeroFeeOuterDockCapExceeded(uint256 planetId, uint256 durationHours, uint256 maxHours);
    error InvalidMainBerthAccountCap(uint256 cap);
    error FleetIsTowImpounded(uint256 fleetId);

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
    event PrepaidDockingSettled(uint256 indexed planetId, uint256 indexed fleetId, uint256 earned, uint256 refunded);
    event VirtualBerthDetachedOnGraduation(uint256 indexed planetId, uint256 indexed fleetId, address indexed owner);

    function _isNewbieOrbit(address mainPlanetPool, address user) internal view returns (bool) {
        if (mainPlanetPool == address(0)) return false;
        (bool ok, bytes memory ret) =
            mainPlanetPool.staticcall(abi.encodeWithSignature("isInNewbieOrbit(address)", user));
        return ok && ret.length >= 32 && abi.decode(ret, (bool));
    }


    function _requireEvictable(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        IPlanetDockingTypes.DockingStatus storage st,
        uint256 planetId,
        uint256 candidateId,
        address candOwner,
        uint64 lastActionAt,
        bool isVirtualBerth,
        PlanetDockingHarvestLib.EvictConfig memory cfg
    ) internal view {
        // S-33b: Newbie virtual orbit (<14d & <800 FUEL) is strictly protected; graduated virtual berth is immediately evictable.
        if (planetId == 1 && isVirtualBerth) {
            if (!_isNewbieOrbit(cfg.mainPlanetPool, candOwner)) return;
            revert PlanetDockingHarvestLib.CandidateStillActive(candidateId, lastActionAt);
        }
        // S-33b: Pure prepaid paid berths: strictly protected within paidUntil (and 7d main cap); evictable after expiry.
        if (st.paidUntilTimestamp != 0 && block.timestamp > st.paidUntilTimestamp) return;
        if (planetId == 1 && s.mainPaidDockExpiry[candidateId] != 0 && block.timestamp > s.mainPaidDockExpiry[candidateId]) {
            return;
        }
        if (st.paidUntilTimestamp == 0) {
            uint256 effIdleAge = cfg.maxIdleAge;
            uint64 lockedIdle = s.fleetLockedIdleEvictionAge[candidateId];
            if (lockedIdle > effIdleAge) effIdleAge = lockedIdle;
            if (address(d.gameConfig) != address(0)) {
                uint256 gcEff = d.gameConfig.effectiveDerelictIdleSeconds(lastActionAt);
                if (gcEff > effIdleAge) effIdleAge = gcEff;
            }
            if (block.timestamp > lastActionAt && (block.timestamp - lastActionAt > effIdleAge)) return;
        }
        revert PlanetDockingHarvestLib.CandidateStillActive(candidateId, lastActionAt);
    }

    function evictToOrbitalSafeZone(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        IPlanetDockingTypes.DockingStatus storage st,
        mapping(uint256 => uint256[]) storage planetBerths,
        mapping(uint256 => uint256) storage berthIndexPlusOne,
        uint256 planetId,
        uint256 candidateId,
        PlanetDockingHarvestLib.EvictConfig memory cfg
    ) external returns (uint64 finalImmune) {
        IFleetState.FleetInfo memory cand = d.fleetState.getFleetInfo(candidateId);
        if (cand.dockedPlanetId != planetId) {
            revert PlanetDockingHarvestLib.CandidateNotDockedHere(candidateId, planetId);
        }
        IFleetStateLockGuard(address(d.fleetState)).requireNotLockedOrImpounded(candidateId);

        bool isVirtualBerth = (berthIndexPlusOne[candidateId] == 0);
        _requireEvictable(s, d, st, planetId, candidateId, cand.owner, cand.lastActionAt, isVirtualBerth, cfg);

        PlanetDockingHarvestLib.clearHarvestSession(s, d, candidateId);
        IFleetStateLockGuard(address(d.fleetState)).forceClearMothball(candidateId);
        delete s.mainPaidDockExpiry[candidateId];
        if (!isVirtualBerth) {
            removeFromBerth(planetBerths, berthIndexPlusOne, planetId, candidateId);
            if (planetId == 1 && s.mainPhysicalBerthCount[cand.owner] > 0) {
                s.mainPhysicalBerthCount[cand.owner] -= 1;
            }
        }
        d.fleetState.setDockedPlanet(candidateId, 0);

        {
            uint64 targetImmune = uint64(block.timestamp + cfg.orbitalSafeImmunity);
            finalImmune = cand.immuneUntil > targetImmune ? cand.immuneUntil : targetImmune;
            d.fleetState.setImmunity(candidateId, finalImmune);
        }

        if (planetId != 1 && (st.lockedFeePerHour < 1e15 || s.fleetHadFreeOuterStay[candidateId])) {
            uint64 cdUntil = uint64(block.timestamp) + 24 hours;
            if (cdUntil > s.freeOuterRedockAvailableAt[cand.owner][planetId]) {
                s.freeOuterRedockAvailableAt[cand.owner][planetId] = cdUntil;
            }
        }
        delete s.fleetHadFreeOuterStay[candidateId];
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

    function enforceAndTrackMainBerthCap(
        PlanetDockingHarvestLib.ExtStorage storage s,
        uint256 planetId,
        address owner
    ) external {
        if (planetId == 1) {
            uint256 cap = s.maxMainBerthsPerAccount == 0 ? 2 : s.maxMainBerthsPerAccount;
            if (s.mainPhysicalBerthCount[owner] >= cap) {
                revert AccountMainBerthCapReached(owner, cap);
            }
            s.mainPhysicalBerthCount[owner] += 1;
        }
    }

    function releaseMainBerthTrack(
        PlanetDockingHarvestLib.ExtStorage storage s,
        mapping(uint256 => uint256[]) storage planetBerths,
        mapping(uint256 => uint256) storage berthIndexPlusOne,
        uint256 planetId,
        uint256 fleetId,
        address owner
    ) external {
        if (berthIndexPlusOne[fleetId] != 0) {
            removeFromBerth(planetBerths, berthIndexPlusOne, planetId, fleetId);
            if (planetId == 1 && s.mainPhysicalBerthCount[owner] > 0) {
                s.mainPhysicalBerthCount[owner] -= 1;
            }
        }
    }

    function detachGraduatedVirtualBerth(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        IPlanetDockingTypes.DockingStatus storage st,
        mapping(uint256 => uint256) storage berthIndexPlusOne,
        address mainPlanetPool,
        uint256 fleetId
    ) external returns (bool detached) {
        if (!st.isDocked || st.planetId != 1 || berthIndexPlusOne[fleetId] != 0) return false;
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(fleetId);
        if (_isNewbieOrbit(mainPlanetPool, info.owner)) return false;

        IFleetStateLockGuard(address(d.fleetState)).requireNotLockedOrImpounded(fleetId);
        PlanetDockingHarvestLib.clearHarvestSession(s, d, fleetId);
        IFleetStateLockGuard(address(d.fleetState)).forceClearMothball(fleetId);
        if (info.dockedPlanetId != 0) d.fleetState.setDockedPlanet(fleetId, 0);
        st.planetId = 0;
        st.isDocked = false;
        st.paidUntilTimestamp = 0;
        st.lockedFeePerHour = 0;
        st.inOrbitalSafeZone = true;
        st.orbitalSafePlanetId = 1;
        delete s.mainPaidDockExpiry[fleetId];
        delete s.fleetLockedIdleEvictionAge[fleetId];
        emit VirtualBerthDetachedOnGraduation(1, fleetId, info.owner);
        return true;
    }

    struct TowDockArgs {
        uint256 fleetId;
        uint256 planetId;
        uint256 berthCap;
        uint256 idleAge;
        address mainPlanetPool;
    }

    function dockTowedFleetAtDefaultPlanet(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        IPlanetDockingTypes.DockingStatus storage st,
        mapping(uint256 => uint256[]) storage planetBerths,
        mapping(uint256 => uint256) storage berthIndexPlusOne,
        mapping(address => uint64) storage mainBerthRedockAvailableAt,
        TowDockArgs memory a
    ) external {
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(a.fleetId);
        if (a.planetId == 1 && mainBerthRedockAvailableAt[info.owner] > block.timestamp) {
            revert PlanetDockingHarvestLib.MainBerthRedockCooldownActive(info.owner, mainBerthRedockAvailableAt[info.owner]);
        }
        bool isMainNewbie = (a.planetId == 1 && _isNewbieOrbit(a.mainPlanetPool, info.owner));
        if (!isMainNewbie) {
            uint256[] storage berths = planetBerths[a.planetId];
            if (berths.length >= a.berthCap) {
                revert PlanetDockingHarvestLib.BerthsFullCandidateRequired(a.planetId);
            }
            if (a.planetId == 1) {
                uint256 cap = s.maxMainBerthsPerAccount == 0 ? 2 : s.maxMainBerthsPerAccount;
                if (s.mainPhysicalBerthCount[info.owner] >= cap) {
                    revert AccountMainBerthCapReached(info.owner, cap);
                }
                s.mainPhysicalBerthCount[info.owner] += 1;
            }
            berths.push(a.fleetId);
            berthIndexPlusOne[a.fleetId] = berths.length;
        }
        d.fleetState.setDockedPlanet(a.fleetId, a.planetId);
        _initMainPaidCap(s, a.fleetId, a.planetId, info.owner, a.mainPlanetPool);
        s.fleetLockedIdleEvictionAge[a.fleetId] = uint64(a.idleAge);
        st.planetId = a.planetId;
        st.dockedAt = uint64(block.timestamp);
        st.paidUntilTimestamp = 0;
        st.lockedFeePerHour = 0;
        st.isDocked = true;
        st.inOrbitalSafeZone = false;
        st.orbitalSafePlanetId = 0;
    }

    function releaseDerelictBerth(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        IPlanetDockingTypes.DockingStatus storage st,
        mapping(uint256 => uint256[]) storage planetBerths,
        mapping(uint256 => uint256) storage berthIndexPlusOne,
        uint256 fleetId
    ) external returns (uint256 pid, bool released, bool wasMainPaid) {
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(fleetId);
        if (info.state != IFleetState.FleetState.Derelict) {
            revert PlanetDockingHarvestLib.FleetNotDerelict(fleetId);
        }
        pid = st.planetId != 0 ? st.planetId : info.dockedPlanetId;
        uint256 idxPlusOne = berthIndexPlusOne[fleetId];
        if (pid == 0 && idxPlusOne == 0) return (0, false, false);

        wasMainPaid = (pid == 1 && s.mainPaidDockExpiry[fleetId] != 0);
        if (pid != 1 && (st.lockedFeePerHour < 1e15 || s.fleetHadFreeOuterStay[fleetId])) {
            uint64 cdUntil = uint64(block.timestamp) + 24 hours;
            if (cdUntil > s.freeOuterRedockAvailableAt[info.owner][pid]) {
                s.freeOuterRedockAvailableAt[info.owner][pid] = cdUntil;
            }
        }
        delete s.fleetHadFreeOuterStay[fleetId];
        PlanetDockingHarvestLib.clearHarvestSession(s, d, fleetId);
        IFleetStateLockGuard(address(d.fleetState)).forceClearMothball(fleetId);
        delete s.mainPaidDockExpiry[fleetId];

        if (pid != 0 && idxPlusOne != 0) {
            removeFromBerth(planetBerths, berthIndexPlusOne, pid, fleetId);
            if (pid == 1 && s.mainPhysicalBerthCount[info.owner] > 0) {
                s.mainPhysicalBerthCount[info.owner] -= 1;
            }
        }
        if (info.dockedPlanetId != 0) d.fleetState.setDockedPlanet(fleetId, 0);
        st.planetId = 0;
        st.isDocked = false;
        st.paidUntilTimestamp = 0;
        st.lockedFeePerHour = 0;
        return (pid, true, wasMainPaid);
    }

    function initMainPaidCap(
        PlanetDockingHarvestLib.ExtStorage storage s,
        uint256 fleetId,
        uint256 planetId,
        address fleetOwner,
        address mainPlanetPool
    ) external {
        _initMainPaidCap(s, fleetId, planetId, fleetOwner, mainPlanetPool);
    }

    function _initMainPaidCap(
        PlanetDockingHarvestLib.ExtStorage storage s,
        uint256 fleetId,
        uint256 planetId,
        address fleetOwner,
        address mainPlanetPool
    ) internal {
        if (planetId == 1) {
            bool newbie = _isNewbieOrbit(mainPlanetPool, fleetOwner);
            s.mainPaidDockExpiry[fleetId] = newbie ? 0 : uint64(block.timestamp + 7 days);
        } else {
            s.mainPaidDockExpiry[fleetId] = 0;
        }
    }

    function _requireNotTowImpoundZone(address cargoLedger, uint256 fleetId) internal view {
        if (cargoLedger != address(0)) {
            (bool ok, bytes memory ret) =
                cargoLedger.staticcall(abi.encodeWithSignature("isTowImpoundZone(uint256)", fleetId));
            if (ok && ret.length >= 32 && abi.decode(ret, (bool))) {
                revert FleetIsTowImpounded(fleetId);
            }
        }
    }

    function prepareUndock(PlanetDockingHarvestLib.Deps memory d, uint256 fleetId)
        external
        view
        returns (uint256 dockedPlanetId)
    {
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert PlanetDockingHarvestLib.UnauthorizedFleetOwner();
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(fleetId);
        _requireNotTowImpoundZone(address(d.cargoLedger), fleetId);
        return info.dockedPlanetId;
    }

    function getDockingExpiryInfo(
        IFleetState fleetState,
        IPlanetDockingTypes.DockingStatus storage st,
        uint256 fleetId,
        uint256 idleAge
    ) external view returns (bool isDocked, uint64 paidUntilTimestamp, bool isExpired, uint256 remainingSeconds) {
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
        bool idleExp = block.timestamp > info.lastActionAt && (block.timestamp - info.lastActionAt) > idleAge;
        return (true, 0, idleExp, 0);
    }

    struct FeeWindow {
        uint64 dockAnchorAt;
        uint64 segStartAt;
        uint64 paidUntil;
    }

    function collectDockingFee(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        mapping(uint256 => IPlanetDockingTypes.PrepaidEscrow) storage prepaidEscrows,
        uint256 fleetId,
        uint256 planetId,
        uint256 durationHours,
        uint256 maxFeePerHour,
        FeeWindow memory w
    ) external returns (uint256 feePerHour, uint256 totalFee) {
        bool isOwner = address(d.planets) != address(0) && d.planets.ownerOf(planetId) == msg.sender;
        feePerHour = isOwner ? 0 : (address(d.planetInfra) != address(0) ? d.planetInfra.planetDockingFeePerHour(planetId) : 0);
        if (!isOwner && feePerHour > maxFeePerHour) {
            revert DockingFeeExceedsMax(planetId, feePerHour, maxFeePerHour);
        }
        if (planetId != 1 && (isOwner || feePerHour < 1e15)) {
            s.fleetHadFreeOuterStay[fleetId] = true;
            uint256 totalSec = w.paidUntil > w.dockAnchorAt ? uint256(w.paidUntil) - uint256(w.dockAnchorAt) : 0;
            if (totalSec > 168 hours) {
                revert ZeroFeeOuterDockCapExceeded(planetId, (totalSec + 1 hours - 1) / 1 hours, 168);
            }
        }
        if (isOwner) {
            return (0, 0);
        }
        totalFee = feePerHour * durationHours;
        if (totalFee > 0) {
            if (address(d.fuelToken) == address(0)) revert PlanetDockingHarvestLib.FuelTokenNotConfigured();
            address planetOwner = d.planets.ownerOf(planetId);
            uint256 usedBound = 0;
            uint256 usedUnbound = totalFee;
            if (address(d.cargoLedger) != address(0)) {
                uint256 boundBal = d.cargoLedger.getBoundBalance(msg.sender, 0);
                if (planetId == 1) {
                    usedBound = boundBal < totalFee ? boundBal : totalFee;
                    if (usedBound > 0) {
                        d.cargoLedger.consumeAssetBoundFirst(msg.sender, 0, usedBound);
                        usedUnbound = totalFee - usedBound;
                    }
                } else if (boundBal > 0) {
                    uint256 unboundBal = d.fuelToken.balanceOf(msg.sender);
                    if (unboundBal < totalFee) {
                        revert BoundFuelForbiddenForDockingFee(msg.sender, totalFee, unboundBal, boundBal);
                    }
                }
            }
            if (usedUnbound > 0) {
                d.fuelToken.transferFrom(msg.sender, address(this), usedUnbound);
            }
            {
                IPlanetDockingTypes.PrepaidEscrow storage esc = prepaidEscrows[fleetId];
                if (esc.paidStartAt == 0) {
                    esc.paidStartAt = w.segStartAt;
                }
                esc.remainingFuel += usedUnbound;
                esc.remainingBound += usedBound;
                esc.paidUntilAt = w.paidUntil;
                esc.payer = msg.sender;
                esc.planetOwner = planetOwner;
                esc.isBoundPlanet = address(d.planets) != address(0) && d.planets.isBoundPlanet(planetId);
            }
            _pushOrMergePrepaidSegment(
                s,
                fleetId,
                PlanetDockingHarvestLib.PrepaidSegment({
                    startAt: w.segStartAt,
                    endAt: w.paidUntil,
                    remainingFuel: usedUnbound,
                    remainingBound: usedBound
                })
            );
        }
    }


    function _pushOrMergePrepaidSegment(
        PlanetDockingHarvestLib.ExtStorage storage s,
        uint256 fleetId,
        PlanetDockingHarvestLib.PrepaidSegment memory nextSeg
    ) internal {
        PlanetDockingHarvestLib.PrepaidSegment[] storage segs = s.prepaidSegments[fleetId];
        uint256 segLen = segs.length;
        if (segLen > 0) {
            PlanetDockingHarvestLib.PrepaidSegment storage lastSeg = segs[segLen - 1];
            uint256 lastDur = lastSeg.endAt > lastSeg.startAt ? uint256(lastSeg.endAt) - uint256(lastSeg.startAt) : 0;
            uint256 newDur = nextSeg.endAt > nextSeg.startAt ? uint256(nextSeg.endAt) - uint256(nextSeg.startAt) : 0;
            if (lastSeg.endAt == nextSeg.startAt && lastDur > 0 && newDur > 0) {
                uint256 lhsF = lastSeg.remainingFuel * newDur;
                uint256 rhsF = nextSeg.remainingFuel * lastDur;
                uint256 diffF = lhsF >= rhsF ? lhsF - rhsF : rhsF - lhsF;
                uint256 lhsB = lastSeg.remainingBound * newDur;
                uint256 rhsB = nextSeg.remainingBound * lastDur;
                uint256 diffB = lhsB >= rhsB ? lhsB - rhsB : rhsB - lhsB;
                if (diffF <= newDur && diffB <= newDur) {
                    lastSeg.endAt = nextSeg.endAt;
                    lastSeg.remainingFuel += nextSeg.remainingFuel;
                    lastSeg.remainingBound += nextSeg.remainingBound;
                    return;
                }
            }
        }
        if (segLen >= MAX_PREPAID_SEGMENTS) {
            revert PrepaidSegmentCapExceeded(fleetId, MAX_PREPAID_SEGMENTS);
        }
        segs.push(nextSeg);
    }

    function _settlePrepaidSegments(
        PlanetDockingHarvestLib.PrepaidSegment[] storage segs,
        bool refundUnused
    ) internal returns (uint256 earnedFuel, uint256 earnedBound, uint256 refundFuel, uint256 refundBound) {
        uint256 writeIdx = 0;
        for (uint256 i = 0; i < segs.length; ++i) {
            PlanetDockingHarvestLib.PrepaidSegment memory m = segs[i];
            if (m.remainingFuel == 0 && m.remainingBound == 0) continue;
            uint256 ef;
            uint256 eb;
            if (block.timestamp >= m.endAt || m.endAt <= m.startAt) {
                ef = m.remainingFuel;
                eb = m.remainingBound;
            } else if (block.timestamp > m.startAt) {
                uint256 elapsed = block.timestamp - uint256(m.startAt);
                uint256 dur = uint256(m.endAt - m.startAt);
                ef = (m.remainingFuel * elapsed) / dur;
                eb = (m.remainingBound * elapsed) / dur;
            }
            earnedFuel += ef;
            earnedBound += eb;
            m.remainingFuel -= ef;
            m.remainingBound -= eb;
            refundFuel += m.remainingFuel;
            refundBound += m.remainingBound;
            if (!refundUnused && block.timestamp < m.endAt && (m.remainingFuel > 0 || m.remainingBound > 0)) {
                if (block.timestamp > m.startAt) m.startAt = uint64(block.timestamp);
                segs[writeIdx++] = m;
            }
        }
        if (!refundUnused) {
            while (segs.length > writeIdx) {
                segs.pop();
            }
        }
    }

    function settlePrepaidEscrow(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        mapping(uint256 => IPlanetDockingTypes.PrepaidEscrow) storage prepaidEscrows,
        uint256 fleetId,
        uint256 planetId,
        bool refundUnused
    ) external {
        IPlanetDockingTypes.PrepaidEscrow memory esc = prepaidEscrows[fleetId];
        if (esc.remainingFuel == 0 && esc.remainingBound == 0) return;

        uint256 earnedFuel;
        uint256 earnedBound;
        uint256 refundFuel;
        uint256 refundBound;

        PlanetDockingHarvestLib.PrepaidSegment[] storage segs = s.prepaidSegments[fleetId];
        uint256 segLen = segs.length;
        if (segLen > 0) {
            (earnedFuel, earnedBound, refundFuel, refundBound) = _settlePrepaidSegments(segs, refundUnused);
        } else {
            earnedFuel = esc.remainingFuel;
            earnedBound = esc.remainingBound;
            if (esc.paidUntilAt > esc.paidStartAt && block.timestamp < esc.paidUntilAt) {
                uint256 elapsed = block.timestamp > esc.paidStartAt ? block.timestamp - uint256(esc.paidStartAt) : 0;
                uint256 dur = uint256(esc.paidUntilAt - esc.paidStartAt);
                earnedFuel = (esc.remainingFuel * elapsed) / dur;
                earnedBound = (esc.remainingBound * elapsed) / dur;
            }
            refundFuel = esc.remainingFuel - earnedFuel;
            refundBound = esc.remainingBound - earnedBound;
        }

        if (refundUnused) {
            delete prepaidEscrows[fleetId];
            delete s.prepaidSegments[fleetId];
        } else {
            IPlanetDockingTypes.PrepaidEscrow storage escS = prepaidEscrows[fleetId];
            escS.remainingFuel = refundFuel;
            escS.remainingBound = refundBound;
            escS.paidStartAt = uint64(block.timestamp);
        }

        address liveOwner = address(d.planets) != address(0) ? d.planets.ownerOf(planetId) : esc.planetOwner;
        if (earnedFuel > 0) {
            if (esc.isBoundPlanet) {
                if (address(d.cargoLedger) == address(0)) revert CargoLedgerNotConfigured();
                d.fuelToken.burn(earnedFuel);
                d.cargoLedger.creditBound(liveOwner, 0, earnedFuel);
            } else {
                d.fuelToken.transfer(liveOwner, earnedFuel);
            }
        }
        if (earnedBound > 0) {
            if (address(d.cargoLedger) == address(0)) revert CargoLedgerNotConfigured();
            d.cargoLedger.creditBound(liveOwner, 0, earnedBound);
        }
        if (refundUnused) {
            if (refundFuel > 0) {
                d.fuelToken.transfer(esc.payer, refundFuel);
            }
            if (refundBound > 0 && address(d.cargoLedger) != address(0)) {
                d.cargoLedger.creditBound(esc.payer, 0, refundBound);
            }
            emit PrepaidDockingSettled(planetId, fleetId, earnedFuel + earnedBound, refundFuel + refundBound);
        }
    }

    function _verifyRecallCoords(
        PlanetDockingHarvestLib.Deps memory d,
        uint256 originPlanetId,
        PlanetDockingHarvestLib.RecallArgs memory a
    ) internal view {
        if (address(d.planets) == address(0)) return;
        (int32 ox, int32 oy, int32 oz,, bool oHas) = d.planets.planetCoord(originPlanetId);
        (int32 txP, int32 tyP, int32 tzP,, bool dHas) = d.planets.planetCoord(a.destPlanetId);
        if (!oHas && originPlanetId == 1) oHas = true;
        if (!dHas && a.destPlanetId == 1) dHas = true;
        if (!oHas || !dHas) revert PlanetDockingHarvestLib.RemoteRecallCoordMismatch(originPlanetId, a.destPlanetId);
        uint256 rDx = ox >= txP ? uint256(int256(ox) - int256(txP)) : uint256(int256(txP) - int256(ox));
        uint256 rDy = oy >= tyP ? uint256(int256(oy) - int256(tyP)) : uint256(int256(tyP) - int256(oy));
        uint256 rDz = oz >= tzP ? uint256(int256(oz) - int256(tzP)) : uint256(int256(tzP) - int256(oz));
        if (a.dx != rDx || a.dy != rDy || a.dz != rDz) {
            revert PlanetDockingHarvestLib.RemoteRecallCoordMismatch(originPlanetId, a.destPlanetId);
        }
    }

    function initiateRemoteRecallPrecheckAndCharge(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        mapping(uint256 => bool) storage isPublicPlanet,
        PlanetDockingHarvestLib.RecallArgs memory a
    ) external returns (uint256 originPlanetId, uint64 arrivalAt, uint256 fuelPaid, uint256 axisTokensPaid) {
        IFleetState.FleetInfo memory info = d.fleetState.getFleetInfo(a.fleetId);
        if (info.owner != msg.sender) revert PlanetDockingHarvestLib.UnauthorizedFleetOwner();
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(a.fleetId);
        _requireNotTowImpoundZone(address(d.cargoLedger), a.fleetId);
        originPlanetId = info.dockedPlanetId;
        if (originPlanetId == 0) revert PlanetDockingHarvestLib.FleetNotDocked(a.fleetId);
        if (s.remoteRecalls[a.fleetId].active) revert PlanetDockingHarvestLib.RemoteRecallAlreadyActive(a.fleetId);
        if (!isPublicPlanet[originPlanetId] || !isPublicPlanet[a.destPlanetId]) {
            revert PlanetDockingHarvestLib.RemoteRecallRequiresPublicPlanet(originPlanetId, a.destPlanetId);
        }
        if (address(d.planetInfra) != address(0) && d.planetInfra.isBlacklisted(a.destPlanetId, msg.sender)) {
            revert PlanetDockingHarvestLib.BlacklistedByPlanet(a.destPlanetId, msg.sender);
        }

        _verifyRecallCoords(d, originPlanetId, a);
        uint256 dist = a.dx + a.dy + a.dz;
        if (dist == 0) revert PlanetDockingHarvestLib.RemoteRecallZeroDistance();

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

    function completeRemoteRecall(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        uint256 fleetId
    ) external {
        IPlanetDockingTypes.RemoteRecallOrder storage order = s.remoteRecalls[fleetId];
        if (!order.active) revert PlanetDockingHarvestLib.RemoteRecallNotActive(fleetId);
        if (msg.sender != order.owner && msg.sender != d.contractOwner) {
            revert PlanetDockingHarvestLib.UnauthorizedFleetOwner();
        }
        if (block.timestamp < order.arrivalAt) {
            revert PlanetDockingHarvestLib.RemoteRecallStillInTransit(fleetId, order.arrivalAt);
        }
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

    function mergeRecalledFleet(
        PlanetDockingHarvestLib.ExtStorage storage s,
        PlanetDockingHarvestLib.Deps memory d,
        uint256 fleetId
    ) external {
        IPlanetDockingTypes.RemoteRecallOrder storage order = s.remoteRecalls[fleetId];
        if (order.owner != msg.sender) revert PlanetDockingHarvestLib.UnauthorizedFleetOwner();
        if (!order.pendingMerge) revert PlanetDockingHarvestLib.RemoteRecallNotPendingMerge(fleetId);
        IFleetStateLockGuard(address(d.fleetState)).requireActiveAndNotLocked(fleetId);

        uint256 dest = order.destPlanetId;
        order.pendingMerge = false;
        d.fleetState.touchAction(fleetId);

        emit RemoteRecallMerged(fleetId, dest, msg.sender);
    }

    function _burnFuelBoundFirst(PlanetDockingHarvestLib.Deps memory d, address user, uint256 amount) internal {
        if (amount == 0) return;
        if (address(d.cargoLedger) != address(0)) {
            d.cargoLedger.consumeAssetBoundFirst(user, 0, amount);
        } else {
            if (address(d.fuelToken) == address(0)) revert PlanetDockingHarvestLib.FuelTokenNotConfigured();
            d.fuelToken.burnFrom(user, amount);
        }
    }

    function _burnResourceBoundFirst(
        PlanetDockingHarvestLib.Deps memory d,
        address user,
        uint16 resourceId,
        uint256 amount
    ) internal {
        if (amount == 0) return;
        if (address(d.cargoLedger) != address(0)) {
            d.cargoLedger.consumeAssetBoundFirst(user, resourceId, amount);
        } else {
            if (address(d.resourceTokens) == address(0)) revert PlanetDockingHarvestLib.ResourceTokensNotConfigured();
            d.resourceTokens.burn(user, uint256(resourceId), amount);
        }
    }

    function verifyDockCoords(
        PlanetNFT planets,
        address cargoLedger,
        uint256 fleetId,
        uint256 planetId,
        bytes32 fleetCoordHash,
        uint32 fleetSectorId
    ) external view {
        _requireNotTowImpoundZone(cargoLedger, fleetId);
        if (address(planets) == address(0)) return;
        bytes32 pHash = planets.planetCoordHash(planetId);
        if (pHash == bytes32(0) || fleetCoordHash != pHash) {
            revert PlanetDockingHarvestLib.FleetNotAtPlanetCoord(fleetId, planetId, fleetCoordHash, pHash);
        }
        (,,, uint32 pSectorId,) = planets.planetCoord(planetId);
        if (fleetSectorId != pSectorId) {
            revert PlanetDockingHarvestLib.FleetNotAtPlanetSector(fleetId, planetId, fleetSectorId, pSectorId);
        }
    }
}
