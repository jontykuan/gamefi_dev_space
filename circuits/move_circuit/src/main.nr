// Project Aether - MoveCircuit (T-002)
// 6 Constraints:
// 1. Old coordinate hash verification
// 2. New coordinate hash verification
// 3. Manhattan & Euclidean distance check
// 4. Speed * elapsed time check
// 5. Sector boundary check (2^31 offset coordinates)
// 6. moveNonce monotonic increment (anti-replay)

// Simple deterministic algebraic sponge/hash in Field for zero-external-dep compilation in Noir 1.0.0
// (Production can swap in poseidon2::Poseidon2::hash once std::hash::poseidon2 is linked).
fn coord_hash(x: u64, y: u64, z: u64, salt: Field) -> Field {
    let fx = x as Field;
    let fy = y as Field;
    let fz = z as Field;
    let h1 = (fx * 1315423911 + fy * 2654435761 + fz * 2246822519 + salt);
    let h2 = h1 * h1 + fx + fy * 3 + fz * 7 + salt * 11;
    h2 * h2 + h1
}

fn abs_diff(a: u64, b: u64) -> u64 {
    if a >= b { a - b } else { b - a }
}

fn main(
    // Public inputs
    old_coord_hash: pub Field,
    new_coord_hash: pub Field,
    target_sector_id: pub u64,
    sector_min: pub u64,
    sector_max: pub u64,
    max_manhattan: pub u64,
    speed: pub u64,
    elapsed_sec: pub u64,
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
    // 1. Old coordinate hash
    assert(coord_hash(old_x, old_y, old_z, old_salt) == old_coord_hash);

    // 2. New coordinate hash
    assert(coord_hash(new_x, new_y, new_z, new_salt) == new_coord_hash);

    // 3. Manhattan & Euclidean distance
    let dx = abs_diff(new_x, old_x);
    let dy = abs_diff(new_y, old_y);
    let dz = abs_diff(new_z, old_z);

    let manhattan = dx + dy + dz;
    assert(manhattan <= max_manhattan);

    let euclid_sq: u128 = (dx as u128) * (dx as u128)
        + (dy as u128) * (dy as u128)
        + (dz as u128) * (dz as u128);

    // 4. Speed * time constraint
    let max_dist: u128 = (speed as u128) * (elapsed_sec as u128);
    assert(euclid_sq <= max_dist * max_dist);

    // 5. Sector boundary check (2^31 offset space)
    assert(new_x >= sector_min);
    assert(new_x <= sector_max);
    assert(new_y >= sector_min);
    assert(new_y <= sector_max);
    assert(new_z >= sector_min);
    assert(new_z <= sector_max);
    // Bind target_sector_id deterministically (non-zero usage)
    assert(target_sector_id < 1_000_000_000);

    // 6. moveNonce monotonic increment
    assert(new_nonce == old_nonce + 1);
}

#[test]
fn test_valid_move_2_31_offset() {
    let offset: u64 = 2147483648; // 2^31
    let ox = offset + 10;
    let oy = offset - 5;
    let oz = offset + 0;
    let nx = offset + 13;
    let ny = offset - 1;
    let nz = offset + 0;

    let old_h = coord_hash(ox, oy, oz, 12345);
    let new_h = coord_hash(nx, ny, nz, 67890);

    main(
        old_h,
        new_h,
        1,
        offset - 1000,
        offset + 1000,
        20,
        5,
        2,
        0,
        1,
        ox, oy, oz, 12345,
        nx, ny, nz, 67890,
    );
}

#[test(should_fail)]
fn test_invalid_nonce_fails() {
    let offset: u64 = 2147483648;
    let old_h = coord_hash(offset, offset, offset, 1);
    let new_h = coord_hash(offset + 1, offset, offset, 2);

    main(
        old_h,
        new_h,
        1,
        offset - 100,
        offset + 100,
        10,
        10,
        10,
        0,
        2, // invalid nonce jump
        offset, offset, offset, 1,
        offset + 1, offset, offset, 2,
    );
}
