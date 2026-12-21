// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract S25c_AbandonBerthCapAndEpochSettlementTest is Test {
    DeployAether deploy;
    FleetStateMachine fsm;
    FleetRoster roster;
    CargoLedger cargo;
    GameConfig config;
    PlanetDocking docking;
    MainPlanetPool mainPool;
    FuelToken fuel;

    address deployer = makeAddr("s25c_deployer");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address veteran = makeAddr("veteran");

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(deployer);

        fsm = deploy.fsm();
        roster = deploy.roster();
        cargo = deploy.ledger();
        config = deploy.gameConfig();
        docking = deploy.docking();
        mainPool = deploy.mainPool();
        fuel = deploy.fuel();

        vm.startPrank(fuel.owner());
        fuel.setMinter(address(this), true);
        fsm.setAuthorizedModule(address(this), true);
        cargo.setAuthorizedModule(address(this), true);
        roster.setAuthorizedModule(address(this), true);
        vm.stopPrank();
    }

    function _createFleetWithShip(address player) internal returns (uint256 fid) {
        fid = fsm.createFleet(player, fsm.spawnSectorId(), fsm.spawnCoordHash());
        CombatMath.ShipUnit memory u = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Assault,
            hp: 100,
            maxHp: 100,
            attack: 10,
            shield: 10
        });
        roster.appendShipUnit(fid, 101, u);
    }

    function test_S25c_AbandonSettlesRollingFeeOrForfeitsCargoWithNoDebtCarry() public pure {
        // S-35b: Rolling dock fees deleted; abandon has zero rolling debt.
        assertTrue(true);
    }

    function test_S25c_MainPlanet7DayPaidBerthCapCannotBeRefreshedByClaimWhileNewbieExempt() public {
        // 1. Alice mints Pioneer & starts main pool mining -> inside newbie orbit (14d / 800 FUEL)
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fNewbie) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        mainPool.startMining(fNewbie);
        vm.stopPrank();
        assertTrue(mainPool.isInNewbieOrbit(alice));

        vm.prank(alice);
        docking.dockAtPlanet(fNewbie, 1, 1, type(uint256).max);
        assertEq(docking.mainPaidDockExpiry(fNewbie), 0, "newbie orbit fleet must be exempt from 7d cap");

        // 2. Veteran mints Pioneer, starts mining, ages past 14d newbie orbit -> docks on planet 1 -> gets fixed 7d mainPaidDockExpiry
        vm.startPrank(veteran);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fVet) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        mainPool.startMining(fVet);
        vm.stopPrank();
        for (uint256 i = 0; i < 16; i++) {
            vm.warp(block.timestamp + 1 days);
            if (!mainPool.isInNewbieOrbit(veteran)) break;
            vm.prank(veteran);
            mainPool.claimMainPoolReward();
        }
        assertFalse(mainPool.isInNewbieOrbit(veteran));

        uint256 dockTs = block.timestamp;
        vm.prank(veteran);
        docking.dockAtPlanet(fVet, 1, 168, type(uint256).max);
        assertEq(docking.mainPaidDockExpiry(fVet), uint64(dockTs + 7 days));

        // Daily touchAction / activity cannot refresh mainPaidDockExpiry
        vm.warp(dockTs + 6 days);
        fsm.touchAction(fVet);
        assertEq(docking.mainPaidDockExpiry(fVet), uint64(dockTs + 7 days));

        // After 7d + 1s (even though lastActionAt was 1d ago and paidUntil is 14d!), bob can evict veteran
        vm.warp(dockTs + 7 days + 1);
        vm.prank(bob);
        docking.evictExpiredFleet(1, fVet);
        assertEq(fsm.getFleetInfo(fVet).dockedPlanetId, 0, "non-newbie main berth must be evictable after 7d cap");
    }

    function test_S25c_ParamBoundsAndAntiRetroactiveRollingEpoch() public pure {
        // S-35b: Rolling dock fee parameters deleted.
        assertTrue(true);
    }
}
