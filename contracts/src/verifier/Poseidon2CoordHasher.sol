// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ICoordHasher} from "../interfaces/ICoordHasher.sol";
import {Field} from "@poseidon2/bn254/solidity/Field.sol";
import {LibPoseidon2} from "@poseidon2/bn254/solidity/LibPoseidon2.sol";

/// @title Poseidon2CoordHasher
/// @notice On-chain BN254 Poseidon2 (t=4) coordinate commitment hasher (T-002 / T-201).
///         Uses `LibPoseidon2.load()` Barretenberg/Noir constants and matches
///         Noir `std::hash::poseidon2_permutation([x_off, y_off, z_off, salt])[0]`
///         using 2^31 (2147483648) offset coordinate encoding.
contract Poseidon2CoordHasher is ICoordHasher {
    using Field for Field.Type;

    int64 public constant OFFSET_2_31 = 2147483648;
    uint256 private constant ROUNDS_F = 8;
    uint256 private constant ROUNDS_P = 56;

    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure override returns (bytes32) {
        uint256 ux = uint256(uint64(int64(x) + OFFSET_2_31));
        uint256 uy = uint256(uint64(int64(y) + OFFSET_2_31));
        uint256 uz = uint256(uint64(int64(z) + OFFSET_2_31));
        uint256 usalt = uint256(salt) % Field.PRIME;

        Field.Type[4] memory state = [
            Field.toFieldUnchecked(ux),
            Field.toFieldUnchecked(uy),
            Field.toFieldUnchecked(uz),
            Field.toFieldUnchecked(usalt)
        ];

        LibPoseidon2.Constants memory c = LibPoseidon2.load();
        Field.Type[4] memory out = _permutation(state, c.internal_matrix_diagonal, c.round_constant);
        return Field.toBytes32(out[0]);
    }

    function _permutation(
        Field.Type[4] memory state,
        Field.Type[4] memory diag,
        Field.Type[4][64] memory rc
    ) private pure returns (Field.Type[4] memory) {
        _matMul4x4(state);

        uint256 rfFirst = ROUNDS_F / 2;
        for (uint256 r = 0; r < rfFirst; ++r) {
            _addRC(state, rc, r);
            _sbox4(state);
            _matMul4x4(state);
        }

        uint256 pEnd = rfFirst + ROUNDS_P;
        for (uint256 r = rfFirst; r < pEnd; ++r) {
            state[0] = state[0].add(rc[r][0]);
            state[0] = _sbox1(state[0]);
            _internalMatMul(state, diag);
        }

        uint256 total = ROUNDS_F + ROUNDS_P;
        for (uint256 r = pEnd; r < total; ++r) {
            _addRC(state, rc, r);
            _sbox4(state);
            _matMul4x4(state);
        }

        return state;
    }

    function _sbox1(Field.Type x) private pure returns (Field.Type) {
        Field.Type x2 = x.mul(x);
        Field.Type x4 = x2.mul(x2);
        return x4.mul(x);
    }

    function _sbox4(Field.Type[4] memory s) private pure {
        s[0] = _sbox1(s[0]);
        s[1] = _sbox1(s[1]);
        s[2] = _sbox1(s[2]);
        s[3] = _sbox1(s[3]);
    }

    function _addRC(Field.Type[4] memory s, Field.Type[4][64] memory rc, uint256 r) private pure {
        s[0] = s[0].add(rc[r][0]);
        s[1] = s[1].add(rc[r][1]);
        s[2] = s[2].add(rc[r][2]);
        s[3] = s[3].add(rc[r][3]);
    }

    function _matMul4x4(Field.Type[4] memory s) private pure {
        Field.Type t0 = s[0].add(s[1]);
        Field.Type t1 = s[2].add(s[3]);
        Field.Type t2 = s[1].add(s[1]).add(t1);
        Field.Type t3 = s[3].add(s[3]).add(t0);
        Field.Type t4 = t1.add(t1).add(t1).add(t1).add(t3);
        Field.Type t5 = t0.add(t0).add(t0).add(t0).add(t2);
        Field.Type t6 = t3.add(t5);
        Field.Type t7 = t2.add(t4);
        s[0] = t6;
        s[1] = t5;
        s[2] = t7;
        s[3] = t4;
    }

    function _internalMatMul(Field.Type[4] memory s, Field.Type[4] memory d) private pure {
        Field.Type sum = s[0].add(s[1]).add(s[2]).add(s[3]);
        s[0] = s[0].mul(d[0]).add(sum);
        s[1] = s[1].mul(d[1]).add(sum);
        s[2] = s[2].mul(d[2]).add(sum);
        s[3] = s[3].mul(d[3]).add(sum);
    }
}
