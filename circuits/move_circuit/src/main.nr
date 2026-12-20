// Project Aether - MoveCircuit (S-29a) using Noir std::hash::poseidon2
// Proves coordinate commitments, 3-axis displacements (dx, dy, dz), squared Euclidean distance (dist_sq),
// sector boundaries (SECTOR_HALF_SPAN = 10_000 in 2^31 offset space), canonical target_sector_id binding
// (< 1e9, derived from new_x/new_y/new_z), and moveNonce increment.
// Time/speed curves (Math.sqrt(distSq) * GameConfig.timeFactor) live strictly in Solidity.

use std::hash::poseidon2_permutation;

global SECTOR_HALF_SPAN: u64 = 10_000;
global SECTOR_FULL_SPAN: u64 = 20_000;
global SECTOR_MOD: u64 = 999_999_999;

fn coord_hash(x: u64, y: u64, z: u64, salt: Field) -> Field {
    poseidon2_permutation([x as Field, y as Field, z as Field, salt])[0]
}

fn abs_diff(a: u64, b: u64) -> u64 {
    if a >= b { a - b } else { b - a }
}

/// Canonical S-29a sector ID derivation in 2^31-offset coordinate space.
/// Produces strictly [1, 999_999_999] (< 1e9, non-zero) matching FleetStateMachine & PlanetNFT.computeSectorId.
fn compute_sector_id_offset(x: u64, y: u64, z: u64) -> u64 {
    let sx = x / SECTOR_FULL_SPAN;
    let sy = y / SECTOR_FULL_SPAN;
    let sz = z / SECTOR_FULL_SPAN;
    1 + ((sx * 73_856_093 + sy * 19_349_663 + sz * 83_492_791) % SECTOR_MOD)
}

fn main(
    // Public inputs (11)
    old_coord_hash: pub Field,
    new_coord_hash: pub Field,
    target_sector_id: pub u64,
    sector_min: pub u64,
    sector_max: pub u64,
    dx: pub u64,
    dy: pub u64,
    dz: pub u64,
    dist_sq: pub u128,
    old_nonce: pub u64,
    new_nonce: pub u64,
    // Private inputs (2^31 offset coordinates)
    old_x: u64,
    old_y: u64,
    old_z: u64,
    old_salt: Field,
    new_x: u64,
    new_y: u64,
    new_z: u64,
    new_salt: Field,
) {
    // 1. Old coordinate commitment (Poseidon2)
    assert(coord_hash(old_x, old_y, old_z, old_salt) == old_coord_hash);

    // 2. New coordinate commitment (Poseidon2)
    assert(coord_hash(new_x, new_y, new_z, new_salt) == new_coord_hash);

    // 3. 3-axis absolute displacement & squared Euclidean distance
    let actual_dx = abs_diff(new_x, old_x);
    let actual_dy = abs_diff(new_y, old_y);
    let actual_dz = abs_diff(new_z, old_z);
    assert(actual_dx == dx);
    assert(actual_dy == dy);
    assert(actual_dz == dz);

    let computed_dist_sq: u128 = (dx as u128) * (dx as u128)
        + (dy as u128) * (dy as u128)
        + (dz as u128) * (dz as u128);
    assert(computed_dist_sq == dist_sq);

    // 4. Sector boundary check & S-29a canonical sectorId binding
    assert(sector_max == sector_min + SECTOR_FULL_SPAN);
    assert(new_x >= sector_min);
    assert(new_x <= sector_max);
    assert(new_y >= sector_min);
    assert(new_y <= sector_max);
    assert(new_z >= sector_min);
    assert(new_z <= sector_max);
    let derived_sector_id = compute_sector_id_offset(new_x, new_y, new_z);
    assert(target_sector_id == derived_sector_id);
    assert(target_sector_id < 1_000_000_000);

    // 5. moveNonce monotonic increment (anti-replay)
    assert(new_nonce == old_nonce + 1);
}

#[test]
fn test_valid_3axis_move_poseidon2() {
    let offset: u64 = 2147483648; // 2^31
    let ox = offset + 10;
    let oy = offset - 5;
    let oz = offset + 0;
    let nx = offset + 13;
    let ny = offset - 1;
    let nz = offset + 0;

    let old_h = coord_hash(ox, oy, oz, 12345);
    let new_h = coord_hash(nx, ny, nz, 67890);
    let expected_sector = compute_sector_id_offset(nx, ny, nz);
    assert(expected_sector == 829_804_551);

    main(
        old_h,
        new_h,
        expected_sector,
        offset - SECTOR_HALF_SPAN,
        offset + SECTOR_HALF_SPAN,
        3,
        4,
        0,
        25,
        0,
        1,
        ox, oy, oz, 12345,
        nx, ny, nz, 67890,
    );
}

#[test]
fn test_zero_distance_move_valid() {
    let offset: u64 = 2147483648;
    let old_h = coord_hash(offset, offset, offset, 11);
    let new_h = coord_hash(offset, offset, offset, 22);
    let expected_sector = compute_sector_id_offset(offset, offset, offset);

    main(
        old_h,
        new_h,
        expected_sector,
        offset - SECTOR_HALF_SPAN,
        offset + SECTOR_HALF_SPAN,
        0,
        0,
        0,
        0,
        0,
        1,
        offset, offset, offset, 11,
        offset, offset, offset, 22,
    );
}

#[test(should_fail)]
fn test_wrong_sector_id_fails() {
    let offset: u64 = 2147483648;
    let old_h = coord_hash(offset, offset, offset, 1);
    let new_h = coord_hash(offset + 3, offset + 4, offset, 2);

    main(
        old_h,
        new_h,
        1, // tampered: does not match compute_sector_id_offset(offset + 3, offset + 4, offset)
        offset - SECTOR_HALF_SPAN,
        offset + SECTOR_HALF_SPAN,
        3,
        4,
        0,
        25,
        0,
        1,
        offset, offset, offset, 1,
        offset + 3, offset + 4, offset, 2,
    );
}

#[test(should_fail)]
fn test_wrong_dist_sq_fails() {
    let offset: u64 = 2147483648;
    let old_h = coord_hash(offset, offset, offset, 1);
    let new_h = coord_hash(offset + 3, offset + 4, offset, 2);
    let expected_sector = compute_sector_id_offset(offset + 3, offset + 4, offset);

    main(
        old_h,
        new_h,
        expected_sector,
        offset - SECTOR_HALF_SPAN,
        offset + SECTOR_HALF_SPAN,
        3,
        4,
        0,
        24, // tampered: should be 25
        0,
        1,
        offset, offset, offset, 1,
        offset + 3, offset + 4, offset, 2,
    );
}

#[test(should_fail)]
fn test_wrong_dx_fails() {
    let offset: u64 = 2147483648;
    let old_h = coord_hash(offset, offset, offset, 1);
    let new_h = coord_hash(offset + 3, offset + 4, offset, 2);
    let expected_sector = compute_sector_id_offset(offset + 3, offset + 4, offset);

    main(
        old_h,
        new_h,
        expected_sector,
        offset - SECTOR_HALF_SPAN,
        offset + SECTOR_HALF_SPAN,
        2, // tampered: should be 3
        4,
        0,
        20,
        0,
        1,
        offset, offset, offset, 1,
        offset + 3, offset + 4, offset, 2,
    );
}

#[test(should_fail)]
fn test_out_of_sector_bounds_fails() {
    let offset: u64 = 2147483648;
    let old_h = coord_hash(offset, offset, offset, 1);
    let new_h = coord_hash(offset + SECTOR_HALF_SPAN + 1, offset, offset, 2);
    let expected_sector = compute_sector_id_offset(offset + SECTOR_HALF_SPAN + 1, offset, offset);

    main(
        old_h,
        new_h,
        expected_sector,
        offset - SECTOR_HALF_SPAN,
        offset + SECTOR_HALF_SPAN,
        SECTOR_HALF_SPAN + 1,
        0,
        0,
        ((SECTOR_HALF_SPAN + 1) as u128) * ((SECTOR_HALF_SPAN + 1) as u128),
        0,
        1,
        offset, offset, offset, 1,
        offset + SECTOR_HALF_SPAN + 1, offset, offset, 2,
    );
}

#[test(should_fail)]
fn test_invalid_nonce_fails() {
    let offset: u64 = 2147483648;
    let old_h = coord_hash(offset, offset, offset, 1);
    let new_h = coord_hash(offset + 1, offset, offset, 2);
    let expected_sector = compute_sector_id_offset(offset + 1, offset, offset);

    main(
        old_h,
        new_h,
        expected_sector,
        offset - SECTOR_HALF_SPAN,
        offset + SECTOR_HALF_SPAN,
        1,
        0,
        0,
        1,
        0,
        2, // tampered: should be 1
        offset, offset, offset, 1,
        offset + 1, offset, offset, 2,
    );
}
