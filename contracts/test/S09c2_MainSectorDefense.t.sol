// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {DeepSpaceTrade} from "../src/world/DeepSpaceTrade.sol";

contract S09c2MainSectorDefenseTest is Test {
    FleetStateMachine fsm;
    CargoLedger ledger;
    FuelToken fuel;
    DirectionTokens tokens;
    GameConfig config;
    DeepSpaceTrade dst;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        config = new GameConfig();
        dst = new DeepSpaceTrade(address(fsm), address(ledger), address(fuel), address(config));

        ledger.setAuthorizedModule(address(this), true);
        ledger.setAuthorizedModule(address(dst), true);
        fsm.setAuthorizedModule(address(dst), true);
        fuel.mint(bob, 1_000e18);
        vm.prank(bob);
        fuel.approve(address(dst), type(uint256).max);
    }

    function test_S09c2_MainSectorForbidsDeepSpaceTradeAndFleetCargoTransfer() public {
        // Two fleets in Main Planet sector (sectorId = 0)
        uint256 fAlice = fsm.createFleet(alice, 0, keccak256("a0"));
        uint256 fBob = fsm.createFleet(bob, 0, keccak256("b0"));
        ledger.creditFleetCargo(fAlice, 1, 50);

        // Adversarial: createTradeOffer in Main Planet sector 0 MUST revert
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(DeepSpaceTrade.DeepSpaceTradeForbiddenInMainSector.selector, 0));
        dst.createTradeOffer(fAlice, fBob, 1, 10, 5e18, uint64(block.timestamp + 1 hours));

        // Adversarial: transferFleetCargo in Main Planet sector 0 MUST revert
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CargoLedger.CargoTransferForbiddenInMainSector.selector, 0));
        ledger.transferFleetCargo(fAlice, fBob, 1, 10);
    }

    function test_S09c2_OuterSectorAllowsDeepSpaceTradeAndFleetCargoTransfer() public {
        // Two fleets in outer sector 42
        uint256 fAlice = fsm.createFleet(alice, 42, keccak256("a42"));
        uint256 fBob = fsm.createFleet(bob, 42, keccak256("b42"));
        ledger.creditFleetCargo(fAlice, 1, 50);

        // Deep-space P2P trade succeeds in outer sector
        vm.prank(alice);
        uint256 offerId = dst.createTradeOffer(fAlice, fBob, 1, 10, 5e18, uint64(block.timestamp + 1 hours));
        vm.prank(bob);
        dst.settleTradeOffer(offerId);
        assertEq(ledger.getFleetCargo(fBob, 1), 10);

        // Fleet-to-fleet cargo transfer succeeds in outer sector
        vm.prank(alice);
        ledger.transferFleetCargo(fAlice, fBob, 1, 15);
        assertEq(ledger.getFleetCargo(fAlice, 1), 25);
        assertEq(ledger.getFleetCargo(fBob, 1), 25);

        // Adversarial: unauthorized caller cannot transfer alice's cargo
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ICargoLedger.UnauthorizedLedgerCaller.selector, bob));
        ledger.transferFleetCargo(fAlice, fBob, 1, 5);
    }
}
