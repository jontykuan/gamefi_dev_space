// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IFleetState
/// @notice Strict state machine & type contract for fleets and ship classes (T-101).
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

    error FleetNotFound(uint256 fleetId);
    error UnauthorizedFleetCaller(address caller);
    error InvalidStateTransition(uint256 fleetId, FleetState from, FleetState to);
    error FleetNotTargetableByRadar(uint256 fleetId, FleetState currentState);

    event FleetCreated(uint256 indexed fleetId, address indexed owner, uint32 sectorId, bytes32 coordHash);
    event FleetStateChanged(uint256 indexed fleetId, FleetState indexed from, FleetState indexed to);
    event FleetActionTouched(uint256 indexed fleetId, uint64 timestamp);
    event FleetDockedPlanetChanged(uint256 indexed fleetId, uint256 indexed planetId);
    event FleetCoordUpdated(uint256 indexed fleetId, uint32 indexed sectorId, bytes32 newCoordHash, uint64 newMoveNonce);

    function getFleetState(uint256 fleetId) external view returns (FleetState);
    function getFleetInfo(uint256 fleetId) external view returns (FleetInfo memory);
    function isTransitionAllowed(FleetState from, FleetState to) external pure returns (bool);
    function isTargetableByRadar(uint256 fleetId) external view returns (bool);

    function transitionState(uint256 fleetId, FleetState to) external;
    function touchAction(uint256 fleetId) external;
    function setStealthCoord(uint256 fleetId, uint32 sectorId, bytes32 newCoordHash, uint64 newMoveNonce) external;
    function setDockedPlanet(uint256 fleetId, uint256 planetId) external;
    function setImmunity(uint256 fleetId, uint64 immuneUntil) external;
}
