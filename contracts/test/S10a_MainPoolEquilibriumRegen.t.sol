// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";

contract S10a_MainPoolEquilibriumRegenTest is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PioneerShipNFT pioneer;
    MainPlanetPool pool;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address stranger = makeAddr("stranger");

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        pool = new MainPlanetPool(address(pioneer), address(fsm), address(fuel), address(ledger), address(config));

        fsm.setAuthorizedModule(address(pioneer), true);
        fsm.setAuthorizedModule(address(pool), true);
        fuel.setMinter(address(pioneer), true);
        fuel.setMinter(address(pool), true);
        ledger.setAuthorizedModule(address(pioneer), true);
        ledger.setAuthorizedModule(address(pool), true);
        tokens.setOperator(address(ledger), true);
    }

    function _onboardAndDock(address player, bytes32 tag) internal returns (uint256 fid) {
        vm.startPrank(player);
        pioneer.claimStarterPack();
        fuel.approve(address(pioneer), type(uint256).max);
        (, fid) = pioneer.mintPioneerShip(0, tag);
        vm.stopPrank();
        fsm.setDockedPlanet(fid, 1);
    }

    function test_S10a_Capacity10MAndEquilibriumRegenThreeWaterBands() public {
        assertEq(config.mainPoolTotalCapacity(), 10_000_000e18);
        assertEq(pool.poolReserve(), 10_000_000e18);
        assertEq(pool.activeMinerCount(), 0);
        // Zero active miners => 0 hourly regen
        assertEq(pool.getCurrentRegenPerHour(), 0);

        uint256 fAlice = _onboardAndDock(alice, keccak256("s10a_alice"));
        uint256 fBob = _onboardAndDock(bob, keccak256("s10a_bob"));

        vm.prank(alice);
        pool.startMining(fAlice);
        vm.prank(bob);
        pool.startMining(fBob);
        assertEq(pool.activeMinerCount(), 2);

        // Band 1: High water (>80%) -> factor 0.5x -> 2 * 18 * 0.5 = 18e18 / hr
        // Drain to 9,000,000e18 (90%) via storage slot? Better: use setMainPoolParams / real drain or check reserve directly.
        // We can test all 3 bands cleanly by setting totalCap temporarily or draining via claim!
        // Let's set totalCap = 1000e18 temporarily to test exact band math with real claims, then verify 10M fuzz.
        config.setMainPoolParams(18e18, 1_000e18, 1_000);
        // S-27c: lowering totalCapacity no longer confiscates poolReserve; set reserve directly to test 3 water bands
        vm.store(address(pool), bytes32(uint256(1)), bytes32(uint256(1_000e18)));
        assertEq(pool.poolReserve(), 1_000e18);

        // Drain 100e18 -> reserve = 900e18 (90% > 80%) -> factor 0.5x
        // 2 active miners: after 5 hours each claims 90e18? Let's just warp 5 hours & alice claims 90e18
        vm.warp(block.timestamp + 5 hours);
        vm.prank(alice);
        uint256 c1 = pool.claimMainPoolReward();
        assertEq(c1, 90e18);
        assertEq(pool.poolReserve(), 910e18); // 91% (>80%)
        assertEq(pool.getCurrentRegenFactorBps(), 5_000); // 0.5x
        assertEq(pool.getCurrentRegenPerHour(), 18e18); // 2 * 18 * 0.5 = 18e18/hr

        // Check 1 hour regen at >80%: 910 + 18 = 928e18
        vm.warp(block.timestamp + 1 hours);
        assertEq(pool.currentPoolReserve(), 928e18);

        // Band 2: Mid water (20%..80%): warp 20 hours so Alice & Bob drain below 80%
        vm.warp(block.timestamp + 20 hours);
        vm.prank(alice);
        pool.claimMainPoolReward(); // 21h * 18 = 378e18
        vm.prank(bob);
        pool.claimMainPoolReward(); // 26h * 18 = 468e18 (capped by reserve)
        // Reserve should now be in low water (<20%)! Let's check exact reserve
        uint256 rAfterDrain = pool.poolReserve();
        assertLt(rAfterDrain, 200e18); // <20% of 1000e18
        assertEq(pool.getCurrentRegenFactorBps(), 15_000); // 1.5x
        assertEq(pool.getCurrentRegenPerHour(), 54e18); // 2 * 18 * 1.5 = 54e18/hr

        // After 2 hours at <20%: +108e18
        vm.warp(block.timestamp + 2 hours);
        assertEq(pool.currentPoolReserve(), rAfterDrain + 108e18);

        // Now push into mid-water band (20% <= reserve <= 80%) by advancing 5 hours -> +270e18 -> sync via stopMining
        vm.warp(block.timestamp + 5 hours);
        vm.prank(bob);
        pool.stopMining(); // syncs pool first (at 2 miners), then decrements activeMinerCount to 1
        assertEq(pool.activeMinerCount(), 1);
        uint256 rMid = pool.poolReserve();
        assertGe(rMid, 200e18);
        assertLe(rMid, 800e18);
        assertEq(pool.getCurrentRegenFactorBps(), 10_000); // 1.0x
        assertEq(pool.getCurrentRegenPerHour(), 18e18); // 1 * 18 * 1.0 = 18e18/hr

        // Stop last miner -> activeMinerCount = 0 -> regen = 0
        vm.prank(alice);
        pool.stopMining();
        assertEq(pool.activeMinerCount(), 0);
        assertEq(pool.getCurrentRegenPerHour(), 0);
        uint256 rFrozen = pool.poolReserve();
        vm.warp(block.timestamp + 100 hours);
        assertEq(pool.currentPoolReserve(), rFrozen);
    }

    function test_S10a_AdversarialNonOwnerAndInvalidThresholdsRevert() public {
        vm.prank(stranger);
        vm.expectRevert();
        pool.setEquilibriumRegenParams(20e18, 2_000, 8_000, 15_000, 10_000, 5_000);

        vm.prank(stranger);
        vm.expectRevert();
        pool.setEquilibriumRegenEnabled(false);

        // low > high reverts
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.InvalidWaterThresholds.selector, 9_000, 8_000));
        pool.setEquilibriumRegenParams(18e18, 9_000, 8_000, 15_000, 10_000, 5_000);

        // high > 10_000 reverts
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.InvalidWaterThresholds.selector, 2_000, 10_001));
        pool.setEquilibriumRegenParams(18e18, 2_000, 10_001, 15_000, 10_000, 5_000);

        // Parameterization works for owner
        pool.setEquilibriumRegenParams(25e18, 3_000, 7_000, 20_000, 10_000, 4_000);
        assertEq(pool.regenBasePerActiveMinerPerHour(), 25e18);
        assertEq(pool.lowWaterThresholdBps(), 3_000);
        assertEq(pool.highWaterThresholdBps(), 7_000);
        assertEq(pool.lowWaterFactorBps(), 20_000);
        assertEq(pool.highWaterFactorBps(), 4_000);
    }

    function testFuzz_S10a_EquilibriumRegenNeverOverflowsOrExceeds10M(uint64 elapsedSeconds) public {
        elapsedSeconds = uint64(bound(elapsedSeconds, 1, 365 days * 50));
        uint256 fAlice = _onboardAndDock(alice, keccak256("s10a_fuzz"));
        vm.prank(alice);
        pool.startMining(fAlice);

        vm.warp(block.timestamp + uint256(elapsedSeconds));
        uint256 r = pool.currentPoolReserve();
        assertLe(r, 10_000_000e18);
    }
}
