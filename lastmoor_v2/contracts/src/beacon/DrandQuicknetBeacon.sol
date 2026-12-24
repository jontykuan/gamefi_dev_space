// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IRandomnessBeacon} from "../interfaces/IRandomnessBeacon.sol";

/// @title DrandQuicknetBeacon
/// @notice Lazy-relay drand Quicknet (BLS12-381) randomness beacon (T-001).
///         - Defaults to authentic Quicknet G2 public key (or explicit 256-byte non-zero key)
///         - Computes RFC 9380 hash_to_curve(sha256(round)) + EIP-2537 pairing inside a unified
///           gas-capped self-call (`VERIFY_GAS_CAP`) so invalid proofs cannot drain forwarded gas
///         - Derives `randomness = sha256(compressed_48_byte_G1_signature)` matching drand Quicknet standard.
contract DrandQuicknetBeacon is IRandomnessBeacon {
    uint64 public constant QUICKNET_GENESIS = 1692803367;
    uint64 public constant QUICKNET_PERIOD = 3;

    address public constant BLS12_G1ADD_PRECOMPILE = address(0x0b);
    address public constant BLS12_PAIRING_PRECOMPILE = address(0x0f);
    address public constant BLS12_MAP_FP_TO_G1_PRECOMPILE = address(0x10);

    /// @notice Unified gas cap covering BOTH hash_to_curve(round) and pairing check.
    uint256 public constant VERIFY_GAS_CAP = 260_000;

    // BLS12-381 base field modulus p (381-bit)
    uint256 internal constant BLS_P_HI = 0x1a0111ea397fe69a4b1ba7b6434bacd7;
    uint256 internal constant BLS_P_LO = 0x64774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaab;

    // (P - 1) / 2 for BLS12-381 G1 compression lexicographical sort flag
    uint256 internal constant HALF_P_HI = 0x0d0088f51cbff34d258dd3db21a5d66b;
    uint256 internal constant HALF_P_LO = 0xb23ba5c279c2895fb39869507b587b120f55ffff58a9ffffdcff7fffffffd555;

    bytes public constant DST = "BLS_SIG_BLS12381G1_XMD:SHA-256_SSWU_RO_NUL_";

    // Authentic drand Quicknet G2 public key (256-byte EIP-2537 uncompressed format)
    bytes public constant QUICKNET_DEFAULT_PUBKEY_G2 =
        hex"000000000000000000000000000000000d1fec758c921cc22b0e17e63aaf4bcb5ed66304de9cf809bd274ca73bab4af5a6e9c76a4bc09e76eae8991ef5ece45a"
        hex"0000000000000000000000000000000003cf0f2896adee7eb8b5f01fcad3912212c437e0073e911fb90022d3e760183c8c4b450b6a0a6c3ac6a5776a2d106451"
        hex"000000000000000000000000000000000e5db2b6bfbb01c867749cadffca88b36c24f3012ba09fc4d3022c5c37dce0f977d3adb5d183c7477c442b1f04515273"
        hex"0000000000000000000000000000000001a714f2edb74119a2f2b0d5a7c75ba902d163700a61bc224ededd8e63aef7be1aaf8e93d7a9718b047ccddb3eb5d68b";

    // Negated BLS12-381 G2 generator in EIP-2537 uncompressed 256-byte format
    bytes public constant NEG_G2_GEN =
        hex"00000000000000000000000000000000024aa2b2f08f0a91260805272dc51051c6e47ad4fa403b02b4510b647ae3d1770bac0326a805bbefd48056c8c121bdb8"
        hex"0000000000000000000000000000000013e02b6052719f607dacd3a088274f65596bd0d09920b61ab5da61bbdc7f5049334cf11213945d57e5ac7d055d042b7e"
        hex"000000000000000000000000000000000d1b3cc2c7027888be51d9ef691d77bcb679afda66c73f17f9ee3837a55024f78c71363275a75d75d86bab79f74782aa"
        hex"0000000000000000000000000000000013fa4d4a0ad8b1ce186ed5061789213d993923066dddaf1040bc3ff59f825c78df74f2d75467e25e0f55f8a00fa030ed";

    mapping(uint64 => bytes32) public drandRounds;
    bytes public quicknetPubKeyG2;

    error InvalidQuicknetPubKey();

    constructor(bytes memory _quicknetPubKeyG2) {
        if (_quicknetPubKeyG2.length == 0) {
            quicknetPubKeyG2 = QUICKNET_DEFAULT_PUBKEY_G2;
        } else {
            if (_quicknetPubKeyG2.length != 256) revert InvalidQuicknetPubKey();
            quicknetPubKeyG2 = _quicknetPubKeyG2;
        }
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

    /// @notice Compresses a 128-byte EIP-2537 G1 point (64-byte x || 64-byte y) into standard 48-byte BLS12-381 compressed G1.
    function compressG1(bytes calldata g1Uncompressed) public pure returns (bytes memory compressed) {
        require(g1Uncompressed.length == 128, "invalid G1 len");
        // x is in bytes [16..64), y is in bytes [80..128)
        compressed = new bytes(48);
        for (uint256 i = 0; i < 48; ++i) {
            compressed[i] = g1Uncompressed[16 + i];
        }
        uint256 yHi = uint256(bytes32(g1Uncompressed[64:96]));
        uint256 yLo = uint256(bytes32(g1Uncompressed[96:128]));
        bool yLarger = (yHi > HALF_P_HI) || (yHi == HALF_P_HI && yLo > HALF_P_LO);

        uint8 flags = 0x80; // compressed bit
        if (yLarger) {
            flags |= 0x20; // lexicographically larger y bit
        }
        compressed[0] = bytes1(uint8(compressed[0]) | flags);
    }

    /// @notice Gas-capped internal verification helper (hash_to_curve + pairing both inside VERIFY_GAS_CAP).
    function verifyRoundWithCap(uint64 round, bytes calldata proof) external view returns (bool) {
        bytes memory msgG1 = hashRoundToG1(round);
        bytes memory pairingInput = abi.encodePacked(proof, NEG_G2_GEN, msgG1, quicknetPubKeyG2);
        (bool ok, bytes memory ret) = BLS12_PAIRING_PRECOMPILE.staticcall(pairingInput);
        return ok && ret.length == 32 && abi.decode(ret, (uint256)) == 1;
    }

    /// @notice RFC 9380 hash_to_curve(sha256(uint64_be(round))) -> 128-byte EIP-2537 G1 point.
    function hashRoundToG1(uint64 round) public view returns (bytes memory g1Point) {
        bytes32 msgDigest = sha256(abi.encodePacked(round));
        (bytes memory fp0, bytes memory fp1) = _hashToField2(abi.encodePacked(msgDigest));

        (bool ok0, bytes memory q0) = BLS12_MAP_FP_TO_G1_PRECOMPILE.staticcall(fp0);
        (bool ok1, bytes memory q1) = BLS12_MAP_FP_TO_G1_PRECOMPILE.staticcall(fp1);
        if (!ok0 || !ok1 || q0.length != 128 || q1.length != 128) {
            revert InvalidBeaconProof(round);
        }

        (bool okAdd, bytes memory sumG1) = BLS12_G1ADD_PRECOMPILE.staticcall(abi.encodePacked(q0, q1));
        if (!okAdd || sumG1.length != 128) {
            revert InvalidBeaconProof(round);
        }
        return sumG1;
    }

    /// @notice Lazy Relay: `proof` is the 128-byte EIP-2537 uncompressed G1 signature for `round`.
    function fulfillOrGet(uint64 round, bytes calldata proof) external override returns (bytes32 randomness) {
        bytes32 cached = drandRounds[round];
        if (cached != bytes32(0)) {
            return cached;
        }
        if (round > currentRound()) {
            revert RoundInFuture(round);
        }
        if (proof.length != 128) {
            revert InvalidBeaconProof(round);
        }

        // Wrap BOTH hash_to_curve and pairing inside VERIFY_GAS_CAP so invalid proofs cannot drain gas
        uint256 gasBefore = gasleft();
        bool valid;
        try this.verifyRoundWithCap{gas: VERIFY_GAS_CAP}(round, proof) returns (bool res) {
            valid = res;
        } catch {
            uint256 used = gasBefore - gasleft();
            if (used >= VERIFY_GAS_CAP - 5_000) {
                revert BeaconVerificationGasExceeded(round);
            }
            revert InvalidBeaconProof(round);
        }
        if (!valid) {
            revert InvalidBeaconProof(round);
        }

        // Standard drand Quicknet randomness = sha256(compressed_48_byte_signature)
        randomness = sha256(compressG1(proof));
        if (randomness == bytes32(0)) {
            randomness = bytes32(uint256(1));
        }
        drandRounds[round] = randomness;
        emit RoundFulfilled(round, randomness, msg.sender);
    }

    function _hashToField2(bytes memory msgBytes) internal view returns (bytes memory fp0, bytes memory fp1) {
        bytes memory dstPrime = abi.encodePacked(DST, uint8(DST.length));
        bytes memory msgPrime = abi.encodePacked(new bytes(64), msgBytes, uint16(128), uint8(0), dstPrime);
        bytes32 b0 = sha256(msgPrime);
        bytes32 b1 = sha256(abi.encodePacked(b0, uint8(1), dstPrime));
        bytes32 b2 = sha256(abi.encodePacked(b0 ^ b1, uint8(2), dstPrime));
        bytes32 b3 = sha256(abi.encodePacked(b0 ^ b2, uint8(3), dstPrime));
        bytes32 b4 = sha256(abi.encodePacked(b0 ^ b3, uint8(4), dstPrime));

        fp0 = _modP64(abi.encodePacked(b1, b2));
        fp1 = _modP64(abi.encodePacked(b3, b4));
    }

    function _modP64(bytes memory val64) internal view returns (bytes memory out64) {
        bytes memory pBytes = abi.encodePacked(uint128(0), uint128(BLS_P_HI), BLS_P_LO);
        bytes memory input = abi.encodePacked(uint256(64), uint256(1), uint256(64), val64, uint8(1), pBytes);
        out64 = new bytes(64);
        assembly {
            let success := staticcall(gas(), 0x05, add(input, 32), mload(input), add(out64, 32), 64)
            if iszero(success) { revert(0, 0) }
        }
    }
}
