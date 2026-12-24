// Lastmoor v2.1 - RadarEvade Circuit (BN254 + Poseidon2, Context-Bound, 16-bit Bounds, u128)
// Proves fleet's secret coordinates lie strictly outside squared Euclidean radius
// of an active sonar scan center, bound to `challenge_id` to prevent cross-challenge replay.

use std::hash::poseidon2_permutation;

global MAX_COORD: u32 = 65535;

fn poseidon2_hash(inputs: [Field; 4]) -> Field {
    poseidon2_permutation(inputs)[0]
}

fn abs_diff(a: u32, b: u32) -> u32 {
    if a >= b { a - b } else { b - a }
}

fn main(
    // Public inputs (6)
    coord_hash: pub Field,
    cx: pub u32,
    cy: pub u32,
    cz: pub u32,
    radius_sq: pub u64,
    challenge_id: pub u64,
    // Private inputs (4)
    x: u32,
    y: u32,
    z: u32,
    salt: Field,
) {
    assert(x <= MAX_COORD);
    assert(y <= MAX_COORD);
    assert(z <= MAX_COORD);
    assert(cx <= MAX_COORD);
    assert(cy <= MAX_COORD);
    assert(cz <= MAX_COORD);

    assert(poseidon2_hash([x as Field, y as Field, z as Field, salt]) == coord_hash);

    let dx = abs_diff(x, cx) as u128;
    let dy = abs_diff(y, cy) as u128;
    let dz = abs_diff(z, cz) as u128;
    let dist_sq: u128 = dx * dx + dy * dy + dz * dz;
    assert(dist_sq > (radius_sq as u128));

    // Context binding to challenge_id
    assert(challenge_id > 0);
    let ctx_tag = poseidon2_hash([coord_hash, challenge_id as Field, radius_sq as Field, 2]);
    assert(ctx_tag != 0);
}

#[test]
fn test_valid_evade_strictly_outside_radius() {
    let x: u32 = 32781;
    let y: u32 = 32764;
    let z: u32 = 32778;
    let salt: Field = 222222222;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    main(h, 32779, 32762, 32777, 4, 1, x, y, z, salt);
}

#[test]
fn test_far_corner_no_overflow() {
    let h = poseidon2_hash([0, 0, 0, 12345]);
    main(h, 65535, 65535, 65535, 9, 1, 0, 0, 0, 12345);
}

#[test(should_fail)]
fn test_boundary_equal_radius_sq_fails() {
    let x: u32 = 32781;
    let y: u32 = 32764;
    let z: u32 = 32778;
    let salt: Field = 222222222;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    main(h, 32779, 32762, 32777, 9, 1, x, y, z, salt);
}

#[test(should_fail)]
fn test_zero_challenge_id_fails() {
    let x: u32 = 32781;
    let y: u32 = 32764;
    let z: u32 = 32778;
    let salt: Field = 222222222;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    main(h, 32779, 32762, 32777, 4, 0, x, y, z, salt);
}
