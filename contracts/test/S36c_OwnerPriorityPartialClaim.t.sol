// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";

contract MockPlanetsS36c {
    address public owner;
    uint16 public resourceId;
    bool public bound;

    constructor(address _owner, uint16 _resourceId, bool _bound) {
        owner = _owner;
        resourceId = _resourceId;
        bound = _bound;
    }

    function ownerOf(uint256) external view returns (address) {
        return owner;
    }

    function planetData(uint256) external view returns (uint32, uint16, uint256, uint8) {
        return (1, resourceId, 1400, 2);
    }

    function isBoundPlanet(uint256) external view returns (bool) {
        return bound;
    }
}

contract MockFacilityRegistryS36c {
    uint256 public veinRemaining;

    function setVeinRemaining(uint256 v) external {
        veinRemaining = v;
    }

    function getVeinRemaining(uint256, uint16) external view returns (uint256) {
        return veinRemaining;
    }

    function consumeVeinReserve(uint256, uint16, uint256 amount) external returns (uint256 consumed) {
        consumed = amount <= veinRemaining ? amount : veinRemaining;
        veinRemaining -= consumed;
    }
}

contract MockResourceTokensS36c {
    mapping(address => mapping(uint256 => uint256)) public balanceOf;

    function mint(address to, uint256 id, uint256 amount) external {
        balanceOf[to][id] += amount;
    }
}

/// @title S36c_OwnerPriorityPartialClaim
/// @notice Verifies claimOwnerPriorityYield preserves unpaid remainder when veinRemaining < owed.
contract S36c_OwnerPriorityPartialClaim is Test {
    PlanetDockingHarvestLib.ExtStorage internal _ext;
    MockPlanetsS36c internal planets;
    MockFacilityRegistryS36c internal fac;
    MockResourceTokensS36c internal tokens;
    address internal planetOwner = makeAddr("planetOwner");
    uint256 internal constant PID = 42;
    uint16 internal constant RID = 1;

    function setUp() public {
        planets = new MockPlanetsS36c(planetOwner, RID, false);
        fac = new MockFacilityRegistryS36c();
        tokens = new MockResourceTokensS36c();

        // Seed exact S-36c verification scenario: owed = 1,400, veinRemaining = 50
        _ext.planetPools[PID].ownerPendingYield = 1400;
        _ext.planetPools[PID].lastUpdateAt = uint64(block.timestamp);
        fac.setVeinRemaining(50);
    }

    function _typedDeps() internal view returns (PlanetDockingHarvestLib.Deps memory d) {
        d.planets = PlanetNFT(address(planets));
        d.facilityRegistry = FacilityRegistry(address(fac));
        d.resourceTokens = DirectionTokens(address(tokens));
    }

    function callClaim(uint256 pid) external returns (uint256) {
        return PlanetDockingHarvestLib.claimOwnerPriorityYield(_ext, _typedDeps(), pid);
    }

    function test_S36c_PartialClaimPreservesRemainingOwedAndConservesTotal() public {
        // First claim: owed = 1,400, veinRemaining = 50 -> claimed = 50, owed = 1,350, veinRemaining = 0
        vm.prank(planetOwner);
        uint256 claimed1 = this.callClaim(PID);
        assertEq(claimed1, 50, "first claim must pay exact veinRemaining (50)");
        assertEq(_ext.planetPools[PID].ownerPendingYield, 1350, "unpaid remainder (1350) must stay owed");
        assertEq(fac.veinRemaining(), 0, "veinRemaining must drop to 0");
        assertEq(tokens.balanceOf(planetOwner, RID), 50, "owner receives 50");

        // Second claim while vein == 0: pays 0, preserves full 1,350
        vm.prank(planetOwner);
        uint256 claimedEmpty = this.callClaim(PID);
        assertEq(claimedEmpty, 0, "claim with empty vein pays 0");
        assertEq(_ext.planetPools[PID].ownerPendingYield, 1350, "owed must stay 1350 when vein empty");

        // Vein regenerates -> claim remaining 1,350, total conserved = 1,400
        fac.setVeinRemaining(1500);
        vm.prank(planetOwner);
        uint256 claimed2 = this.callClaim(PID);
        assertEq(claimed2, 1350, "second claim pays full remaining 1350");
        assertEq(_ext.planetPools[PID].ownerPendingYield, 0, "owed fully settled after second claim");
        assertEq(fac.veinRemaining(), 150, "veinRemaining deducted by exactly 1350");
        assertEq(tokens.balanceOf(planetOwner, RID), 1400, "total conserved (50 + 1350 == 1400)");
    }
}
