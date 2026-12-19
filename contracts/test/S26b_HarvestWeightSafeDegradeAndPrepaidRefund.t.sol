// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";

/// @title S26b_HarvestWeightSafeDegradeAndPrepaidRefundTest
/// @notice Verifies S-26b:
///         1) Weight-based harvest cargo clamp via creditFleetCargoSafe (unitWeight > 1 never overflows).
///         2) Safe-degrade settlement on undock / evictExpiredFleet when cargo weight is full or
///            16 lootable slots are full (never reverts & bricks fleet in berth).
///         3) Prepaid docking fee escrow settlement & pro-rata refund of unused prepaid hours on early undock,
///            plus bound-planet escrow settling into creditBound.
contract S26b_HarvestWeightSafeDegradeAndPrepaidRefundTest is Test {
    DeployAether internal deploy;
    GameConfig internal config;
    FuelToken internal fuel;
    CargoLedger internal ledger;
    ResourceRegistry internal registry;
    FleetStateMachine internal fsm;
    FleetRoster internal roster;
    PlanetNFT internal planets;
    PlanetInfra internal infra;
    PlanetDocking internal docking;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal charlie = address(0xC4A7);

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(address(0xD39));
        config = deploy.gameConfig();
        fuel = deploy.fuel();
        ledger = deploy.ledger();
        registry = deploy.resourceRegistry();
        fsm = deploy.fsm();
        roster = deploy.roster();
        planets = deploy.planets();
        infra = deploy.infra();
        docking = deploy.docking();

        address ownerAddr = config.owner();
        vm.startPrank(ownerAddr);
        fuel.setMinter(address(this), true);
        planets.setMinter(address(this), true);
        fsm.setAuthorizedModule(address(this), true);
        roster.setAuthorizedModule(address(this), true);
        ledger.setAuthorizedModule(address(this), true);
        registry.transferOwnership(address(this));
        planets.transferOwnership(address(this));
        vm.stopPrank();
    }

    function _makeFleetWithShip(address owner, uint32 sectorId, bytes32 coordHash) internal returns (uint256 fId) {
        fId = fsm.createFleet(owner, sectorId, coordHash);
        roster.appendShipUnit(
            fId,
            101,
            CombatMath.ShipUnit({shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 10, shield: 10})
        );
    }

    function test_S26b_1_WeightBasedCargoClampAnd16SlotSafeDegrade() public {
        bytes32 pHash = keccak256("s26b_heavy");
        uint256 fId = _makeFleetWithShip(alice, 5, pHash);

        // Register a heavy resource (ID 42, unitWeight = 10)
        registry.registerResource(42, "HVY", "Heavy Alloy", 10, true, 0);
        assertEq(registry.getUnitWeight(42), 10);

        (,,, uint256 maxCap) = ledger.getCargoUsage(fId);
        uint256 w1 = registry.getUnitWeight(1);
        // Pre-fill fleet so only 36 weight remains (divisible by w1=2)
        ledger.creditFleetCargo(fId, 1, (maxCap - 36) / w1);
        (,, uint256 used0,) = ledger.getCargoUsage(fId);
        assertEq(used0, maxCap - 36);

        // Attempt to credit 10 units of weight-10 resource (would need 100 weight) -> clamps to 3 units (30 weight)
        uint256 credited = ledger.creditFleetCargoSafe(fId, 42, 10);
        assertEq(credited, 3, "must clamp by unitWeight (36 / 10 = 3)");
        assertEq(ledger.getFleetCargo(fId, 42), 3);
        (,, uint256 used1,) = ledger.getCargoUsage(fId);
        assertEq(used1, maxCap - 6, "total weight must never exceed maxCap");

        // Attempt another credit when only 5 weight remains (< unitWeight 10) -> returns 0 cleanly without reverting
        uint256 credited2 = ledger.creditFleetCargoSafe(fId, 42, 5);
        assertEq(credited2, 0, "insufficient remaining weight for 1 unit must return 0");

        // 16-slot safe-degrade test on a fresh fleet
        uint256 f2 = _makeFleetWithShip(alice, 5, pHash);
        for (uint16 rid = 1; rid <= 16; rid++) {
            try registry.registerResource(rid, "RES", "Res", 1, true, 0) {} catch {}
            ledger.creditFleetCargo(f2, rid, 1);
        }
        try registry.registerResource(17, "R17", "Res17", 1, true, 0) {} catch {}
        uint256 credited17 = ledger.creditFleetCargoSafe(f2, 17, 50);
        assertEq(credited17, 0, "16-slot full must safely degrade to 0 instead of reverting");
    }

    function test_S26b_2_SafeDegradeUndockAndEvictWhenCargoOrSlotsFull() public {
        bytes32 pHash = keccak256("s26b_safedegrade");
        uint256 pid = planets.mintPlanetWithCoordHash(bob, 1, 5, 1, 100_000, 1, pHash);
        vm.prank(bob);
        infra.setPlanetCoordsPublic(pid, true);

        // Fleet 1: 100% full cargo weight while harvesting -> undock must succeed without reverting
        uint256 f1 = _makeFleetWithShip(alice, 5, pHash);
        vm.startPrank(alice);
        docking.dockAtPlanet(f1, pid, 2, 0);
        docking.startDockedHarvest(f1);
        vm.stopPrank();

        (,,, uint256 maxCap1) = ledger.getCargoUsage(f1);
        ledger.creditFleetCargo(f1, 1, maxCap1 / registry.getUnitWeight(1));
        vm.warp(block.timestamp + 1 hours);

        vm.prank(alice);
        docking.undock(f1);
        assertFalse(docking.getDockingStatus(f1).isDocked, "full-cargo fleet must undock cleanly");
        assertEq(docking.getDockedFleets(pid).length, 0, "berth must be released");

        // Fleet 2: 16 distinct lootable slots full (excluding planet's resourceId=1) -> evictExpiredFleet must succeed
        uint256 f2 = _makeFleetWithShip(charlie, 5, pHash);
        for (uint16 rid = 2; rid <= 17; rid++) {
            try registry.registerResource(rid, "SLT", "SlotRes", 1, true, 0) {} catch {}
            ledger.creditFleetCargo(f2, rid, 1);
        }
        vm.startPrank(charlie);
        docking.dockAtPlanet(f2, pid, 1, 0);
        docking.startDockedHarvest(f2);
        vm.stopPrank();

        vm.warp(block.timestamp + 2 hours);
        docking.evictExpiredFleet(pid, f2);
        assertFalse(docking.getDockingStatus(f2).isDocked, "16-slot-full expired fleet must be evictable");
        assertEq(docking.getDockedFleets(pid).length, 0, "berth released after eviction");
    }

    function test_S26b_3_PrepaidEscrowProRataRefundAndBoundPlanetSettlement() public {
        bytes32 pHash = keccak256("s26b_escrow");
        uint256 pid = planets.mintPlanetWithCoordHash(bob, 1, 5, 1, 100_000, 1, pHash);
        vm.startPrank(bob);
        infra.setPlanetCoordsPublic(pid, true);
        infra.setPlanetDockingFeePerHour(pid, 4e18); // 4 FUEL/hr
        vm.stopPrank();

        uint256 fAlice = _makeFleetWithShip(alice, 5, pHash);
        fuel.mint(alice, 100e18);
        vm.startPrank(alice);
        fuel.approve(address(docking), type(uint256).max);
        uint256 aliceStart = fuel.balanceOf(alice);
        uint256 bobStart = fuel.balanceOf(bob);

        // Prepay 4 hours = 16 FUEL -> held in escrow (Bob has 0 yet)
        docking.dockAtPlanet(fAlice, pid, 4, 10e18);
        assertEq(aliceStart - fuel.balanceOf(alice), 16e18);
        assertEq(fuel.balanceOf(bob), bobStart, "fee must be held in escrow before settlement");
        assertEq(fuel.balanceOf(address(docking)), 16e18);

        // Undock early after 1 hour (25% elapsed) -> 4 FUEL to Bob, 12 FUEL refunded to Alice
        vm.warp(block.timestamp + 1 hours);
        docking.undock(fAlice);
        vm.stopPrank();

        assertEq(fuel.balanceOf(bob) - bobStart, 4e18, "owner receives pro-rata 25% (4 FUEL)");
        assertEq(aliceStart - fuel.balanceOf(alice), 4e18, "payer refunded unused 75% (12 FUEL)");
        assertEq(fuel.balanceOf(address(docking)), 0, "escrow emptied cleanly");

        // Bound planet escrow settlement: early undock at 50% -> earned half goes to boundBalance (0 tradable), unused half refunded
        bytes32 bpHash = keccak256("s26b_bound_escrow");
        uint256 bpid = planets.mintPlanetWithCoordHash(bob, 1, 5, 1, 100_000, 1, bpHash);
        planets.markBoundPlanet(bpid);
        vm.startPrank(bob);
        infra.setPlanetCoordsPublic(bpid, true);
        infra.setPlanetDockingFeePerHour(bpid, 6e18); // 6 FUEL/hr
        vm.stopPrank();

        uint256 fCharlie = _makeFleetWithShip(charlie, 5, bpHash);
        fuel.mint(charlie, 100e18);
        uint256 bobTradBefore = fuel.balanceOf(bob);
        uint256 bobBoundBefore = ledger.getBoundBalance(bob, 0);
        uint256 charlieStart = fuel.balanceOf(charlie);

        vm.startPrank(charlie);
        fuel.approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fCharlie, bpid, 2, 10e18); // 12 FUEL escrowed
        vm.warp(block.timestamp + 1 hours); // 50% elapsed -> 6 FUEL earned, 6 FUEL refunded
        docking.undock(fCharlie);
        vm.stopPrank();

        assertEq(fuel.balanceOf(bob), bobTradBefore, "bound planet owner receives 0 tradable");
        assertEq(ledger.getBoundBalance(bob, 0) - bobBoundBefore, 6e18, "bound planet owner receives 6 FUEL as creditBound");
        assertEq(charlieStart - fuel.balanceOf(charlie), 6e18, "charlie refunded 6 unused FUEL");
    }
}
