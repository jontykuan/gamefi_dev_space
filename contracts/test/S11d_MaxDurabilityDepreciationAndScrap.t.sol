// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ShipRepair} from "../src/core/ShipRepair.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract S11d_MaxDurabilityDepreciationAndScrapTest is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PlanetNFT planets;
    PlanetDocking docking;
    ShipRepair repair;

    address alice = makeAddr("alice");
    uint256 mainPlanetId;
    uint256 fleetId;

    function setUp() public {
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 8);
        repair = new ShipRepair(address(fsm), address(roster), address(ledger), address(fuel), address(planets));

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(repair), true);
        roster.setAuthorizedModule(address(repair), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(repair), true);
        tokens.setOperator(address(ledger), true);
        fuel.setMinter(address(ledger), true);

        mainPlanetId = planets.mintPlanet(makeAddr("treasury"), 1, 1, 1_000_000, 3);
        repair.setMainPlanetId(mainPlanetId);

        fleetId = fsm.createFleet(alice, 1, keccak256("s11d_alice"));
        // Index 0: Pioneer (hull 0), Index 1: Assault Warship (hull 101)
        roster.appendShipUnit(
            fleetId,
            0,
            CombatMath.ShipUnit({
                shipClass: IFleetState.ShipClass(0),
                hp: 100,
                maxHp: 100,
                attack: 5,
                shield: 10
            })
        );
        roster.appendShipUnit(
            fleetId,
            101,
            CombatMath.ShipUnit({
                shipClass: IFleetState.ShipClass.Assault,
                hp: 100,
                maxHp: 100,
                attack: 20,
                shield: 15
            })
        );

        vm.prank(alice);
        docking.dockAtPlanet(fleetId, mainPlanetId, 168, type(uint256).max);

        fuel.mint(alice, 100_000e18);
        tokens.setOperator(address(this), true);
        tokens.mint(alice, 1, 10_000);
        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        fuel.approve(address(repair), type(uint256).max);
        vm.stopPrank();
    }

    function test_S11d_TransitMiningExploreDepreciateMaxDurabilityAndPioneerExempt() public {
        // 1. Transit wear (5,000 units -> 5 points wear; 20% decay = 1 maxHp loss)
        roster.applyTransitDurabilityWear(fleetId, 5_000);
        (CombatMath.ShipUnit memory p1,) = roster.getShipUnitAndHull(fleetId, 0);
        (CombatMath.ShipUnit memory w1,) = roster.getShipUnitAndHull(fleetId, 1);
        assertEq(p1.hp, 100);
        assertEq(p1.maxHp, 100); // Pioneer exempt
        assertEq(w1.hp, 95);
        assertEq(w1.maxHp, 99);

        // 2. Mining wear (5 hours -> 5 points wear; 20% decay = 1 maxHp loss)
        roster.applyMiningDurabilityWear(fleetId, 5 hours);
        (CombatMath.ShipUnit memory w2,) = roster.getShipUnitAndHull(fleetId, 1);
        assertEq(w2.hp, 90);
        assertEq(w2.maxHp, 98);

        // 3. Explore wear (default 2 points; ceil(2 * 20%) = 1 maxHp loss)
        roster.applyExploreDurabilityWear(fleetId);
        (CombatMath.ShipUnit memory p3,) = roster.getShipUnitAndHull(fleetId, 0);
        (CombatMath.ShipUnit memory w3,) = roster.getShipUnitAndHull(fleetId, 1);
        assertEq(p3.hp, 100);
        assertEq(p3.maxHp, 100); // Pioneer still 100% exempt
        assertEq(w3.hp, 88);
        assertEq(w3.maxHp, 97);
    }

    function test_S11d_MaxRepairsForceScrapWarshipWhilePioneerNeverScraps() public {
        assertEq(roster.maxRepairCount(), 5);

        // Repairs 1..4 restore warship to depreciated maxHp
        for (uint256 r = 1; r <= 4; ++r) {
            roster.applyExploreDurabilityWear(fleetId);
            vm.prank(alice);
            repair.repairShip(fleetId, 1);
            assertEq(roster.shipRepairCount(fleetId, 1), r);
            assertFalse(roster.shipScrapped(fleetId, 1));
        }

        // 5th repair hits maxRepairCount -> forced scrap!
        roster.applyExploreDurabilityWear(fleetId);
        vm.prank(alice);
        repair.repairShip(fleetId, 1);
        assertEq(roster.shipRepairCount(fleetId, 1), 5);
        assertTrue(roster.shipScrapped(fleetId, 1));
        assertTrue(roster.hasCrippledShip(fleetId)); // blocks combat!
        (CombatMath.ShipUnit memory scrappedUnit,) = roster.getShipUnitAndHull(fleetId, 1);
        assertEq(scrappedUnit.hp, 0);
        assertEq(scrappedUnit.maxHp, 0);

        // Attempting to repair a force-scrapped ship reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ShipRepair.ShipForcedScrapped.selector, fleetId, 1, 5, 5));
        repair.repairShip(fleetId, 1);

        // Pioneer can be damaged in combat & repaired 6 times: NEVER increments repair count, NEVER scraps!
        for (uint256 i = 0; i < 6; ++i) {
            roster.setShipHp(fleetId, 0, 50);
            vm.prank(alice);
            repair.repairShip(fleetId, 0);
        }
        assertEq(roster.shipRepairCount(fleetId, 0), 0);
        assertFalse(roster.shipScrapped(fleetId, 0));
        (CombatMath.ShipUnit memory pFinal,) = roster.getShipUnitAndHull(fleetId, 0);
        assertEq(pFinal.hp, 100);
        assertEq(pFinal.maxHp, 100);
    }
}
