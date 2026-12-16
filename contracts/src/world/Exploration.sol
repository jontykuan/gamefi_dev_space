// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IRandomnessBeacon} from "../interfaces/IRandomnessBeacon.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {SpawnMath} from "../libraries/SpawnMath.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {PlanetNFT} from "./PlanetNFT.sol";

/// @title Exploration
/// @notice Two-step exposed exploration & lottery planet generation (T-201).
///         Step 1: `exploreChunk` verifies coordinate hash + chunk bounds, moves fleet to IdleExposed,
///                 takes 55 $FUEL, locks target IRandomnessBeacon round.
///         Step 2: `finalizeExplore` is permissionless; pays 10 $FUEL to caller, burns 45 $FUEL,
///                 runs SpawnMath, mints PlanetNFT to original `explorer`.
contract Exploration {
    uint256 public constant EXPLORE_COST = 55e18;
    uint256 public constant RELAY_REWARD = 10e18;
    uint256 public constant EXPLORE_BURN = 45e18;

    IRandomnessBeacon public immutable beacon;
    IFleetState public immutable fleetState;
    FuelToken public immutable fuel;
    PlanetNFT public immutable planets;

    struct ExploreCommit {
        address explorer;
        uint256 fleetId;
        uint32 zoneId;
        uint64 targetRound;
        bool finalized;
    }

    mapping(bytes32 => ExploreCommit) public commits;
    mapping(uint32 => uint256) public zonePlanetCount;

    error ChunkAlreadyExplored(bytes32 chunkId);
    error CommitNotFound(bytes32 chunkId);
    error AlreadyFinalized(bytes32 chunkId);
    error InvalidCoordHash();
    error UnauthorizedExplorer();

    event ChunkExploreStarted(bytes32 indexed chunkId, address indexed explorer, uint256 indexed fleetId, uint64 targetRound);
    event ChunkExploreFinalized(bytes32 indexed chunkId, address indexed explorer, bool spawned, uint256 planetId);

    constructor(address _beacon, address _fleetState, address _fuel, address _planets) {
        beacon = IRandomnessBeacon(_beacon);
        fleetState = IFleetState(_fleetState);
        fuel = FuelToken(_fuel);
        planets = PlanetNFT(_planets);
    }

    function exploreChunk(
        uint256 fleetId,
        bytes32 chunkId,
        uint32 zoneId,
        int32 x,
        int32 y,
        int32 z,
        bytes32 salt
    ) external {
        if (commits[chunkId].explorer != address(0)) revert ChunkAlreadyExplored(chunkId);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedExplorer();
        if (keccak256(abi.encodePacked(x, y, z, salt)) != info.coordHash) {
            revert InvalidCoordHash();
        }

        // Transition fleet to IdleExposed if currently Stealth or InTransit
        if (info.state != IFleetState.FleetState.IdleExposed) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        }
        fleetState.touchAction(fleetId);

        // Lock 55 $FUEL in this contract (10 paid to finalizer, 45 burned)
        fuel.transferFrom(msg.sender, address(this), EXPLORE_COST);

        uint64 targetRound = beacon.targetRoundAfter(1);
        commits[chunkId] = ExploreCommit({
            explorer: msg.sender,
            fleetId: fleetId,
            zoneId: zoneId,
            targetRound: targetRound,
            finalized: false
        });

        emit ChunkExploreStarted(chunkId, msg.sender, fleetId, targetRound);
    }

    /// @notice Permissionless finalization: third party can call, receives 10 $FUEL,
    ///         45 $FUEL is burned, and any spawned Planet NFT goes to `explorer`.
    function finalizeExplore(bytes32 chunkId, bytes calldata beaconProof) external returns (bool spawned, uint256 planetId) {
        ExploreCommit storage c = commits[chunkId];
        if (c.explorer == address(0)) revert CommitNotFound(chunkId);
        if (c.finalized) revert AlreadyFinalized(chunkId);

        c.finalized = true;
        bytes32 rand = beacon.fulfillOrGet(c.targetRound, beaconProof);

        // Burn 45 $FUEL, reward 10 $FUEL to caller
        fuel.burn(EXPLORE_BURN);
        fuel.transfer(msg.sender, RELAY_REWARD);

        uint256 n = zonePlanetCount[c.zoneId];
        spawned = SpawnMath.shouldSpawnPlanet(rand, n);
        if (spawned) {
            zonePlanetCount[c.zoneId] = n + 1;
            uint16 resourceId = uint16((uint256(rand) % 16) + 1);
            uint256 reserves = 10_000 + (uint256(rand >> 16) % 90_000);
            uint8 maxScale = uint8((uint256(rand >> 32) % 3) + 1);
            planetId = planets.mintPlanet(c.explorer, c.zoneId, resourceId, reserves, maxScale);
        }

        emit ChunkExploreFinalized(chunkId, c.explorer, spawned, planetId);
    }
}
