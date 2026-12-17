// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";

contract ResourceRegistryTest is Test {
    GameConfig public config;
    ResourceRegistry public registry;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetInfra public infra;
    OrderbookMarket public market;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        registry = new ResourceRegistry();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));

        ledger.setGameConfig(address(config));
        ledger.setResourceRegistry(address(registry));
        infra.setGameConfig(address(config));
        infra.setResourceRegistry(address(registry));
        infra.setAuthorizedMarket(address(market), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(market), true);
        fuel.setMinter(address(market), true);
    }

    /// @notice Verifies 6 finalized resources, getResource(id) view, and ResourceRegistered event.
    function test_R01_SixFinalizedResourcesGetResourceAndEvent() public {
        uint16[] memory ids = registry.getRegisteredResourceIds();
        assertEq(ids.length, 8);

        ResourceRegistry.ResourceDef memory r1 = registry.getResource(1);
        assertEq(r1.code, "SILICON_IRON");
        assertEq(r1.unitWeight, 2);
        assertTrue(r1.isLootable);
        assertEq(r1.minCommForTransfer, 0);

        assertEq(registry.getResource(2).unitWeight, 1); // 振晶
        assertEq(registry.getResource(3).unitWeight, 2); // 亞空間原液
        assertEq(registry.getResource(4).unitWeight, 3); // 海克斯鋼
        assertEq(registry.getResource(5).unitWeight, 5); // 重子核

        ResourceRegistry.ResourceDef memory r6 = registry.getResource(6);
        assertEq(r6.code, "AETHERIUM_CRYSTAL");
        assertEq(r6.unitWeight, 10);
        assertTrue(r6.isLootable);
        assertEq(r6.minCommForTransfer, 3);

        vm.expectEmit(true, false, false, true, address(registry));
        emit ResourceRegistry.ResourceRegistered(9, "NON_LOOT_ITEM", "Badge", 2, false, 0);
        registry.registerResource(9, "NON_LOOT_ITEM", "Badge", 2, false, 0);

        ResourceRegistry.ResourceDef memory r9 = registry.getResource(9);
        assertEq(r9.unitWeight, 2);
        assertFalse(r9.isLootable);
    }

    /// @notice unitWeight==0, id==0, or axis ID collision 10001..10003 reverts; non-owner reverts.
    function test_R01_ZeroUnitWeightAndAxisCollisionRevert() public {
        vm.expectRevert(abi.encodeWithSelector(ResourceRegistry.InvalidUnitWeight.selector, 10));
        registry.registerResource(10, "ZERO_W", "Zero", 0, true, 0);

        vm.expectRevert(abi.encodeWithSelector(ResourceRegistry.InvalidResourceId.selector, 0));
        registry.registerResource(0, "ZERO_ID", "ZeroId", 1, true, 0);

        for (uint16 axisId = 10_001; axisId <= 10_003; ++axisId) {
            vm.expectRevert(abi.encodeWithSelector(ResourceRegistry.ReservedAxisIdCollision.selector, axisId));
            registry.registerResource(axisId, "AXIS", "Axis", 1, false, 0);
        }

        vm.prank(alice);
        vm.expectRevert();
        registry.registerResource(8, "UNAUTH", "Unauth", 1, true, 0);
    }

    /// @notice CargoLedger enforces unitWeight capacity; non-isLootable axis tokens (10001..10003)
    ///         do NOT occupy the 16 lootable slots.
    function test_R01_CargoLedgerWeightedCapacityAndNonLootableAxisSlots() public {
        uint256 f1 = fsm.createFleet(alice, 1, keccak256("f1"));

        // ID 6 has unitWeight = 10: 95 units => weight 950 <= 1,000
        ledger.creditFleetCargo(f1, 6, 95);
        (uint256 usedSlots, uint256 maxSlots, uint256 usedWeight, uint256 maxCap) = ledger.getCargoUsage(f1);
        assertEq(usedSlots, 1);
        assertEq(maxSlots, 16);
        assertEq(usedWeight, 950);
        assertEq(maxCap, 1_000);

        // +6 units of ID 6 => +60 weight => 1,010 > 1,000 reverts CargoCapacityExceeded
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoCapacityExceeded.selector, f1, 950, 60, 1_000));
        ledger.creditFleetCargo(f1, 6, 6);

        // New fleet: fill all 16 lootable slots (IDs 1..16, 1 unit each)
        uint256 f2 = fsm.createFleet(alice, 1, keccak256("f2"));
        for (uint16 rid = 1; rid <= 16; ++rid) {
            ledger.creditFleetCargo(f2, rid, 1);
        }
        assertEq(ledger.getFleetResourceIds(f2).length, 16);

        // 17th lootable resource reverts CargoSlotLimitExceeded
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoSlotLimitExceeded.selector, f2, 17));
        ledger.creditFleetCargo(f2, 17, 1);

        // Non-lootable axis tokens (10001..10003) DO NOT consume the 16 lootable slots!
        ledger.creditFleetCargo(f2, uint16(tokens.AXIS_X()), 10);
        ledger.creditFleetCargo(f2, uint16(tokens.AXIS_Y()), 10);
        ledger.creditFleetCargo(f2, uint16(tokens.AXIS_Z()), 10);

        assertEq(ledger.getFleetResourceIds(f2).length, 16);
        assertEq(ledger.getFleetCargo(f2, uint16(tokens.AXIS_X())), 10);
        assertEq(ledger.getFleetCargo(f2, uint16(tokens.AXIS_Y())), 10);
        assertEq(ledger.getFleetCargo(f2, uint16(tokens.AXIS_Z())), 10);

        // Loot snapshot contains ONLY the 16 lootable resources (axis tokens excluded)
        (uint16[] memory snapIds,) = ledger.getFleetCargoSnapshot(f2);
        assertEq(snapIds.length, 16);

        // clearFleetCargo zeroes both lootable and non-lootable cargo cleanly
        ledger.clearFleetCargo(f2);
        assertEq(ledger.getFleetCargo(f2, uint16(tokens.AXIS_X())), 0);
        (,, uint256 clearedWeight,) = ledger.getCargoUsage(f2);
        assertEq(clearedWeight, 0);
    }

    /// @notice ID 6 (Aetherium Ore) inter-planet transfer reverts when planet has < 3 comm facilities, succeeds at 3.
    function test_R01_Id6InterPlanetTransferRequiresThreeCommFacilities() public {
        uint256 planetId = planets.mintPlanet(alice, 1, 6, 100_000, 3);
        fuel.mint(bob, 1_000e18);
        tokens.mint(bob, 1, 100);
        tokens.mint(bob, 6, 100);

        // Lv.1 (< 3 comm): ID 1 succeeds, ID 6 reverts InsufficientCommForResourceTransfer
        vm.prank(alice);
        infra.setInfraLevel(planetId, 1);
        assertTrue(infra.canTransferResource(planetId, 1));
        assertFalse(infra.canTransferResource(planetId, 6));

        vm.startPrank(bob);
        fuel.approve(address(market), 100e18);
        market.placeOrder(planetId, 1, 10, 1e18, uint64(block.number + 100));

        vm.expectRevert(
            abi.encodeWithSelector(PlanetInfra.InsufficientCommForResourceTransfer.selector, planetId, 6, 1, 3)
        );
        market.placeOrder(planetId, 6, 10, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        // Lv.2 (still < 3 comm): ID 6 still reverts
        vm.prank(alice);
        infra.setInfraLevel(planetId, 2);
        assertFalse(infra.canTransferResource(planetId, 6));

        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetInfra.InsufficientCommForResourceTransfer.selector, planetId, 6, 2, 3)
        );
        market.placeOrder(planetId, 6, 10, 1e18, uint64(block.number + 100));

        // Lv.3 (3 comm facilities): ID 6 succeeds and consumes weight = 10 * 10 = 100
        vm.prank(alice);
        infra.setInfraLevel(planetId, 3);
        assertTrue(infra.canTransferResource(planetId, 6));

        vm.prank(bob);
        market.placeOrder(planetId, 6, 10, 1e18, uint64(block.number + 100));
        // Bob used 10*2 (ID1) + 10*10 (ID6) = 120 weight out of 25,000
        assertEq(infra.getRemainingDailyQuota(planetId, bob), 25_000 - 120);
    }
}
