// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDeedNFT} from "../src/world/PlanetDeedNFT.sol";

contract PlanetDeedMintTest is Test {
    PlanetNFT public planets;
    PlanetDeedNFT public deeds;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        planets = new PlanetNFT();
        deeds = new PlanetDeedNFT();

        planets.setDeedNFT(address(deeds));
        deeds.setAuthorizedRedeemer(address(planets), true);
    }

    /// @notice Route A mint computes sectorId on-chain, emits sectorId in event, marks deed redeemed, and locks coord.
    function test_G05_MintPlanetWithDeedEmitsSectorIdAndMarksRedeemed() public {
        uint256 deedId = deeds.mintDeed(alice, 5, 75_000, 3);
        int32 x = 120;
        int32 y = -450;
        int32 z = 880;
        uint32 expectedSectorId = planets.computeSectorId(x, y, z);

        vm.expectEmit(true, true, true, true, address(planets));
        emit PlanetNFT.PlanetMintedWithDeed(1, deedId, alice, expectedSectorId, x, y, z);

        vm.prank(alice);
        (uint256 planetId, uint32 sectorId) = planets.mintPlanetWithDeed(deedId, x, y, z);

        assertEq(planetId, 1);
        assertEq(sectorId, expectedSectorId);
        assertEq(planets.ownerOf(planetId), alice);
        assertTrue(deeds.isRedeemed(deedId));
        assertTrue(planets.occupiedCoord(planets.computeCoordKey(x, y, z)));

        {
            (uint32 zoneId, uint16 resourceId, uint256 totalReserves, uint8 maxScale) = planets.planetData(planetId);
            assertEq(zoneId, planets.computeZoneId(x, y, z));
            assertEq(resourceId, 5);
            assertEq(totalReserves, 75_000);
            assertEq(maxScale, 3);
        }

        {
            (int32 cx, int32 cy, int32 cz, uint32 cSector, bool hasCoord) = planets.planetCoord(planetId);
            assertEq(cx, x);
            assertEq(cy, y);
            assertEq(cz, z);
            assertEq(cSector, expectedSectorId);
            assertTrue(hasCoord);
        }
    }

    /// @notice Redeeming the same deed twice reverts DeedAlreadyRedeemed.
    function test_G05_DuplicateDeedRedeemReverts() public {
        uint256 deedId = deeds.mintDeed(alice, 2, 50_000, 2);

        vm.startPrank(alice);
        planets.mintPlanetWithDeed(deedId, 10, 20, 30);

        vm.expectRevert(abi.encodeWithSelector(PlanetNFT.DeedAlreadyRedeemed.selector, deedId));
        planets.mintPlanetWithDeed(deedId, 99, 99, 99);
        vm.stopPrank();
    }

    /// @notice Minting a second deed on the same plaintext coordinate reverts CoordinateAlreadyOccupied.
    function test_G05_SameCoordinateRemintReverts() public {
        uint256 deed1 = deeds.mintDeed(alice, 1, 50_000, 1);
        uint256 deed2 = deeds.mintDeed(bob, 4, 60_000, 2);

        vm.prank(alice);
        planets.mintPlanetWithDeed(deed1, 500, -300, 700);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetNFT.CoordinateAlreadyOccupied.selector, 500, -300, 700));
        planets.mintPlanetWithDeed(deed2, 500, -300, 700);

        // Bob's deed was NOT consumed by the failed attempt and succeeds at a free coordinate
        assertFalse(deeds.isRedeemed(deed2));
        vm.prank(bob);
        (uint256 planetId2,) = planets.mintPlanetWithDeed(deed2, 501, -300, 700);
        assertEq(planets.ownerOf(planetId2), bob);
    }

    /// @notice Non-holder cannot redeem someone else's deed.
    function test_G05_UnauthorizedDeedHolderReverts() public {
        uint256 deedId = deeds.mintDeed(alice, 1, 50_000, 1);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(PlanetNFT.UnauthorizedDeedHolder.selector, deedId, bob));
        planets.mintPlanetWithDeed(deedId, 1, 2, 3);
    }
}
