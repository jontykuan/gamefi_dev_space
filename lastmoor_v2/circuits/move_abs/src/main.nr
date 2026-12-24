// Lastmoor v2.1 - MoveAbs Circuit (BN254 + Poseidon2, Context-Bound, 16-bit Bounds)
// Proves unsigned absolute 3-axis displacement (abs_dx, abs_dy, abs_dz) and
// destination sector_id while hiding movement sign (+/-), bound to (fleet_id, move_nonce).

use std::hash::poseidon2_permutation;

global MAX_COORD: u32 = 65535;

fn poseidon2_hash(inputs: [Field; 4]) -> Field {
    poseidon2_permutation(inputs)[0]
}

fn abs_diff(a: u32, b: u32) -> u32 {
    if a >= b { a - b } else { b - a }
}

fn pack_sector(x: u32, y: u32, z: u32) -> u64 {
    assert(x <= MAX_COORD);
    assert(y <= MAX_COORD);
    assert(z <= MAX_COORD);
    let sx = (x >> 3) as u64;
    let sy = (y >> 3) as u64;
    let sz = (z >> 3) as u64;
    (sx << 32) | (sy << 16) | sz
}

fn main(
    // Public inputs (8)
    old_coord_hash: pub Field,
    new_coord_hash: pub Field,
    new_sector_id: pub u64,
    abs_dx: pub u32,
    abs_dy: pub u32,
    abs_dz: pub u32,
    fleet_id: pub u64,
    move_nonce: pub u32,
    // Private inputs (8)
    x1: u32,
    y1: u32,
    z1: u32,
    salt1: Field,
    x2: u32,
    y2: u32,
    z2: u32,
    salt2: Field,
) {
    assert(x1 <= MAX_COORD);
    assert(y1 <= MAX_COORD);
    assert(z1 <= MAX_COORD);
    assert(x2 <= MAX_COORD);
    assert(y2 <= MAX_COORD);
    assert(z2 <= MAX_COORD);

    assert(poseidon2_hash([x1 as Field, y1 as Field, z1 as Field, salt1]) == old_coord_hash);
    assert(poseidon2_hash([x2 as Field, y2 as Field, z2 as Field, salt2]) == new_coord_hash);

    assert(abs_diff(x1, x2) == abs_dx);
    assert(abs_diff(y1, y2) == abs_dy);
    assert(abs_diff(z1, z2) == abs_dz);

    let manhattan: u64 = (abs_dx as u64) + (abs_dy as u64) + (abs_dz as u64);
    assert(manhattan > 0);

    assert(pack_sector(x2, y2, z2) == new_sector_id);

    // Context binding to (fleet_id, move_nonce)
    assert(fleet_id > 0);
    let ctx_tag = poseidon2_hash([old_coord_hash, new_coord_hash, fleet_id as Field, move_nonce as Field]);
    assert(ctx_tag != 0);
}

#[test]
fn test_valid_move_context_bound() {
    let x1: u32 = 32771;
    let y1: u32 = 32769;
    let z1: u32 = 32775;
    let salt1: Field = 987654321;
    let x2: u32 = 32781;
    let y2: u32 = 32764;
    let z2: u32 = 32778;
    let salt2: Field = 222222222;

    let h1 = poseidon2_hash([x1 as Field, y1 as Field, z1 as Field, salt1]);
    let h2 = poseidon2_hash([x2 as Field, y2 as Field, z2 as Field, salt2]);
    let sec2 = pack_sector(x2, y2, z2);
    main(h1, h2, sec2, 10, 5, 3, 1, 0, x1, y1, z1, salt1, x2, y2, z2, salt2);
}

#[test]
fn test_move_from_tow_salt_zero_succeeds() {
    let x1: u32 = 32768;
    let y1: u32 = 32768;
    let z1: u32 = 32768;
    let x2: u32 = 32780;
    let y2: u32 = 32768;
    let z2: u32 = 32768;
    let h1 = poseidon2_hash([x1 as Field, y1 as Field, z1 as Field, 0]);
    let h2 = poseidon2_hash([x2 as Field, y2 as Field, z2 as Field, 777777]);
    let sec2 = pack_sector(x2, y2, z2);
    main(h1, h2, sec2, 12, 0, 0, 1, 1, x1, y1, z1, 0, x2, y2, z2, 777777);
}

#[test(should_fail)]
fn test_zero_distance_move_fails() {
    let x: u32 = 32770;
    let h1 = poseidon2_hash([x as Field, x as Field, x as Field, 1]);
    let h2 = poseidon2_hash([x as Field, x as Field, x as Field, 2]);
    let sec = pack_sector(x, x, x);
    main(h1, h2, sec, 0, 0, 0, 1, 0, x, x, x, 1, x, x, x, 2);
}

#[test(should_fail)]
fn test_coord_overflow_fails() {
    let x1: u32 = 32770;
    let x2: u32 = 70000;
    let h1 = poseidon2_hash([x1 as Field, x1 as Field, x1 as Field, 1]);
    let h2 = poseidon2_hash([x2 as Field, x1 as Field, x1 as Field, 2]);
    main(h1, h2, 0, 37230, 0, 0, 1, 0, x1, x1, x1, 1, x2, x1, x1, 2);
}

#[test(should_fail)]
fn test_zero_fleet_id_fails() {
    let x1: u32 = 32770;
    let x2: u32 = 32775;
    let h1 = poseidon2_hash([x1 as Field, x1 as Field, x1 as Field, 1]);
    let h2 = poseidon2_hash([x2 as Field, x1 as Field, x1 as Field, 2]);
    let sec2 = pack_sector(x2, x1, x1);
    main(h1, h2, sec2, 5, 0, 0, 0, 0, x1, x1, x1, 1, x2, x1, x1, 2);
}
