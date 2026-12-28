pragma circom 2.1.6;
include "./lib/poseidon2_bn254_t4.circom";
include "./lib/utils.circom";

// Lastmoor v2.4 - RadarEvade Circuit (Groth16 BN254 + Poseidon2)
// Public inputs (6): [coord_hash, cx, cy, cz, radius_sq, challenge_id]
template RadarEvade() {
    signal input coord_hash;
    signal input cx;
    signal input cy;
    signal input cz;
    signal input radius_sq;
    signal input challenge_id;

    signal input x;
    signal input y;
    signal input z;
    signal input salt;

    // 1. 16-bit world bounds on (x,y,z) and (cx,cy,cz)
    component bx = Num2Bits(16); bx.in <== x;
    component by = Num2Bits(16); by.in <== y;
    component bz = Num2Bits(16); bz.in <== z;
    component bcx = Num2Bits(16); bcx.in <== cx;
    component bcy = Num2Bits(16); bcy.in <== cy;
    component bcz = Num2Bits(16); bcz.in <== cz;

    // 2. Poseidon2 coordinate commitment
    component h = Poseidon2Hash4();
    h.in[0] <== x; h.in[1] <== y; h.in[2] <== z; h.in[3] <== salt;
    h.out === coord_hash;

    // 3. Squared Euclidean distance strictly greater than radius_sq
    // Max dist_sq = 3 * 65535^2 = 12,884,508,675 < 2^34
    // Enforce radius_sq in [0, 2^64 - 1] and (dist_sq - radius_sq - 1) in [0, 2^34 - 1]
    component br = Num2Bits(64);
    br.in <== radius_sq;

    signal dx; dx <== x - cx;
    signal dy; dy <== y - cy;
    signal dz; dz <== z - cz;
    signal dx2; dx2 <== dx * dx;
    signal dy2; dy2 <== dy * dy;
    signal dz2; dz2 <== dz * dz;
    signal distSq; distSq <== dx2 + dy2 + dz2;

    signal margin;
    margin <== distSq - radius_sq - 1;
    component bMargin = Num2Bits(34);
    bMargin.in <== margin;

    // 4. Context binding to challenge_id
    component nzCh = AssertNonZero();
    nzCh.in <== challenge_id;

    component ctx = Poseidon2Hash4();
    ctx.in[0] <== coord_hash;
    ctx.in[1] <== challenge_id;
    ctx.in[2] <== radius_sq;
    ctx.in[3] <== 2;
    component nzCtx = AssertNonZero();
    nzCtx.in <== ctx.out;
}

component main { public [coord_hash, cx, cy, cz, radius_sq, challenge_id] } = RadarEvade();
