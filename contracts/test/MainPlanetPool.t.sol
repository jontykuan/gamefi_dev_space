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

contract MainPlanetPoolTest is Test {
    GameConfig public config;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PioneerShipNFT public pioneer;
    MainPlanetPool public pool;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.roll(100);

        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        pool = new MainPlanetPool(address(pioneer), address(fsm), address(fuel), address(ledger), address(config));

        fsm.setFuelToken(address(fuel));
        fsm.setGameConfig(address(config));
        fsm.setAuthorizedModule(address(pioneer), true);
        fsm.setAuthorizedModule(address(pool), true);

        fuel.setMinter(address(pioneer), true);
        fuel.setMinter(address(pool), true);

        ledger.setAuthorizedModule(address(pool), true);
        ledger.setGameConfig(address(config));
    }

    function _onboard(address player) internal returns (uint256 pioneerFleetId) {
        vm.startPrank(player);
        pioneer.claimStarterPack();
        fuel.approve(address(pioneer), 20e18);
        (, pioneerFleetId) = pioneer.mintPioneerShip(0, keccak256(abi.encodePacked(player, "pioneer")));
        vm.stopPrank();
        fsm.setDockedPlanet(pioneerFleetId, 1);
    }

    /// @notice Only Pioneer Ship can mine; a second fleet or duplicate mine reverts.
    function test_G04b_SecondShipOrDuplicateMineReverts() public {
        uint256 pioneerFleet = _onboard(alice);

        // Give Alice FUEL to build a second (non-Pioneer) fleet
        fuel.mint(alice, 200e18);
        vm.startPrank(alice);
        fuel.approve(address(fsm), 150e18);
        uint256 secondFleet = fsm.createFleetForSelf(0, keccak256("second_fleet"));

        // Second fleet is NOT Pioneer -> reverts
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.OnlyPioneerFleetAllowed.selector, secondFleet));
        pool.startMining(secondFleet);

        // Pioneer fleet succeeds
        pool.startMining(pioneerFleet);

        // Second mine call by same wallet reverts
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.AlreadyMiningInMainPool.selector, alice));
        pool.startMining(pioneerFleet);
        vm.stopPrank();
    }

    /// @notice Integer age decay: rate = baseRate * H / (H + ageBlocks), H = 1,296,000.
    ///         Also verifies finite pool depletion and 10% regeneration under time-warp.
    function test_G04b_AgeDecayFormulaAndPoolRegen() public {
        uint256 pioneerFleet = _onboard(alice);

        vm.prank(alice);
        pool.startMining(pioneerFleet);

        // Age 0 -> 18e18 / hr
        assertEq(pool.getCurrentMainPoolRate(alice), 18e18);

        // Fast-forward 1 half-life (1,296,000 blocks) -> 18e18 * H / 2H = 9e18 / hr
        vm.roll(block.number + 604_800);
        assertEq(pool.getCurrentMainPoolRate(alice), 9e18);

        // Fast-forward another half-life (total 2H) -> 18e18 * H / 3H = 6e18 / hr
        vm.roll(block.number + 604_800);
        assertEq(pool.getCurrentMainPoolRate(alice), 6e18);

        // Claim after 10 hours at 6e18/hr -> 60e18 FUEL minted & deducted from pool
        vm.warp(block.timestamp + 10 hours);
        uint256 reserveBefore = pool.currentPoolReserve();
        assertEq(reserveBefore, 10_000_000e18);

        uint256 boundBefore = ledger.getBoundBalance(alice, 0);
        vm.prank(alice);
        uint256 claimed = pool.claimMainPoolReward();
        assertEq(claimed, 60e18);
        assertEq(ledger.getBoundBalance(alice, 0) - boundBefore, 60e18);
        assertEq(pool.poolReserve(), 10_000_000e18 - 60e18);

        // S-10a: 1 active miner * 18/hr * 0.5x (>80% water) = 9e18/hr -> +90e18 over 10h, capped at 10,000,000e18
        vm.warp(block.timestamp + 10 hours);
        assertEq(pool.currentPoolReserve(), 10_000_000e18);
    }

    /// @notice Abandon-reset reverts if any Active/InTransit fleet exists; once all fleets abandoned,
    ///         cargo & unclaimed yield are zeroed and base rate is restored.
    function test_G04b_AbandonResetPreconditionsAndRateRecovery() public {
        uint256 pioneerFleet = _onboard(alice);

        // Credit cargo onto Alice's Pioneer fleet and start mining
        ledger.creditFleetCargo(pioneerFleet, 1, 500);
        vm.prank(alice);
        pool.startMining(pioneerFleet);

        // Build a second fleet as well
        fuel.mint(alice, 200e18);
        vm.startPrank(alice);
        fuel.approve(address(fsm), 150e18);
        uint256 secondFleet = fsm.createFleetForSelf(0, keccak256("alice_f2"));
        vm.stopPrank();

        // Advance 1 half-life & 5 hours so rate decays to 9e18/hr and unclaimed reward accrues
        vm.roll(block.number + 604_800);
        vm.warp(block.timestamp + 5 hours);
        assertEq(pool.getCurrentMainPoolRate(alice), 9e18);
        assertEq(pool.pendingMainPoolReward(alice), 45e18);

        // Attempt abandonAndResetAccount with 2 active fleets -> reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.ActiveFleetsRemaining.selector, alice, 2));
        pool.abandonAndResetAccount();

        // Abandon only Pioneer fleet -> still 1 active fleet -> still reverts
        vm.startPrank(alice);
        fsm.abandonFleet(pioneerFleet);
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.ActiveFleetsRemaining.selector, alice, 1));
        pool.abandonAndResetAccount();

        // Abandon second fleet -> 0 active fleets -> abandonAndResetAccount succeeds
        fsm.abandonFleet(secondFleet);
        uint256 fuelBefore = fuel.balanceOf(alice);
        pool.abandonAndResetAccount();
        vm.stopPrank();

        // Rate recovered to full 18e18/hr, cargo zeroed, unclaimed yield forfeited (no FUEL minted)
        assertEq(pool.getCurrentMainPoolRate(alice), 18e18);
        assertEq(ledger.getFleetCargo(pioneerFleet, 1), 0);
        assertEq(pool.pendingMainPoolReward(alice), 0);
        assertEq(fuel.balanceOf(alice), fuelBefore);
    }
}
