// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";

contract CargoLedgerTest is Test {
    FleetStateMachine public fsm;
    DirectionTokens public tokens;
    CargoLedger public ledger;

    address public alice = address(0xA11CE);
    uint256 public fleetId;

    function setUp() public {
        fsm = new FleetStateMachine();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        tokens.setOperator(address(ledger), true);

        fleetId = fsm.createFleet(alice, 1, keccak256("c"));
        fsm.setDockedPlanet(fleetId, 101);
    }

    function test_ExternalTransferCannotIncreaseFleetCargo() public {
        tokens.mint(alice, 1, 500);
        assertEq(tokens.balanceOf(alice, 1), 500);
        assertEq(ledger.getFleetCargo(fleetId, 1), 0);
    }

    function test_SeventeenthResourceSlotReverts() public {
        for (uint16 rid = 1; rid <= 16; ++rid) {
            ledger.creditFleetCargo(fleetId, rid, 10);
        }
        assertEq(ledger.getFleetResourceIds(fleetId).length, 16);

        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoSlotLimitExceeded.selector, fleetId, uint16(17)));
        ledger.creditFleetCargo(fleetId, 17, 1);
    }

    function test_LootLockedBlocksOutboundAllowsInbound() public {
        ledger.creditFleetCargo(fleetId, 1, 100);
        ledger.setLootLocked(fleetId, true);

        // Outbound unload reverts
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.CargoLootLocked.selector, fleetId));
        ledger.unloadCargo(fleetId, 101, 1, 50);

        // Inbound credit still allowed
        ledger.creditFleetCargo(fleetId, 2, 25);
        assertEq(ledger.getFleetCargo(fleetId, 2), 25);
    }

    function test_OutOfPlanetCommRadiusReverts() public {
        tokens.mint(alice, 1, 100);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.OutOfPlanetCommRadius.selector, fleetId, 999));
        ledger.loadCargo(fleetId, 999, 1, 10);
    }
}
