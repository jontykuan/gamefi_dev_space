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

    function test_S25c_AbandonSettlesRollingFeeOrForfeitsCargoWithNoDebtCarry() public {
        // Enable rolling dock fee: 24h free, 1 FUEL/hr base
        vm.prank(fuel.owner());
        docking.setRollingDockFeeParams(true, 7 days, 24 hours, 6 hours, 1e18);

        // Case A: Alice has enough bound FUEL -> abandon deducts fee from boundBalance
        uint256 fAlice = _createFleetWithShip(alice);
        cargo.creditBound(alice, 0, 50e18);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 1, type(uint256).max);

        vm.warp(block.timestamp + 26 hours); // 2h overtime -> 2 FUEL due
        uint256 boundBefore = cargo.getBoundBalance(alice, 0);

        vm.prank(alice);
        fsm.abandonFleet(fAlice);

        assertLt(cargo.getBoundBalance(alice, 0), boundBefore, "abandon must deduct pending rolling fee from bound FUEL");
        assertEq(docking.getDockedFleets(1).length, 0, "berth released");

        // Case B: Bob has 0 FUEL but 40 units of cargo -> abandon forfeits cargo and leaves 0 unpaid debt
        uint256 fBob = _createFleetWithShip(bob);
        cargo.creditFleetCargo(fBob, 1, 40);
        vm.prank(bob);
        docking.dockAtPlanet(fBob, 1, 1, type(uint256).max);

        vm.warp(block.timestamp + 26 hours);
        vm.prank(bob);
        fsm.abandonFleet(fBob);

        assertEq(cargo.getFleetCargo(fBob, 1), 0, "shortfall on abandon must forfeit fleet cargo");
        (,, uint256 unpaid,,) = docking.getRollingDockInfo(fBob);
        assertEq(unpaid, 0, "no account debt carry after abandon forfeiture");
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
        docking.dockAtPlanet(fVet, 1, 168 * 2, type(uint256).max); // paidUntil = 14d, but 7d cap applies!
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

    function test_S25c_ParamBoundsAndAntiRetroactiveRollingEpoch() public {
        // 1. Hard bounds enforced
        GameConfig.Config memory badCfg = config.getConfig();
        badCfg.timeFactor = 99_999;
        vm.prank(fuel.owner());
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        config.setConfig(badCfg);

        vm.prank(fuel.owner());
        vm.expectRevert(MainPlanetPool.InvalidPoolParamBounds.selector);
        mainPool.setNewbieAndCutoffParams(100 days, 800e18, 30 days, 1000);

        vm.prank(fuel.owner());
        vm.expectRevert(PlanetDockingHarvestLib.InvalidRollingDockParams.selector);
        docking.setRollingDockFeeParams(true, 31 days, 24 hours, 6 hours, 1e18);

        // 2. Anti-retroactive rolling dock fee: Alice docks while rolling fee is DISABLED
        vm.prank(fuel.owner());
        docking.setRollingDockFeeParams(false, 7 days, 24 hours, 6 hours, 1e18);

        uint256 fAlice = _createFleetWithShip(alice);
        cargo.creditBound(alice, 0, 100e18);
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 1, type(uint256).max);

        // 48h pass, then owner enables rolling fee & slashes freeDuration to 1h!
        vm.warp(block.timestamp + 48 hours);
        vm.prank(fuel.owner());
        docking.setRollingDockFeeParams(true, 7 days, 1 hours, 6 hours, 50e18);
        assertGe(docking.rollingFeeEpoch(), 2);

        // Alice undocks -> locked epoch had enabled=false, so 0 retroactive charge!
        uint256 boundBefore = cargo.getBoundBalance(alice, 0);
        vm.prank(alice);
        docking.undock(fAlice);
        assertEq(cargo.getBoundBalance(alice, 0), boundBefore, "mid-dock param change must not retroactively charge");
    }
}
