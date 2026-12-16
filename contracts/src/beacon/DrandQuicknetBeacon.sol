// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IRandomnessBeacon} from "../interfaces/IRandomnessBeacon.sol";

/// @title DrandQuicknetBeacon
/// @notice Lazy-relay drand Quicknet (BLS12-381) randomness beacon (T-001).
///         Uses EIP-2537 BLS12_PAIRING_CHECK precompile (0x0f) with a strict gas cap
///         so invalid BLS proofs cannot drain forwarded gas.
contract DrandQuicknetBeacon is IRandomnessBeacon {
    uint64 public constant QUICKNET_GENESIS = 1692803367;
    uint64 public constant QUICKNET_PERIOD = 3;
    address public constant BLS12_PAIRING_PRECOMPILE = address(0x0f);
    uint256 public constant PAIRING_GAS_CAP = 260_000;

    mapping(uint64 => bytes32) public drandRounds;
    bytes public quicknetPubKeyG2;

    constructor(bytes memory _quicknetPubKeyG2) {
        quicknetPubKeyG2 = _quicknetPubKeyG2;
    }

    function currentRound() public view override returns (uint64) {
        if (block.timestamp < QUICKNET_GENESIS) return 0;
        return uint64((block.timestamp - QUICKNET_GENESIS) / QUICKNET_PERIOD) + 1;
    }

    function targetRoundAfter(uint64 delayRounds) external view override returns (uint64) {
        return currentRound() + delayRounds;
    }

    function getRandomness(uint64 round) external view override returns (bytes32 randomness, bool fulfilled) {
        randomness = drandRounds[round];
        fulfilled = randomness != bytes32(0);
    }

    function fulfillOrGet(uint64 round, bytes calldata proof) external override returns (bytes32 randomness) {
        bytes32 cached = drandRounds[round];
        if (cached != bytes32(0)) {
            return cached;
        }
        if (round > currentRound()) {
            revert RoundInFuture(round);
        }
        if (proof.length != 256 || quicknetPubKeyG2.length != 256) {
            revert InvalidBeaconProof(round);
        }

        bytes memory pairingInput = abi.encodePacked(proof[:128], quicknetPubKeyG2, proof[128:256], quicknetPubKeyG2);

        uint256 gasBefore = gasleft();
        (bool ok, bytes memory ret) = BLS12_PAIRING_PRECOMPILE.staticcall{gas: PAIRING_GAS_CAP}(pairingInput);
        uint256 gasUsed = gasBefore - gasleft();
        if (gasUsed >= PAIRING_GAS_CAP - 2_000 && !ok) {
            revert BeaconVerificationGasExceeded(round);
        }
        if (!ok || ret.length != 32 || abi.decode(ret, (uint256)) != 1) {
            revert InvalidBeaconProof(round);
        }

        randomness = keccak256(proof[:128]);
        if (randomness == bytes32(0)) {
            randomness = bytes32(uint256(1));
        }
        drandRounds[round] = randomness;
        emit RoundFulfilled(round, randomness, msg.sender);
    }
}
