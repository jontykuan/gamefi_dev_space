// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";

contract S11b_RollingWindowDockingFeeTest is Test {
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PlanetNFT planets;
    PlanetDocking docking;

    address alice = makeAddr("alice");
    address planetOwner = makeAddr("planetOwner");
    address stranger = makeAddr("stranger");
    uint256 planetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        docking = new PlanetDocking(address(fsm), 8);

        fsm.setAuthorizedModule(address(docking), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(docking), true);
        docking.setPlanets(address(planets));
        docking.setFuelToken(address(fuel));
        docking.setCargoLedger(address(ledger));

        planets.mintPlanet(planetOwner, 1, 1, 50_000, 1); // dummy Silent Harbor #1
        planetId = planets.mintPlanet(planetOwner, 1, 1, 50_000, 1);
    }

    /// @notice Adversarial: Flying out for 1 block (or 23h59m59s) and re-docking MUST NOT reset the 14-day rolling timer!
    ///         Only leaving for a full 24h resets the accumulated docking duration.
    /// @notice S-35b: Rolling dock fee system removed; graduated docking is 100% pure prepaid escrow.
    function test_S11b_RollingWindowRemovedPurePrepaidOnly() public {
        uint256 fAlice = fsm.createFleet(alice, 1, bytes32(uint256(1)));
        LegacyDockAlign.align(vm, planets, fsm, fAlice, 1);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 24, type(uint256).max);
        vm.warp(block.timestamp + 15 days);
        uint256 fuelBefore = fuel.balanceOf(alice);
        vm.prank(alice);
        docking.undock(fAlice);
        assertEq(fuel.balanceOf(alice), fuelBefore, "zero post-hoc rolling fee charged");
    }
}
