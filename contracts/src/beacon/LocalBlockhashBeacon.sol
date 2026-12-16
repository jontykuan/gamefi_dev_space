// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IRandomnessBeacon} from "../interfaces/IRandomnessBeacon.sol";

/// @title LocalBlockhashBeacon
/// @notice PoA / Anvil fallback implementation of IRandomnessBeacon using blockhash (T-001 / T-401).
contract LocalBlockhashBeacon is IRandomnessBeacon {
    uint64 public immutable genesisTimestamp;
    uint64 public constant PERIOD = 3;

    mapping(uint64 => bytes32) public rounds;

    constructor() {
        genesisTimestamp = uint64(block.timestamp);
    }

    function currentRound() public view override returns (uint64) {
        if (block.timestamp < genesisTimestamp) return 1;
        return uint64((block.timestamp - genesisTimestamp) / PERIOD) + 1;
    }

    function targetRoundAfter(uint64 delayRounds) external view override returns (uint64) {
        return currentRound() + delayRounds;
    }

    function getRandomness(uint64 round) external view override returns (bytes32 randomness, bool fulfilled) {
        randomness = rounds[round];
        fulfilled = randomness != bytes32(0);
    }

    function fulfillOrGet(uint64 round, bytes calldata) external override returns (bytes32 randomness) {
        bytes32 cached = rounds[round];
        if (cached != bytes32(0)) return cached;
        if (round > currentRound()) revert RoundInFuture(round);

        bytes32 bh = blockhash(block.number > 0 ? block.number - 1 : 0);
        randomness = keccak256(abi.encodePacked(bh, round, block.prevrandao));
        if (randomness == bytes32(0)) randomness = bytes32(uint256(1));

        rounds[round] = randomness;
        emit RoundFulfilled(round, randomness, msg.sender);
    }
}
