// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {Extractor} from "../src/world/Extractor.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";

contract WorldAndTradeTest is Test {
    LocalBlockhashBeacon public beacon;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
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
        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets));
        docking = new PlanetDocking(address(fsm), 1); // max 1 berth per planet for eviction test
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

        fuel.mint(alice, 1000e18);
        fuel.mint(bob, 1000e18);
        fuel.mint(carol, 1000e18);
    }

    // T-201: Third-party finalizeExplore mints Planet NFT to explorer & blocks duplicate chunkId
    function test_T201_ExplorationThirdPartyFinalizeAndNoDuplicate() public {
        bytes32 salt = keccak256("salt");
        bytes32 coordHash = keccak256(abi.encodePacked(int32(10), int32(20), int32(30), salt));
        uint256 fleetId = fsm.createFleet(alice, 1, coordHash);

        vm.startPrank(alice);
        fuel.approve(address(exploration), 55e18);
        bytes32 chunkId = keccak256("chunk-1");
        exploration.exploreChunk(fleetId, chunkId, 1, 10, 20, 30, salt);
        vm.stopPrank();

        // Duplicate exploreChunk reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Exploration.ChunkAlreadyExplored.selector, chunkId));
        exploration.exploreChunk(fleetId, chunkId, 1, 10, 20, 30, salt);

        // Advance time so targetRound is reachable, then Carol (3rd party) finalizes
        vm.warp(block.timestamp + 6);
        uint256 carolBefore = fuel.balanceOf(carol);
        vm.prank(carol);
        (bool spawned, uint256 planetId) = exploration.finalizeExplore(chunkId, "");
        assertEq(fuel.balanceOf(carol) - carolBefore, 10e18);
        if (spawned) {
            assertEq(planets.ownerOf(planetId), alice);
        }
    }

    // T-202: Lazy eviction succeeds for >7d zombie fleet, fails for active fleet
    function test_T202_DockingLazyEviction() public {
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("f1"));
        uint256 f2 = fsm.createFleet(bob, 1, keccak256("f2"));

        vm.prank(alice);
        docking.dockAtPlanet(f1, 1, 0);

        // Active fleet cannot be evicted
        vm.prank(bob);
        vm.expectRevert();
        docking.dockAtPlanet(f2, 1, f1);

        // Warp > 7 days -> zombie fleet evicted in same tx
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(bob);
        docking.dockAtPlanet(f2, 1, f1);

        assertEq(fsm.getFleetInfo(f1).dockedPlanetId, 0);
        assertEq(fsm.getFleetInfo(f2).dockedPlanetId, 1);
    }

    // T-203: Lv.1 Extractor after 12h without maintenance yields strictly 4h output; ERC-4907 renter can maintain
    function test_T203_ExtractorDutyCycleAndERC4907() public {
        uint256 planetId = planets.mintPlanet(alice, 1, 1, 100_000, 1);
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("f1"));
        vm.prank(alice);
        docking.dockAtPlanet(f1, planetId, 0);

        vm.startPrank(alice);
        extractor.installExtractor(planetId, 1, 100); // 100/hour, Lv.1 = 4h cap
        planets.setUser(planetId, bob, uint64(block.timestamp + 2 days));
        vm.stopPrank();

        // Warp 12 hours without maintenance -> output capped at 4 hours = 400
        vm.warp(block.timestamp + 12 hours);
        assertEq(extractor.pendingOutput(planetId), 400);

        // ERC-4907 renter (bob) can maintain
        vm.prank(bob);
        extractor.maintainExtractor(planetId);
    }

    // T-204 & T-205: Blacklist O(1) reset on transferFrom; blacklisted can cancelOrder; tax hike > maxBuyerTaxBps reverts
    function test_T204_T205_BlacklistResetAndAntiFrontrunOrderbook() public {
        uint256 planetId = planets.mintPlanet(alice, 1, 1, 100_000, 3);
        vm.startPrank(alice);
        infra.setInfraLevel(planetId, 3);
        infra.setPlanetTaxBps(planetId, 200); // 2%
        infra.setBlacklisted(planetId, bob, true);
        vm.stopPrank();

        assertTrue(infra.isBlacklisted(planetId, bob));

        // Blacklisted Bob cannot place new order
        tokens.mint(bob, 1, 100);
        vm.startPrank(bob);
        fuel.approve(address(market), 100e18);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BlacklistedByPlanet.selector, planetId, bob));
        market.placeOrder(planetId, 1, 10, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        // PlanetNFT transferFrom resets blacklist O(1)
        vm.prank(alice);
        planets.transferFrom(alice, carol, planetId);
        assertFalse(infra.isBlacklisted(planetId, bob));

        // Now Bob can place order
        vm.startPrank(bob);
        uint256 orderId = market.placeOrder(planetId, 1, 10, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        // Carol (new planet owner) hikes tax to 1000 bps (10%), Alice's fillOrder with maxBuyerTaxBps=500 reverts!
        vm.prank(carol);
        infra.setPlanetTaxBps(planetId, 1000);

        vm.startPrank(alice);
        fuel.approve(address(market), 100e18);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BuyerTaxExceedsMax.selector, uint16(1000), uint16(500)));
        market.fillOrder(orderId, 5, 500);
        vm.stopPrank();

        // Even if Carol re-blacklists Bob, Bob can unconditionally cancelOrder
        vm.startPrank(carol);
        infra.setBlacklisted(planetId, bob, true);
        vm.stopPrank();

        vm.prank(bob);
        market.cancelOrder(orderId);
        assertEq(tokens.balanceOf(bob, 1), 100);
    }
}
