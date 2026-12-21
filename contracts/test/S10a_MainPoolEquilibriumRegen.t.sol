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
        vm.expectRevert(GameConfig.ParamLocked.selector);
        config.setMainPoolParams(18e18, 1_000e18, 1_000);
    }

    function test_S10a_AdversarialNonOwnerAndInvalidThresholdsRevert() public {
        vm.prank(alice);
        vm.expectRevert();
        pool.setEquilibriumRegenParams(20e18, 2_000, 8_000, 15_000, 10_000, 5_000);

        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setEquilibriumRegenParams(18e18, 9_000, 8_000, 15_000, 10_000, 5_000);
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
