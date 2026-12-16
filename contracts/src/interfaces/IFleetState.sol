// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IFleetState
/// @notice Strict state machine & type contract for fleets and ship classes (T-101 / G-03b).
///         Replaces scattered booleans with an explicit transition matrix ("Make Impossible States Impossible").
interface IFleetState {
    enum FleetState {
        IdleExposed,
        Stealth,
        InTransit,
        SignalLost,
        CombatLocked,
        InBattle,
        Derelict
    }

    /// @notice Placeholder ship classes (uint16 / enum only during closed beta, no dynamic registry).
    enum ShipClass {
        Assault,
        Shield,
        Disruptor,
        Civilian
    }

    struct FleetInfo {
        address owner;
        FleetState state;
        uint64 lastActionAt;
        uint64 moveNonce;
        uint32 sectorId;
        bytes32 coordHash;
        uint256 dockedPlanetId;
        uint64 immuneUntil;
    }

    struct TransitInfo {
        uint32 fromSectorId;
        uint32 targetSectorId;
        bytes32 targetCoordHash;
        uint64 startBlock;
        uint64 arrivalTimestamp;
        uint64 dx;
        uint64 dy;
        uint64 dz;
        uint256 distSq;
        bool active;
    }

    error FleetNotFound(uint256 fleetId);
    error UnauthorizedFleetCaller(address caller);
    error InvalidStateTransition(uint256 fleetId, FleetState from, FleetState to);
    error FleetNotTargetableByRadar(uint256 fleetId, FleetState currentState);
    error TransitNotActive(uint256 fleetId);
    error TransitNotArrived(uint256 fleetId, uint64 arrivalTimestamp, uint64 currentTimestamp);
    error InvalidMoveProof(uint256 fleetId);

    event FleetCreated(uint256 indexed fleetId, address indexed owner, uint32 sectorId, bytes32 coordHash);
    event FleetStateChanged(uint256 indexed fleetId, FleetState indexed from, FleetState indexed to);
    event FleetActionTouched(uint256 indexed fleetId, uint64 timestamp);
    event FleetDockedPlanetChanged(uint256 indexed fleetId, uint256 indexed planetId);
    event FleetCoordUpdated(uint256 indexed fleetId, uint32 indexed sectorId, bytes32 newCoordHash, uint64 newMoveNonce);
    event FleetSectorExposed(uint256 indexed fleetId, uint32 indexed sectorId);
    event FleetTransitStarted(
        uint256 indexed fleetId,
        uint32 indexed fromSectorId,
        uint32 indexed targetSectorId,
        uint64 arrivalTimestamp,
        uint256 fuelCost
    );
    event FleetTransitCompleted(
        uint256 indexed fleetId, uint32 indexed sectorId, bytes32 newCoordHash, uint64 newMoveNonce
    );
    event FleetAbandoned(uint256 indexed fleetId, address indexed owner);

    function getFleetState(uint256 fleetId) external view returns (FleetState);
    function getFleetInfo(uint256 fleetId) external view returns (FleetInfo memory);
    function getTransitInfo(uint256 fleetId) external view returns (TransitInfo memory);
    function isTransitionAllowed(FleetState from, FleetState to) external pure returns (bool);
    function isTargetableByRadar(uint256 fleetId) external view returns (bool);

    function transitionState(uint256 fleetId, FleetState to) external;
    function touchAction(uint256 fleetId) external;
    function setStealthCoord(uint256 fleetId, uint32 sectorId, bytes32 newCoordHash, uint64 newMoveNonce) external;
    function setDockedPlanet(uint256 fleetId, uint256 planetId) external;
    function setImmunity(uint256 fleetId, uint64 immuneUntil) external;
    function getOwnerFleets(address fleetOwner) external view returns (uint256[] memory);
    function getActiveFleetCount(address fleetOwner) external view returns (uint256);
    function abandonFleet(uint256 fleetId) external;
}
