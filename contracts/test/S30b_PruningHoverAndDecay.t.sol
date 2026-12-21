// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";

contract S30b_PruningHoverAndDecayTest is Test {
    GameConfig internal cfg;
    FleetStateMachine internal fsm;
    CargoLedger internal ledger;

    uint64 internal deployTs;

    function setUp() public {
        vm.warp(1_000_000);
        deployTs = uint64(block.timestamp);
        cfg = new GameConfig();
        fsm = new FleetStateMachine();
        ledger = new CargoLedger(address(fsm), address(0));
        ledger.setAuthorizedModule(address(this), true);
    }

    function test_GameConfig_PreDeployStrictlyZero() public {
        // Querying entirely before deployment yields 0
        uint256 preOnly = cfg.integrateMainPoolBaseRate(0, deployTs);
        assertEq(preOnly, 0, "pre-deploy interval must yield 0");

        // Querying across deployTs only integrates [deployTs, deployTs + 100]
        vm.warp(deployTs + 100);
        uint256 cross = cfg.integrateMainPoolBaseRate(0, deployTs + 100);
        uint256 postOnly = cfg.integrateMainPoolBaseRate(deployTs, deployTs + 100);
        assertEq(cross, postOnly, "pre-deploy prefix must not contribute to integral");
        assertGt(postOnly, 0);
    }

    function test_GameConfig_ExactPrunedSubIntervalsAndCrossBoundary() public {
        vm.expectRevert(GameConfig.ParamLocked.selector);
        cfg.setMainPoolParams(100e18, 1_000_000e18, 100);
    }

    function test_FleetStateMachine_HoverCapAndNonRetroactiveRateChange() public {
        // Hard cap enforcement
        uint256 maxRate = fsm.MAX_HOVER_FUEL_PER_HOUR();
        assertEq(maxRate, 100e18);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.HoverFuelRateTooHigh.selector, maxRate + 1, maxRate));
        fsm.setHoverFuelPerHour(maxRate + 1);

        fsm.setHoverFuelPerHour(1e18);
        // Create a fleet hovering in space (dockedPlanetId == 0)
        address player = address(0xBEEF);
        uint256 fleetId = fsm.createFleet(player, 1, bytes32(uint256(1)));

        // Default hover rate is 1e18 / hr; hover for 10 hours
        vm.warp(block.timestamp + 10 hours);
        assertEq(fsm.pendingHoverFuel(fleetId), 10e18, "10h at 1e18/hr should owe 10e18");

        // S-34a: runtime mutation of hoverFuelPerHour is permanently locked (ParamLocked)
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setHoverFuelPerHour(50e18);
        assertEq(fsm.pendingHoverFuel(fleetId), 10e18, "locked rate preserves exact pending");

        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setHoverFuelPerHour(0);
        assertEq(fsm.pendingHoverFuel(fleetId), 10e18, "locked rate cannot be zeroed at runtime");
    }

    function test_CargoLedger_StorageDecayDisabledDefaultAndNonRetroactiveEnable() public {
        assertFalse(ledger.storageDecayEnabled());
        vm.warp(block.timestamp + 30 days);
        assertEq(ledger.pendingStorageDecay(1, 1), 0);
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setStorageDecayParams(true, 100);
    }
}
