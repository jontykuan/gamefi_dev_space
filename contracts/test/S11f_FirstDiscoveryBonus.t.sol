// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IRandomnessBeacon} from "../src/interfaces/IRandomnessBeacon.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {Exploration} from "../src/world/Exploration.sol";

contract MockFixedBeacon is IRandomnessBeacon {
    bytes32 public fixedRand;

    function setRand(bytes32 r) external {
        fixedRand = r;
    }

    function currentRound() external pure returns (uint64) { return 1; }
    function getRandomness(uint64) external view returns (bytes32, bool) { return (fixedRand, true); }
    function targetRoundAfter(uint64) external pure returns (uint64) {
        return 1;
    }

    function fulfillOrGet(uint64, bytes calldata) external view returns (bytes32) {
        return fixedRand;
    }
}

contract MockSimpleHasher is ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure returns (bytes32) {
        return keccak256(abi.encode(x, y, z, salt));
    }
}

contract S11f_FirstDiscoveryBonusTest is Test {
    MockFixedBeacon beacon;
    MockSimpleHasher hasher;
    FleetStateMachine fsm;
    FuelToken fuel;
    PlanetNFT planets;
    Exploration exploration;

    address alice = makeAddr("alice");
    address relayer = makeAddr("relayer");

    function setUp() public {
        beacon = new MockFixedBeacon();
        hasher = new MockSimpleHasher();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        planets = new PlanetNFT();
        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));

        fsm.setAuthorizedModule(address(exploration), true);
        planets.setMinter(address(exploration), true);
        fuel.setMinter(address(exploration), true);

        fuel.mint(alice, 500e18);
        vm.prank(alice);
        fuel.approve(address(exploration), type(uint256).max);
    }

    function test_S11f_FirstDiscoveryBonusDefault65PercentAndFirstMintOnly() public {
        // Default 65% of 55 FUEL = 35.75 FUEL
        assertEq(exploration.firstDiscoveryBonusBps(), 6_500);
        assertEq(exploration.computeFirstDiscoveryBonus(), 35.75e18);

        // Bounds guard: <50% (4999) or >80% (8001) reverts; non-admin reverts
        vm.expectRevert(abi.encodeWithSelector(Exploration.InvalidFirstDiscoveryBonusBps.selector, 4_999));
        exploration.setFirstDiscoveryBonusBps(4_999);
        vm.expectRevert(abi.encodeWithSelector(Exploration.InvalidFirstDiscoveryBonusBps.selector, 8_001));
        exploration.setFirstDiscoveryBonusBps(8_001);
        vm.prank(alice);
        vm.expectRevert(Exploration.UnauthorizedExplorer.selector);
        exploration.setFirstDiscoveryBonusBps(7_000);

        // 1. Spawn succeeds (rand % 10000 = 0 < 3500) -> pays 35.75 FUEL first-discovery bonus
        beacon.setRand(bytes32(uint256(0)));
        bytes32 salt1 = keccak256("s1");
        uint256 fleet1 = fsm.createFleet(alice, 10, hasher.hashCoord(16, 16, 16, salt1));
        uint256 balBefore = fuel.balanceOf(alice);

        bytes32 h1 = hasher.hashCoord(16, 16, 16, salt1);
        vm.prank(alice);
        (bytes32 chunk1,) = exploration.exploreChunk(fleet1, h1);
        assertEq(fuel.balanceOf(alice), balBefore - 55e18);

        vm.prank(relayer);
        (bool spawned1, uint256 planet1) = exploration.finalizeExplore(chunk1, "");
        assertTrue(spawned1);
        assertGt(planet1, 0);
        assertTrue(exploration.firstDiscoveryBonusPaid(planet1));
        assertEq(fuel.balanceOf(alice), balBefore - 55e18 + 10e18 + 35.75e18);

        // Re-finalizing or re-exploring same chunk strictly reverts (no double-claim)
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(Exploration.AlreadyFinalized.selector, chunk1));
        exploration.finalizeExplore(chunk1, "");
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Exploration.ChunkAlreadyExplored.selector, chunk1));
        exploration.exploreChunk(fleet1, h1);

        // 2. Non-spawn exploration (rand % 10000 = 9999 >= probBps) -> ZERO bonus paid!
        beacon.setRand(bytes32(uint256(9_999)));
        bytes32 salt2 = keccak256("s2");
        uint256 fleet2 = fsm.createFleet(alice, 10, hasher.hashCoord(32, 32, 32, salt2));
        uint256 balBefore2 = fuel.balanceOf(alice);

        bytes32 h2 = hasher.hashCoord(32, 32, 32, salt2);
        vm.prank(alice);
        (bytes32 chunk2,) = exploration.exploreChunk(fleet2, h2);
        vm.prank(relayer);
        (bool spawned2, uint256 planet2) = exploration.finalizeExplore(chunk2, "");
        assertFalse(spawned2);
        assertEq(planet2, 0);
        assertEq(fuel.balanceOf(alice), balBefore2 - 55e18 + 10e18); // relay refund to explorer, zero discovery bonus

        // 3. Configurable within [50%, 80%] (e.g. 80% = 44 FUEL)
        exploration.setFirstDiscoveryBonusBps(8_000);
        assertEq(exploration.computeFirstDiscoveryBonus(), 44e18);
    }
}
