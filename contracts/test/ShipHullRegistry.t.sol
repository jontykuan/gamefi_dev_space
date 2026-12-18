// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

/// @notice R-02 ShipHullRegistry unit & adversarial tests.
contract ShipHullRegistryTest is Test {
    ShipHullRegistry public hulls;
    ResourceRegistry public resources;
    GameConfig public config;
    FleetStateMachine public fsm;
    DirectionTokens public tokens;
    FuelToken public fuel;
    CargoLedger public ledger;
    PioneerShipNFT public pioneer;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        hulls = new ShipHullRegistry();
        resources = new ResourceRegistry();
        config = new GameConfig();
        fsm = new FleetStateMachine();
        tokens = new DirectionTokens();
        fuel = new FuelToken();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));

        ledger.setGameConfig(address(config));
        ledger.setResourceRegistry(address(resources));
        ledger.setShipHullRegistry(address(hulls));
        ledger.setAuthorizedModule(address(this), true);

        pioneer.setShipHullRegistry(address(hulls));
        fsm.setAuthorizedModule(address(pioneer), true);
        fuel.setMinter(address(pioneer), true);
    }

    function testGetShipHullClosedBetaModels() public {
        ShipHullRegistry.ShipHull memory h0 = hulls.getShipHull(0);
        assertEq(h0.hullModelId, 0);
        assertEq(uint8(h0.shipClass), uint8(IFleetState.ShipClass.Civilian));
        assertEq(h0.tier, 0);
        assertEq(h0.moduleSlots, 1);
        assertEq(h0.cargoCapacity, 400); // S-12e
        assertEq(h0.miningBonusBps, 5_000); // S-12e
        assertEq(h0.salvageRecoveryBps, 10_000);
        assertTrue(h0.isSoulbound);
        assertTrue(h0.enabled);

        ShipHullRegistry.ShipHull memory h101 = hulls.getShipHull(101);
        assertEq(uint8(h101.shipClass), uint8(IFleetState.ShipClass.Assault));
        assertEq(h101.tier, 1);
        assertEq(h101.moduleSlots, 2);
        assertEq(h101.cargoCapacity, 600);
        assertEq(h101.miningBonusBps, 10_000);
        assertEq(h101.salvageRecoveryBps, 10_000);
        assertFalse(h101.isSoulbound);
        assertTrue(h101.enabled);

        ShipHullRegistry.ShipHull memory h201 = hulls.getShipHull(201);
        assertEq(uint8(h201.shipClass), uint8(IFleetState.ShipClass.Shield));
        assertEq(h201.cargoCapacity, 1_600);
        assertEq(h201.miningBonusBps, 10_000);
        assertEq(h201.salvageRecoveryBps, 10_000);
        assertFalse(h201.isSoulbound);
        assertTrue(h201.enabled);

        ShipHullRegistry.ShipHull memory h301 = hulls.getShipHull(301);
        assertEq(uint8(h301.shipClass), uint8(IFleetState.ShipClass.Disruptor));
        assertEq(h301.cargoCapacity, 800);
        assertEq(h301.miningBonusBps, 10_000);
        assertEq(h301.salvageRecoveryBps, 10_000);
        assertFalse(h301.isSoulbound);
        assertTrue(h301.enabled);

        uint16[] memory ids = hulls.getRegisteredHullIds();
        assertEq(ids.length, 4);

        vm.expectRevert(abi.encodeWithSelector(ShipHullRegistry.HullModelNotRegistered.selector, 999));
        hulls.getShipHull(999);
    }

    function testCombatMathThreeWarshipCounter14x() public view {
        CombatMath.ShipUnit memory assault = hulls.toCombatUnit(101);
        CombatMath.ShipUnit memory shield = hulls.toCombatUnit(201);
        CombatMath.ShipUnit memory disruptor = hulls.toCombatUnit(301);

        // Verify RPS cycle: Assault > Disruptor > Shield > Assault
        assertTrue(CombatMath.isCounter(assault.shipClass, disruptor.shipClass));
        assertTrue(CombatMath.isCounter(disruptor.shipClass, shield.shipClass));
        assertTrue(CombatMath.isCounter(shield.shipClass, assault.shipClass));

        assertFalse(CombatMath.isCounter(disruptor.shipClass, assault.shipClass));
        assertFalse(CombatMath.isCounter(shield.shipClass, disruptor.shipClass));
        assertFalse(CombatMath.isCounter(assault.shipClass, shield.shipClass));

        // Verify exact 1.4x (14/10) raw damage multiplier before shield mitigation (defenderShield = 0 isolates pure multiplier)
        uint256 dmgAssaultVsDisruptor = CombatMath.computeDamage(assault.shipClass, assault.attack, disruptor.shipClass, 0);
        uint256 dmgAssaultBase = CombatMath.computeDamage(assault.shipClass, assault.attack, assault.shipClass, 0);
        assertEq(dmgAssaultVsDisruptor, (dmgAssaultBase * 14) / 10);

        uint256 dmgDisruptorVsShield = CombatMath.computeDamage(disruptor.shipClass, disruptor.attack, shield.shipClass, 0);
        uint256 dmgDisruptorBase = CombatMath.computeDamage(disruptor.shipClass, disruptor.attack, disruptor.shipClass, 0);
        assertEq(dmgDisruptorVsShield, (dmgDisruptorBase * 14) / 10);

        uint256 dmgShieldVsAssault = CombatMath.computeDamage(shield.shipClass, shield.attack, assault.shipClass, 0);
        uint256 dmgShieldBase = CombatMath.computeDamage(shield.shipClass, shield.attack, shield.shipClass, 0);
        assertEq(dmgShieldVsAssault, (dmgShieldBase * 14) / 10);

        // Verify full duel pair resolution with actual hull stats
        // Assault (180 * 14 / 10 = 252) vs Disruptor (shield 300): reduced = (252+1)/2 = 126 <= 300 => 1 dmg
        // Disruptor (150) vs Assault (shield 200): reduced = (150+1)/2 = 75 <= 200 => 1 dmg
        // Test also with shield = 50 where reduced > defenderShield:
        // Assault vs Disruptor (shield 50): reduced = 126 > 50 => 126 - 5 = 121
        uint256 dmgAtoDLowShield = CombatMath.computeDamage(assault.shipClass, assault.attack, disruptor.shipClass, 50);
        assertEq(dmgAtoDLowShield, 121);
        (CombatMath.ShipUnit memory aOut, CombatMath.ShipUnit memory dOut) = CombatMath.resolveDuelPair(assault, disruptor);
        assertEq(dOut.hp, disruptor.hp - 1);
        assertEq(aOut.hp, assault.hp - 1);
    }

    function testShieldHull1600CapacityStillHardLocks16LootableSlots() public {
        uint256 fleetId = fsm.createFleet(alice, 1, bytes32(uint256(1)));
        ledger.setFleetHullModel(fleetId, 201); // Shield T1 => 1,600 capacity

        (uint256 usedSlots, uint256 maxSlots, uint256 usedCap, uint256 maxCap) = ledger.getCargoUsage(fleetId);
        assertEq(usedSlots, 0);
        assertEq(maxSlots, 16);
        assertEq(usedCap, 0);
        assertEq(maxCap, 1_600);

        // Load 1,500 weight of Resonance Crystal (ID 2, unitWeight = 1) => exceeds default 1,000, succeeds under Shield 1,600
        ledger.creditFleetCargo(fleetId, 2, 1_500);
        (, , usedCap, maxCap) = ledger.getCargoUsage(fleetId);
        assertEq(usedCap, 1_500);
        assertEq(maxCap, 1_600);

        // Exceeding 1,600 reverts CargoCapacityExceeded
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoCapacityExceeded.selector, fleetId, 1_500, 101, 1_600));
        ledger.creditFleetCargo(fleetId, 2, 101);

        // Clear cargo and verify 16 distinct lootable resource types hard-lock still holds even with 1,600 capacity
        ledger.clearFleetCargo(fleetId);
        for (uint16 rid = 1; rid <= 16; ++rid) {
            ledger.creditFleetCargo(fleetId, rid, 1);
        }
        (usedSlots, maxSlots, usedCap, maxCap) = ledger.getCargoUsage(fleetId);
        assertEq(usedSlots, 16);
        assertEq(maxSlots, 16);
        assertLt(usedCap, 1_600); // Plenty of weight remaining, yet slots are full

        // 17th distinct lootable resource MUST revert even though capacity has >1,500 headroom
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoSlotLimitExceeded.selector, fleetId, 17));
        ledger.creditFleetCargo(fleetId, 17, 1);

        // Non-lootable axis token (10001) still does NOT consume the 16 lootable slots
        ledger.creditFleetCargo(fleetId, 10_001, 5);
        (usedSlots, , , ) = ledger.getCargoUsage(fleetId);
        assertEq(usedSlots, 16);
    }

    function testPioneerHullIsSoulboundTransferReverts() public {
        assertTrue(hulls.isSoulboundHull(0));
        assertFalse(hulls.isSoulboundHull(101));
        assertFalse(hulls.isSoulboundHull(201));
        assertFalse(hulls.isSoulboundHull(301));

        vm.startPrank(alice);
        pioneer.claimStarterPack();
        fuel.approve(address(pioneer), pioneer.PIONEER_MINT_COST());
        (uint256 tokenId,) = pioneer.mintPioneerShip(1, bytes32(uint256(42)));

        vm.expectRevert(PioneerShipNFT.PioneerNonTransferable.selector);
        pioneer.transferFrom(alice, bob, tokenId);

        vm.expectRevert(PioneerShipNFT.PioneerNonTransferable.selector);
        pioneer.safeTransferFrom(alice, bob, tokenId);
        vm.stopPrank();
    }

    function testRegisterDecoupledTierModelAndDisableGuard() public {
        // Register Assault T2 (hullModelId = 102) without adding a new ShipClass enum value
        hulls.registerShipHull(
            ShipHullRegistry.ShipHull({
                hullModelId: 102,
                code: "HULL_ASSAULT_T2",
                name: unicode"重型突擊艦",
                shipClass: IFleetState.ShipClass.Assault,
                tier: 2,
                moduleSlots: 3,
                hp: 1_500,
                shield: 320,
                attack: 240,
                speedBps: 11_500,
                fuelBurnBps: 11_000,
                cargoCapacity: 1_200,
                miningBonusBps: 0,
                salvageRecoveryBps: 0,
                isSoulbound: false,
                enabled: false,
                exists: true
            })
        );

        assertFalse(hulls.isHullEnabled(102));
        vm.expectRevert(abi.encodeWithSelector(ShipHullRegistry.HullModelDisabled.selector, 102));
        hulls.toCombatUnit(102);

        uint256 fleetId = fsm.createFleet(alice, 1, bytes32(uint256(2)));
        vm.expectRevert(abi.encodeWithSelector(ShipHullRegistry.HullModelDisabled.selector, 102));
        ledger.setFleetHullModel(fleetId, 102);

        hulls.setHullEnabled(102, true);
        assertTrue(hulls.isHullEnabled(102));
        ledger.setFleetHullModel(fleetId, 102);
        (, , , uint256 maxCap) = ledger.getCargoUsage(fleetId);
        assertEq(maxCap, 1_200);
    }
}
