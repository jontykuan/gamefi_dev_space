// Lastmoor v2.0 - RadarEvade Circuit (BN254 + Poseidon2)
// Proves that a fleet's secret coordinates lie strictly outside the squared
// Euclidean radius of an active sonar scan center, clearing the spatial lock.

use std::hash::poseidon2_permutation;

fn poseidon2_hash(inputs: [Field; 4]) -> Field {
    poseidon2_permutation(inputs)[0]
}

fn abs_diff(a: u32, b: u32) -> u32 {
    if a >= b { a - b } else { b - a }
}

fn main(
    // Public inputs (5)
    coord_hash: pub Field,
    cx: pub u32,
    cy: pub u32,
    cz: pub u32,
    radius_sq: pub u64,
    // Private inputs (4)
    x: u32,
    y: u32,
    z: u32,
    salt: Field,
) {
    // 1. Verify fleet coordinate commitment
    assert(poseidon2_hash([x as Field, y as Field, z as Field, salt]) == coord_hash);

    // 2. Compute squared Euclidean distance in u128 to prevent overflow
    let dx = abs_diff(x, cx) as u128;
    let dy = abs_diff(y, cy) as u128;
    let dz = abs_diff(z, cz) as u128;
    let dist_sq: u128 = dx * dx + dy * dy + dz * dz;

    // 3. Strictly outside scan sphere
    assert(dist_sq > (radius_sq as u128));
}

#[test]
fn test_valid_evade_strictly_outside_radius() {
    let x: u32 = 32800;
    let y: u32 = 32800;
    let z: u32 = 32800;
    let salt: Field = 55555;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);

    // Scan center at (32798, 32798, 32799): dx=2, dy=2, dz=1 -> dist_sq = 9
    // Radar radius = 2 -> radius_sq = 4; 9 > 4 passes
    main(h, 32798, 32798, 32799, 4, x, y, z, salt);
}

#[test(should_fail)]
fn test_boundary_equal_radius_sq_fails() {
    let x: u32 = 32800;
    let y: u32 = 32800;
    let z: u32 = 32800;
    let salt: Field = 55555;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);

    // dx=2, dy=2, dz=1 -> dist_sq == 9 == radius_sq (must be strictly greater)
    main(h, 32798, 32798, 32799, 9, x, y, z, salt);
}

#[test(should_fail)]
fn test_inside_radius_fails() {
    let x: u32 = 32800;
    let y: u32 = 32800;
    let z: u32 = 32800;
    let salt: Field = 55555;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);

    // dx=1, dy=1, dz=0 -> dist_sq = 2 < 9
    main(h, 32799, 32799, 32800, 9, x, y, z, salt);
}

#[test(should_fail)]
fn test_wrong_coord_hash_fails() {
    let x: u32 = 32800;
    let y: u32 = 32800;
    let z: u32 = 32800;
    let salt: Field = 55555;
    let wrong_h = poseidon2_hash([x as Field, y as Field, z as Field, salt + 1]);

    main(wrong_h, 32790, 32790, 32790, 4, x, y, z, salt);
}
