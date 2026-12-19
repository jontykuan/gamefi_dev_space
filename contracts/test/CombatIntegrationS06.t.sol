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
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract CombatIntegrationS06Test is Test {
    GameConfig public config;
    ResourceRegistry public resourceRegistry;
    ShipHullRegistry public hullRegistry;
    FleetStateMachine public fsm;
    FleetRoster public roster;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    SnapshotCombat public combat;
    PlanetNFT public planets;
    PlanetDocking public docking;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public planetOwner = address(0xCAFE);

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.roll(10_000);

        config = new GameConfig();
        resourceRegistry = new ResourceRegistry();
        hullRegistry = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 8);

        ledger.setGameConfig(address(config));
        ledger.setResourceRegistry(address(resourceRegistry));
        ledger.setShipHullRegistry(address(hullRegistry));
        ledger.setFleetRoster(address(roster));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(docking), true);

        roster.setGameConfig(address(config));
        roster.setShipHullRegistry(address(hullRegistry));
        roster.setAuthorizedModule(address(combat), true);

        fsm.setAuthorizedModule(address(combat), true);
        fsm.setAuthorizedModule(address(docking), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));

        combat.setPlanetDocking(address(docking));
    }

    function testS06_RealRosterCounterHpWritebackCrippledGateAndBoundExcludedFromSnapshot() public {
        uint256 fAtt = fsm.createFleet(alice, 10, keccak256("att"));
        uint256 fDef = fsm.createFleet(bob, 10, keccak256("def"));

        // Attacker: strong Assault (101) countering Defender's Disruptor (301) with 1.4x RPS counter
        // Defender takes lethal/crippling damage (HP <= 20%) while attacker also takes residual damage
        CombatMath.ShipUnit memory attUnit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 130, shield: 0
        });
        CombatMath.ShipUnit memory defUnit = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Disruptor, hp: 100, maxHp: 100, attack: 90, shield: 10
        });
        roster.appendShipUnit(fAtt, 101, attUnit);
        roster.appendShipUnit(fDef, 301, defUnit);

        // Give defender BOTH unbound fleet cargo (100 Crystal) AND account-bound assets (500 FUEL + 200 Silicon)
        ledger.creditFleetCargo(fDef, 2, 100);
        ledger.creditBound(bob, 0, 500e18);
        ledger.creditBound(bob, 1, 200);

        uint8[] memory order = new uint8[](1);
        order[0] = 0;
        bytes32 salt = keccak256("s06_salt");
        bytes32 commitHash = keccak256(abi.encodePacked(order, salt));

        vm.prank(alice);
        uint256 battleId = combat.initiateCombatLock(fAtt, fDef, commitHash);

        combat.revealOrder(battleId, order, salt);

        // Verify post-battle residual HP writeback:
        // Assault (130 atk * 1.4x = 182) vs Disruptor (shield 10 => (182+1)/2 - 1 = 90 dmg -> defender HP = 10 <= 20% CRIPPLED!)
        // Defender survives with 10 HP and counterattacks 90 dmg (no shield) -> attacker HP = 10 <= 20% CRIPPLED!
        (CombatMath.ShipUnit memory attAfter,) = roster.getShipUnitAndHull(fAtt, 0);
        (CombatMath.ShipUnit memory defAfter,) = roster.getShipUnitAndHull(fDef, 0);
        assertEq(defAfter.hp, 10);
        assertEq(attAfter.hp, 10);
        assertTrue(roster.isShipCrippled(fDef, 0));
        assertTrue(roster.isShipCrippled(fAtt, 0));
        assertTrue(roster.hasCrippledShip(fAtt));

        // Claim loot after delay: bound balances of Bob remain 100% untouched (never in loot snapshot!)
        vm.roll(block.number + 3);
        combat.claimLoot(battleId);
        assertEq(ledger.getBoundBalance(bob, 0), 500e18);
        assertEq(ledger.getBoundBalance(bob, 1), 200);
        assertGt(ledger.getFleetCargo(fAtt, 2), 0);

        // Adversarial: Crippled fleet CANNOT engage in another battle until repaired
        assertFalse(combat.canEngageCombat(fAtt, fDef));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SnapshotCombat.CrippledShipCannotEngage.selector, fAtt));
        combat.initiateCombatLock(fAtt, fDef, commitHash);
    }

    function testS06_DispatchedOuterMinerCannotEngageCombat() public {
        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        uint256 outerPlanet = planets.mintPlanet(planetOwner, 20, 1, 50_000, 1);
        uint256 fMiner = fsm.createFleet(alice, 20, keccak256("miner"));
        uint256 fTarget = fsm.createFleet(bob, 20, keccak256("target"));

        CombatMath.ShipUnit memory healthy = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 50, shield: 10
        });
        roster.appendShipUnit(fMiner, 101, healthy);
        roster.appendShipUnit(fTarget, 101, healthy);

        // Dock & dispatch fMiner for outer-planet staking harvest
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fMiner, outerPlanet);
        docking.dockAtPlanet(fMiner, outerPlanet, 168, type(uint256).max);
        docking.startDockedHarvest(fMiner);

        assertFalse(combat.canEngageCombat(fMiner, fTarget));
        vm.expectRevert(abi.encodeWithSelector(SnapshotCombat.DispatchedMinerCannotEngage.selector, fMiner));
        combat.initiateCombatLock(fMiner, fTarget, keccak256("commit"));
        vm.stopPrank();
    }
}
