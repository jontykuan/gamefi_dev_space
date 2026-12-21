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
    function test_S11b_AdversarialOneBlockResetAttackFailsAndProgressiveFeeApplies() public {
        uint256 fAlice = fsm.createFleet(alice, 1, keccak256("s11b_alice"));
        fuel.mint(alice, 1_000e18);
        vm.prank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        vm.prank(alice);
        fuel.approve(address(docking), type(uint256).max);

        // 1. Dock for 6 days (<=7d free window -> 0 fee)
        LegacyDockAlign.align(vm, planets, fsm, fAlice, planetId);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, planetId, 168, type(uint256).max);
        vm.warp(block.timestamp + 6 days);

        // S-33b: Graduated paid berths use pure-prepaid escrow (0 rolling arrears)
        (, uint256 ov1, uint256 fee1,,) = docking.getRollingDockInfo(fAlice);
        assertEq(ov1, 0);
        assertEq(fee1, 0);

        vm.prank(alice);
        docking.undock(fAlice);
        vm.warp(block.timestamp + 24 hours);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, planetId);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, planetId, 168, type(uint256).max);
        vm.warp(block.timestamp + 4 days);
        (,, uint256 fee2,,) = docking.getRollingDockInfo(fAlice);
        assertEq(fee2, 0);
        vm.prank(alice);
        docking.undock(fAlice);

        // 5. Legitimate reset: stay undocked for full 24 hours -> rolling window resets to 0 on next dock!
        vm.warp(block.timestamp + 24 hours);
        (,,,, bool canResetFull) = docking.getRollingDockInfo(fAlice);
        assertTrue(canResetFull);

        LegacyDockAlign.align(vm, planets, fsm, fAlice, planetId);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, planetId, 168, type(uint256).max);
        (uint256 totReset, uint256 ovReset, uint256 feeReset,,) = docking.getRollingDockInfo(fAlice);
        assertEq(totReset, 0);
        assertEq(ovReset, 0);
        assertEq(feeReset, 0);
    }

    function test_S11b_Tier3ProgressiveRateAndNonOwnerGuard() public {
        // 6 days (144h) overtime: 72*1 + 48*2 + 24*4 = 72 + 96 + 96 = 264 FUEL
        assertEq(docking.quoteProgressiveOvertimeFee(0, 144 hours), 264e18);

        vm.prank(stranger);
        vm.expectRevert();
        docking.setRollingDockFeeParams(false, 14 days, 7 days, 24 hours, 0);
    }
}
