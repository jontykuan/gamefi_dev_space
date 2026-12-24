// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingBerthLib} from "../src/libraries/PlanetDockingBerthLib.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {Poseidon2CoordHasher} from "../src/verifier/Poseidon2CoordHasher.sol";
import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";

contract Lane3S29BlastTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    PlanetDocking internal dockingC;
    // cached refs: vm.prank is consumed by deploy.xxx() getter calls, so never chain them
    address internal fsmA; address internal fuelA; address internal infraA; address internal ledgerA;
    address internal poolA; address internal planetsA; address internal hasherA; address internal facilityA;
    address internal pioneerA;
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal ownerAddr = address(0x0A0A);

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.fuel().owner();
        dockingC = deploy.docking();
        fsmA = address(deploy.fsm()); fuelA = address(deploy.fuel()); infraA = address(deploy.infra());
        ledgerA = address(deploy.ledger()); poolA = address(deploy.mainPool());
        planetsA = address(deploy.planets()); hasherA = address(deploy.coordHasher());
        facilityA = address(deploy.facilityRegistry()); pioneerA = address(deploy.pioneerShip());
    }

    function _onboard(address p) internal returns (uint256 f) {
        vm.startPrank(p);
        PioneerShipNFT(pioneerA).claimStarterPack();
        (, f) = PioneerShipNFT(pioneerA).mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
    }

    function _outerPlanet() internal returns (uint256 p2) {
        vm.startPrank(deployer);
        bytes32 h = Poseidon2CoordHasher(hasherA).hashCoord(50, 50, 50, bytes32(uint256(222)));
        uint32 sec = PlanetNFT(planetsA).computeSectorId(50, 50, 50);
        p2 = PlanetNFT(planetsA).mintPlanetWithCoordHash(bob, 1, sec, 1, 100_000, 2, h);
        vm.stopPrank();
        vm.startPrank(bob);
        PlanetInfra(infraA).setInfraLevel(p2, 2);
        PlanetInfra(infraA).setPlanetCoordsPublic(p2, true);
        vm.stopPrank();
    }

    function _fundAlice(uint256 amt) internal {
        vm.prank(fsmA);
        FuelToken(fuelA).mint(alice, amt);
        vm.prank(alice);
        FuelToken(fuelA).approve(address(dockingC), type(uint256).max);
        vm.prank(alice);
        FuelToken(fuelA).approve(address(CargoLedger(ledgerA)), type(uint256).max);
    }

    // 1) 32 segments all EXPIRED: settle(false) never prunes zero segments -> extend permanently cap-reverts
    function test_L3_1_ExpiredSegmentsBlockExtendForever() public {
        uint256 f = _onboard(alice);
        uint256 p2 = _outerPlanet();
        _fundAlice(50_000e18);
        uint32 sec50 = PlanetNFT(planetsA).computeSectorId(50, 50, 50);
        bytes32 h50 = Poseidon2CoordHasher(hasherA).hashCoord(50, 50, 50, bytes32(uint256(222)));
        vm.prank(deployer);
        FleetStateMachine(fsmA).setStealthCoord(f, sec50, h50, 1);
        PlanetDocking docking = dockingC;
        vm.prank(bob);
        PlanetInfra(infraA).setPlanetDockingFeePerHour(p2, 1e18);
        vm.prank(alice);
        docking.dockAtPlanet(f, p2, 1, type(uint256).max, 0);
        for (uint256 i = 2; i <= 32; ++i) {
            vm.prank(bob);
            PlanetInfra(infraA).setPlanetDockingFeePerHour(p2, i % 2 == 0 ? 2e18 : 1e18);
            vm.prank(alice);
            docking.extendDocking(f, 1, type(uint256).max);
        }
        // all 32h prepaid expires; fleet still docked, escrow fully earned
        vm.warp(block.timestamp + 100 hours);
        uint256 balBefore = FuelToken(fuelA).balanceOf(alice);
        uint256 bobBefore = FuelToken(fuelA).balanceOf(bob);
        vm.prank(bob);
        PlanetInfra(infraA).setPlanetDockingFeePerHour(p2, 1e18);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDockingBerthLib.PrepaidSegmentCapExceeded.selector, f, 32));
        docking.extendDocking(f, 1, type(uint256).max);
        // atomic: no fee taken, but earned escrow also NOT paid to planet owner (settle rolled back)
        assertEq(FuelToken(fuelA).balanceOf(alice), balBefore);
        assertEq(FuelToken(fuelA).balanceOf(bob), bobBefore, "earned prepaid stuck until undock/evict");
        // only escape: undock (loses berth) then redock
        vm.prank(alice);
        docking.undock(f);
        assertGt(FuelToken(fuelA).balanceOf(bob), bobBefore, "undock finally pays earned");
    }

    // 2) SAME fee rate, extend near expiry repeatedly: floor + zeroed segments proliferate to cap
    function test_L3_2_SameRateNearExpiryExtendsHitCap() public {
        uint256 f = _onboard(alice);
        uint256 p2 = _outerPlanet();
        _fundAlice(50_000e18);
        uint32 sec50 = PlanetNFT(planetsA).computeSectorId(50, 50, 50);
        bytes32 h50 = Poseidon2CoordHasher(hasherA).hashCoord(50, 50, 50, bytes32(uint256(222)));
        vm.prank(deployer);
        FleetStateMachine(fsmA).setStealthCoord(f, sec50, h50, 1);
        PlanetDocking docking = dockingC;
        vm.prank(bob);
        PlanetInfra(infraA).setPlanetDockingFeePerHour(p2, 3); // 3 wei/h, never changes
        vm.prank(alice);
        docking.dockAtPlanet(f, p2, 1, type(uint256).max, 0);
        uint256 okCount = 0;
        bool capped = false;
        for (uint256 i = 0; i < 40; ++i) {
            vm.warp(block.timestamp + 90 minutes);
            vm.prank(alice);
            try docking.extendDocking(f, 1, type(uint256).max) {
                okCount++;
            } catch (bytes memory err) {
                assertEq(bytes4(err), PlanetDockingBerthLib.PrepaidSegmentCapExceeded.selector);
                capped = true;
                break;
            }
        }
        emit log_named_uint("same-rate extends ok before cap", okCount);
        assertTrue(capped, "same-rate extends must eventually cap (no prune/merge)");
    }

    // 3) Evict retained IOU: (a) vein-cap excess vaporized, not retained; (b) retained not reserved vs vein drain
    function test_L3_3_EvictRetainedVeinCapLossAndUnreserved() public {
        vm.prank(deployer);
        uint256 outer = PlanetNFT(planetsA).mintPlanet(ownerAddr, 2, 1, 500_000, 3);
        vm.prank(ownerAddr);
        PlanetInfra(infraA).setPlanetCoordsPublic(outer, true);
        _fundAlice(5_000e18);
        uint256 f = _onboard(alice);
        PlanetDocking docking = dockingC;
        LegacyDockAlign.align(vm, PlanetNFT(planetsA), FleetStateMachine(fsmA), f, outer);
        vm.startPrank(alice);
        docking.dockAtPlanet(f, outer, 2, 10e18);
        docking.startDockedHarvest(f);
        vm.stopPrank();
        vm.prank(deployer);
        CargoLedger(ledgerA).creditFleetCargo(f, 2, 400); // full cargo
        vm.warp(block.timestamp + 5 hours);
        (uint256 pendingBefore,) = docking.pendingDockedHarvest(f);
        emit log_named_uint("pendingBefore", pendingBefore);
        assertGt(pendingBefore, 50);
        // vein nearly depleted by others before evict settlement
        vm.prank(deployer);
        FacilityRegistry(facilityA).setPlanetVein(outer, 1, 10);
        vm.prank(bob);
        docking.evictExpiredFleet(outer, f);
        (uint256 retained,) = docking.getEvictedHarvestPending(f, outer);
        emit log_named_uint("retained after vein=10 evict", retained);
        assertLe(retained, 10, "excess over vein cap is dropped, not retained as IOU");
        // (b) drain remaining vein -> claim pays 0, IOU stranded (no reservation at evict time)
        vm.prank(deployer);
        CargoLedger(ledgerA).clearFleetCargo(f);
        vm.prank(deployer);
        FacilityRegistry(facilityA).setPlanetVein(outer, 1, 0);
        vm.prank(alice);
        uint256 claimed = docking.claimEvictedHarvestPending(f, outer);
        assertEq(claimed, 0, "unreserved IOU pays 0 when vein drained");
        (uint256 rem,) = docking.getEvictedHarvestPending(f, outer);
        assertEq(rem, retained, "IOU remains but unpayable until vein regen/refill");
    }

    // 4) newbieFuelCap lower bound is only >0: 1 wei accepted, retroactively graduates claimed newbies
    function test_L3_4_NewbieFuelCapOneWeiRetroactive() public {
        uint256 f = _onboard(alice);
        vm.prank(alice);
        MainPlanetPool(poolA).startMining(f);
        vm.warp(block.timestamp + 1 hours);
        vm.prank(alice);
        uint256 claimed = MainPlanetPool(poolA).claimMainPoolReward();
        emit log_named_uint("claimed", claimed);
        assertGt(claimed, 1);
        assertTrue(MainPlanetPool(poolA).isInNewbieOrbit(alice), "newbie before cap cut");
        vm.prank(deployer);
        MainPlanetPool(poolA).setNewbieAndCutoffParams(14 days, 1, 45 days, 1_000); // 1 wei cap accepted
        assertEq(MainPlanetPool(poolA).newbieOrbitFuelCap(), 1);
        assertFalse(MainPlanetPool(poolA).isInNewbieOrbit(alice), "instant retroactive graduation within duration");
    }

    // 5) Tow impound zone: only initiateMove blocked; undock/extend/unload/recall bypass redeem
    function test_L3_5_TowImpoundBypasses() public {
        uint256 f = _onboard(alice);
        _fundAlice(50_000e18);
        // move out then tow home (mirrors S29b 4a setup via direct tow from spawn is fine too)
        vm.prank(alice);
        CargoLedger(ledgerA).towFleetToDefaultPlanet(f);
        assertTrue(CargoLedger(ledgerA).isTowImpoundZone(f));
        PlanetDocking docking = dockingC;
        // extendDocking while impounded (docked at planet1 physical/virtual?)
        emit log_named_uint("dockedPlanet", FleetStateMachine(fsmA).getFleetInfo(f).dockedPlanetId);
        // undock while impounded
        vm.prank(alice);
        docking.undock(f);
        assertEq(FleetStateMachine(fsmA).getFleetInfo(f).dockedPlanetId, 0, "undocked while tow-impounded");
        assertTrue(CargoLedger(ledgerA).isTowImpoundZone(f), "still impounded, redeem fee unpaid");
        // redock at planet1 while impounded
        vm.prank(alice);
        docking.dockAtPlanet(f, 1, 1, type(uint256).max, 0);
        assertEq(FleetStateMachine(fsmA).getFleetInfo(f).dockedPlanetId, 1, "redocked while impounded");
        // remote recall to public outer planet while impounded = movement without redeem
        uint256 p2 = _outerPlanet();
        vm.prank(bob);
        docking.setPublicPlanet(p2, true);
        LegacyDockAlign.alignPlanetOnly(vm, PlanetNFT(planetsA), p2, 50, 50, 50);
        vm.startPrank(deployer);
        CargoLedger(ledgerA).creditBound(alice, 10_001, 100);
        CargoLedger(ledgerA).creditBound(alice, 10_002, 100);
        CargoLedger(ledgerA).creditBound(alice, 10_003, 100);
        vm.stopPrank();
        vm.prank(alice);
        (uint64 arrival,,) = docking.initiateRemoteRecall(f, p2, 50, 50, 50);
        assertGt(arrival, block.timestamp);
        assertTrue(CargoLedger(ledgerA).isTowImpoundZone(f), "recalled away, redeem fee still unpaid");
        emit log_named_uint("state after recall (InTransit=?)", uint256(FleetStateMachine(fsmA).getFleetInfo(f).state));
    }
}
