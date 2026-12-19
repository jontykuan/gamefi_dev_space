// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Vm} from "forge-std/Vm.sol";
import {PlanetNFT} from "../../src/world/PlanetNFT.sol";
import {FleetStateMachine} from "../../src/core/FleetStateMachine.sol";
import {IFleetState} from "../../src/interfaces/IFleetState.sol";

/// @notice Test-only helper for legacy S01-S17 unit tests that minted planets via legacy `mintPlanet()`
///         (which leaves `planetCoordHash == bytes32(0)`) before S-25a enforced fail-closed dock verification.
library LegacyDockAlign {
    /// @dev Aligns a legacy planet's on-chain storage `planetCoordHash` (slot 15) and `planetCoord.sectorId` (slot 12)
    ///      to match `fleetId`'s current on-chain location when the planet has no locked coordHash yet.
    function alignPlanetOnly(Vm vm, PlanetNFT planets, uint256 planetId, int32 x, int32 y, int32 z) internal returns (uint32 sec, bytes32 h) {
        sec = planets.computeSectorId(x, y, z);
        h = planets.computeCoordHash(x, y, z);
        bytes32 baseSlot = keccak256(abi.encode(planetId, uint256(12)));
        uint256 packed = uint256(uint32(x))
            | (uint256(uint32(y)) << 32)
            | (uint256(uint32(z)) << 64)
            | (uint256(sec) << 96)
            | (uint256(1) << 128);
        vm.store(address(planets), baseSlot, bytes32(packed));
        vm.store(address(planets), keccak256(abi.encode(planetId, uint256(15))), h);
    }

    function alignAt(Vm vm, PlanetNFT planets, FleetStateMachine fsm, uint256 fleetId, uint256 planetId, int32 x, int32 y, int32 z) internal {
        (uint32 sec, bytes32 h) = alignPlanetOnly(vm, planets, planetId, x, y, z);
        uint64 nonce = fsm.getFleetInfo(fleetId).moveNonce;
        vm.prank(fsm.owner());
        fsm.setStealthCoord(fleetId, sec, h, nonce + 1);
    }

    function align(Vm vm, PlanetNFT planets, FleetStateMachine fsm, uint256 fleetId, uint256 planetId) internal {
        IFleetState.FleetInfo memory info = fsm.getFleetInfo(fleetId);
        // Write planetCoordHash[planetId] = info.coordHash (slot 15)
        bytes32 hashSlot = keccak256(abi.encode(planetId, uint256(15)));
        vm.store(address(planets), hashSlot, info.coordHash);
        // Write planetCoord[planetId] packed (x=0, y=0, z=0, sectorId=info.sectorId, hasCoord=true) at slot 12
        // Layout: int32 x (bits 0..31), int32 y (32..63), int32 z (64..95), uint32 sectorId (96..127), bool hasCoord (128..135)
        bytes32 coordSlot = keccak256(abi.encode(planetId, uint256(12)));
        uint256 packed = (uint256(info.sectorId) << 96) | (uint256(1) << 128);
        vm.store(address(planets), coordSlot, bytes32(packed));
    }
}
