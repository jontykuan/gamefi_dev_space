// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {Extractor} from "../src/world/Extractor.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";

contract TestCoordHasher is ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure override returns (bytes32) {
        return keccak256(abi.encodePacked(x, y, z, salt));
    }
}

contract WorldAndTradeTest is Test {
    LocalBlockhashBeacon public beacon;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    TestCoordHasher public hasher;
    Exploration public exploration;
    PlanetDocking public docking;
    Extractor public extractor;
    PlanetInfra public infra;
    OrderbookMarket public market;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public carol = address(0xCA201);

    function setUp() public {
        vm.warp(1700000000);
        beacon = new LocalBlockhashBeacon();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        hasher = new TestCoordHasher();
        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));
        docking = new PlanetDocking(address(fsm), 1);
        extractor = new Extractor(address(planets), address(fsm), address(ledger));
        infra = new PlanetInfra(address(planets));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));

        fsm.setAuthorizedModule(address(exploration), true);
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(extractor), true);
        ledger.setAuthorizedModule(address(extractor), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(market), true);
        planets.setMinter(address(exploration), true);
        fuel.setMinter(address(market), true);
        infra.setAuthorizedMarket(address(market), true);

        fuel.mint(alice, 1000e18);
        fuel.mint(bob, 1000e18);
        fuel.mint(carol, 1000e18);
    }

    function test_T201_DeterministicChunkAndZoneNoSpoofing() public {
        bytes32 salt = keccak256("salt");
        bytes32 coordHash = hasher.hashCoord(10, 20, 30, salt);
        uint256 fleetId = fsm.createFleet(alice, 1, coordHash);

        vm.startPrank(alice);
        fuel.approve(address(exploration), 55e18);
        (bytes32 chunkId, uint32 zoneId) = exploration.exploreChunk(fleetId, 10, 20, 30, salt);
        assertEq(chunkId, exploration.computeChunkId(10, 20, 30));
        assertEq(zoneId, exploration.computeZoneId(10, 20, 30));
        vm.stopPrank();

        // Another fleet in the same 16x16x16 chunk cannot spoof zoneId to re-explore
        bytes32 coordHash2 = hasher.hashCoord(11, 21, 31, salt);
        uint256 fleetId2 = fsm.createFleet(bob, 1, coordHash2);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Exploration.ChunkAlreadyExplored.selector, chunkId));
        exploration.exploreChunk(fleetId2, 11, 21, 31, salt);

        vm.warp(block.timestamp + 6);
        uint256 aliceBeforeFinalize = fuel.balanceOf(alice);
        uint256 carolBefore = fuel.balanceOf(carol);
        vm.prank(carol);
        (bool spawned, uint256 planetId) = exploration.finalizeExplore(chunkId, "");
        assertEq(fuel.balanceOf(carol), carolBefore);
        assertEq(fuel.balanceOf(alice) - aliceBeforeFinalize, 10e18);
        if (spawned) {
            assertEq(planets.ownerOf(planetId), alice);
        }
    }

    function test_T202_DockingLazyEviction() public {
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("f1"));
        uint256 f2 = fsm.createFleet(bob, 1, keccak256("f2"));

        vm.prank(alice);
        docking.dockAtPlanet(f1, 1, 168, type(uint256).max);

        vm.prank(bob);
        vm.expectRevert();
        docking.dockAtPlanet(f2, 1, 168, type(uint256).max, f1);

        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(bob);
        docking.dockAtPlanet(f2, 1, 168, type(uint256).max, f1);

        assertEq(fsm.getFleetInfo(f1).dockedPlanetId, 0);
        assertEq(fsm.getFleetInfo(f2).dockedPlanetId, 1);
    }

    function test_T203_ExtractorDutyCycleAndERC4907() public {
        uint256 planetId = planets.mintPlanet(alice, 1, 1, 100_000, 1);
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("f1"));
        vm.prank(alice);
        docking.dockAtPlanet(f1, planetId, 168, type(uint256).max);

        vm.startPrank(alice);
        extractor.installExtractor(planetId, 1);
        planets.setUser(planetId, bob, uint64(block.timestamp + 2 days));
        vm.stopPrank();

        vm.warp(block.timestamp + 12 hours);
        assertEq(extractor.pendingOutput(planetId), 40);

        vm.prank(bob);
        extractor.maintainExtractor(planetId);
    }

    function test_T204_T205_AntiGriefingUnitWeightQuotaAndCancelRefund() public {
        uint256 planetId = planets.mintPlanet(alice, 1, 1, 100_000, 3);
        vm.startPrank(alice);
        infra.setInfraLevel(planetId, 1); // Lv.1 limit = 1,000 CargoWeight
        infra.setPlanetTaxBps(planetId, 200);
        vm.stopPrank();

        // Stranger CANNOT grief Bob's daily quota directly
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(PlanetInfra.UnauthorizedQuotaCaller.selector, carol));
        infra.consumeDailyQuota(planetId, bob, 1, 500);

        // Set resource 1 unit weight = 5 => 200 units = 1,000 weight (max Lv.1), 201 units = 1,005 -> reverts
        infra.setResourceUnitWeight(1, 5);
        tokens.mint(bob, 1, 500);

        vm.startPrank(bob);
        fuel.approve(address(market), 100e18);
        vm.expectRevert();
        market.placeOrder(planetId, 1, 201, 1e18, uint64(block.number + 100));

        uint256 orderId = market.placeOrder(planetId, 1, 200, 1e18, uint64(block.number + 100));
        uint256 today = block.timestamp / 1 days;
        assertEq(infra.dailyQuotaUsed(planetId, today, bob), 1000);

        // Cancel order on same day refunds daily quota back to 0!
        market.cancelOrder(orderId);
        assertEq(infra.dailyQuotaUsed(planetId, today, bob), 0);
        assertEq(tokens.balanceOf(bob, 1), 500);
        vm.stopPrank();
    }
}
