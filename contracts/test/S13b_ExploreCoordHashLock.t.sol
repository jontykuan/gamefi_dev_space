// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";

contract MockHasherS13b is ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure override returns (bytes32) {
        return keccak256(abi.encodePacked(x, y, z, salt));
    }
}

/// @title S13b_ExploreCoordHashLockTest
/// @notice Verifies S-13b:
///         - `finalizeExplore` binds `coordHash` immutably to the minted PlanetNFT.
///         - Plaintext `(x, y, z)` are NOT written on-chain (`hasCoord == false`, privacy preserved).
///         - Adversarial post-hoc coordinate picking (claiming a different coordinate, re-locking coordHash,
///           or re-minting the same coordHash) strictly reverts.
contract S13b_ExploreCoordHashLockTest is Test {
    LocalBlockhashBeacon beacon;
    FleetStateMachine fsm;
    FuelToken fuel;
    PlanetNFT planets;
    MockHasherS13b hasher;
    Exploration exploration;

    address explorer = makeAddr("explorer");

    function setUp() public {
        beacon = new LocalBlockhashBeacon();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        planets = new PlanetNFT();
        hasher = new MockHasherS13b();
        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));

        fsm.setAuthorizedModule(address(exploration), true);
        planets.setMinter(address(exploration), true);
        fuel.setMinter(address(exploration), true);

        fuel.mint(explorer, 10_000e18);
        vm.prank(explorer);
        fuel.approve(address(exploration), type(uint256).max);
    }

    int32 constant BASE_X = 1234;
    int32 constant BASE_Y = -567;
    int32 constant BASE_Z = 890;
    bytes32 constant SECRET_SALT = keccak256("secret_salt_s13b");

    function _exploreUntilSpawn() internal returns (uint256 planetId, int32 hitX, bytes32 hitHash) {
        for (uint256 attempt = 0; attempt < 30; attempt++) {
            int32 txCoord = BASE_X + int32(int256(attempt * 32));
            bytes32 h = hasher.hashCoord(txCoord, BASE_Y, BASE_Z, SECRET_SALT);
            uint256 fid = fsm.createFleet(explorer, 42, h);

            vm.prank(explorer);
            (bytes32 chunkId,) = exploration.exploreChunk(fid, txCoord, BASE_Y, BASE_Z, SECRET_SALT);
            vm.roll(block.number + 5); vm.warp(block.timestamp + 15);

            (bool sp, uint256 pid) = exploration.finalizeExplore(chunkId, "");
            if (sp) {
                return (pid, txCoord, h);
            }
        }
        revert("expected planet spawn within 30 attempts");
    }

    function test_S13b_FinalizeExploreLocksCoordHashPreservesPrivacyAndBlocksPostHocPicking() public {
        (uint256 planetId, int32 hitX, bytes32 expectedHash) = _exploreUntilSpawn();
        assertGt(planetId, 0);

        // 1. coordHash is immutably locked to the exploration fleet's coordHash
        assertEq(planets.planetCoordHash(planetId), expectedHash);
        assertTrue(planets.occupiedCoordHash(expectedHash));

        // 2. Privacy preserved: plaintext (x, y, z) NOT stored on-chain (hasCoord == false)
        {
            (int32 px, int32 py, int32 pz, uint32 pSector, bool hasCoord) = planets.planetCoord(planetId);
            assertFalse(hasCoord);
            assertEq(px, 0);
            assertEq(py, 0);
            assertEq(pz, 0);
            assertEq(pSector, planets.computeSectorId(hitX, BASE_Y, BASE_Z));
        }

        // 3. Original exploration coordinates verify cleanly
        assertTrue(planets.verifyPlanetCoord(planetId, hitX, BASE_Y, BASE_Z, SECRET_SALT, address(hasher)));
        planets.requireValidPlanetCoord(planetId, hitX, BASE_Y, BASE_Z, SECRET_SALT, address(hasher));

        // 4. Adversarial: Post-hoc coordinate picking (trying to claim a better coordinate) reverts CoordHashMismatch
        bytes32 fakeHash = hasher.hashCoord(9999, BASE_Y, BASE_Z, SECRET_SALT);
        assertFalse(planets.verifyPlanetCoord(planetId, 9999, BASE_Y, BASE_Z, SECRET_SALT, address(hasher)));
        vm.expectRevert(
            abi.encodeWithSelector(PlanetNFT.CoordHashMismatch.selector, planetId, expectedHash, fakeHash)
        );
        planets.requireValidPlanetCoord(planetId, 9999, BASE_Y, BASE_Z, SECRET_SALT, address(hasher));

        // 5. Adversarial: Re-locking / overwriting coordHash after mint reverts CoordHashAlreadyLocked
        vm.expectRevert(abi.encodeWithSelector(PlanetNFT.CoordHashAlreadyLocked.selector, planetId));
        planets.lockPlanetCoordHash(planetId, fakeHash);

        // 6. Adversarial: Re-minting another planet at the same coordHash reverts CoordHashAlreadyOccupied
        vm.expectRevert(abi.encodeWithSelector(PlanetNFT.CoordHashAlreadyOccupied.selector, expectedHash));
        planets.mintPlanetWithCoordHash(explorer, 1, 42, 1, 10_000, 1, expectedHash);
    }
}
