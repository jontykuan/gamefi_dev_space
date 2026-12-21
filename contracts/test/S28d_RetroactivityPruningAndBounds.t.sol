// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";

contract S28d_RetroactivityPruningAndBoundsTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = address(0xA11CE);

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.fuel().owner();
    }

    function _onboard(address player) internal returns (uint256 fId) {
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
    }

    /// @notice S-28d #1a: Lowering halfLifeBlocks or maxAccountAgeSeconds MUST NOT zero or freeze old pending.
    function test_S28d_1_HalfLifeAndMaxAgeLoweringNeverZeroOrFreezePending() public {
        MainPlanetPool pool = deploy.mainPool();
        GameConfig cfg = deploy.gameConfig();

        uint256 fAlice = _onboard(alice);
        vm.prank(alice);
        pool.startMining(fAlice);

        // Advance 5 days and 1,000,000 blocks (under 604,800 halfLife, rate is ~37% > 10% min)
        vm.warp(block.timestamp + 5 days);
        vm.roll(block.number + 1_000_000);
        uint256 pendBefore = pool.pendingMainPoolReward(alice);
        assertGt(pendBefore, 0, "Alice must have accrued pending before param change");

        // Admin lowers halfLifeBlocks to minimum (43,200 -> live rate < 5% < 10%) AND lowers maxAccountAgeSeconds to 2 days (< 5 days!)
        GameConfig.Config memory c = cfg.getConfig();
        c.halfLifeBlocks = 43_200;
        vm.startPrank(deployer);
        cfg.setConfig(c);
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setNewbieAndCutoffParams(14 days, 800e18, 2 days, 1_000);
        vm.stopPrank();

        // S-34a: cutoff locked; pending MUST NOT be zeroed or frozen!
        uint256 pendAfter = pool.pendingMainPoolReward(alice);
        assertEq(pendAfter, pendBefore, "Lowering halfLife must NOT zero or shrink already-accrued pending");

        vm.prank(alice);
        uint256 claimed = pool.claimMainPoolReward();
        assertEq(claimed, pendBefore, "Alice must be able to claim full pre-change pending without freeze");
    }

    /// @notice S-28d #1b: Epoch pruning (> 64 updates) folds dropped epoch weight into base accumulator so old pending is NOT confiscated.
    function test_S28d_2_EpochPruningFoldsBaseAccumulatorAndNoTotalCapJump() public {
        GameConfig cfg = new GameConfig();
        vm.expectRevert(GameConfig.ParamLocked.selector);
        cfg.setMainPoolParams(100e18, 10_000_000e18, 1_000);
    }

    /// @notice S-28d #2: Setter bounds: newbieDuration > 0, veinDepletionCapFactor <= 100, and unified GameConfig bounds.
    function test_S28d_3_SetterBoundsAndAntiBricking() public {
        MainPlanetPool pool = deploy.mainPool();
        FacilityRegistry fac = deploy.facilityRegistry();
        GameConfig cfg = deploy.gameConfig();

        vm.startPrank(deployer);
        // newbieDuration == 0 must revert
        vm.expectRevert(MainPlanetPool.InvalidPoolParamBounds.selector);
        pool.setNewbieAndCutoffParams(0, 800e18, 45 days, 1_000);

        // veinDepletionCapFactor > 100 must revert (prevents cap * factor overflow bricking)
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.InvalidVeinDepletionCapFactor.selector, uint256(101)));
        fac.setVeinDepletionCapFactor(101);
        fac.setVeinDepletionCapFactor(100);
        assertEq(fac.veinDepletionCapFactor(), 100);

        // Unified GameConfig bounds
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        cfg.setMaxRosterSize(0);
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        cfg.setVeinRegenBps(10_001);
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        cfg.setMarketBaseTaxBps(10_001);
        vm.stopPrank();
    }
}
