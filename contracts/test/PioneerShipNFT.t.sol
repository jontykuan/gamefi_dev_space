// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract PioneerShipNFTTest is Test {
    FleetStateMachine public fsm;
    FuelToken public fuel;
    PioneerShipNFT public pioneer;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);

    function setUp() public {
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));

        fsm.setFuelToken(address(fuel));
        fsm.setAuthorizedModule(address(pioneer), true);
        fuel.setMinter(address(pioneer), true);
    }

    function test_ClaimStarterPackOnceAndDuplicateReverts() public {
        vm.prank(alice);
        pioneer.claimStarterPack();

        assertTrue(pioneer.starterClaimed(alice));
        assertEq(fuel.balanceOf(alice), pioneer.STARTER_FUEL_GRANT());

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PioneerShipNFT.StarterPackAlreadyClaimed.selector, alice));
        pioneer.claimStarterPack();
    }

    function test_MintPioneerShipWithoutStarterPackReverts() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PioneerShipNFT.StarterPackNotClaimed.selector, alice));
        pioneer.mintPioneerShip(1, keccak256("coord-1"));
    }

    function test_MintPioneerShipConsumesFuelAndCreatesFirstFleet() public {
        bytes32 h1 = keccak256("alice-pioneer-coord");

        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (uint256 tokenId, uint256 fleetId) = pioneer.mintPioneerShip(1, h1);
        vm.stopPrank();

        assertEq(tokenId, 1);
        assertEq(fleetId, 1);
        assertEq(pioneer.ownerOf(tokenId), alice);
        assertEq(pioneer.pioneerTokenOf(alice), tokenId);
        assertEq(pioneer.pioneerFleetOf(alice), fleetId);
        assertEq(fuel.balanceOf(alice), pioneer.STARTER_FUEL_GRANT() - pioneer.PIONEER_MINT_COST());

        IFleetState.FleetInfo memory info = fsm.getFleetInfo(fleetId);
        assertEq(info.owner, alice);
        assertEq(info.sectorId, 1);
        assertEq(info.coordHash, h1);
        assertEq(uint256(info.state), uint256(IFleetState.FleetState.IdleExposed));
    }

    function test_MintPioneerShipDuplicateReverts() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (uint256 tokenId,) = pioneer.mintPioneerShip(1, keccak256("c1"));

        vm.expectRevert(abi.encodeWithSelector(PioneerShipNFT.PioneerAlreadyMinted.selector, alice, tokenId));
        pioneer.mintPioneerShip(1, keccak256("c2"));
        vm.stopPrank();
    }

    function test_PioneerShipIsSoulboundNonTransferable() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (uint256 tokenId,) = pioneer.mintPioneerShip(1, keccak256("c1"));

        vm.expectRevert(PioneerShipNFT.PioneerNonTransferable.selector);
        pioneer.transferFrom(alice, bob, tokenId);
        vm.stopPrank();
    }

    function test_OnboardingThenBuildSecondAndThirdFleetWithFuel() public {
        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fleet1) = pioneer.mintPioneerShip(1, keccak256("f1"));
        assertEq(fleet1, 1);

        // Remaining starter FUEL (80) is insufficient for 2nd fleet (150) -> reverts
        fuel.approve(address(fsm), type(uint256).max);
        vm.expectRevert();
        fsm.createFleetForSelf(1, keccak256("f2-fail"));
        vm.stopPrank();

        // Simulate earning 300 FUEL through exploration/mining/market
        fuel.mint(alice, 300e18);
        uint256 balBefore = fuel.balanceOf(alice);
        uint256 cost = fsm.fleetBuildFuelCost();

        vm.startPrank(alice);
        uint256 fleet2 = fsm.createFleetForSelf(1, keccak256("f2"));
        uint256 fleet3 = fsm.createFleetForSelf(2, keccak256("f3"));
        vm.stopPrank();

        assertEq(fleet2, 2);
        assertEq(fleet3, 3);
        assertEq(fsm.getFleetInfo(fleet2).owner, alice);
        assertEq(fsm.getFleetInfo(fleet3).owner, alice);
        assertEq(fsm.getFleetInfo(fleet3).sectorId, 2);
        assertEq(fuel.balanceOf(alice), balBefore - (cost * 2));
    }
}
