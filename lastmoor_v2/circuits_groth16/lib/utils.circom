pragma circom 2.1.6;

template Num2Bits(n) {
    signal input in;
    signal output out[n];
    var lc1 = 0;
    var e2 = 1;
    for (var i = 0; i < n; i++) {
        out[i] <-- (in >> i) & 1;
        out[i] * (out[i] - 1) === 0;
        lc1 += out[i] * e2;
        e2 = e2 + e2;
    }
    lc1 === in;
}

template AssertNonZero() {
    signal input in;
    signal inv;
    inv <-- in != 0 ? 1 / in : 0;
    in * inv === 1;
}

// Range checks a, b in [0, 65535] assumed by caller; proves out == |a - b| in [0, 65535]
template AbsDiff16() {
    signal input a;
    signal input b;
    signal output out;

    signal isGe;
    isGe <-- a >= b ? 1 : 0;
    isGe * (isGe - 1) === 0;

    // If isGe == 1: out = a - b; else out = b - a
    // out = (2 * isGe - 1) * (a - b)
    signal diff;
    diff <== a - b;
    signal sgn;
    sgn <== 2 * isGe - 1;
    out <== sgn * diff;

    // Enforce out in [0, 65535] so wrong isGe (which yields p - |a-b|) cannot pass!
    component rc = Num2Bits(16);
    rc.in <== out;
}

// Extracts 13-bit sector coordinate (x >> 3) from a 16-bit coordinate x in [0, 65535]
template Coord16ToSectorCoord() {
    signal input coord;
    signal output sectorCoord;

    component bits = Num2Bits(16);
    bits.in <== coord;

    var acc = 0;
    var e2 = 1;
    for (var i = 3; i < 16; i++) {
        acc += bits.out[i] * e2;
        e2 = e2 + e2;
    }
    sectorCoord <== acc;
}
