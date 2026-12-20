// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IFleetStateLockGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
    function requireNotLockedOrImpounded(uint256 fleetId) external view;
    function forceClearMothball(uint256 fleetId) external;
}

interface IPlanetDockingTypes {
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
        uint256 lockedBaseFeePerHour;
        bool hasLockedBaseFee;
        uint256 unpaidFeeFuel;
    }

    struct MiningTaxSchedule {
        uint256 currentBps;
        uint256 pendingBps;
        uint64 effectiveAt;
        bool initialized;
    }

    struct PrepaidEscrow {
        uint256 remainingFuel;
        uint256 remainingBound;
        uint64 paidStartAt;
        uint64 paidUntilAt;
        address payer;
        address planetOwner;
        bool isBoundPlanet;
    }
}
