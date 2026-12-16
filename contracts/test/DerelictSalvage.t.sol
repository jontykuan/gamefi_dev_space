// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";

contract DerelictSalvageTest is Test {
    GameConfig public config;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    DerelictSalvage public salvage;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        salvage = new DerelictSalvage(address(fsm), address(ledger), address(fuel), address(config));

        fsm.setAuthorizedModule(address(salvage), true);
        ledger.setAuthorizedModule(address(salvage), true);
        ledger.setGameConfig(address(config));

        fuel.mint(bob, 1_000e18);
    }

    /// @notice Marking Derelict reverts before 7 days; at >=7 days emits ONLY sectorId without leaking coords/coordHash.
    function test_G06c_MarkDerelictAfter7DaysEmitsOnlySectorIdNoCoordLeak() public {
        bytes32 secretCoordHash = keccak256("secret_x_y_z_salt");
        uint256 fAlice = fsm.createFleet(alice, 88, secretCoordHash);

        // 7 days - 1 second -> reverts
        vm.warp(block.timestamp + 7 days - 1);
        assertFalse(salvage.isDerelictEligible(fAlice));
        vm.expectRevert(
            abi.encodeWithSelector(DerelictSalvage.FleetNotIdleLongEnough.selector, fAlice, 7 days - 1, 7 days)
        );
        salvage.markDerelict(fAlice);

        // Exactly 7 days -> succeeds, record logs to verify NO coordHash or xyz data is emitted
        vm.warp(block.timestamp + 1);
        assertTrue(salvage.isDerelictEligible(fAlice));

        vm.recordLogs();
        salvage.markDerelict(fAlice);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(uint8(fsm.getFleetState(fAlice)), uint8(IFleetState.FleetState.Derelict));

        bool foundDerelictEvent = false;
        bytes32 expectedTopic0 = keccak256("FleetMarkedDerelict(uint256,uint32)");
        for (uint256 i = 0; i < logs.length; ++i) {
            // Ensure secretCoordHash never appears in any topic or data
            assertTrue(logs[i].data.length == 0 || keccak256(logs[i].data) != keccak256(abi.encode(secretCoordHash)));
            if (logs[i].topics[0] == expectedTopic0) {
                foundDerelictEvent = true;
                assertEq(logs[i].topics.length, 3); // topic0 + fleetId + sectorId ONLY
                assertEq(uint256(logs[i].topics[1]), fAlice);
                assertEq(uint256(logs[i].topics[2]), 88);
                assertEq(logs[i].data.length, 0); // zero unindexed coord payload
            }
        }
        assertTrue(foundDerelictEvent);
    }

    /// @notice Unscanned derelict salvage reverts; after radar scan in same sector, residual cargo transfers cleanly.
    function test_G06c_UnscannedSalvageRevertsAndScannedSalvageTransfersCargo() public {
        uint256 fAlice = fsm.createFleet(alice, 88, keccak256("alice_secret"));
        uint256 fBob = fsm.createFleet(bob, 88, keccak256("bob_coord"));

        ledger.creditFleetCargo(fAlice, 1, 250);
        ledger.creditFleetCargo(fAlice, 5, 150);

        vm.warp(block.timestamp + 7 days);
        salvage.markDerelict(fAlice);

        // Salvaging without prior radar scan reverts DerelictNotScanned
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(DerelictSalvage.DerelictNotScanned.selector, fAlice, bob));
        salvage.salvageDerelict(fBob, fAlice);

        // Bob radar-scans derelict (burns 10 FUEL) then salvages all residual cargo
        uint256 bobFuelBefore = fuel.balanceOf(bob);
        vm.startPrank(bob);
        fuel.approve(address(salvage), 10e18);
        salvage.scanDerelict(fBob, fAlice);
        assertEq(bobFuelBefore - fuel.balanceOf(bob), 10e18);
        assertTrue(salvage.scannedBy(fAlice, bob));

        uint256 total = salvage.salvageDerelict(fBob, fAlice);
        assertEq(total, 400);
        assertEq(ledger.getFleetCargo(fBob, 1), 250);
        assertEq(ledger.getFleetCargo(fBob, 5), 150);
        assertEq(ledger.getFleetCargo(fAlice, 1), 0);
        assertEq(ledger.getFleetCargo(fAlice, 5), 0);

        // Duplicate salvage reverts
        vm.expectRevert(abi.encodeWithSelector(DerelictSalvage.DerelictAlreadySalvaged.selector, fAlice));
        salvage.salvageDerelict(fBob, fAlice);
        vm.stopPrank();
    }
}
