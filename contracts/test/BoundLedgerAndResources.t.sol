// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {DeepSpaceTrade} from "../src/world/DeepSpaceTrade.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";

contract MockS01CoordHasher is ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure returns (bytes32) {
        return keccak256(abi.encodePacked(x, y, z, salt));
    }
}

/// @notice S-01 Bound Starter Asset Ledger + Resource Registry Completion (ID6 rename, ID7, ID8) tests.
contract BoundLedgerAndResourcesTest is Test {
    ResourceRegistry public registry;
    GameConfig public config;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PioneerShipNFT public pioneer;
    PlanetNFT public planets;
    PlanetInfra public infra;
    OrderbookMarket public market;
    DeepSpaceTrade public deepSpaceTrade;
    DerelictSalvage public derelictSalvage;
    MainPlanetPool public mainPool;
    LocalBlockhashBeacon public beacon;
    MockS01CoordHasher public hasher;
    Exploration public exploration;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.roll(100);

        registry = new ResourceRegistry();
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));
        deepSpaceTrade = new DeepSpaceTrade(address(fsm), address(ledger), address(fuel), address(config));
        derelictSalvage = new DerelictSalvage(address(fsm), address(ledger), address(fuel), address(config));
        mainPool = new MainPlanetPool(address(pioneer), address(fsm), address(fuel), address(ledger), address(config));
        beacon = new LocalBlockhashBeacon();
        hasher = new MockS01CoordHasher();
        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));

        ledger.setGameConfig(address(config));
        ledger.setFuelToken(address(fuel));
        ledger.setResourceRegistry(address(registry));
        ledger.setAuthorizedModule(address(this), true);
        ledger.setAuthorizedModule(address(pioneer), true);
        ledger.setAuthorizedModule(address(mainPool), true);
        ledger.setAuthorizedModule(address(exploration), true);
        ledger.setAuthorizedModule(address(derelictSalvage), true);

        pioneer.setCargoLedger(address(ledger));
        fsm.setAuthorizedModule(address(pioneer), true);
        fsm.setAuthorizedModule(address(mainPool), true);
        fsm.setAuthorizedModule(address(exploration), true);
        fsm.setAuthorizedModule(address(derelictSalvage), true);
        fsm.setAuthorizedModule(address(deepSpaceTrade), true);

        mainPool.setBoundOutputEnabled(true);
        mainPool.setTradableOutputEnabled(false);
        exploration.setCargoLedger(address(ledger));
        planets.setMinter(address(exploration), true);
        fuel.setMinter(address(exploration), true);
        fuel.setMinter(address(mainPool), true);

        infra.setGameConfig(address(config));
        infra.setResourceRegistry(address(registry));
        infra.setAuthorizedMarket(address(market), true);
        market.setCargoLedger(address(ledger));
        market.setGameConfig(address(config));
        ledger.setAuthorizedModule(address(market), true);
        fuel.setMinter(address(market), true);
        tokens.setOperator(address(market), true);
        tokens.setOperator(address(ledger), true);
    }

    function testS01_EightResourcesId6RenameId7Id8AndCommGate() public view {
        uint16[] memory ids = registry.getRegisteredResourceIds();
        assertEq(ids.length, 8);

        ResourceRegistry.ResourceDef memory r6 = registry.getResource(6);
        assertEq(r6.code, "AETHERIUM_CRYSTAL");
        assertEq(r6.name, unicode"乙金晶");
        assertEq(r6.unitWeight, 10);
        assertEq(r6.minCommForTransfer, 3);

        ResourceRegistry.ResourceDef memory r7 = registry.getResource(7);
        assertEq(r7.code, "SUPERCONDUCTING_CLUSTER");
        assertEq(r7.name, unicode"超導晶簇");
        assertEq(r7.unitWeight, 4);
        assertEq(r7.minCommForTransfer, 0);

        ResourceRegistry.ResourceDef memory r8 = registry.getResource(8);
        assertEq(r8.code, "SINGULARITY_DUST");
        assertEq(r8.name, unicode"奇點塵");
        assertEq(r8.unitWeight, 8);
        assertEq(r8.minCommForTransfer, 3);
    }

    function testS01_StarterPackAndMainPoolCreditBoundAndPriorityDeductionOrder() public {
        // 1. Starter pack 100 FUEL -> boundBalance[alice][0] = 100e18, unbound FUEL = 0
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        assertEq(ledger.getBoundBalance(alice, 0), 100e18);
        assertEq(fuel.balanceOf(alice), 0);

        // 2. Mint Pioneer Ship consumes 20 FUEL from bound -> 80e18 bound left
        (, uint256 fPioneer) = pioneer.mintPioneerShip(0, keccak256("alice_pioneer"));
        assertEq(ledger.getBoundBalance(alice, 0), 80e18);
        vm.stopPrank();
        fsm.setDockedPlanet(fPioneer, 1);
        vm.startPrank(alice);

        // 3. MainPlanetPool output credits boundBalance (not unbound FUEL)
        mainPool.startMining(fPioneer);
        vm.warp(block.timestamp + 2 hours);
        uint256 reward = mainPool.claimMainPoolReward();
        assertEq(reward, 36e18);
        assertEq(ledger.getBoundBalance(alice, 0), 116e18);
        assertEq(fuel.balanceOf(alice), 0);
        vm.stopPrank();

        // 4. Priority deduction order: give Alice 50e18 unbound FUEL, spend 140e18 -> consumes 116e18 bound FIRST, then 24e18 unbound
        fuel.mint(alice, 50e18);
        vm.prank(alice);
        fuel.approve(address(ledger), type(uint256).max);

        (uint256 usedBound, uint256 usedUnbound) = ledger.consumeAssetBoundFirst(alice, 0, 140e18);
        assertEq(usedBound, 116e18);
        assertEq(usedUnbound, 24e18);
        assertEq(ledger.getBoundBalance(alice, 0), 0);
        assertEq(fuel.balanceOf(alice), 26e18);

        // 5. Same priority deduction order for resource ID 1 (Silicon Iron)
        ledger.creditBound(alice, 1, 30);
        tokens.mint(alice, 1, 50);
        (uint256 bRes, uint256 uRes) = ledger.consumeAssetBoundFirst(alice, 1, 45);
        assertEq(bRes, 30);
        assertEq(uRes, 15);
        assertEq(ledger.getBoundBalance(alice, 1), 0);
        assertEq(tokens.balanceOf(alice, 1), 35);
    }

    function testS01_BoundForbiddenTransferOrderFakeTradeGovernanceTreasury() public {
        vm.prank(alice);
        pioneer.claimStarterPack(); // 100e18 bound FUEL, 0 unbound
        ledger.creditBound(alice, 1, 50); // 50 bound Silicon Iron, 0 unbound

        // 1. Transfer bound reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CargoLedger.BoundAssetNonTransferable.selector, alice, 0));
        ledger.transferBound(bob, 0, 10e18);

        // 2. Treasury deposit reverts
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(CargoLedger.BoundAssetForbiddenForAction.selector, alice, 0, "TREASURY_DEPOSIT")
        );
        ledger.depositBoundToTreasury(0, 10e18);

        // 3. Governance threshold excludes bound FUEL
        assertEq(ledger.getGovernanceEligibleBalance(alice), 0);

        // 4. Orderbook placeOrder (R-08): listing fee can use bound FUEL; bound resource order reverts on outer planet
        //    or at main planet when mainPlanetTradeEnabled is turned off
        uint256 p1 = planets.mintPlanet(bob, 1, 1, 10_000, 2);
        uint256 pOuter = planets.mintPlanet(bob, 2, 1, 10_000, 2);
        vm.startPrank(bob);
        infra.setInfraLevel(p1, 2);
        infra.setInfraLevel(pOuter, 2);
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BoundAssetForbiddenForOrder.selector, alice, 1));
        market.placeOrder(pOuter, 1, 10, 1e18, uint64(block.number + 100));

        config.setMainPlanetTradeEnabled(false);
        fuel.mint(alice, 20e18);
        vm.startPrank(alice);
        fuel.approve(address(market), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(OrderbookMarket.BoundAssetForbiddenForOrder.selector, alice, 1));
        market.placeOrder(p1, 1, 10, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        // 5. Fake trade with only bound FUEL reverts BoundAssetForbiddenForFakeTrade
        vm.prank(alice);
        fuel.transfer(bob, 20e18); // drain unbound FUEL back to 0
        uint256 fAlice = fsm.createFleet(alice, 1, bytes32(uint256(1)));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(DeepSpaceTrade.BoundAssetForbiddenForFakeTrade.selector, alice));
        deepSpaceTrade.executeFakeTrade(fAlice);
    }

    function testS01_BoundExcludedFromLootSnapshotAndDerelictSalvagePool() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fAlice) = pioneer.mintPioneerShip(5, keccak256("alice_derelict"));
        vm.stopPrank();

        // Alice has 80e18 bound FUEL + 50 bound Silicon Iron, plus 10 unbound Silicon Iron in fleetCargo
        ledger.creditBound(alice, 1, 50);
        ledger.creditFleetCargo(fAlice, 1, 10);

        // Loot snapshot contains ONLY the 10 unbound cargo units (0 bound assets!)
        (uint16[] memory snapIds, uint256[] memory snapAmts) = ledger.getFleetCargoSnapshot(fAlice);
        assertEq(snapIds.length, 1);
        assertEq(snapIds[0], 1);
        assertEq(snapAmts[0], 10);

        // Fleet becomes derelict after 7 days -> Bob scans & salvages
        vm.warp(block.timestamp + 7 days + 1);
        derelictSalvage.markDerelict(fAlice);

        uint256 fBob = fsm.createFleet(bob, 5, keccak256("bob_salvager"));
        fuel.mint(bob, 50e18);
        vm.startPrank(bob);
        fuel.approve(address(derelictSalvage), type(uint256).max);
        derelictSalvage.scanDerelict(fBob, fAlice);
        uint256 salvaged = derelictSalvage.salvageDerelict(fBob, fAlice);
        vm.stopPrank();

        // Bob only salvaged the 10 unbound cargo units; Alice's boundBalance is untouched!
        assertEq(salvaged, 10);
        assertEq(ledger.getFleetCargo(fBob, 1), 10);
        assertEq(ledger.getBoundBalance(alice, 0), 80e18);
        assertEq(ledger.getBoundBalance(alice, 1), 50);
    }

    function testS01_ExploreRefundStaysBoundZeroLaundering() public {
        bytes32 salt = keccak256("salt1");
        bytes32 coordHash = hasher.hashCoord(100, 200, 300, salt);

        vm.startPrank(alice);
        pioneer.claimStarterPack(); // 100e18 bound
        (, uint256 fPioneer) = pioneer.mintPioneerShip(1, coordHash); // 80e18 bound left

        // Explore costs 55e18 -> paid from bound -> 25e18 bound left, 0 unbound
        (bytes32 chunkId,) = exploration.exploreChunk(fPioneer, 100, 200, 300, salt);
        assertEq(ledger.getBoundBalance(alice, 0), 25e18);
        assertEq(fuel.balanceOf(alice), 0);

        // Finalize explore -> 10e18 refund/relay stays BOUND (35e18 bound, 0 unbound FUEL — zero laundering!)
        vm.roll(block.number + 5);
        vm.warp(block.timestamp + 30);
        exploration.finalizeExplore(chunkId, "");
        vm.stopPrank();

        assertEq(ledger.getBoundBalance(alice, 0), 35e18);
        assertEq(fuel.balanceOf(alice), 0);
    }
}
