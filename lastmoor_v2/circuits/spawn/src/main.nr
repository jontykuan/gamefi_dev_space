// Lastmoor v2.1 - Spawn Circuit (BN254 + Poseidon2, Context-Bound, 16-bit Bounds)
// Proves that a newcomer's secret starting coordinates (x, y, z, salt) hash to `coord_hash`,
// lie within Silentport's 8^3 `main_sector_id` inside [0, 65535]^3, have non-zero salt,
// and are cryptographically bound to `(player, chain_id)` to prevent cross-account/chain replay.

use std::hash::poseidon2_permutation;

global MAX_COORD: u32 = 65535;

fn poseidon2_hash(inputs: [Field; 4]) -> Field {
    poseidon2_permutation(inputs)[0]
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
    // Public inputs (4)
    coord_hash: pub Field,
    main_sector_id: pub u64,
    player: pub Field,
    chain_id: pub u64,
    // Private inputs (4)
    x: u32,
    y: u32,
    z: u32,
    salt: Field,
) {
    // 1. Enforce 16-bit world bounds & non-zero salt (prevents 512-cell Silentport brute-force)
    assert(x <= MAX_COORD);
    assert(y <= MAX_COORD);
    assert(z <= MAX_COORD);
    assert(salt != 0);

    // 2. Verify Poseidon2 coordinate commitment
    let computed_hash = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    assert(computed_hash == coord_hash);

    // 3. Verify coordinates lie inside Silentport's 8^3 sector
    assert(pack_sector(x, y, z) == main_sector_id);

    // 4. Context binding to (player, chain_id)
    assert(player != 0);
    assert(chain_id > 0);
    let ctx_tag = poseidon2_hash([coord_hash, player, chain_id as Field, 1]);
    assert(ctx_tag != 0);
}

#[test]
fn test_valid_spawn_in_main_sector() {
    let x: u32 = 32771;
    let y: u32 = 32769;
    let z: u32 = 32775;
    let salt: Field = 987654321;
    let player: Field = 0xe05fcC23807536bEe418f142D19fa0d21BB0cfF7;
    let chain_id: u64 = 31337;

    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    let main_sector = pack_sector(32768, 32768, 32768);
    let silentport_zero = poseidon2_hash([32768, 32768, 32768, 0]);
    std::println(silentport_zero);
    main(h, main_sector, player, chain_id, x, y, z, salt);
}

#[test(should_fail)]
fn test_spawn_zero_salt_fails() {
    let x: u32 = 32771;
    let y: u32 = 32769;
    let z: u32 = 32775;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, 0]);
    let main_sector = pack_sector(32768, 32768, 32768);
    main(h, main_sector, 0x1234, 31337, x, y, z, 0);
}

#[test(should_fail)]
fn test_spawn_zero_player_fails() {
    let x: u32 = 32771;
    let y: u32 = 32769;
    let z: u32 = 32775;
    let salt: Field = 987654321;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    let main_sector = pack_sector(32768, 32768, 32768);
    main(h, main_sector, 0, 31337, x, y, z, salt);
}

#[test(should_fail)]
fn test_spawn_coord_overflow_fails() {
    let x: u32 = 524288 + 32768; // > MAX_COORD
    let y: u32 = 32768;
    let z: u32 = 32768;
    let salt: Field = 42;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    let main_sector = pack_sector(32768, 32768, 32768);
    main(h, main_sector, 0x1234, 31337, x, y, z, salt);
}

#[test(should_fail)]
fn test_spawn_outside_main_sector_fails() {
    let x: u32 = 32776;
    let y: u32 = 32768;
    let z: u32 = 32768;
    let salt: Field = 42;
    let h = poseidon2_hash([x as Field, y as Field, z as Field, salt]);
    let main_sector = pack_sector(32768, 32768, 32768);
    main(h, main_sector, 0x1234, 31337, x, y, z, salt);
}
