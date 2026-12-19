// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {ShipRepair} from "../src/core/ShipRepair.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetVaultAndRepairBay} from "../src/world/PlanetVaultAndRepairBay.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract PlanetVaultAndRepairBayTest is Test {
    GameConfig public config;
    ResourceRegistry public resourceRegistry;
    ShipHullRegistry public hullRegistry;
    FleetStateMachine public fsm;
    FleetRoster public roster;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    ShipModuleManager public modules;
    ShipRepair public repair;
    PlanetNFT public planets;
    PlanetInfra public infra;
    PlanetDocking public docking;
    PlanetVaultAndRepairBay public vaultBay;

    address public alice = address(0xA11CE);
    address public planetOwner = address(0xCAFE);

    uint256 public outerPlanetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        resourceRegistry = new ResourceRegistry();
        hullRegistry = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        modules = new ShipModuleManager(
            address(fsm), address(ledger), address(hullRegistry), address(fuel), address(tokens)
        );
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        docking = new PlanetDocking(address(fsm), 8);
        vaultBay = new PlanetVaultAndRepairBay(
            address(planets), address(infra), address(fsm), address(ledger), address(tokens)
        );
        repair = new ShipRepair(address(fsm), address(roster), address(ledger), address(fuel), address(planets));

        ledger.setGameConfig(address(config));
        ledger.setResourceRegistry(address(resourceRegistry));
        ledger.setShipHullRegistry(address(hullRegistry));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(vaultBay), true);
        ledger.setAuthorizedModule(address(modules), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(repair), true);

        roster.setGameConfig(address(config));
        roster.setShipHullRegistry(address(hullRegistry));
        roster.setAuthorizedModule(address(repair), true);

        fsm.setAuthorizedModule(address(vaultBay), true);
        fsm.setAuthorizedModule(address(modules), true);
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(repair), true);

        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(vaultBay), true);
        tokens.setOperator(address(modules), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setPlanetInfra(address(infra));

        vaultBay.setShipModuleManager(address(modules));
        repair.setRepairBayProvider(address(vaultBay));

        planets.mintPlanet(planetOwner, 0, 1, 100_000, 3); // ID 1 (main)
        outerPlanetId = planets.mintPlanet(planetOwner, 5, 1, 50_000, 3); // ID 2 (outer)
    }

    function testS05a_AuxSlotsRepairBayLv1To3AndDecoupledShipRepairIntegration() public {
        // Infra Lv.0 -> auxSlotCap = 0 -> building Repair Bay reverts RepairBayRequiresInfraLevel
        assertEq(infra.getAuxSlotCap(outerPlanetId), 0);
        assertFalse(vaultBay.hasRepairBay(outerPlanetId));
        assertEq(vaultBay.getRepairBayLevel(outerPlanetId), 0);

        vm.prank(planetOwner);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetVaultAndRepairBay.RepairBayRequiresInfraLevel.selector, outerPlanetId, 0, 1)
        );
        vaultBay.buildOrUpgradeRepairBay(outerPlanetId);

        // Fund planet owner & upgrade Infra Lv.1 -> Lv.2 -> Lv.3, building Repair Bay Lv.1 -> Lv.2 -> Lv.3
        fuel.mint(planetOwner, 1_000e18);
        tokens.mint(planetOwner, 4, 300);
        tokens.mint(planetOwner, 7, 100);

        vm.startPrank(planetOwner);
        fuel.approve(address(ledger), type(uint256).max);
        infra.setInfraLevel(outerPlanetId, 1);
        assertEq(infra.getAuxSlotCap(outerPlanetId), 1);
        vaultBay.buildOrUpgradeRepairBay(outerPlanetId);
        assertEq(vaultBay.getRepairBayLevel(outerPlanetId), 1);
        assertEq(vaultBay.activeAuxCount(outerPlanetId), 1);
        assertTrue(vaultBay.hasRepairBay(outerPlanetId));

        infra.setInfraLevel(outerPlanetId, 2);
        assertEq(infra.getAuxSlotCap(outerPlanetId), 2);
        vaultBay.buildOrUpgradeRepairBay(outerPlanetId);
        assertEq(vaultBay.getRepairBayLevel(outerPlanetId), 2);

        infra.setInfraLevel(outerPlanetId, 3);
        assertEq(infra.getAuxSlotCap(outerPlanetId), 3);
        vaultBay.buildOrUpgradeRepairBay(outerPlanetId);
        assertEq(vaultBay.getRepairBayLevel(outerPlanetId), 3);
        vm.stopPrank();

        // Decoupled R-07 ShipRepair reads Lv.3 directly via IRepairBayProvider -> 15% fee, 75% material cost
        uint256 fAlice = fsm.createFleet(alice, 5, keccak256("bay_client"));
        CombatMath.ShipUnit memory dmgUnit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault, hp: 10, maxHp: 100, attack: 40, shield: 10
        });
        roster.appendShipUnit(fAlice, 101, dmgUnit);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, outerPlanetId);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, outerPlanetId, 168, type(uint256).max);

        ShipRepair.RepairQuote memory q = repair.quoteRepair(fAlice, 0);
        assertEq(q.bayLevel, 3);
        assertEq(q.bayFeeBps, 1_500);
        assertEq(q.materialCostBps, 8_000);
    }

    function testS05a_PlanetVaultInfraLv2BoundGuardLootSnapshotExclusionAndAdversarialBlacklistLocks() public {
        uint256 fAlice = fsm.createFleet(alice, 5, keccak256("vault_fleet"));
        LegacyDockAlign.align(vm, planets, fsm, fAlice, outerPlanetId);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, outerPlanetId, 168, type(uint256).max);

        // 1. Infra Lv.1 < 2 -> reverts VaultRequiresInfraLevel2
        vm.prank(planetOwner);
        infra.setInfraLevel(outerPlanetId, 1);

        tokens.mint(alice, 1, 200);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetVaultAndRepairBay.VaultRequiresInfraLevel2.selector, outerPlanetId, 1)
        );
        vaultBay.depositToVault(outerPlanetId, fAlice, 1, 50);

        // Upgrade to Infra Lv.2
        vm.prank(planetOwner);
        infra.setInfraLevel(outerPlanetId, 2);

        // 2. Bound materials strictly forbidden in vault
        ledger.creditBound(alice, 2, 100);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetVaultAndRepairBay.BoundAssetForbiddenInVault.selector, alice, 2));
        vaultBay.depositToVault(outerPlanetId, fAlice, 2, 50);

        // 3. LootLocked blocks deposit
        ledger.setLootLocked(fAlice, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetVaultAndRepairBay.VaultDepositLootLocked.selector, fAlice));
        vaultBay.depositToVault(outerPlanetId, fAlice, 1, 50);
        ledger.setLootLocked(fAlice, false);

        // 4. Normal docked deposit succeeds and NEVER enters CargoLedger loot snapshot
        vm.prank(alice);
        vaultBay.depositToVault(outerPlanetId, fAlice, 1, 100);
        assertEq(vaultBay.vaultBalance(outerPlanetId, alice, 1), 100);
        (uint16[] memory snapIds,) = ledger.getFleetCargoSnapshot(fAlice);
        assertEq(snapIds.length, 0);

        // 5. TowImpounded blocks deposit
        uint256 fImp = fsm.createFleet(alice, 5, keccak256("imp_fleet"));
        ledger.setFleetHullModel(fImp, 101);
        LegacyDockAlign.align(vm, planets, fsm, fImp, outerPlanetId);
        vm.prank(alice);
        docking.dockAtPlanet(fImp, outerPlanetId, 168, type(uint256).max);
        ledger.creditBound(alice, 0, 100e18);
        vm.startPrank(alice);
        modules.installModule(fImp, modules.MODULE_TOW());
        modules.refillTowModule(fImp);
        docking.undock(fImp);
        modules.activateEmergencyTow(fImp, 10, 0, 0, bytes32(0), 1);
        assertTrue(modules.isTowImpounded(fImp));
        vm.stopPrank();
        // Even if docked at outerPlanetId while impounded, deposit reverts VaultDepositTowImpounded
        fsm.setDockedPlanet(fImp, outerPlanetId);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetVaultAndRepairBay.VaultDepositTowImpounded.selector, fImp));
        vaultBay.depositToVault(outerPlanetId, fImp, 1, 10);

        // 6. Infra Lv.3 Blacklist: deposit reverts BlacklistedByPlanet, withdraw ALWAYS succeeds even after undock!
        vm.startPrank(planetOwner);
        infra.setInfraLevel(outerPlanetId, 3);
        infra.setBlacklisted(outerPlanetId, alice, true);
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(PlanetVaultAndRepairBay.BlacklistedByPlanet.selector, outerPlanetId, alice)
        );
        vaultBay.depositToVault(outerPlanetId, fAlice, 1, 10);

        // Undock alice (or evicted) -> withdraw STILL succeeds cleanly!
        vm.startPrank(alice);
        docking.undock(fAlice);
        uint256 balBefore = tokens.balanceOf(alice, 1);
        vaultBay.withdrawFromVault(outerPlanetId, fAlice, 1, 100);
        assertEq(tokens.balanceOf(alice, 1) - balBefore, 100);
        assertEq(vaultBay.vaultBalance(outerPlanetId, alice, 1), 0);
        vm.stopPrank();
    }
}
