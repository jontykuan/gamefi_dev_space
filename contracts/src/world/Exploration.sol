// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IRandomnessBeacon} from "../interfaces/IRandomnessBeacon.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICoordHasher} from "../interfaces/ICoordHasher.sol";
import {SpawnMath} from "../libraries/SpawnMath.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {CargoLedger} from "../core/CargoLedger.sol";
import {PlanetNFT} from "./PlanetNFT.sol";

interface IFleetStateLockGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
    function spawnCoordHash() external view returns (bytes32);
}

/// @title Exploration
/// @notice Two-step exposed exploration & lottery planet generation (T-201).
///         Fixes audit finding #4:
///         - Both `zoneId` and `chunkId` are deterministically derived from verified `(x, y, z)` coordinates;
///           callers CANNOT spoof `zoneId` to re-explore the same coordinate chunk.
///         - Uses injected `ICoordHasher` (e.g., on-chain Poseidon2 matching Noir MoveCircuit).
contract Exploration {
    uint256 public constant EXPLORE_COST = 55e18;
    uint256 public constant RELAY_REWARD = 10e18;
    uint256 public constant EXPLORE_BURN = 45e18;
    uint256 public constant EXPIRED_REFUND_BOUND = 25e18;

    IRandomnessBeacon public immutable beacon;
    IFleetState public immutable fleetState;
    FuelToken public immutable fuel;
    PlanetNFT public immutable planets;
    ICoordHasher public immutable coordHasher;
    address public immutable admin;
    CargoLedger public cargoLedger;

    uint256 public constant DYNAMIC_SPAWN_BASE_BPS = 3_500; // 35%
    uint256 public constant DYNAMIC_SPAWN_FLOOR_BPS = 500;  // 5%
    uint256 public constant BPS_DENOM = 10_000;
    uint256 public constant MIN_FIRST_DISCOVERY_BONUS_BPS = 5_000; // 50%
    uint256 public constant MAX_FIRST_DISCOVERY_BONUS_BPS = 8_000; // 80%
    uint256 public constant DEFAULT_FIRST_DISCOVERY_BONUS_BPS = 6_500; // 65%
    uint256 public firstDiscoveryBonusBps = DEFAULT_FIRST_DISCOVERY_BONUS_BPS;

    uint64 public constant FINALIZE_WINDOW_ROUNDS = 300;

    struct ExploreCommit {
        address explorer;
        uint256 fleetId;
        uint32 zoneId;
        uint32 sectorId;
        uint64 targetRound;
        uint64 deadlineRound;
        uint16 lockedProbBps;
        bytes32 coordHash;
        bool finalized;
    }

    mapping(bytes32 => ExploreCommit) public commits;
    mapping(uint32 => uint256) public zonePlanetCount;
    mapping(uint32 => uint256) public sectorPlanetCount;
    mapping(bytes32 => bool) public commitPaidWithBound;
    // S-25a: Per-fleet monotonic nonce for deterministic Silent Harbor exploration chunks
    mapping(uint256 => uint256) public fleetExploreNonce;
    mapping(uint256 => bool) public firstDiscoveryBonusPaid;
    mapping(bytes32 => bool) public commitRefunded;

    error ChunkAlreadyExplored(bytes32 chunkId);
    error CommitNotFound(bytes32 chunkId);
    error AlreadyFinalized(bytes32 chunkId);
    error FleetIsDerelict(uint256 fleetId);
    error InvalidCoordHash();
    error CannotExploreAtSpawn();
    error UnauthorizedExplorer();
    error InvalidFirstDiscoveryBonusBps(uint256 bps);
    error ExploreCommitExpired(bytes32 chunkId, uint64 deadlineRound, uint64 currentRound);
    error ExploreCommitNotExpired(bytes32 chunkId, uint64 deadlineRound, uint64 currentRound);
    error ExploreCommitAlreadyRefunded(bytes32 chunkId);
    error CargoLedgerNotConfigured();

    event ChunkExploreStarted(bytes32 indexed chunkId, uint32 indexed zoneId, address indexed explorer, uint256 fleetId, uint64 targetRound);
    event ChunkExploreFinalized(bytes32 indexed chunkId, address indexed explorer, bool spawned, uint256 planetId);
    event FirstDiscoveryBonusBpsUpdated(uint256 newBps);
    event FirstDiscoveryBonusPaid(bytes32 indexed chunkId, uint256 indexed planetId, address indexed explorer, uint256 bonusAmount);
    event ExploreCommitExpiredRefunded(bytes32 indexed chunkId, address indexed explorer, uint256 refundedBound);

    constructor(address _beacon, address _fleetState, address _fuel, address _planets, address _coordHasher) {
        beacon = IRandomnessBeacon(_beacon);
        fleetState = IFleetState(_fleetState);
        fuel = FuelToken(_fuel);
        planets = PlanetNFT(_planets);
        coordHasher = ICoordHasher(_coordHasher);
        admin = msg.sender;
    }

    function setCargoLedger(address _cargoLedger) external {
        if (msg.sender != admin) revert UnauthorizedExplorer();
        cargoLedger = CargoLedger(_cargoLedger);
    }

    /// @notice S-11f: Admin configures first-discovery planet mint bonus (50%-80% of EXPLORE_COST, default 65%).
    function setFirstDiscoveryBonusBps(uint256 newBps) external {
        if (msg.sender != admin) revert UnauthorizedExplorer();
        if (newBps < MIN_FIRST_DISCOVERY_BONUS_BPS || newBps > MAX_FIRST_DISCOVERY_BONUS_BPS) {
            revert InvalidFirstDiscoveryBonusBps(newBps);
        }
        firstDiscoveryBonusBps = newBps;
        emit FirstDiscoveryBonusBpsUpdated(newBps);
    }

    function computeFirstDiscoveryBonus() public view returns (uint256) {
        return (EXPLORE_COST * firstDiscoveryBonusBps) / BPS_DENOM;
    }

    /// @notice Deterministic 256x256x256 zone ID derived strictly from coordinates.
    function computeZoneId(int32 x, int32 y, int32 z) public pure returns (uint32) {
        return uint32(uint256(keccak256(abi.encodePacked(x >> 8, y >> 8, z >> 8))));
    }

    /// @notice Deterministic 16x16x16 chunk ID derived strictly from coordinates (no caller-supplied zoneId).
    function computeChunkId(int32 x, int32 y, int32 z) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(x >> 4, y >> 4, z >> 4));
    }

    /// @notice S-09d dynamic spawn probability in bps: max(5%, 35% / (1 + sectorPlanetCount)).
    function computeDynamicSpawnRateBps(uint256 existingInSector) public pure returns (uint256) {
        uint256 raw = DYNAMIC_SPAWN_BASE_BPS / (1 + existingInSector);
        return raw < DYNAMIC_SPAWN_FLOOR_BPS ? DYNAMIC_SPAWN_FLOOR_BPS : raw;
    }

    /// @notice S-23: Deterministic commitment-based chunk ID (no plaintext coords/salt in calldata).
    function computeChunkIdFromHash(bytes32 coordHash) public pure returns (bytes32) {
        return keccak256(abi.encodePacked("AETHER_CHUNK", coordHash));
    }

    function computeZoneIdFromHash(uint32 sectorId, bytes32 coordHash) public pure returns (uint32) {
        return uint32(uint256(keccak256(abi.encodePacked("AETHER_ZONE", sectorId, coordHash))));
    }

    function exploreChunk(
        uint256 fleetId,
        bytes32 coordHash
    ) external returns (bytes32 chunkId, uint32 zoneId) {
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedExplorer();

        if (coordHash == bytes32(0) || coordHash != info.coordHash) {
            revert InvalidCoordHash();
        }
        bytes32 spawnHash = IFleetStateLockGuard(address(fleetState)).spawnCoordHash();
        if (info.dockedPlanetId == 1 || (spawnHash != bytes32(0) && coordHash == spawnHash)) {
            revert CannotExploreAtSpawn();
        }

        chunkId = computeChunkIdFromHash(coordHash);
        zoneId = computeZoneIdFromHash(info.sectorId, coordHash);
        uint32 computedSectorId = info.sectorId;
        if (commits[chunkId].explorer != address(0)) revert ChunkAlreadyExplored(chunkId);

        if (info.state != IFleetState.FleetState.IdleExposed) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        }
        fleetState.touchAction(fleetId);

        if (address(cargoLedger) != address(0)) {
            (uint256 usedBound,) = cargoLedger.consumeAssetBoundFirst(msg.sender, 0, EXPLORE_COST);
            commitPaidWithBound[chunkId] = usedBound > 0;
        } else {
            fuel.transferFrom(msg.sender, address(this), EXPLORE_COST);
        }

        uint64 targetRound = beacon.targetRoundAfter(1);
        uint64 deadlineRound = targetRound + FINALIZE_WINDOW_ROUNDS;
        uint16 lockedProbBps = uint16(computeDynamicSpawnRateBps(sectorPlanetCount[computedSectorId]));
        commits[chunkId] = ExploreCommit({
            explorer: msg.sender,
            fleetId: fleetId,
            zoneId: zoneId,
            sectorId: computedSectorId,
            targetRound: targetRound,
            deadlineRound: deadlineRound,
            lockedProbBps: lockedProbBps,
            coordHash: coordHash,
            finalized: false
        });

        fleetExploreNonce[fleetId] += 1;
        emit ChunkExploreStarted(chunkId, zoneId, msg.sender, fleetId, targetRound);
    }

    function finalizeExplore(bytes32 chunkId, bytes calldata beaconProof) external returns (bool spawned, uint256 planetId) {
        ExploreCommit storage c = commits[chunkId];
        if (c.explorer == address(0)) revert CommitNotFound(chunkId);
        if (c.finalized) revert AlreadyFinalized(chunkId);
        if (fleetState.getFleetState(c.fleetId) == IFleetState.FleetState.Derelict) {
            revert FleetIsDerelict(c.fleetId);
        }
        uint64 curRound = beacon.currentRound();
        if (curRound > c.deadlineRound) {
            revert ExploreCommitExpired(chunkId, c.deadlineRound, curRound);
        }

        c.finalized = true;
        bytes32 rand = beacon.fulfillOrGet(c.targetRound, beaconProof);

        if (address(cargoLedger) != address(0)) {
            // T1 / S-01: relay reward/refund always goes to c.explorer (never hijacked by keeper msg.sender),
            // and stays bound when exploration was paid (in whole or part) with bound FUEL.
            if (commitPaidWithBound[chunkId]) {
                cargoLedger.creditBound(c.explorer, 0, RELAY_REWARD);
            } else {
                fuel.mint(c.explorer, RELAY_REWARD);
            }
        } else {
            fuel.burn(EXPLORE_BURN);
            fuel.transfer(c.explorer, RELAY_REWARD);
        }

        uint256 sectorN = sectorPlanetCount[c.sectorId];
        uint256 probBps = uint256(c.lockedProbBps);
        spawned = (uint256(rand) % BPS_DENOM) < probBps;
        if (spawned) {
            zonePlanetCount[c.zoneId] += 1;
            sectorPlanetCount[c.sectorId] = sectorN + 1;
            uint16 resourceId = uint16((uint256(rand) % 16) + 1);
            uint256 reserves = 10_000 + (uint256(rand >> 16) % 90_000);
            uint8 maxScale = uint8((uint256(rand >> 32) % 3) + 1);
            planetId = planets.mintPlanetWithCoordHash(
                c.explorer,
                c.zoneId,
                c.sectorId,
                resourceId,
                reserves,
                maxScale,
                c.coordHash
            );
            if (commitPaidWithBound[chunkId]) {
                planets.markBoundPlanet(planetId);
            }
            if (!firstDiscoveryBonusPaid[planetId]) {
                firstDiscoveryBonusPaid[planetId] = true;
                uint256 bonus = computeFirstDiscoveryBonus();
                if (bonus > 0) {
                    if (commitPaidWithBound[chunkId] && address(cargoLedger) != address(0)) {
                        cargoLedger.creditBound(c.explorer, 0, bonus);
                        emit FirstDiscoveryBonusPaid(chunkId, planetId, c.explorer, bonus);
                    } else if (fuel.minters(address(this))) {
                        fuel.mint(c.explorer, bonus);
                        emit FirstDiscoveryBonusPaid(chunkId, planetId, c.explorer, bonus);
                    }
                }
            }
        }

        emit ChunkExploreFinalized(chunkId, c.explorer, spawned, planetId);
    }

    /// @notice S-32a1: Refunds 25 bound FUEL (retaining 30 FUEL sunk penalty) once an unfinalized explore commit expires.
    ///         Follows strict CEI: marks `commitRefunded[chunkId] = true` before crediting boundBalance.
    function claimExpiredExploreRefund(bytes32 chunkId) external returns (uint256 refunded) {
        ExploreCommit storage c = commits[chunkId];
        if (c.explorer == address(0)) revert CommitNotFound(chunkId);
        if (c.explorer != msg.sender) revert UnauthorizedExplorer();
        if (c.finalized) revert AlreadyFinalized(chunkId);
        if (commitRefunded[chunkId]) revert ExploreCommitAlreadyRefunded(chunkId);
        uint64 curRound = beacon.currentRound();
        if (curRound <= c.deadlineRound) {
            revert ExploreCommitNotExpired(chunkId, c.deadlineRound, curRound);
        }
        if (address(cargoLedger) == address(0)) revert CargoLedgerNotConfigured();

        commitRefunded[chunkId] = true;
        refunded = EXPIRED_REFUND_BOUND;
        cargoLedger.creditBound(c.explorer, 0, refunded);
        emit ExploreCommitExpiredRefunded(chunkId, c.explorer, refunded);
    }
}
