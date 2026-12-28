pragma circom 2.1.6;
include "./lib/poseidon2_bn254_t4.circom";
include "./lib/utils.circom";

// Lastmoor v2.4 - Spawn Circuit (Groth16 BN254 + Poseidon2)
// Public inputs (4): [coord_hash, main_sector_id, player, chain_id]
template Spawn() {
    signal input coord_hash;
    signal input main_sector_id;
    signal input player;
    signal input chain_id;

    signal input x;
    signal input y;
    signal input z;
    signal input salt;

    // 1. 16-bit world bounds + sector extraction (x, y, z in [0, 65535])
    component sx = Coord16ToSectorCoord();
    component sy = Coord16ToSectorCoord();
    component sz = Coord16ToSectorCoord();
    sx.coord <== x;
    sy.coord <== y;
    sz.coord <== z;

    // 2. Non-zero salt, player, chain_id
    component nzSalt = AssertNonZero();
    nzSalt.in <== salt;
    component nzPlayer = AssertNonZero();
    nzPlayer.in <== player;
    component nzChain = AssertNonZero();
    nzChain.in <== chain_id;

    // 3. Poseidon2 coordinate commitment
    component h = Poseidon2Hash4();
    h.in[0] <== x;
    h.in[1] <== y;
    h.in[2] <== z;
    h.in[3] <== salt;
    h.out === coord_hash;

    // 4. Verify coordinates lie inside Silentport's 8^3 main_sector_id
    signal packedSector;
    packedSector <== sx.sectorCoord * 4294967296 + sy.sectorCoord * 65536 + sz.sectorCoord;
    packedSector === main_sector_id;

    // 5. Context binding to (player, chain_id)
    component ctx = Poseidon2Hash4();
    ctx.in[0] <== coord_hash;
    ctx.in[1] <== player;
    ctx.in[2] <== chain_id;
    ctx.in[3] <== 1;
    component nzCtx = AssertNonZero();
    nzCtx.in <== ctx.out;
}

component main { public [coord_hash, main_sector_id, player, chain_id] } = Spawn();
