// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract S25b1_UnifiedFleetMutatorGuardsTest is Test {
    DeployAether deploy;
    FleetStateMachine fsm;
    FleetRoster roster;
    Shipyard shipyard;
    CargoLedger cargo;
    PlanetDocking docking;
    PlanetNFT planets;
    DerelictSalvage derelict;
    FuelToken fuel;
    DirectionTokens resources;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address deployer = makeAddr("s25b1_deployer");

    function setUp() public {
        deploy = new DeployAether();
        vm.warp(1_700_000_000);
        deploy.run(deployer);
        fsm = deploy.fsm();
        roster = deploy.roster();
        shipyard = deploy.shipyard();
        cargo = deploy.ledger();
        docking = deploy.docking();
        planets = deploy.planets();
        derelict = deploy.derelictSalvage();
        fuel = deploy.fuel();
        resources = deploy.tokens();

        vm.startPrank(fuel.owner());
        fuel.setMinter(address(this), true);
        resources.setOperator(address(this), true);
        fsm.setAuthorizedModule(address(this), true);
        cargo.setAuthorizedModule(address(this), true);
        roster.setAuthorizedModule(address(this), true);
        planets.setMinter(address(this), true);
        vm.stopPrank();

        fuel.mint(alice, 100_000e18);
        fuel.mint(bob, 100_000e18);
        resources.mint(alice, 1, 10_000);
        resources.mint(alice, 2, 10_000);
        resources.mint(alice, 3, 10_000);
    }

    function _spawnAliceFleetWithExtraShip() internal returns (uint256 f1, uint256 f2) {
        vm.startPrank(alice);
        fuel.approve(address(shipyard), type(uint256).max);
        fuel.approve(address(docking), type(uint256).max);
        fuel.approve(address(cargo), type(uint256).max);
        resources.setApprovalForAll(address(shipyard), true);
        vm.stopPrank();

        f1 = fsm.createFleet(alice, fsm.spawnSectorId(), fsm.spawnCoordHash());
        f2 = fsm.createFleet(alice, fsm.spawnSectorId(), fsm.spawnCoordHash());
        CombatMath.ShipUnit memory u = CombatMath.ShipUnit({shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 10, shield: 10});
        roster.appendShipUnit(f1, 101, u);
        roster.appendShipUnit(f1, 101, u);
        roster.appendShipUnit(f2, 101, u);
    }

    function test_S25b1_CombatLockedBlocksSplitDismantleListUndockTow() public {
        (uint256 f1, uint256 f2) = _spawnAliceFleetWithExtraShip();

        vm.prank(alice);
        docking.dockAtPlanet(f1, 1, 1, type(uint256).max);

        // Lock f1 into CombatLocked
        fsm.transitionState(f1, IFleetState.FleetState.CombatLocked);

        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.CombatLocked));
        roster.splitShipFromFleet(f1, 1, f2);

        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.CombatLocked));
        shipyard.dismantleShip(f1, 1);

        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.CombatLocked));
        shipyard.listShipForSale(f1, 1, 100e18);

        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.CombatLocked));
        docking.undock(f1);

        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.CombatLocked));
        cargo.towFleetToDefaultPlanet(f1);
        vm.stopPrank();
    }

    function test_S25b1_CombatLockedBlocksCargoTransferAndOuterHarvest() public {
        (uint256 f1, uint256 f2) = _spawnAliceFleetWithExtraShip();

        // Mint an outer planet at (100, 0, 0)
        int32 px = 100;
        int32 py = 0;
        int32 pz = 0;
        uint32 pSec = planets.computeSectorId(px, py, pz);
        bytes32 pHash = planets.computeCoordHash(px, py, pz);
        uint256 outerId = planets.mintPlanetWithCoordHash(bob, 1, pSec, 1, 100_000, 1, pHash);

        // Place f1 and f2 at outer planet coords
        fsm.setStealthCoord(f1, pSec, pHash, 1);
        fsm.setStealthCoord(f2, pSec, pHash, 1);
        cargo.creditFleetCargo(f1, 1, 50);

        vm.prank(alice);
        docking.dockAtPlanet(f1, outerId, 2, type(uint256).max);
        vm.prank(alice);
        docking.startDockedHarvest(f1);

        vm.warp(block.timestamp + 1 hours);

        // Enter CombatLocked -> InBattle
        fsm.transitionState(f1, IFleetState.FleetState.CombatLocked);
        fsm.transitionState(f1, IFleetState.FleetState.InBattle);

        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.InBattle));
        cargo.transferFleetCargo(f1, f2, 1, 10);

        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.InBattle));
        docking.claimDockedHarvest(f1);
        vm.stopPrank();
    }

    function test_S25b1_CombatLockedAndLootLockedBlockEvictAndMarkDerelict() public {
        (uint256 f1,) = _spawnAliceFleetWithExtraShip();
        vm.prank(alice);
        docking.dockAtPlanet(f1, 1, 1, type(uint256).max);

        // Advance past both paidUntil and derelictIdleSeconds (30 days)
        vm.warp(block.timestamp + 35 days);

        // Lock f1 in CombatLocked
        fsm.transitionState(f1, IFleetState.FleetState.CombatLocked);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.CombatLocked));
        docking.evictExpiredFleet(1, f1);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetStateLocked.selector, f1, IFleetState.FleetState.CombatLocked));
        derelict.markDerelict(f1);

        // Return to IdleExposed, then apply lootLock -> still blocked
        fsm.transitionState(f1, IFleetState.FleetState.IdleExposed);
        cargo.setLootLocked(f1, true);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsLootLocked.selector, f1));
        docking.evictExpiredFleet(1, f1);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsLootLocked.selector, f1));
        derelict.markDerelict(f1);
    }
}
