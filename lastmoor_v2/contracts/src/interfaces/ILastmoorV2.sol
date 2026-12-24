// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title LastmoorV2Types & Module Interfaces
/// @notice Shared constants, enums, structs, and cross-module interfaces for Lastmoor v2.0.
library LastmoorKeys {
    bytes32 internal constant FLEET_REGISTRY = keccak256("FLEET_REGISTRY");
    bytes32 internal constant NAVIGATION_ENGINE = keccak256("NAVIGATION_ENGINE");
    bytes32 internal constant PLANET_MANAGER = keccak256("PLANET_MANAGER");
    bytes32 internal constant COMBAT_RADAR = keccak256("COMBAT_RADAR");
    bytes32 internal constant MARKET_EXCHANGE = keccak256("MARKET_EXCHANGE");
    bytes32 internal constant SPAWN_VERIFIER = keccak256("SPAWN_VERIFIER");
    bytes32 internal constant MOVE_ABS_VERIFIER = keccak256("MOVE_ABS_VERIFIER");
    bytes32 internal constant RADAR_EVADE_VERIFIER = keccak256("RADAR_EVADE_VERIFIER");

    // Coordinate offset 2^15 = 32768 -> Silentport sector axis = 32768 >> 3 = 4096
    uint32 internal constant COORD_OFFSET = 32_768;
    uint64 internal constant MAIN_SECTOR_ID = (uint64(4096) << 32) | (uint64(4096) << 16) | uint64(4096);

    // Fleet status enum values (uint8)
    uint8 internal constant STATUS_ACTIVE = 0;
    uint8 internal constant STATUS_MOVING = 1;
    uint8 internal constant STATUS_DOCKED = 2;
    uint8 internal constant STATUS_P2P_LOCKED = 3;
    uint8 internal constant STATUS_DISABLED = 4;
    uint8 internal constant STATUS_DERELICT = 5;

    // Building line enum values (uint8)
    uint8 internal constant LINE_BERTH = 0;
    uint8 internal constant LINE_COMM = 1;
    uint8 internal constant LINE_SHIPYARD = 2;
    uint8 internal constant LINE_MINING = 3;
    uint8 internal constant LINE_REFINING = 4;

    function sectorManhattan(uint64 a, uint64 b) internal pure returns (uint64) {
        uint64 ax = (a >> 32) & 0xFFFF;
        uint64 ay = (a >> 16) & 0xFFFF;
        uint64 az = a & 0xFFFF;
        uint64 bx = (b >> 32) & 0xFFFF;
        uint64 by = (b >> 16) & 0xFFFF;
        uint64 bz = b & 0xFFFF;
        uint64 dx = ax >= bx ? ax - bx : bx - ax;
        uint64 dy = ay >= by ? ay - by : by - ay;
        uint64 dz = az >= bz ? az - bz : bz - az;
        return dx + dy + dz;
    }
}

interface IWorldCore {
    function paused() external view returns (bool);
    function pausedAt() external view returns (uint64);
    function totalPausedTime() external view returns (uint64);
    function gameTime() external view returns (uint64);
    function modules(bytes32 key) external view returns (address);
    function isModule(address caller) external view returns (bool);
}

interface IFleetRegistry {
    struct Fleet {
        address owner;
        address radarDelegate;
        bytes32 coordHash;
        uint64 sectorId;
        uint64 lastActiveAt;
        uint32 moveNonce;
        uint16 durabilityBps;
        uint8 tier;
        uint8 status;
        uint8 freeDepartures;
    }

    function getFleet(uint256 fleetId) external view returns (Fleet memory);
    function firstSeenAt(address player) external view returns (uint64);
    function getSectorFleets(uint64 sectorId) external view returns (uint256[] memory);
    function setFleetMoving(uint256 fleetId, bool consumeFreeDeparture) external;
    function completeFleetMove(uint256 fleetId, bytes32 newCoordHash, uint64 newSectorId) external;
    function setFleetStatus(uint256 fleetId, uint8 newStatus) external;
    function touchActivity(uint256 fleetId) external;
    function applyCombatDamage(uint256 fleetId, uint16 damageBps) external returns (uint16 remainingBps);
    function resetCoordAfterTow(uint256 fleetId, bytes32 zeroSaltCoordHash, uint64 targetSectorId) external;
    function popNextValidDerelict() external returns (uint256 fleetId, uint256 purgedCount);
}

interface IPlanetManager {
    function hasAdjacentCommRelay(uint64 sectorA, uint64 sectorB) external view returns (bool);
    function getPublicPlanetCoord(uint256 planetId) external view returns (bytes32 zeroSaltCoordHash, uint64 sectorId, bool isPublic);
    function discoverPlanet(address finder, bytes32 coordHash, uint64 sectorId) external returns (uint256 planetId);
}
