// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";

contract S09e_MasterChefAndSlotsTest is Test {
    GameConfig config;
    FuelToken fuel;
    DirectionTokens tokens;
    FleetStateMachine fsm;
    CargoLedger ledger;
    FleetRoster roster;
    PlanetNFT planets;
    PlanetInfra infra;
    FacilityRegistry facilities;
    PlanetDocking docking;

    address planetOwner = makeAddr("planetOwner");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address sniper = makeAddr("sniper");

    uint256 planetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        fsm = new FleetStateMachine();
        ledger = new CargoLedger(address(fsm), address(tokens));
        roster = new FleetRoster(address(fsm));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        docking = new PlanetDocking(address(fsm), 10);

        fsm.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(docking), true);
        ledger.setGameConfig(address(config));
        roster.setAuthorizedModule(address(this), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(facilities), true);
        tokens.setOperator(address(infra), true);
        fuel.setMinter(address(infra), true);
        facilities.setGameConfig(address(config));
        facilities.setAuthorizedVeinConsumer(address(docking), true);

        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setPlanetInfra(address(infra));
        docking.setFuelToken(address(fuel));
        docking.setResourceTokens(address(tokens));
        docking.setFacilityRegistry(address(facilities));
        docking.setFleetRoster(address(roster));

        // Mint planet: resourceId=1 (Silicon Iron), totalReserves=1000, maxScale=2 -> gross rate = 20/hr
        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        planetId = planets.mintPlanet(planetOwner, 100, 1, 1_000, 2);
        // Upgrade planet infra to Lv.2 (15 berths) so multiple fleets can dock
        fuel.mint(planetOwner, 10_000e18);
        tokens.mint(planetOwner, 4, 1_000);
        tokens.mint(planetOwner, 2, 1_000);
        vm.prank(planetOwner);
        infra.setInfraLevel(planetId, 2); // Lv.2 (15 berths)
    }

    function _setShips(uint256 fleetId, uint256 count) internal {
        CombatMath.ShipUnit[] memory units = new CombatMath.ShipUnit[](count);
        for (uint256 i = 0; i < count; ++i) {
            units[i] = CombatMath.ShipUnit({
                shipClass: IFleetState.ShipClass.Assault,
                hp: 100,
                maxHp: 100,
                attack: 10,
                shield: 20
            });
        }
        roster.setFleetRoster(fleetId, units);
    }

    function test_S09e_MasterChefCrowdingShareAndAntiSniping() public {
        uint256 fAlice = fsm.createFleet(alice, 1, keccak256("alice"));
        uint256 fBob = fsm.createFleet(bob, 1, keccak256("bob"));
        uint256 fSniper = fsm.createFleet(sniper, 1, keccak256("sniper"));

        _setShips(fAlice, 1);
        _setShips(fBob, 1);
        _setShips(fSniper, 2);

        // Alice docks and harvests alone for 2 hours:
        // Gross = 2h * 20/hr = 40; Owner priority 35% = 14; Staker pool 65% = 26 -> all 26 to Alice
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, planetId);
        docking.dockAtPlanet(fAlice, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fAlice);
        vm.stopPrank();

        vm.warp(block.timestamp + 2 hours);

        // Bob joins at T=2h -> pool updates first, so Bob gets 0 of the first 2h
        vm.startPrank(bob);
        LegacyDockAlign.align(vm, planets, fsm, fBob, planetId);
        docking.dockAtPlanet(fBob, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fBob);
        vm.stopPrank();

        (uint256 bobPendingImmediate,) = docking.pendingDockedHarvest(fBob);
        assertEq(bobPendingImmediate, 0);

        // Advance 2 more hours with Alice (1 ship) + Bob (1 ship) = 2 ships total:
        // Gross = 40; Owner 35% = 14; Staker pool = 26 -> 13 each!
        vm.warp(block.timestamp + 2 hours);

        // Sniper docks and joins at T=4h right before everyone claims (tail-sniping attempt!)
        vm.startPrank(sniper);
        LegacyDockAlign.align(vm, planets, fsm, fSniper, planetId);
        docking.dockAtPlanet(fSniper, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fSniper);
        vm.stopPrank();

        // Sniper tries to claim immediately (0s elapsed since joining) -> gets 0!
        (uint256 sniperPending,) = docking.pendingDockedHarvest(fSniper);
        assertEq(sniperPending, 0);

        // Alice should have 26 + 13 = 39 gross before 5% system tax
        (uint256 alicePending,) = docking.pendingDockedHarvest(fAlice);
        (uint256 bobPending,) = docking.pendingDockedHarvest(fBob);
        assertEq(alicePending, 39);
        assertEq(bobPending, 13);

        vm.prank(alice);
        uint256 aliceNet = docking.claimDockedHarvest(fAlice);
        vm.prank(bob);
        uint256 bobNet = docking.claimDockedHarvest(fBob);
        vm.prank(sniper);
        uint256 sniperNet = docking.claimDockedHarvest(fSniper);

        // S-16 ceil tri-split settlement: 39 - ceil(5%=2) - ceil(5%=2) = 35; 13 - 1 - 1 = 11
        assertEq(aliceNet, 35);
        assertEq(bobNet, 11);
        assertEq(sniperNet, 0);

        // Owner priority accumulated 14 + 14 = 28
        (uint256 ownerPending,) = docking.pendingOwnerPriorityYield(planetId);
        assertEq(ownerPending, 28);
        vm.prank(planetOwner);
        uint256 ownerClaimed = docking.claimOwnerPriorityYield(planetId);
        assertEq(ownerClaimed, 28);
        assertEq(tokens.balanceOf(planetOwner, 1), 31); // S-11c: 28 priority + 1 owner tax
    }

    function test_S09e_OwnerPriorityShareAdjustableDownwardOnly() public {
        // Default is 3500 bps (35%)
        assertEq(docking.getPlanetOwnerShareBps(planetId), 3_500);

        // Non-owner cannot adjust
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.OnlyPlanetOwner.selector, alice, planetId));
        docking.setPlanetOwnerShareBps(planetId, 1_000);

        // Owner cannot raise above 3500 bps
        vm.prank(planetOwner);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.OwnerShareExceedsMax.selector, 3_501, 3_500));
        docking.setPlanetOwnerShareBps(planetId, 3_501);

        // Owner lowers to 1000 bps (10%) -> stakers receive 90%
        vm.prank(planetOwner);
        docking.setPlanetOwnerShareBps(planetId, 1_000);
        assertEq(docking.getPlanetOwnerShareBps(planetId), 1_000);

        uint256 fAlice = fsm.createFleet(alice, 1, keccak256("alice_low_share"));
        _setShips(fAlice, 1);
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, planetId);
        docking.dockAtPlanet(fAlice, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fAlice);
        vm.stopPrank();

        vm.warp(block.timestamp + 5 hours); // Gross = 100; Owner 10% = 10; Staker 90% = 90
        (uint256 stakerPending,) = docking.pendingDockedHarvest(fAlice);
        (uint256 ownerPending,) = docking.pendingOwnerPriorityYield(planetId);
        assertEq(stakerPending, 90);
        assertEq(ownerPending, 10);
    }

    function test_S09e_ShipCountHarvestSlotsAndLazyVeinRegen() public {
        // Cap planet harvesting ship slots to 4 ships
        docking.setPlanetHarvestShipSlotCap(planetId, 4);
        assertEq(docking.maxHarvestShipSlots(planetId), 4);

        uint256 fAlice = fsm.createFleet(alice, 1, keccak256("alice_3ships"));
        uint256 fBob = fsm.createFleet(bob, 1, keccak256("bob_2ships"));
        _setShips(fAlice, 3);
        _setShips(fBob, 2);

        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, planetId);
        docking.dockAtPlanet(fAlice, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fAlice); // uses 3 / 4 slots
        vm.stopPrank();

        // Bob with 2 ships exceeds 4-slot cap (3 + 2 > 4) -> reverts HarvestShipSlotsFull
        vm.startPrank(bob);
        LegacyDockAlign.align(vm, planets, fsm, fBob, planetId);
        docking.dockAtPlanet(fBob, planetId, 168, type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.HarvestShipSlotsFull.selector, planetId, 3, 2, 4));
        docking.startDockedHarvest(fBob);
        vm.stopPrank();

        // Alice stops harvesting -> frees 3 slots -> Bob can now start
        vm.prank(alice);
        docking.stopDockedHarvest(fAlice);

        vm.prank(bob);
        docking.startDockedHarvest(fBob);
        assertEq(docking.getPlanetHarvestPool(planetId).totalStakedShips, 2);

        // Verify 15% lazy vein regen after consumption
        facilities.setPlanetVein(planetId, 1, 200);
        vm.warp(block.timestamp + 5 hours); // Gross=100, staker=65
        vm.prank(bob);
        docking.claimDockedHarvest(fBob);
        (uint256 remAfter, uint256 cap,, uint256 regenBps,) = facilities.getVeinRegenStatus(planetId, 1);
        assertEq(cap, 200);
        assertEq(regenBps, 1_500);
        assertEq(remAfter, 135);

        // Roll 18_000 blocks (10 hours at 2s/block): regen = 10h * 20/hr * 15% = 30 -> 161
        vm.roll(block.number + 18_000);
        (uint256 remRegen,,,,) = facilities.getVeinRegenStatus(planetId, 1);
        assertEq(remRegen, 161);
    }
}
