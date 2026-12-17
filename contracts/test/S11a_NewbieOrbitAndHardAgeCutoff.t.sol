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

contract S11a_NewbieOrbitAndHardAgeCutoffTest is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PioneerShipNFT pioneer;
    MainPlanetPool pool;

    address alice = makeAddr("alice");
    address sybil1 = makeAddr("sybil1");
    address sybil2 = makeAddr("sybil2");
    address collector = makeAddr("collector");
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

        pioneer.setCargoLedger(address(ledger));
        fsm.setAuthorizedModule(address(pioneer), true);
        fsm.setAuthorizedModule(address(pool), true);
        fuel.setMinter(address(pioneer), true);
        fuel.setMinter(address(pool), true);
        ledger.setAuthorizedModule(address(pioneer), true);
        ledger.setAuthorizedModule(address(pool), true);
        tokens.setOperator(address(ledger), true);
    }

    function _onboardUndocked(address player, bytes32 tag) internal returns (uint256 fid) {
        vm.startPrank(player);
        pioneer.claimStarterPack();
        (, fid) = pioneer.mintPioneerShip(0, tag);
        vm.stopPrank();
    }

    /// @notice Adversarial: Sybil accounts farming Newbie Orbit get berth-exemption,
    ///         but ALL output is strictly account-bound (0 tradable FUEL, cannot transfer to collector),
    ///         and once >14d AND >=800 FUEL claimed, berth-exemption ends immediately.
    function test_S11a_AdversarialSybilNewbieOrbitBoundOutputAndGraduation() public {
        // Half-life compressed into 14-21d window (14d = 604,800 blocks at Base 2s/block)
        uint256 hl = config.getConfig().halfLifeBlocks;
        assertGe(hl, 604_800);
        assertLe(hl, 907_200);

        uint256 fSybil1 = _onboardUndocked(sybil1, keccak256("sybil1"));
        uint256 fSybil2 = _onboardUndocked(sybil2, keccak256("sybil2"));

        // Neither sybil is docked at mainPlanetId=1, yet both can startMining & claim in Newbie Orbit (berth-exempt)
        assertTrue(pool.isInNewbieOrbit(sybil1));
        vm.prank(sybil1);
        pool.startMining(fSybil1);
        vm.prank(sybil2);
        pool.startMining(fSybil2);

        // Warp 50 hours -> sybil1 claims 900e18 FUEL equiv (still within 14d so output is strictly bound!)
        vm.warp(block.timestamp + 50 hours);
        uint256 sybil1BoundBefore = ledger.getBoundBalance(sybil1, 0);
        vm.prank(sybil1);
        uint256 claimed1 = pool.claimMainPoolReward();
        assertEq(claimed1, 900e18);

        // Adversarial check: 0 tradable ERC20 FUEL minted to sybil1 -> cannot transfer to collector!
        assertEq(fuel.balanceOf(sybil1), 0);
        assertEq(ledger.getBoundBalance(sybil1, 0) - sybil1BoundBefore, 900e18);
        vm.prank(sybil1);
        vm.expectRevert();
        fuel.transfer(collector, 1e18);

        // Even after claiming 900e18 (>=800), sybil1 is still <14 days so still in newbie orbit until 14d elapses
        assertTrue(pool.isInNewbieOrbit(sybil1));

        // Warp past 14 days (total 15 days): sybil1 has >=800 claimed AND >=14d -> graduated out of newbie orbit!
        vm.warp(block.timestamp + 15 days);
        assertFalse(pool.isInNewbieOrbit(sybil1));
        // sybil2 never claimed (<800 FUEL) -> still in newbie orbit due to OR condition (<800 FUEL)
        assertTrue(pool.isInNewbieOrbit(sybil2));

        // Graduated sybil1 is NOT docked at mainPlanetId=1 -> claim now reverts FleetNotDockedAtMainPlanet!
        vm.prank(sybil1);
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.FleetNotDockedAtMainPlanet.selector, fSybil1, 0, 1));
        pool.claimMainPoolReward();
    }

    /// @notice S-11a Hard Age Cutoff: >45 days OR rate <10% permanently revokes main-pool claim eligibility.
    function test_S11a_HardAgeCutoff45DaysAndSub10PercentRate() public {
        uint256 fAlice = _onboardUndocked(alice, keccak256("s11a_alice"));
        vm.prank(alice);
        pool.startMining(fAlice);
        assertTrue(pool.isEligibleForMainPool(alice));

        // Case A: Age exceeds 45 days (45 days + 1 second) -> rate=0, pending=0, claim reverts!
        vm.warp(block.timestamp + 45 days + 1);
        assertFalse(pool.isEligibleForMainPool(alice));
        assertEq(pool.getCurrentMainPoolRate(alice), 0);
        assertEq(pool.pendingMainPoolReward(alice), 0);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.MainPoolEligibilityExpired.selector, alice));
        pool.claimMainPoolReward();

        // Case B: Rate drops below 10% (ageBlocks > 9 * halfLife -> rate = base * H / (H + 9.5H) < 10%)
        // Test on a fresh account within 45 days timestamp but high block age
        uint256 fSybil = _onboardUndocked(sybil1, keccak256("s11a_rate_cutoff"));
        vm.prank(sybil1);
        pool.startMining(fSybil);
        assertTrue(pool.isEligibleForMainPool(sybil1));

        uint256 hl = config.getConfig().halfLifeBlocks;
        vm.roll(block.number + hl * 10); // rate = base * 1 / 11 = 9.09% < 10%
        assertFalse(pool.isEligibleForMainPool(sybil1));
        assertEq(pool.getCurrentMainPoolRate(sybil1), 0);

        vm.prank(sybil1);
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.MainPoolEligibilityExpired.selector, sybil1));
        pool.claimMainPoolReward();

        // Adversarial: non-owner cannot alter newbie/cutoff params
        vm.prank(stranger);
        vm.expectRevert();
        pool.setNewbieAndCutoffParams(1 days, 100e18, 10 days, 500);
    }
}
