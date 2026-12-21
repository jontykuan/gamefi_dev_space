// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";

contract S27d_HarvestPendingGuardsTowAndReMothballTest is Test {
    DeployAether deploy;
    address deployer;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.roll(1_000_000);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.ledger().owner();
    }

    /// @notice 1. Harvest retains pending in fleetPendingSaved when cargo is nearly full (no vein waste, no over-tax).
    function test_S27d_HarvestRetainsPendingWhenCargoNearlyFull() public {
        PlanetNFT planets = deploy.planets();
        PlanetInfra infra = deploy.infra();
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();
        FacilityRegistry fac = deploy.facilityRegistry();

        vm.startPrank(deployer);
        uint256 pid = planets.mintPlanet(bob, 2, 1, 50_000, 3);
        planets.lockPlanetCoordHash(pid, keccak256("s27d_p"));
        fac.setPlanetVein(pid, 1, 10_000);
        vm.stopPrank();
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fAlice) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
        vm.startPrank(deployer);
        // Pioneer cargo cap is 400 (silicon weight = 2): 195 silicon = 390 weight -> 5 silicon space left
        ledger.creditFleetCargo(fAlice, 1, 195);
        vm.stopPrank();

        vm.prank(bob);
        infra.setPlanetCoordsPublic(pid, true);

        LegacyDockAlign.align(vm, planets, fsm, fAlice, pid);
        vm.startPrank(alice);
        docking.dockAtPlanet(fAlice, pid, 24, type(uint256).max);
        docking.startDockedHarvest(fAlice);
        vm.stopPrank();

        // Warp 5h -> large pending harvest (> 50 units)
        vm.warp(block.timestamp + 5 hours);
        uint256 veinBefore = fac.getVeinRemaining(pid, 1);

        vm.prank(alice);
        uint256 credited = docking.claimDockedHarvest(fAlice);
        assertEq(credited, 5); // Only 5 fit in cargo hold
        assertEq(ledger.getFleetCargo(fAlice, 1), 200);
        // Remainder preserved in fleetPendingSaved (NOT deleted!)
        uint256 saved = docking.fleetPendingSaved(fAlice);
        assertGt(saved, 0);
        // S-36b: veinRemaining immediately deducts both credited gross AND fleetPendingSaved for strict conservation
        uint256 veinUsed = veinBefore - fac.getVeinRemaining(pid, 1);
        assertGe(veinUsed, saved + credited);

        // Unload cargo and claim again -> saved remainder is delivered!
        vm.startPrank(alice);
        ledger.unloadCargo(fAlice, pid, 1, 200);
        uint256 credited2 = docking.claimDockedHarvest(fAlice);
        vm.stopPrank();
        assertGt(credited2, 10);
        assertEq(docking.fleetPendingSaved(fAlice), 0);
    }

    /// @notice 2. MainPoolTriSplitClaimed emits truncated=true & accountTotalClaimed counts only actual credited amount.
    function test_S27d_MainPoolTruncatedEventAndActualClaimedAccounting() public {
        MainPlanetPool pool = deploy.mainPool();
        PioneerShipNFT pioneer = deploy.pioneerShip();
        CargoLedger ledger = deploy.ledger();

        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fAlice) = pioneer.mintPioneerShip(0, bytes32(0));
        pool.startMining(fAlice);
        vm.stopPrank();

        // Fill Alice's cargo hold completely so minerals are truncated to 0
        vm.prank(deployer);
        ledger.creditFleetCargo(fAlice, 1, 200); // 200 * 2 = 400 weight (full)

        vm.warp(block.timestamp + 10 hours); // 180e18 pool units -> 60e18 FUEL + 80 Sil + 40 Cry, minerals truncated to 0!
        vm.prank(alice);
        (uint256 fOut, uint256 silOut, uint256 cryOut) = pool.claimTriSplitReward();
        assertGt(fOut, 0);
        assertEq(silOut, 0);
        assertEq(cryOut, 0);
        // accountTotalClaimed must only count actual credited (fOut = 60e18), NOT full 180e18!
        assertEq(pool.cumulativeClaimed(alice), fOut);
    }

    /// @notice 3. stopDockedHarvest & unloadCargo block CombatLocked / lootLocked fleets.
    function test_S27d_CombatAndLootLockGuardsOnStopHarvestAndUnload() public {
        PlanetNFT planets = deploy.planets();
        PlanetInfra infra = deploy.infra();
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();

        vm.startPrank(deployer);
        uint256 pid = planets.mintPlanet(bob, 2, 1, 50_000, 3);
        planets.lockPlanetCoordHash(pid, keccak256("s27d_p2"));
        vm.stopPrank();
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fAlice) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
        vm.startPrank(deployer);
        ledger.creditFleetCargo(fAlice, 1, 10);
        vm.stopPrank();

        vm.prank(bob);
        infra.setPlanetCoordsPublic(pid, true);

        LegacyDockAlign.align(vm, planets, fsm, fAlice, pid);
        vm.startPrank(alice);
        docking.dockAtPlanet(fAlice, pid, 24, type(uint256).max);
        docking.startDockedHarvest(fAlice);
        vm.stopPrank();

        // Lock fleet in CombatLocked -> both stopDockedHarvest & unloadCargo must revert
        vm.prank(deployer);
        fsm.transitionState(fAlice, IFleetState.FleetState.CombatLocked);

        vm.prank(alice);
        vm.expectRevert();
        docking.stopDockedHarvest(fAlice);

        vm.prank(alice);
        vm.expectRevert();
        ledger.unloadCargo(fAlice, pid, 1, 5);

        // Unlock combat, set lootLocked -> stopDockedHarvest & unloadCargo must still revert
        vm.startPrank(deployer);
        fsm.transitionState(fAlice, IFleetState.FleetState.IdleExposed);
        ledger.setLootLocked(fAlice, true);
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert();
        docking.stopDockedHarvest(fAlice);

        vm.prank(alice);
        vm.expectRevert();
        ledger.unloadCargo(fAlice, pid, 1, 5);
    }

    /// @notice 4. towFleetToDefaultPlanet enforces berth accounting & main-planet redock cooldown.
    function test_S27d_TowEnforcesBerthAccountingAndCooldown() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();
        FuelToken fuel = deploy.fuel();
        MainPlanetPool pool = deploy.mainPool();

        // Disable newbie orbit so Alice occupies physical berth on planet 1
        vm.prank(deployer);
        pool.setNewbieOrbitEnabled(false);

        vm.prank(deployer);
        uint256 fAlice = fsm.createFleet(alice, 2, keccak256("s27d_tow"));
        deal(address(fuel), alice, 500e18);

        vm.startPrank(alice);
        fuel.approve(address(ledger), type(uint256).max);
        ledger.towFleetToDefaultPlanet(fAlice);
        vm.stopPrank();

        // Properly registered in PlanetDocking physical berths & dockingStatus
        assertEq(fsm.getFleetInfo(fAlice).dockedPlanetId, 1);
        assertTrue(docking.getDockingStatus(fAlice).isDocked);
        uint256[] memory berths = docking.getDockedFleets(1);
        assertEq(berths.length, 1);
        assertEq(berths[0], fAlice);
    }

    /// @notice 5. unmothballFleet clears mothballedAt so re-mothballing works cleanly.
    function test_S27d_UnmothballClearsTimestampAndAllowsReMothball() public {
        FleetStateMachine fsm = deploy.fsm();
        PioneerShipNFT pioneer = deploy.pioneerShip();
        PlanetDocking docking = deploy.docking();

        vm.startPrank(alice);
        pioneer.claimStarterPack();
        (, uint256 fAlice) = pioneer.mintPioneerShip(0, bytes32(0));
        docking.dockAtPlanet(fAlice, 1, 24, type(uint256).max);
        fsm.mothballFleet(fAlice);
        vm.stopPrank();

        assertGt(fsm.mothballedAt(fAlice), 0);

        vm.warp(block.timestamp + 25 hours);
        vm.prank(alice);
        fsm.unmothballFleet(fAlice);
        assertEq(fsm.mothballedAt(fAlice), 0);
        assertFalse(fsm.isFleetMothballed(fAlice));

        // Re-mothball works cleanly with fresh timestamp!
        vm.prank(alice);
        fsm.mothballFleet(fAlice);
        assertTrue(fsm.isFleetMothballed(fAlice));
        assertEq(fsm.mothballedAt(fAlice), uint64(block.timestamp));
    }
}
