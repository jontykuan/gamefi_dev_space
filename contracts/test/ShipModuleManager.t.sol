// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {DeepSpaceTrade} from "../src/world/DeepSpaceTrade.sol";
import {GravityWaveRadar} from "../src/combat/GravityWaveRadar.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";
import {IMoveVerifier} from "../src/interfaces/IMoveVerifier.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract MockR03CoordHasher is ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure returns (bytes32) {
        return keccak256(abi.encodePacked(x, y, z, salt));
    }
}

contract MockR03Verifier is IMoveVerifier {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

/// @notice R-03 ShipModuleManager & distance-balance emergency tow unit & adversarial tests.
contract ShipModuleManagerTest is Test {
    ShipHullRegistry public hulls;
    FleetStateMachine public fsm;
    FleetRoster public roster;
    FuelToken public fuel;
    DirectionTokens public tokens;
    GameConfig public config;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetDocking public docking;
    DeepSpaceTrade public deepTrade;
    ShipModuleManager public modules;
    GravityWaveRadar public radar;
    LocalBlockhashBeacon public beacon;
    MockR03CoordHasher public hasher;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public rewardPool = address(0xBEEF);

    function setUp() public {
        vm.warp(1_700_000_000);
        hulls = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        config = new GameConfig();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 8);
        deepTrade = new DeepSpaceTrade(address(fsm), address(ledger), address(fuel), address(config));
        modules = new ShipModuleManager(
            address(fsm), address(ledger), address(hulls), address(fuel), address(tokens)
        );
        beacon = new LocalBlockhashBeacon();
        hasher = new MockR03CoordHasher();
        radar = new GravityWaveRadar(
            address(beacon), address(fsm), address(ledger), address(fuel), rewardPool, address(new MockR03Verifier())
        );

        ledger.setGameConfig(address(config));
        ledger.setFuelToken(address(fuel));
        ledger.setShipHullRegistry(address(hulls));
        ledger.setAuthorizedModule(address(this), true);
        ledger.setAuthorizedModule(address(modules), true);
        ledger.setAuthorizedModule(address(deepTrade), true);

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(modules), true);
        fsm.setAuthorizedModule(address(radar), true);
        fsm.setAuthorizedModule(address(deepTrade), true);
        fsm.setRadar(address(radar));

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));

        modules.setFleetRoster(address(roster));
        modules.setCoordHasher(address(hasher));
        modules.setPlanets(address(planets));

        radar.setShipModuleManager(address(modules));
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(modules), true);
    }

    function testR03_ModuleSlotsPioneerRadarGuardSingleTowAndRadarPingGate() public {
        uint256 p1 = planets.mintPlanet(alice, 1, 1, 10_000, 2);
        uint256 fPioneer = fsm.createFleet(alice, 1, keccak256("pioneer"));
        uint256 fAssault = fsm.createFleet(alice, 1, keccak256("assault"));
        ledger.setFleetHullModel(fPioneer, 0);
        ledger.setFleetHullModel(fAssault, 101); // 2 module slots

        // Undocked install reverts FleetMustBeDocked
        uint8 modTowInit = modules.MODULE_TOW();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.FleetMustBeDocked.selector, fPioneer));
        modules.installModule(fPioneer, modTowInit);

        // Dock both fleets
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fPioneer, p1);
        docking.dockAtPlanet(fPioneer, p1, 168, type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, fAssault, p1);
        docking.dockAtPlanet(fAssault, p1, 168, type(uint256).max);

        // Pioneer cannot equip Radar
        uint8 modRadar = modules.MODULE_RADAR();
        uint8 modTow = modules.MODULE_TOW();
        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.PioneerCannotEquipRadar.selector, fPioneer));
        modules.installModule(fPioneer, modRadar);

        vm.stopPrank();
        fuel.mint(alice, 200e18);
        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        // Pioneer equips 1 Tow module (uses 1/1 slot, does NOT occupy 16-slot cargo)
        modules.installModule(fPioneer, modTow);
        (uint256 usedCargoSlots,,,) = ledger.getCargoUsage(fPioneer);
        assertEq(usedCargoSlots, 0);

        // Second Tow module on same fleet reverts TowModuleAlreadyEquipped
        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.TowModuleAlreadyEquipped.selector, fPioneer));
        modules.installModule(fPioneer, modTow);

        vm.stopPrank();
        // GravityWaveRadar initiatePing without radar module reverts RadarModuleRequired
        fuel.mint(alice, 100e18);
        vm.startPrank(alice);
        fuel.approve(address(radar), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.RadarModuleRequired.selector, alice));
        radar.initiatePing(1, 1, "");

        // Assault equips Tow + Radar (2/2 slots); 3rd module reverts ModuleSlotsExceeded
        modules.installModule(fAssault, modTow);
        modules.installModule(fAssault, modRadar);
        assertTrue(modules.hasRadarEquipped(alice));
        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.ModuleSlotsExceeded.selector, fAssault, 2, 2));
        modules.installModule(fAssault, modRadar);
        vm.stopPrank();
    }

    function testR03_PrefillBoundFuelForbiddenStatesPoseidon2DistanceBalanceAndImpound() public {
        uint256 p1 = planets.mintPlanet(alice, 1, 1, 10_000, 2);
        bytes32 salt = keccak256("origin_salt");
        bytes32 originHash = hasher.hashCoord(300, 400, 0, salt); // distance to (0,0,0) = 500
        uint256 fPioneer = fsm.createFleet(alice, 5, originHash);
        uint256 fBob = fsm.createFleet(bob, 0, keccak256("bob_sector0"));
        ledger.setFleetHullModel(fPioneer, 0); // Pioneer exempt from T2

        // Give Alice 50 bound FUEL (0 unbound) -> prefill succeeds using bound FUEL!
        ledger.creditBound(alice, 0, 50e18);
        ledger.creditFleetCargo(fPioneer, 1, 10);

        fuel.mint(alice, 200e18);
        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, fPioneer, p1);
        docking.dockAtPlanet(fPioneer, p1, 168, type(uint256).max);
        modules.installModule(fPioneer, modules.MODULE_TOW());

        // Calling tow before refill reverts TowModuleNotCharged
        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.TowModuleNotCharged.selector, fPioneer));
        modules.activateEmergencyTow(fPioneer, 300, 400, 0, salt, 0);

        // Refill burns 50 bound FUEL
        modules.refillTowModule(fPioneer);
        assertEq(ledger.getBoundBalance(alice, 0), 0);
        assertTrue(modules.towCharged(fPioneer));
        docking.undock(fPioneer);
        vm.stopPrank();

        // Forbidden during InTransit
        fsm.transitionState(fPioneer, IFleetState.FleetState.InTransit);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ShipModuleManager.TowForbiddenInState.selector, fPioneer, IFleetState.FleetState.InTransit
            )
        );
        modules.activateEmergencyTow(fPioneer, 300, 400, 0, salt, 0);

        // Back to IdleExposed, test forbidden during active immunity cooldown
        fsm.transitionState(fPioneer, IFleetState.FleetState.IdleExposed);
        uint64 immuneUntil = uint64(block.timestamp + 4 hours);
        fsm.setImmunity(fPioneer, immuneUntil);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(ShipModuleManager.TowForbiddenDuringImmunity.selector, fPioneer, immuneUntil)
        );
        modules.activateEmergencyTow(fPioneer, 300, 400, 0, salt, 0);

        // Warp past immunity; forged origin coords revert InvalidOriginCoordHash
        vm.warp(immuneUntil + 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.InvalidOriginCoordHash.selector, fPioneer));
        modules.activateEmergencyTow(fPioneer, 100, 0, 0, salt, 0);

        // Authentic Poseidon2 origin (300, 400, 0) -> dist = 500, normal FUEL = 25e18, 1.4x = 35e18, T2 = 0 (Pioneer!)
        vm.prank(alice);
        (uint256 fuelDue, uint256 hexDue) = modules.activateEmergencyTow(fPioneer, 300, 400, 0, salt, 0);
        assertEq(fuelDue, 35e18);
        assertEq(hexDue, 0);
        assertFalse(modules.towCharged(fPioneer));
        assertTrue(modules.isTowImpounded(fPioneer));
        // TowImpounded occupies ZERO berths
        assertEq(fsm.getFleetInfo(fPioneer).dockedPlanetId, 0);

        // While TowImpounded: unloadCargo, DeepSpaceTrade, and abandonFleet ALL revert!
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoLootLocked.selector, fPioneer));
        ledger.unloadCargo(fPioneer, 1, 1, 5);

        vm.expectRevert(abi.encodeWithSelector(DeepSpaceTrade.CargoLockedForTrade.selector, fPioneer));
        deepTrade.createTradeOffer(fPioneer, fBob, 1, 5, 1e18, uint64(block.timestamp + 1 hours));

        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.FleetIsTowImpounded.selector, fPioneer));
        modules.abandonFleet(fPioneer);

        vm.stopPrank();
        // Pay balance (35 FUEL) -> releases TowImpounded & unlocks cargo
        fuel.mint(alice, 35e18);
        vm.startPrank(alice);
        fuel.approve(address(ledger), 35e18);
        modules.payTowBalance(fPioneer);
        vm.stopPrank();

        assertFalse(modules.isTowImpounded(fPioneer));
        assertFalse(ledger.isLootLocked(fPioneer));
    }

    function testR03_WarshipMultiShipBalanceBeaconProfitShareAndAbandonNoRefund() public {
        // Bob owns beacon planet pBeacon at (100, 0, 0), sector 2
        uint256 pBeacon = planets.mintPlanet(bob, 2, 1, 10_000, 2);
        modules.setPlanetCoord(pBeacon, 100, 0, 0, 2, keccak256("beacon_2"));

        bytes32 salt = keccak256("warship_salt");
        // Origin (1100, 0, 0) -> distance to (100, 0, 0) = 1,000
        bytes32 originHash = hasher.hashCoord(1_100, 0, 0, salt);
        uint256 fWar = fsm.createFleet(alice, 9, originHash);
        ledger.setFleetHullModel(fWar, 101); // Assault T1 (NOT Pioneer -> pays T2 Hex Steel!)

        // Roster with 3 ships -> balance scales by 3x!
        CombatMath.ShipUnit[] memory units = new CombatMath.ShipUnit[](3);
        units[0] = hulls.toCombatUnit(101);
        units[1] = hulls.toCombatUnit(101);
        units[2] = hulls.toCombatUnit(201);
        roster.setFleetRoster(fWar, units);

        uint256 pHome = planets.mintPlanet(alice, 1, 1, 10_000, 2);
        fuel.mint(alice, 500e18);
        tokens.mint(alice, 4, 100);

        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        fuel.approve(address(modules), type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, fWar, pHome);
        docking.dockAtPlanet(fWar, pHome, 168, type(uint256).max);
        modules.installModule(fWar, modules.MODULE_TOW());
        modules.refillTowModule(fWar);
        docking.undock(fWar);

        // dist = 1,000 -> normal FUEL = 50e18 -> 1.4x * 3 ships = 210e18 FUEL; T2 = ((1000/100)+1)*3 = 33 Hex Steel
        (uint256 fuelDue, uint256 hexDue) = modules.activateEmergencyTow(fWar, 1_100, 0, 0, salt, pBeacon);
        assertEq(fuelDue, 210e18);
        assertEq(hexDue, 33);

        // Pay tow balance: Bob receives 25% beacon share = 52.5e18 FUEL
        uint256 bobFuelBefore = fuel.balanceOf(bob);
        uint256 beaconShare = modules.payTowBalance(fWar);
        assertEq(beaconShare, 52_500_000_000_000_000_000);
        assertEq(fuel.balanceOf(bob) - bobFuelBefore, beaconShare);
        assertEq(tokens.balanceOf(alice, 4), 67);

        // Re-dock (after 24h free-outer redock cooldown), refill 50 FUEL, then abandonFleet -> 50 FUEL is NOT refunded
        vm.warp(block.timestamp + 24 hours);
        LegacyDockAlign.align(vm, planets, fsm, fWar, pHome);
        docking.dockAtPlanet(fWar, pHome, 168, type(uint256).max);
        modules.refillTowModule(fWar);
        uint256 fuelAfterRefill = fuel.balanceOf(alice);
        modules.abandonFleet(fWar);
        assertEq(fuel.balanceOf(alice), fuelAfterRefill);
        assertFalse(modules.towCharged(fWar));
        vm.stopPrank();
    }
}
