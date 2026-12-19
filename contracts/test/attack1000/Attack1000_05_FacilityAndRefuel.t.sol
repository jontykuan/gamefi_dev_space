// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../../src/core/FleetRoster.sol";
import {FuelToken} from "../../src/core/FuelToken.sol";
import {DirectionTokens} from "../../src/core/DirectionTokens.sol";
import {CargoLedger} from "../../src/core/CargoLedger.sol";
import {ShipRepair} from "../../src/core/ShipRepair.sol";
import {PlanetNFT} from "../../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../../src/world/PlanetDocking.sol";
import {Extractor} from "../../src/world/Extractor.sol";
import {FacilityRegistry} from "../../src/world/FacilityRegistry.sol";
import {IRepairBayProvider} from "../../src/interfaces/IRepairBayProvider.sol";

contract MockBayAttack05 is IRepairBayProvider {
    function hasRepairBay(uint256) external pure returns (bool) {
        return true;
    }

    function getRepairBayLevel(uint256) external pure returns (uint8) {
        return 2;
    }
}

/// @title Attack1000_05_FacilityAndRefuel
/// @notice S-15d adversarial suite (Vectors 14-15):
///         14. Force settle/snapshot before maintenance blocks 25x idle-output exploit on Extractor & FacilityRegistry.
///         15. ShipRepair.refuelAtStation actually delivers 1:1 backed fuel to fleetFuelTank (both reserve & escrow modes).
contract Attack1000_05_FacilityAndRefuel is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PlanetNFT planets;
    PlanetInfra infra;
    PlanetDocking docking;
    Extractor extractor;
    FacilityRegistry registry;
    ShipRepair repair;

    address ownerAddr = makeAddr("planetOwner");
    address alice = makeAddr("alice");
    uint256 outerPlanetId;

    function setUp() public {
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        docking = new PlanetDocking(address(fsm), 8);
        extractor = new Extractor(address(planets), address(fsm), address(ledger));
        registry = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        repair = new ShipRepair(address(fsm), address(roster), address(ledger), address(fuel), address(planets));

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(repair), true);
        fsm.setAuthorizedModule(address(extractor), true);
        docking.setPlanetInfra(address(infra));
        docking.setPlanets(address(planets));
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(repair), true);
        ledger.setAuthorizedModule(address(extractor), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(extractor), true);
        tokens.setOperator(address(registry), true);
        tokens.setOperator(address(this), true);
        fuel.setMinter(address(this), true);
        repair.setRepairBayProvider(address(new MockBayAttack05()));

        planets.mintPlanet(makeAddr("treasury"), 1, 1, 1_000_000, 3); // main planet
        outerPlanetId = planets.mintPlanet(ownerAddr, 2, 1, 100_000, 1); // outer planet, scale=1, Silicon(1)

        fuel.mint(ownerAddr, 100_000e18);
        fuel.mint(alice, 100_000e18);
        tokens.mint(ownerAddr, 1, 100_000);
        tokens.mint(ownerAddr, 2, 100_000);
        tokens.mint(ownerAddr, 3, 100_000);
        tokens.mint(ownerAddr, 4, 100_000);

        vm.startPrank(ownerAddr);
        fuel.approve(address(registry), type(uint256).max);
        fuel.approve(address(repair), type(uint256).max);
        vm.stopPrank();

        vm.startPrank(alice);
        fuel.approve(address(repair), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        vm.stopPrank();
    }

    /// @notice Vector 14: 100h idle + maintainExtractor / payMaintenance cannot retroactively mint 25x duty-cycle output.
    function test_V14_MaintainForcesSettleBlocks25xIdleExploit() public {
        // --- Part A: Legacy Extractor ---
        vm.prank(ownerAddr);
        extractor.installExtractor(outerPlanetId, 1); // Lv.1: 4h duty cycle, rate = 10/h => max 40 per cycle

        // Idle for 100 hours (25x the 4h duty cycle)
        vm.warp(block.timestamp + 100 hours);
        assertEq(extractor.pendingOutput(outerPlanetId), 40, "capped at 4h before maintain");

        // Maintain at t=100h: previously reset lastMaintainAt without advancing lastClaimAt -> yielded 1000 (25x)!
        vm.prank(ownerAddr);
        extractor.maintainExtractor(outerPlanetId);
        assertEq(extractor.pendingOutput(outerPlanetId), 40, "S-15d: no retroactive 25x mint after maintain");

        // Another 4h produces strictly 1 more duty cycle (+40 => 80 total)
        vm.warp(block.timestamp + 4 hours);
        assertEq(extractor.pendingOutput(outerPlanetId), 80, "exactly 2 duty cycles total");

        vm.prank(ownerAddr);
        uint256 claimedExt = extractor.claimInfraToAddress(outerPlanetId);
        assertEq(claimedExt, 80);
        assertEq(extractor.pendingOutput(outerPlanetId), 0);

        // --- Part B: FacilityRegistry (maintainExtractor AND prepaid payMaintenance) ---
        vm.startPrank(ownerAddr);
        infra.setInfraLevel(outerPlanetId, 1);
        uint256 instId = registry.buildExtractor(outerPlanetId, 1, 1); // Silicon extractor Lv.1 (4h cap)
        // Prepay 30 days of maintenance so nowTs <= curPaidUntil when calling payMaintenance later
        registry.payMaintenance(instId, 30);
        vm.stopPrank();

        uint256 ratePerHour = registry.getExtractorInstance(instId).ratePerHour;
        uint256 oneCycleYield = ratePerHour * 4;

        // Idle for 100 hours -> capped at 1 cycle (4h)
        vm.warp(block.timestamp + 100 hours);
        assertEq(registry.computedPendingOutput(instId), oneCycleYield, "registry capped at 4h before maintain");

        // Attack 1: maintainExtractor after 100h idle
        vm.prank(ownerAddr);
        registry.maintainExtractor(instId);
        assertEq(
            registry.computedPendingOutput(instId),
            oneCycleYield,
            "S-15d: FacilityRegistry maintainExtractor blocks 25x idle exploit"
        );

        // Idle another 100 hours -> capped at +1 cycle (2 cycles total)
        vm.warp(block.timestamp + 100 hours);
        assertEq(registry.computedPendingOutput(instId), oneCycleYield * 2);

        // Attack 2: payMaintenance while prepaid (else branch) after 100h idle
        vm.prank(ownerAddr);
        registry.payMaintenance(instId, 1);
        assertEq(
            registry.computedPendingOutput(instId),
            oneCycleYield * 2,
            "S-15d: FacilityRegistry payMaintenance else-branch blocks 25x idle exploit"
        );
    }

    /// @notice Vector 15: refuelAtStation actually delivers 1:1 backed FUEL into fleetFuelTank (escrow & station-reserve modes).
    function test_V15_RefuelAtStationActuallyDeliversFuel() public {
        uint256 fleetId = fsm.createFleet(alice, 2, keccak256("v15_fleet"));
        vm.prank(alice);
        docking.dockAtPlanet(fleetId, outerPlanetId, 168, type(uint256).max);

        // Mode 1: Escrow refuel (no station reserve pre-stocked) -> delivers 1,000 FUEL into fleetFuelTank + 5% tax to planetOwner
        uint256 ownerBefore = fuel.balanceOf(ownerAddr);
        uint256 aliceBefore = fuel.balanceOf(alice);
        vm.prank(alice);
        uint256 tax1 = repair.refuelAtStation(fleetId, 1_000e18);

        assertEq(tax1, 50e18);
        assertEq(repair.fleetFuelTank(fleetId), 1_000e18, "S-15d: fleetFuelTank credited with real fuel");
        assertEq(fuel.balanceOf(address(repair)), 1_000e18, "1:1 FUEL backing in ShipRepair");
        assertEq(fuel.balanceOf(ownerAddr) - ownerBefore, 50e18, "planetOwner receives 5% tax");
        assertEq(aliceBefore - fuel.balanceOf(alice), 1_050e18, "alice pays fuel principal + 5% tax");

        // Mode 2: Station pre-stocked reserve -> draws from stationFuelReserve and delivers to fleetFuelTank
        vm.prank(ownerAddr);
        repair.depositStationFuel(outerPlanetId, 2_000e18);
        assertEq(repair.stationFuelReserve(outerPlanetId), 2_000e18);

        uint256 ownerBefore2 = fuel.balanceOf(ownerAddr);
        vm.prank(alice);
        uint256 tax2 = repair.refuelAtStation(fleetId, 1_500e18);

        assertEq(tax2, 75e18);
        assertEq(repair.stationFuelReserve(outerPlanetId), 500e18, "station reserve decremented");
        assertEq(repair.fleetFuelTank(fleetId), 2_500e18, "fleetFuelTank incremented by delivered fuel");
        assertEq(fuel.balanceOf(ownerAddr) - ownerBefore2, 1_575e18, "planetOwner receives fuel payment + 5% tax");

        // Withdraw real FUEL from fleetFuelTank back to wallet while docked
        uint256 aliceBeforeWithdraw = fuel.balanceOf(alice);
        vm.prank(alice);
        repair.withdrawFleetFuel(fleetId, 2_500e18);
        assertEq(repair.fleetFuelTank(fleetId), 0);
        assertEq(fuel.balanceOf(alice) - aliceBeforeWithdraw, 2_500e18, "real FUEL withdrawn 1:1");
    }
}
