pragma circom 2.1.6;
include "./lib/poseidon2_bn254_t4.circom";
include "./lib/utils.circom";

// Lastmoor v2.4 - MoveAbs Circuit (Groth16 BN254 + Poseidon2)
// Public inputs (8): [old_coord_hash, new_coord_hash, new_sector_id, abs_dx, abs_dy, abs_dz, fleet_id, move_nonce]
template MoveAbs() {
    signal input old_coord_hash;
    signal input new_coord_hash;
    signal input new_sector_id;
    signal input abs_dx;
    signal input abs_dy;
    signal input abs_dz;
    signal input fleet_id;
    signal input move_nonce;

    signal input x1;
    signal input y1;
    signal input z1;
    signal input salt1;
    signal input x2;
    signal input y2;
    signal input z2;
    signal input salt2;

    // 1. 16-bit bounds on fromCoord (x1, y1, z1) & toCoord (x2, y2, z2) + sector extraction
    component b_x1 = Num2Bits(16); b_x1.in <== x1;
    component b_y1 = Num2Bits(16); b_y1.in <== y1;
    component b_z1 = Num2Bits(16); b_z1.in <== z1;

    component sx2 = Coord16ToSectorCoord(); sx2.coord <== x2;
    component sy2 = Coord16ToSectorCoord(); sy2.coord <== y2;
    component sz2 = Coord16ToSectorCoord(); sz2.coord <== z2;

    // 2. Poseidon2 commitments for old & new coordinates
    component h1 = Poseidon2Hash4();
    h1.in[0] <== x1; h1.in[1] <== y1; h1.in[2] <== z1; h1.in[3] <== salt1;
    h1.out === old_coord_hash;

    component h2 = Poseidon2Hash4();
    h2.in[0] <== x2; h2.in[1] <== y2; h2.in[2] <== z2; h2.in[3] <== salt2;
    h2.out === new_coord_hash;

    // 3. Unsigned absolute 3-axis displacement
    component dx = AbsDiff16(); dx.a <== x1; dx.b <== x2; dx.out === abs_dx;
    component dy = AbsDiff16(); dy.a <== y1; dy.b <== y2; dy.out === abs_dy;
    component dz = AbsDiff16(); dz.a <== z1; dz.b <== z2; dz.out === abs_dz;

    // 4. Non-zero Manhattan distance
    component nzDist = AssertNonZero();
    nzDist.in <== abs_dx + abs_dy + abs_dz;

    // 5. Destination sector match
    signal packedSector;
    packedSector <== sx2.sectorCoord * 4294967296 + sy2.sectorCoord * 65536 + sz2.sectorCoord;
    packedSector === new_sector_id;

    // 6. Context binding to (fleet_id, move_nonce)
    component nzFleet = AssertNonZero();
    nzFleet.in <== fleet_id;

    component ctx = Poseidon2Hash4();
    ctx.in[0] <== old_coord_hash;
    ctx.in[1] <== new_coord_hash;
    ctx.in[2] <== fleet_id;
    ctx.in[3] <== move_nonce;
    component nzCtx = AssertNonZero();
    nzCtx.in <== ctx.out;
}

component main { public [old_coord_hash, new_coord_hash, new_sector_id, abs_dx, abs_dy, abs_dz, fleet_id, move_nonce] } = MoveAbs();
