// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../../src/core/FleetStateMachine.sol";
import {IFleetState} from "../../src/interfaces/IFleetState.sol";
import {IFleetRoster} from "../../src/interfaces/IFleetRoster.sol";
import {FleetRoster} from "../../src/core/FleetRoster.sol";
import {ShipHullRegistry} from "../../src/core/ShipHullRegistry.sol";
import {CargoLedger} from "../../src/core/CargoLedger.sol";
import {GameConfig} from "../../src/core/GameConfig.sol";
import {Shipyard} from "../../src/core/Shipyard.sol";
import {FuelToken} from "../../src/core/FuelToken.sol";
import {DirectionTokens} from "../../src/core/DirectionTokens.sol";
import {CombatMath} from "../../src/libraries/CombatMath.sol";

/// @notice Attack1000 Suite 1 (S-15a): FleetRoster & Shipyard adversarial regression (5 vectors)
contract Attack1000_01_ShipyardRosterTest is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    ShipHullRegistry hulls;
    CargoLedger ledger;
    GameConfig config;
    Shipyard shipyard;
    FuelToken fuel;
    DirectionTokens tokens;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    uint256 aliceFleet;
    uint256 bobFleet;

    function setUp() public {
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        hulls = new ShipHullRegistry();
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        ledger.setFuelToken(address(fuel));
        ledger.setFleetRoster(address(roster));
        roster.setShipHullRegistry(address(hulls));
        roster.setCargoLedger(address(ledger));
        roster.setGameConfig(address(config));

        shipyard = new Shipyard(
            address(fsm),
            address(hulls),
            address(roster),
            address(ledger),
            address(config)
        );
        shipyard.setFuelToken(address(fuel));
        shipyard.setResourceTokens(address(tokens));
        roster.setAuthorizedModule(address(shipyard), true);
        ledger.setAuthorizedModule(address(shipyard), true);
        fsm.setAuthorizedModule(address(shipyard), true);
        fuel.setMinter(address(shipyard), true);
        tokens.setOperator(address(shipyard), true);
        tokens.setOperator(address(ledger), true);
        fuel.setMinter(address(ledger), true);

        aliceFleet = fsm.createFleet(alice, 1, keccak256("a0"));
        bobFleet = fsm.createFleet(bob, 1, keccak256("b0"));
        fsm.setDockedPlanet(aliceFleet, 1);
        fsm.setDockedPlanet(bobFleet, 1);

        // Fund Alice & Bob for ship builds & market trades
        fuel.mint(alice, 10_000e18);
        fuel.mint(bob, 10_000e18);
        tokens.mint(alice, 1, 5_000);
        tokens.mint(alice, 2, 5_000);
        tokens.mint(alice, 4, 5_000);
        vm.prank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        vm.prank(alice);
        fuel.approve(address(shipyard), type(uint256).max);
        vm.prank(bob);
        fuel.approve(address(ledger), type(uint256).max);
        vm.prank(bob);
        fuel.approve(address(shipyard), type(uint256).max);
    }

    /// @notice Vector 1: Fleet owner CANNOT call setFleetRoster to mint free ships or wipe bound flags.
    function test_Attack1_FleetOwnerCannotCallSetFleetRoster() public {
        CombatMath.ShipUnit[] memory fakeUnits = new CombatMath.ShipUnit[](2);
        fakeUnits[0] = hulls.toCombatUnit(101);
        fakeUnits[1] = hulls.toCombatUnit(201);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IFleetRoster.UnauthorizedRosterCaller.selector, alice));
        roster.setFleetRoster(aliceFleet, fakeUnits);
    }

    /// @notice Vector 2: Listed ship is locked by unique unitId (blocks duplicate listing, combat lock, and dismantle).
    function test_Attack2_ListedShipUnitIdBlocksDuplicateListCombatAndDismantle() public {
        vm.prank(alice);
        shipyard.buildShip(aliceFleet, 101);
        uint256 unitId = roster.getShipUnitId(aliceFleet, 0);

        vm.prank(alice);
        uint256 listingId = shipyard.listShipForSale(aliceFleet, 0, 100e18);
        assertTrue(roster.isUnitListed(unitId));

        // Duplicate listing must revert
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.ShipAlreadyListed.selector, unitId));
        shipyard.listShipForSale(aliceFleet, 0, 100e18);

        // Combat lock on fleet with listed ship must revert
        vm.expectRevert(abi.encodeWithSelector(FleetRoster.FleetHasListedShip.selector, aliceFleet));
        roster.setCombatLock(aliceFleet, true);

        // Dismantling listed ship must revert
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FleetRoster.ShipUnitListedForSale.selector, unitId));
        shipyard.dismantleShip(aliceFleet, 0);

        // Cancelling unlocks cleanly
        vm.prank(alice);
        shipyard.cancelShipListing(listingId);
        assertFalse(roster.isUnitListed(unitId));
    }

    /// @notice Vector 3: repairCount metadata transfers with unitId across ownership/fleet transfer (no wash-reset).
    function test_Attack3_RepairCountTransfersWithUnitId() public {
        vm.prank(alice);
        shipyard.buildShip(aliceFleet, 101);
        uint256 unitId = roster.getShipUnitId(aliceFleet, 0);

        // Record 3 repairs before sale
        roster.recordShipRepair(aliceFleet, 0);
        roster.recordShipRepair(aliceFleet, 0);
        roster.recordShipRepair(aliceFleet, 0);
        assertEq(roster.shipRepairCount(aliceFleet, 0), 3);
        assertEq(roster.unitRepairCount(unitId), 3);

        vm.prank(alice);
        uint256 listingId = shipyard.listShipForSale(aliceFleet, 0, 100e18);
        vm.prank(bob);
        shipyard.buyListedShip(listingId, bobFleet);

        assertEq(roster.getShipUnitId(bobFleet, 0), unitId);
        assertEq(roster.shipRepairCount(bobFleet, 0), 3, "repairCount must follow unitId to buyer");
        assertEq(roster.unitRepairCount(unitId), 3);
    }

    /// @notice Vector 4: Scrapped ship (repairCount >= maxRepairCount) CANNOT be listed on ShipMarket.
    function test_Attack4_ScrappedShipCannotBeListed() public {
        vm.prank(alice);
        shipyard.buildShip(aliceFleet, 101);

        // Hit maxRepairCount = 5 => forced scrap
        for (uint256 i = 0; i < 5; ++i) {
            roster.recordShipRepair(aliceFleet, 0);
        }
        assertTrue(roster.shipScrapped(aliceFleet, 0));

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.CannotListScrappedShip.selector, aliceFleet, 0));
        shipyard.listShipForSale(aliceFleet, 0, 50e18);
    }

    /// @notice Vector 5: First-purchase bound ship CANNOT be dismantled to launder bound value into tradable assets.
    function test_Attack5_BoundShipCannotBeDismantled() public {
        vm.prank(alice);
        shipyard.buildShip(aliceFleet, 101);
        vm.prank(alice);
        uint256 listingId = shipyard.listShipForSale(aliceFleet, 0, 100e18);

        // Bob's first ship purchase => permanently bound
        vm.prank(bob);
        (, bool boundFlag) = shipyard.buyListedShip(listingId, bobFleet);
        assertTrue(boundFlag);
        assertTrue(roster.isFirstPurchaseBoundShip(bobFleet, 0));

        // Bob attempting to dismantle bound ship into tradable FUEL/minerals MUST revert
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Shipyard.CannotDismantleBoundShip.selector, bobFleet, 0));
        shipyard.dismantleShip(bobFleet, 0);
    }
}
