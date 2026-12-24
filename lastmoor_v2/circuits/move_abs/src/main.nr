// Lastmoor v2.0 - MoveAbs Circuit (BN254 + Poseidon2)
// Proves unsigned absolute 3-axis displacement (abs_dx, abs_dy, abs_dz) and
// destination sector_id while hiding movement sign (+/-) on each axis.

use std::hash::poseidon2_permutation;

global MAX_SECTOR_AXIS: u64 = 65536;

fn poseidon2_hash(inputs: [Field; 4]) -> Field {
    poseidon2_permutation(inputs)[0]
}

fn abs_diff(a: u32, b: u32) -> u32 {
    if a >= b { a - b } else { b - a }
}

fn pack_sector(x: u32, y: u32, z: u32) -> u64 {
    let sx = (x >> 3) as u64;
    let sy = (y >> 3) as u64;
    let sz = (z >> 3) as u64;
    assert(sx < MAX_SECTOR_AXIS);
    assert(sy < MAX_SECTOR_AXIS);
    assert(sz < MAX_SECTOR_AXIS);
    (sx << 32) | (sy << 16) | sz
}

fn main(
    // Public inputs (6)
    old_coord_hash: pub Field,
    new_coord_hash: pub Field,
    new_sector_id: pub u64,
    abs_dx: pub u32,
    abs_dy: pub u32,
    abs_dz: pub u32,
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
    // 1. Old coordinate commitment
    assert(poseidon2_hash([x1 as Field, y1 as Field, z1 as Field, salt1]) == old_coord_hash);

    // 2. New coordinate commitment
    assert(poseidon2_hash([x2 as Field, y2 as Field, z2 as Field, salt2]) == new_coord_hash);

    // 3. Unsigned absolute displacement on each axis (hides sign)
    assert(abs_diff(x1, x2) == abs_dx);
    assert(abs_diff(y1, y2) == abs_dy);
    assert(abs_diff(z1, z2) == abs_dz);

    // 4. Forbid zero-distance no-op jumps (prevents nonce washing)
    // Cast to u64 before summing to prevent u32 overflow wrap-around
    let manhattan: u64 = (abs_dx as u64) + (abs_dy as u64) + (abs_dz as u64);
    assert(manhattan > 0);

    // 5. Destination sector binding
    assert(pack_sector(x2, y2, z2) == new_sector_id);
}

#[test]
fn test_valid_move_positive_and_negative_directions() {
    let x1: u32 = 32770;
    let y1: u32 = 32770;
    let z1: u32 = 32770;
    let salt1: Field = 111;

    // Move (+10, -5, +3) -> crosses out of Silentport sector
    let x2: u32 = 32780;
    let y2: u32 = 32765;
    let z2: u32 = 32773;
    let salt2: Field = 222;

    let h1 = poseidon2_hash([x1 as Field, y1 as Field, z1 as Field, salt1]);
    let h2 = poseidon2_hash([x2 as Field, y2 as Field, z2 as Field, salt2]);
    let sec2 = pack_sector(x2, y2, z2);

    main(h1, h2, sec2, 10, 5, 3, x1, y1, z1, salt1, x2, y2, z2, salt2);
}

#[test(should_fail)]
fn test_zero_distance_move_fails() {
    let x: u32 = 32770;
    let y: u32 = 32770;
    let z: u32 = 32770;
    let h1 = poseidon2_hash([x as Field, y as Field, z as Field, 1]);
    let h2 = poseidon2_hash([x as Field, y as Field, z as Field, 2]);
    let sec = pack_sector(x, y, z);

    main(h1, h2, sec, 0, 0, 0, x, y, z, 1, x, y, z, 2);
}

#[test(should_fail)]
fn test_wrong_abs_delta_fails() {
    let x1: u32 = 32770;
    let y1: u32 = 32770;
    let z1: u32 = 32770;
    let x2: u32 = 32775;
    let y2: u32 = 32770;
    let z2: u32 = 32770;
    let h1 = poseidon2_hash([x1 as Field, y1 as Field, z1 as Field, 1]);
    let h2 = poseidon2_hash([x2 as Field, y2 as Field, z2 as Field, 2]);
    let sec2 = pack_sector(x2, y2, z2);

    main(h1, h2, sec2, 4, 0, 0, x1, y1, z1, 1, x2, y2, z2, 2);
}

#[test(should_fail)]
fn test_wrong_target_sector_fails() {
    let x1: u32 = 32770;
    let y1: u32 = 32770;
    let z1: u32 = 32770;
    let x2: u32 = 32780;
    let y2: u32 = 32770;
    let z2: u32 = 32770;
    let h1 = poseidon2_hash([x1 as Field, y1 as Field, z1 as Field, 1]);
    let h2 = poseidon2_hash([x2 as Field, y2 as Field, z2 as Field, 2]);
    let wrong_sec = pack_sector(x1, y1, z1);

    main(h1, h2, wrong_sec, 10, 0, 0, x1, y1, z1, 1, x2, y2, z2, 2);
}
