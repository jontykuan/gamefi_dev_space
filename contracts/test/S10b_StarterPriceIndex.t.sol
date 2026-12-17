// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";

contract S10b_StarterPriceIndexTest is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PioneerShipNFT pioneer;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");
    address dave = makeAddr("dave");
    address eve = makeAddr("eve");
    address stranger = makeAddr("stranger");

    function setUp() public {
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));

        pioneer.setCargoLedger(address(ledger));
        pioneer.setGameConfig(address(config));
        fsm.setAuthorizedModule(address(pioneer), true);
        ledger.setAuthorizedModule(address(pioneer), true);
        fuel.setMinter(address(pioneer), true);
    }

    function test_S10b_StarterPriceIndexDefaultOnClamp50To300AndToggleOff() public {
        // Default: switch ON, anchor = 20 FUEL => index = 1.0x (10_000 bps) => 100 FUEL
        assertTrue(pioneer.starterPriceIndexEnabled());
        assertEq(pioneer.effectivePioneerMintCost(), 20e18);
        assertEq(pioneer.currentPriceIndexBps(), 10_000);
        assertEq(pioneer.currentStarterFuelGrant(), 100e18);

        vm.prank(alice);
        pioneer.claimStarterPack();
        assertEq(ledger.getBoundBalance(alice, 0), 100e18);

        // Mint cost doubles to 40 FUEL (index = 2.0x) => starter grant = 200 FUEL
        GameConfig.Config memory c = config.getConfig();
        c.pioneerMintCost = 40e18;
        config.setConfig(c);
        assertEq(pioneer.currentPriceIndexBps(), 20_000);
        assertEq(pioneer.currentStarterFuelGrant(), 200e18);

        vm.prank(bob);
        pioneer.claimStarterPack();
        assertEq(ledger.getBoundBalance(bob, 0), 200e18);

        // Extreme high mint cost 100 FUEL (index = 5.0x => raw 500 FUEL) => clamped to ceiling 300 FUEL
        c.pioneerMintCost = 100e18;
        config.setConfig(c);
        assertEq(pioneer.currentStarterFuelGrant(), 300e18);

        vm.prank(carol);
        pioneer.claimStarterPack();
        assertEq(ledger.getBoundBalance(carol, 0), 300e18);

        // Extreme low mint cost 4 FUEL (index = 0.2x => raw 20 FUEL) => clamped to floor 50 FUEL
        c.pioneerMintCost = 4e18;
        config.setConfig(c);
        assertEq(pioneer.currentStarterFuelGrant(), 50e18);

        vm.prank(dave);
        pioneer.claimStarterPack();
        assertEq(ledger.getBoundBalance(dave, 0), 50e18);

        // Toggle switch OFF => fixed 100 FUEL regardless of mint cost
        pioneer.setStarterPriceIndexEnabled(false);
        assertEq(pioneer.currentStarterFuelGrant(), 100e18);

        vm.prank(eve);
        pioneer.claimStarterPack();
        assertEq(ledger.getBoundBalance(eve, 0), 100e18);
    }

    function test_S10b_AdversarialNonOwnerAndInvalidBoundsRevert() public {
        vm.prank(stranger);
        vm.expectRevert();
        pioneer.setStarterPriceIndexEnabled(false);

        vm.prank(stranger);
        vm.expectRevert();
        pioneer.setCurrentAnchorMintCost(40e18);

        vm.prank(stranger);
        vm.expectRevert();
        pioneer.setStarterGrantBounds(50e18, 300e18);

        // min > max reverts
        vm.expectRevert(abi.encodeWithSelector(PioneerShipNFT.InvalidStarterGrantBounds.selector, 301e18, 300e18));
        pioneer.setStarterGrantBounds(301e18, 300e18);
    }
}
