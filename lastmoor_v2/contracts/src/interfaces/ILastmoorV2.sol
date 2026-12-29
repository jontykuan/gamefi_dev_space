// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title LastmoorV2Types & Module Interfaces
/// @notice Shared constants, enums, structs, and cross-module interfaces for Lastmoor v2.3.1 (SSOT).
library LastmoorKeys {
    bytes32 internal constant FLEET_REGISTRY = keccak256("FLEET_REGISTRY");
    bytes32 internal constant SHIP_REGISTRY = keccak256("SHIP_REGISTRY");
    bytes32 internal constant NAVIGATION_ENGINE = keccak256("NAVIGATION_ENGINE");
    bytes32 internal constant PLANET_MANAGER = keccak256("PLANET_MANAGER");
    bytes32 internal constant COMBAT_RADAR = keccak256("COMBAT_RADAR");
    bytes32 internal constant COMBAT_ENGINE = keccak256("COMBAT_ENGINE");
    bytes32 internal constant MARKET_EXCHANGE = keccak256("MARKET_EXCHANGE");
    bytes32 internal constant RESOURCE_VAULT = keccak256("RESOURCE_VAULT");
    bytes32 internal constant FUEL_ECONOMY = keccak256("FUEL_ECONOMY");
    bytes32 internal constant DRAND_BEACON = keccak256("DRAND_BEACON");
    bytes32 internal constant SPAWN_VERIFIER = keccak256("SPAWN_VERIFIER");
    bytes32 internal constant MOVE_ABS_VERIFIER = keccak256("MOVE_ABS_VERIFIER");
    bytes32 internal constant RADAR_EVADE_VERIFIER = keccak256("RADAR_EVADE_VERIFIER");
    bytes32 internal constant POSEIDON2_HASHER = keccak256("POSEIDON2_HASHER");
    bytes32 internal constant MINING_STAKE_MANAGER = keccak256("MINING_STAKE_MANAGER");
    bytes32 internal constant ITEM_CONSUMABLES = keccak256("ITEM_CONSUMABLES");
    bytes32 internal constant EQUIPMENT_AND_STATIONS = keccak256("EQUIPMENT_AND_STATIONS");
    bytes32 internal constant ASSET_MARKETPLACE = keccak256("ASSET_MARKETPLACE");

    // Resource & Item IDs (ERC-1155)
    uint256 internal constant ID_FUEL = 0;
    uint256 internal constant ID_SILICON_IRON = 1;
    uint256 internal constant ID_RESONANCE_CRYSTAL = 2;
    uint256 internal constant ID_HEX_STEEL = 3;
    uint256 internal constant ID_TOW_BEACON = 10;
    uint256 internal constant ID_REPAIR_KIT = 20;
    uint256 internal constant ID_SHIELD_CELL = 21;
    uint256 internal constant ID_BLUEPRINT_VANGUARD = 30;

    // Ship Types (v2.2+ / v2.3)
    uint16 internal constant SHIP_PIONEER = 0;
    uint16 internal constant SHIP_ASSAULT = 101;
    uint16 internal constant SHIP_SHIELD = 201;
    uint16 internal constant SHIP_DISRUPTOR = 301;
    uint16 internal constant SHIP_VANGUARD = 401;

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

    error InvalidCoord();

    function coordToSector(uint32[3] calldata c) internal pure returns (uint64) {
        if (c[0] > MAX_COORD || c[1] > MAX_COORD || c[2] > MAX_COORD) revert InvalidCoord();
        return (uint64(c[0] >> 3) << 32) | (uint64(c[1] >> 3) << 16) | uint64(c[2] >> 3);
    }

    function distSq(uint32[3] calldata a, uint32[3] calldata b) internal pure returns (uint256) {
        uint256 dx = a[0] >= b[0] ? uint256(a[0]) - uint256(b[0]) : uint256(b[0]) - uint256(a[0]);
        uint256 dy = a[1] >= b[1] ? uint256(a[1]) - uint256(b[1]) : uint256(b[1]) - uint256(a[1]);
        uint256 dz = a[2] >= b[2] ? uint256(a[2]) - uint256(b[2]) : uint256(b[2]) - uint256(a[2]);
        return dx * dx + dy * dy + dz * dz;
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
    function isGM(address caller) external view returns (bool);
}

interface IResourceVault {
    function quoteAxisFuel(uint32[3] calldata absDelta) external view returns (uint256);
    function buyAndBurnAxes(address payer, uint32[3] calldata absDelta) external returns (uint256);
    function mintResource(address to, uint256 id, uint256 amount) external;
    function burnResource(address from, uint256 id, uint256 amount) external;
    function transferResource(address from, address to, uint256 id, uint256 amount) external;
    function creditFleetCargo(uint256 fleetId, uint256 id, uint256 amount) external;
    function debitFleetCargo(uint256 fleetId, uint256 id, uint256 amount) external;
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
    function stakeShipForMining(address owner, uint256 shipId, uint64 planetId) external;
    function unstakeShipFromMining(address owner, uint256 shipId) external;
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
    function syncFleetDurability(uint256 fleetId, uint16 newDurabilityBps, bool hasDisabledShip) external;
    function resetCoordAfterTow(uint256 fleetId, bytes32 zeroSaltCoordHash, uint64 targetSectorId) external;
    function popNextValidDerelict() external returns (uint256 fleetId, uint8 tier, uint256 purgedCount);
}

interface INavigationEngine {
    function hasPendingMove(uint256 fleetId) external view returns (bool);
}

interface IPlanetManager {
    function hasAdjacentCommRelay(uint64 sectorA, uint64 sectorB) external view returns (bool);
    function getPublicPlanetCoord(uint256 planetId) external view returns (bytes32 zeroSaltCoordHash, uint64 sectorId, bool isPublic);
    function discoverPlanet(address finder, bytes32 coordHash, uint64 sectorId) external returns (uint256 planetId);
    function isFleetAtShipyard(uint256 fleetId, uint256 planetId, bytes32 fleetCoordHash) external view returns (bool);
    function isPlanetCoord(bytes32 coordHash) external view returns (bool);
    function getDockSession(uint256 fleetId) external view returns (uint256 planetId, uint64 paidUntil, bool docked);
    function ownerOf(uint256 planetId) external view returns (address);
    function getPlanetVein(uint256 planetId) external view returns (uint256);
    function consumeVein(uint256 planetId, uint256 maxAmount) external returns (uint256 taken);
    function getPlanetBuildingLevel(uint256 planetId, uint8 line) external view returns (uint8);
    function getPlanetActiveBerths(uint256 planetId) external view returns (uint16);
    function getPlanetMiningTaxBps(uint256 planetId) external view returns (uint16);
    function getPlanetCoordHash(uint256 planetId) external view returns (bytes32);
    function releaseDerelictBerth(uint256 fleetId) external;
}

interface IFuelEconomy {
    function registerPlanet(uint256 planetId, bytes32 coordHash) external;
    function fuelExtractorLevel(uint256 planetId) external view returns (uint8);
    function planetResourceType(uint256 planetId) external view returns (uint256);
    function settlePlanetFuel(uint256 planetId) external returns (uint256 minted);
}

interface IMiningStakeManager {
    function planetStakedShipCount(uint256 planetId) external view returns (uint256);
    function planetFuelReserve(uint256 planetId) external view returns (uint256);
    function checkpointPlanet(uint256 planetId) external;
}

interface ICombatRadar {
    function hasActiveSpatialLock(uint256 fleetId) external view returns (bool);
    function activeScannerChallengeCount(uint256 fleetId) external view returns (uint256);
    function clearChallengeOnSettlement(uint256 challengeId, uint256 targetFleetId) external;
    function clearTowOnTransfer(uint256 fleetId) external;
    function activateSpatialLock(uint256 challengeId, uint256 attackerShipCount) external;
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

interface IEquipmentAndStations {
    function getShipBonuses(uint256 shipId) external view returns (uint16 atkBps, uint16 defBps);
    function onBattleSettled(
        uint256 challengeId,
        address winner,
        address loser,
        uint256[] calldata loserShipIds,
        bool isTimeout
    ) external;
    function spawnDerelictStation(bytes32 coordHash, uint64 sectorId) external returns (uint256 stationId);
    function shipEquippedAncientGear(uint256 shipId) external view returns (uint256);
    function equippedToShip(uint256 gearId) external view returns (uint256);
}

interface IPoseidon2Hasher {
    function hashCoord(uint32[3] calldata coord, bytes32 salt) external pure returns (bytes32);
    function permute4(uint256[4] calldata input) external pure returns (uint256[4] memory);
}
