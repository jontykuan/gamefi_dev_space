// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ShipRepair} from "../src/core/ShipRepair.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {IRepairBayProvider} from "../src/interfaces/IRepairBayProvider.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract MockBayS12g1 is IRepairBayProvider {
    function hasRepairBay(uint256) external pure returns (bool) { return true; }
    function getRepairBayLevel(uint256) external pure returns (uint8) { return 2; }
}

contract S12g1_DeepSpaceRepairRefuelAndCoordVisibilityTest is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    ShipRepair repair;
    PlanetNFT planets;
    PlanetInfra infra;
    PlanetDocking docking;

    address planetOwner = makeAddr("planetOwner");
    address alice = makeAddr("alice");
    uint256 outerPlanetId;

    function setUp() public {
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        docking = new PlanetDocking(address(fsm), 8);
        repair = new ShipRepair(address(fsm), address(roster), address(ledger), address(fuel), address(planets));

        fsm.setAuthorizedModule(address(docking), true);
        docking.setPlanetInfra(address(infra));
        docking.setPlanets(address(planets));
        fsm.setAuthorizedModule(address(repair), true);
        roster.setAuthorizedModule(address(repair), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(repair), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(this), true);
        repair.setRepairBayProvider(address(new MockBayS12g1()));

        planets.mintPlanet(makeAddr("treasury"), 1, 1, 1_000_000, 3); // planet 1 = main
        outerPlanetId = planets.mintPlanet(planetOwner, 2, 1, 10_000, 2); // planet 2 = outer

        fuel.mint(alice, 50_000e18);
        tokens.mint(alice, 1, 10_000);
        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        fuel.approve(address(repair), type(uint256).max);
        vm.stopPrank();
    }

    function test_S12g1_DeepSpaceRepairPoorEfficiencyAndStationRefuelTax() public {
        uint256 fleetId = fsm.createFleet(alice, 2, keccak256("s12g1_f"));
        roster.appendShipUnit(
            fleetId,
            101,
            CombatMath.ShipUnit({
                shipClass: IFleetState.ShipClass.Assault,
                hp: 20, // missing 80 durability
                maxHp: 100,
                attack: 20,
                shield: 15
            })
        );

        // Undocked deep-space emergency repair: restores only 25% of 80 = 20 points, at 3x unit cost (300 FUEL, 120 Sil)!
        vm.prank(alice);
        (uint256 restored, uint256 fuelBurned, uint256 silUsed) = repair.deepSpaceEmergencyRepair(fleetId, 0);
        assertEq(restored, 20);
        assertEq(fuelBurned, 300e18); // 20 * 5 FUEL * 3x = 300 FUEL
        assertEq(silUsed, 120);       // 20 * 2 Sil * 3x = 120 Sil
        (CombatMath.ShipUnit memory uAfter,) = roster.getShipUnitAndHull(fleetId, 0);
        assertEq(uAfter.hp, 40);

        // Dock at outer planet with Lv.2 Repair Bay: full 60-point repair costs only 0.8x = 240 FUEL (< 300 for 20 pts!)
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fleetId, outerPlanetId);
        docking.dockAtPlanet(fleetId, outerPlanetId, 168, type(uint256).max);
        ShipRepair.RepairQuote memory q = repair.quoteRepair(fleetId, 0);
        assertEq(q.fuelBurn, 240e18); // 60 * 5 * 0.8 = 240 FUEL for 3x more HP restored!

        // Station refuel pays 5% service tax to planetOwner
        uint256 ownerBefore = fuel.balanceOf(planetOwner);
        uint256 refuelTax = repair.refuelAtStation(fleetId, 1_000e18);
        vm.stopPrank();
        assertEq(refuelTax, 50e18);
        assertEq(fuel.balanceOf(planetOwner) - ownerBefore, 50e18);
    }

    /// @notice Adversarial: Only planet owner can toggle public port <-> stealth base; stealth base blocks external docking.
    function test_S12g1_AdversarialPlanetCoordVisibilityToggle() public {
        // Default: public commercial port (true)
        assertTrue(infra.isPlanetCoordsPublic(outerPlanetId));

        // Non-owner cannot flip visibility
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetInfra.OnlyPlanetOwner.selector, alice, outerPlanetId));
        infra.setPlanetCoordsPublic(outerPlanetId, false);

        // Owner switches to stealth base (false) -> external visitor docking reverts PlanetNotPublic
        vm.prank(planetOwner);
        infra.setPlanetCoordsPublic(outerPlanetId, false);
        assertFalse(infra.isPlanetCoordsPublic(outerPlanetId));

        uint256 aliceFleet = fsm.createFleet(alice, 2, keccak256("s12g1_ext"));
        LegacyDockAlign.align(vm, planets, fsm, aliceFleet, outerPlanetId);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.PlanetNotPublic.selector, outerPlanetId));
        docking.dockAtPlanet(aliceFleet, outerPlanetId, 168, type(uint256).max);

        // Owner's own fleet can still dock at their stealth base
        uint256 ownerFleet = fsm.createFleet(planetOwner, 2, keccak256("s12g1_own"));
        LegacyDockAlign.align(vm, planets, fsm, ownerFleet, outerPlanetId);
        vm.prank(planetOwner);
        docking.dockAtPlanet(ownerFleet, outerPlanetId, 168, type(uint256).max);

        // Owner re-opens as public commercial port (true) -> external visitor docking succeeds
        vm.prank(planetOwner);
        infra.setPlanetCoordsPublic(outerPlanetId, true);
        assertTrue(infra.isPlanetCoordsPublic(outerPlanetId));
        LegacyDockAlign.align(vm, planets, fsm, aliceFleet, outerPlanetId);
        vm.prank(alice);
        docking.dockAtPlanet(aliceFleet, outerPlanetId, 168, type(uint256).max);
    }
}
