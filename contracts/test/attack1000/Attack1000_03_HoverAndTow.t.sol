// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../../src/core/FleetStateMachine.sol";
import {IFleetState} from "../../src/interfaces/IFleetState.sol";
import {CargoLedger} from "../../src/core/CargoLedger.sol";
import {FuelToken} from "../../src/core/FuelToken.sol";
import {DirectionTokens} from "../../src/core/DirectionTokens.sol";
import {GameConfig} from "../../src/core/GameConfig.sol";
import {MainPlanetPool} from "../../src/world/MainPlanetPool.sol";

/// @notice Attack1000 Suite 3 (S-15c part 1): Hover Arrears -> Debt & Forced TowImpounded + Tow Impound Zone Blocks MainPool (2 vectors)
contract Attack1000_03_HoverAndTowTest is Test {
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    GameConfig config;
    MainPlanetPool mainPool;

    address alice = address(0xA11CE);

    function setUp() public {
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        config = new GameConfig();
        ledger = new CargoLedger(address(fsm), address(tokens));
        ledger.setFuelToken(address(fuel));
        ledger.setGameConfig(address(config));

        fsm.setFuelToken(address(fuel));
        fsm.setAuthorizedModule(address(ledger), true);
        fuel.setMinter(address(fsm), true);
        fuel.setMinter(address(ledger), true);

        mainPool = new MainPlanetPool(address(0), address(fsm), address(fuel), address(ledger), address(config));
        fsm.setMainPlanetPool(address(mainPool));
        fsm.setAuthorizedModule(address(mainPool), true);
        fuel.setMinter(address(mainPool), true);
        ledger.setAuthorizedModule(address(mainPool), true);
    }

    /// @notice Vector 10: Out-of-fuel hover arrears are NOT forgiven; shortfall converts to debt & forces TowImpounded lock.
    function test_Attack10_HoverArrearsBecomeDebtAndForceTowImpound() public {
        uint256 fid = fsm.createFleet(alice, 2, keccak256("deep-hover"));
        // Alice has only 1 FUEL, hovers for 2 hours (owes 6 FUEL at 3 FUEL/hr -> 5 FUEL shortfall)
        fuel.mint(alice, 1e18);
        vm.prank(alice);
        fuel.approve(address(fsm), type(uint256).max);

        vm.warp(block.timestamp + 2 hours);
        (uint256 burned, uint256 shortfall) = fsm.settleHoverFuel(fid);
        assertEq(burned, 1e18);
        assertEq(shortfall, 5e18);
        assertEq(fsm.hoverFuelDebt(fid), 5e18, "shortfall must be recorded as debt, never forgiven");
        assertTrue(fsm.isHoverImpounded(fid), "fleet must be forced into TowImpounded");

        // Impounded fleet CANNOT move until debt is repaid
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsTowImpounded.selector, fid));
        fsm.initiateMove(fid, 2, keccak256("escape"), 10, 0, 0, "");

        // Repaying debt releases impound
        fuel.mint(alice, 10e18);
        vm.prank(alice);
        fsm.repayHoverFuelDebt(fid);
        assertEq(fsm.hoverFuelDebt(fid), 0);
        assertFalse(fsm.isHoverImpounded(fid));
    }

    /// @notice Vector 12: Towed fleet enters independent tow-impound zone and is blocked from claiming MainPlanetPool.
    function test_Attack12_TowEntersImpoundZoneAndBlocksMainPool() public {
        uint256 fid = fsm.createFleet(alice, 2, keccak256("stranded"));
        fuel.mint(alice, 100e18);
        vm.prank(alice);
        fuel.approve(address(ledger), type(uint256).max);

        vm.prank(alice);
        ledger.towFleetToDefaultPlanet(fid);
        assertTrue(ledger.isTowImpoundZone(fid), "towed fleet must be marked in independent tow-impound zone");

        // Attempting to start mining / claim MainPlanetPool while in tow-impound zone MUST revert
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.TowImpoundedCannotClaimMainPool.selector, fid));
        mainPool.startMining(fid);
    }
}
