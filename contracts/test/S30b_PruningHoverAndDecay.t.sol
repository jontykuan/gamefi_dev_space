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
        // Epoch 0: [deployTs, deployTs + 10 hours) at high rate = 10
        uint256 highRate = 100e18;
        uint256 lowRate = 1e18;
        cfg.setMainPoolParams(highRate, 1_000_000e18, 100);

        uint64 tHighEnd = deployTs + 10 hours;
        vm.warp(tHighEnd);

        // Push 70 more epochs (exceeds MAX_EPOCHS = 64 so Epoch 0 and several others get pruned)
        // Each subsequent epoch lasts 60 seconds at lowRate (alternating slightly to verify exactness)
        uint64 cur = tHighEnd;
        for (uint256 i = 0; i < 70; i++) {
            uint256 r = lowRate + (i % 5) * 1e17;
            cfg.setMainPoolParams(r, 1_000_000e18, 100);
            cur += 60;
            vm.warp(cur);
        }

        // Active epoch array must remain bounded <= MAX_EPOCHS (64)
        assertLe(cfg.epochCount(0), cfg.MAX_EPOCHS(), "active epochs must stay <= MAX_EPOCHS");
        assertEq(cfg.epochCount(0), cfg.MAX_EPOCHS(), "active epochs should be capped at 64");

        // 1. Pre-deploy still yields 0 even after pruning
        assertEq(cfg.integrateMainPoolBaseRate(0, deployTs), 0, "pre-deploy after pruning must be 0");

        // 2. Partial front sub-interval inside pruned Epoch 0: [deployTs, deployTs + 3 hours]
        uint256 frontPart = cfg.integrateMainPoolBaseRate(deployTs, deployTs + 3 hours);
        assertEq(frontPart, uint256(3 hours) * highRate, "pruned front sub-interval must be exact");

        // 3. Partial middle sub-interval inside pruned Epoch 0: [deployTs + 2 hours, deployTs + 7 hours]
        uint256 midPart = cfg.integrateMainPoolBaseRate(deployTs + 2 hours, deployTs + 7 hours);
        assertEq(midPart, uint256(5 hours) * highRate, "pruned middle sub-interval must be exact");

        // 4. Tail sub-interval inside pruned low-rate epoch 1: [tHighEnd, tHighEnd + 60]
        // i=0 had r = 1e18
        uint256 tailPart = cfg.integrateMainPoolBaseRate(tHighEnd, tHighEnd + 60);
        assertEq(tailPart, uint256(60) * lowRate, "pruned tail sub-interval must not over-issue");

        // 5. Cross-boundary spanning pruned epochs + active epochs:
        // [deployTs + 5 hours, cur] = 5h * highRate + sum_{i=0..69}(60 * (lowRate + (i%5)*1e17))
        uint256 expectedCross = uint256(5 hours) * highRate;
        for (uint256 i = 0; i < 70; i++) {
            expectedCross += 60 * (lowRate + (i % 5) * 1e17);
        }
        uint256 actualCross = cfg.integrateMainPoolBaseRate(deployTs + 5 hours, cur);
        assertEq(actualCross, expectedCross, "cross-pruning-boundary integral must be bit-for-bit exact");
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
        // Closed-beta default must be disabled
        assertFalse(ledger.storageDecayEnabled(), "storageDecayEnabled must default to false");

        uint256 fleetId = 1;
        uint16 resourceId = 1;
        uint256 amount = 1_000;
        ledger.creditFleetCargo(fleetId, resourceId, amount);
        ledger.touchStorageDecayTimestamp(fleetId, resourceId);

        // Advance 30 days while disabled -> pending decay is 0
        vm.warp(block.timestamp + 30 days);
        assertEq(ledger.pendingStorageDecay(fleetId, resourceId), 0, "0 decay while disabled");

        // Enable decay at 100 bps/day (1%/day) after 30 days -> 0 decay at exact enable timestamp
        uint64 enableTs = uint64(block.timestamp);
        ledger.setStorageDecayParams(true, 100);
        assertEq(ledger.storageDecayEnabledAt(), enableTs, "storageDecayEnabledAt recorded");
        assertEq(ledger.pendingStorageDecay(fleetId, resourceId), 0, "no retroactive 30-day decay upon enable");

        // Advance 1 day after enabling -> exact 1% decay (10)
        vm.warp(block.timestamp + 1 days);
        assertEq(ledger.pendingStorageDecay(fleetId, resourceId), 10, "1 day forward decay should be 1%");

        uint256 settled = ledger.settleStorageDecay(fleetId, resourceId);
        assertEq(settled, 10, "settled decay should match 10");
    }
}
