// Lastmoor v2.0 - Spawn Circuit (BN254 + Poseidon2)
// Proves that a newcomer's secret starting coordinates (x, y, z, salt)
// hash to `coord_hash` and lie within Silentport's 8^3 `main_sector_id`.

use std::hash::poseidon2_permutation;

// Max coordinate per axis such that (coord >> 3) fits cleanly in 16 bits (< 65536),
// guaranteeing collision-free packing: ((sx << 32) | (sy << 16) | sz).
global MAX_SECTOR_AXIS: u64 = 65536;

fn poseidon2_hash(inputs: [Field; 4]) -> Field {
    poseidon2_permutation(inputs)[0]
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
    // Public inputs (2)
    coord_hash: pub Field,
    main_sector_id: pub u64,
    // Private inputs (4)
    x: u32,
    y: u32,
    z: u32,
    salt: Field,
) {
    // 1. Verify Poseidon2 coordinate commitment
    let computed_hash = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    assert(computed_hash == coord_hash);

    // 2. Verify coordinates lie inside Silentport's 8^3 sector
    let sector_id = pack_sector(x, y, z);
    assert(sector_id == main_sector_id);
}

#[test]
fn test_valid_spawn_in_main_sector() {
    // Center offset 2^15 = 32768 -> sector axis = 4096
    // Silentport 8^3 cube spans [32768..32775] on each axis
    let x: u32 = 32771;
    let y: u32 = 32769;
    let z: u32 = 32775;
    let salt: Field = 987654321;

    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    let main_sector = pack_sector(32768, 32768, 32768);
    assert(main_sector == ((4096 as u64) << 32) | ((4096 as u64) << 16) | (4096 as u64));

    main(h, main_sector, x, y, z, salt);
}

#[test(should_fail)]
fn test_spawn_outside_main_sector_fails() {
    let x: u32 = 32776; // 32776 >> 3 == 4097 != 4096
    let y: u32 = 32768;
    let z: u32 = 32768;
    let salt: Field = 42;

    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    let main_sector = pack_sector(32768, 32768, 32768);

    main(h, main_sector, x, y, z, salt);
}

#[test(should_fail)]
fn test_spawn_wrong_hash_fails() {
    let x: u32 = 32770;
    let y: u32 = 32770;
    let z: u32 = 32770;
    let salt: Field = 123;

    let wrong_h = poseidon2_hash([x as Field, y as Field, z as Field, salt + 1]);
    let main_sector = pack_sector(32768, 32768, 32768);

    main(wrong_h, main_sector, x, y, z, salt);
}

#[test(should_fail)]
fn test_spawn_axis_overflow_fails() {
    // 524288 >> 3 == 65536 (exceeds 16-bit sector axis width)
    let x: u32 = 32768;
    let y: u32 = 32768;
    let z: u32 = 524288;
    let salt: Field = 7;

    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    let fake_sector: u64 = ((4096 as u64) << 32) | ((4097 as u64) << 16) | 0;

    main(h, fake_sector, x, y, z, salt);
}
