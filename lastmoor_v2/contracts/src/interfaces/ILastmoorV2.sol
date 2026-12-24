// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title LastmoorV2Types & Module Interfaces
/// @notice Shared constants, enums, structs, and cross-module interfaces for Lastmoor v2.2 (SSOT).
library LastmoorKeys {
    bytes32 internal constant FLEET_REGISTRY = keccak256("FLEET_REGISTRY");
    bytes32 internal constant SHIP_REGISTRY = keccak256("SHIP_REGISTRY");
    bytes32 internal constant NAVIGATION_ENGINE = keccak256("NAVIGATION_ENGINE");
    bytes32 internal constant PLANET_MANAGER = keccak256("PLANET_MANAGER");
    bytes32 internal constant COMBAT_RADAR = keccak256("COMBAT_RADAR");
    bytes32 internal constant COMBAT_ENGINE = keccak256("COMBAT_ENGINE");
    bytes32 internal constant MARKET_EXCHANGE = keccak256("MARKET_EXCHANGE");
    bytes32 internal constant RESOURCE_VAULT = keccak256("RESOURCE_VAULT");
    bytes32 internal constant DRAND_BEACON = keccak256("DRAND_BEACON");
    bytes32 internal constant SPAWN_VERIFIER = keccak256("SPAWN_VERIFIER");
    bytes32 internal constant MOVE_ABS_VERIFIER = keccak256("MOVE_ABS_VERIFIER");
    bytes32 internal constant RADAR_EVADE_VERIFIER = keccak256("RADAR_EVADE_VERIFIER");

    // Resource IDs
    uint256 internal constant ID_FUEL = 0;
    uint256 internal constant ID_SILICON_IRON = 1;
    uint256 internal constant ID_RESONANCE_CRYSTAL = 2;
    uint256 internal constant ID_HEX_STEEL = 3;
    uint256 internal constant ID_TOW_BEACON = 10;

    // Ship Types (v2.2)
    uint16 internal constant SHIP_PIONEER = 0;
    uint16 internal constant SHIP_ASSAULT = 101;
    uint16 internal constant SHIP_SHIELD = 201;
    uint16 internal constant SHIP_DISRUPTOR = 301;

    // 16-bit coordinate space [0, 65535], center offset = 32768, sector axis [0, 8191]
    uint32 internal constant COORD_OFFSET = 32_768;
    uint32 internal constant MAX_COORD = 65_535;
    uint64 internal constant MAX_SECTOR_AXIS = 8_191;
    uint64 internal constant MAIN_SECTOR_ID = (uint64(4096) << 32) | (uint64(4096) << 16) | uint64(4096);
    uint64 internal constant MAX_FREE_DEPARTURE_MANHATTAN = 64;

    // Real BN254 Poseidon2 hash: poseidon2_permutation([32768, 32768, 32768, 0])[0]
    bytes32 internal constant SILENTPORT_SALT_ZERO_HASH =
        0x189f9f84612415eb7dc1b583c9925a5dc639d6db034601089022430bf09688b4;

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
    function owner() external view returns (address);
    function paused() external view returns (bool);
    function pausedAt() external view returns (uint64);
    function totalPausedTime() external view returns (uint64);
    function gameTime() external view returns (uint64);
    function modules(bytes32 key) external view returns (address);
    function isModule(address caller) external view returns (bool);
}

interface IResourceVault {
    function quoteAxisFuel(uint32[3] calldata absDelta) external view returns (uint256);
    function buyAndBurnAxes(address payer, uint32[3] calldata absDelta) external returns (uint256);
    function mintResource(address to, uint256 id, uint256 amount) external;
    function burnResource(address from, uint256 id, uint256 amount) external;
    function transferResource(address from, address to, uint256 id, uint256 amount) external;
    function creditFleetCargo(uint256 fleetId, uint256 id, uint256 amount) external;
    function debitFleetCargo(uint256 fleetId, uint256 id, uint256 amount) external;
    function lootFleetCargo(uint256 victimFleetId, uint256 attackerFleetId, uint16 lootBps) external returns (uint256);
    function lockLootSnapshot(uint256 challengeId, uint256 victimFleetId) external;
    function settleLootSnapshot(uint256 challengeId, uint256 attackerFleetId, uint16 lootBps) external returns (uint256);
    function unlockLootSnapshot(uint256 challengeId) external;
    function fleetCargo(uint256 fleetId, uint256 id) external view returns (uint256);
    function balanceOf(address account, uint256 id) external view returns (uint256);
}

interface IShipRegistry {
    struct Ship {
        uint16 shipType;
        uint32 maxDurability;
        uint32 durability;
        uint32 maxShield;
        uint32 shield;
        uint32 attack;
        uint32 cargoCap;
        uint64 stakedPlanetId;
        uint64 lockedChallengeId;
    }

    function mintShip(address to, uint16 shipType) external returns (uint256 shipId);
    function getShip(uint256 shipId) external view returns (Ship memory);
    function ownerOf(uint256 shipId) external view returns (address);
    function hasDisabledActiveShip(address owner) external view returns (bool);
    function isDisabled(uint256 shipId) external view returns (bool);
    function isShipLocked(uint256 shipId) external view returns (bool);
    function lockShipsForCombat(address owner, uint256[] calldata sortedShipIds, uint64 challengeId)
        external
        returns (uint256 totalMaxDur);
    function applyShipCombatResult(uint256 shipId, uint32 newDurability, uint32 newShield) external;
    function repairShip(uint256 shipId, uint32 newDurability, uint32 newShield) external;
}

interface IFleetRegistry {
    struct Fleet {
        address owner;
        address radarDelegate;
        bytes32 coordHash;
        uint64 sectorId;
        uint64 firstSeenAt;
        uint64 lastActiveAt;
        uint32 moveNonce;
        uint16 durabilityBps;
        uint8 tier;
        uint8 status;
        uint8 freeDepartures;
    }

    function getFleet(uint256 fleetId) external view returns (Fleet memory);
    function ownerFleetId(address player) external view returns (uint256);
    function firstSeenAt(address player) external view returns (uint64);
    function getSectorFleets(uint64 sectorId) external view returns (uint256[] memory);
    function mintTieredFleet(address to, bytes32 coordHash, uint64 sectorId, uint8 tier) external returns (uint256);
    function setFleetMoving(uint256 fleetId, bool consumeFreeDeparture) external;
    function completeFleetMove(uint256 fleetId, bytes32 newCoordHash, uint64 newSectorId) external;
    function setFleetStatus(uint256 fleetId, uint8 newStatus) external;
    function touchActivity(uint256 fleetId) external;
    function applyCombatDamage(uint256 fleetId, uint16 damageBps) external returns (uint16 remainingBps);
    function resetCoordAfterTow(uint256 fleetId, bytes32 zeroSaltCoordHash, uint64 targetSectorId) external;
    function popNextValidDerelict() external returns (uint256 fleetId, uint8 tier, uint256 purgedCount);
}

interface IPlanetManager {
    function hasAdjacentCommRelay(uint64 sectorA, uint64 sectorB) external view returns (bool);
    function getPublicPlanetCoord(uint256 planetId) external view returns (bytes32 zeroSaltCoordHash, uint64 sectorId, bool isPublic);
    function discoverPlanet(address finder, bytes32 coordHash, uint64 sectorId) external returns (uint256 planetId);
}

interface ICombatRadar {
    function hasActiveSpatialLock(uint256 fleetId) external view returns (bool);
    function clearChallengeOnSettlement(uint256 challengeId, uint256 targetFleetId) external;
}

interface ICombatEngine {
    function isChallengeActive(uint256 challengeId) external view returns (bool);
    function registerChallenge(
        uint256 challengeId,
        uint256 attackerFleetId,
        uint256 defenderFleetId,
        address attacker,
        address defender,
        uint64 commitDeadline
    ) external;
    function cancelByEvade(uint256 challengeId) external;
}
