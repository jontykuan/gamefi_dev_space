// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";

/// @title S26a_BoundRevenueEpochAndBerthCapTest
/// @notice Verifies S-26a:
///         1) Bound planet owner revenue (priority yield & docking fees) forced into creditBound (zero tradable wash).
///         2) Real Epoch piecewise settlement for mainPoolBaseRatePerHour, extractorBaseRatePerHour, derelictIdleDays,
///            plus complete GameConfig bounds.
///         3) Main-planet berth anti-hogging: isInNewbieOrbit AND graduation, account-level main-berth redock cooldown,
///            and paid rolling docking fee floor > 0.
contract S26a_BoundRevenueEpochAndBerthCapTest is Test {
    DeployAether internal deploy;
    GameConfig internal config;
    FuelToken internal fuel;
    DirectionTokens internal tokens;
    CargoLedger internal ledger;
    FleetStateMachine internal fsm;
    FleetRoster internal roster;
    PioneerShipNFT internal pioneer;
    PlanetNFT internal planets;
    PlanetInfra internal infra;
    PlanetDocking internal docking;
    MainPlanetPool internal mainPool;
    DerelictSalvage internal salvage;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal charlie = address(0xC4A7);

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(address(0xD39));
        config = deploy.gameConfig();
        fuel = deploy.fuel();
        tokens = deploy.tokens();
        ledger = deploy.ledger();
        fsm = deploy.fsm();
        roster = deploy.roster();
        pioneer = deploy.pioneerShip();
        planets = deploy.planets();
        infra = deploy.infra();
        docking = deploy.docking();
        mainPool = deploy.mainPool();
        salvage = deploy.derelictSalvage();

        // Transfer ownership to test harness from deployer (deploy contract)
        address ownerAddr = config.owner();
        vm.startPrank(ownerAddr);
        fuel.setMinter(address(this), true);
        planets.setMinter(address(this), true);
        fsm.setAuthorizedModule(address(this), true);
        roster.setAuthorizedModule(address(this), true);
        config.transferOwnership(address(this));
        docking.transferOwnership(address(this));
        planets.transferOwnership(address(this));
        vm.stopPrank();
    }

    function _onboard(address player) internal returns (uint256 fleetId) {
        vm.startPrank(player);
        pioneer.claimStarterPack();
        (, fleetId) = pioneer.mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
    }

    function test_S26a_1_BoundPlanetOwnerRevenueAllCreditBound() public {
        uint256 fAlice = _onboard(alice);
        // Mint a bound outer planet owned by Alice at a known coordinate
        bytes32 pHash = keccak256("bound_planet_s26a");
        uint256 pid = planets.mintPlanetWithCoordHash(alice, 1, 5, 1, 100_000, 1, pHash);
        planets.markBoundPlanet(pid);
        assertTrue(planets.isBoundPlanet(pid));

        // Alice makes planet public and sets docking fee = 5 FUEL/hr
        vm.startPrank(alice);
        infra.setPlanetCoordsPublic(pid, true);
        infra.setPlanetDockingFeePerHour(pid, 5e18);
        vm.stopPrank();

        // Create Bob's fleet at pid with 1 ship and give Bob tradable FUEL to pay docking fee
        uint256 fBob = fsm.createFleet(bob, 5, pHash);
        roster.appendShipUnit(fBob, 101, CombatMath.ShipUnit({shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 10, shield: 10}));
        fuel.mint(bob, 100e18);
        vm.startPrank(bob);
        fuel.approve(address(docking), type(uint256).max);
        uint256 aliceTradableBefore = fuel.balanceOf(alice);
        uint256 aliceBoundFuelBefore = ledger.getBoundBalance(alice, 0);
        docking.dockAtPlanet(fBob, pid, 2, 10e18); // 2h * 5 FUEL = 10 FUEL
        docking.startDockedHarvest(fBob);
        vm.stopPrank();

        // S-26b: docking fee held in escrow until settlement; warp 2h & undock to settle full fee
        assertEq(fuel.balanceOf(alice), aliceTradableBefore, "bound planet owner must receive 0 tradable docking fee");

        // Warp 2 hours, undock Bob to settle prepaid escrow -> burned & credited to Alice's boundBalance (0 tradable!)
        vm.warp(block.timestamp + 2 hours);
        vm.prank(bob);
        docking.undock(fBob);
        assertEq(fuel.balanceOf(alice), aliceTradableBefore, "bound planet owner must receive 0 tradable docking fee after settle");
        assertEq(ledger.getBoundBalance(alice, 0), aliceBoundFuelBefore + 10e18, "bound planet owner docking fee must be creditBound");
        uint256 aliceTradableResBefore = tokens.balanceOf(alice, 1);
        uint256 aliceBoundResBefore = ledger.getBoundBalance(alice, 1);
        vm.prank(alice);
        uint256 prioClaimed = docking.claimOwnerPriorityYield(pid);
        assertGt(prioClaimed, 0);
        assertEq(tokens.balanceOf(alice, 1), aliceTradableResBefore, "bound planet priority yield must mint 0 tradable");
        assertEq(ledger.getBoundBalance(alice, 1), aliceBoundResBefore + prioClaimed, "bound planet priority yield must be creditBound");
        // Keep fAlice referenced to silence unused warning
        assertGt(fAlice, 0);
    }

    function test_S26a_2_EpochSettlementNonRetroactiveAndConfigBounds() public {
        // Part A: Config bounds reject extreme/zero values
        GameConfig.Config memory badCfg = config.getConfig();
        badCfg.extractorBaseRatePerHour = 0;
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        config.setConfig(badCfg);

        badCfg = config.getConfig();
        badCfg.starterFuelGrant = 20_000e18;
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        config.setConfig(badCfg);

        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        config.setDefaultCargoCapacity(0);
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        config.setTowCostFuel(20_000e18);
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        config.setMaxDockingFeePerHour(2_000e18);
        vm.expectRevert(GameConfig.InvalidConfigBounds.selector);
        config.setCommRadii([uint256(0), 100, 500, 1_200]);

        // Part B: MainPlanetPool baseRate change does NOT retroactively inflate pending rewards
        uint256 fAlice = _onboard(alice);
        vm.prank(alice);
        mainPool.startMining(fAlice);
        vm.warp(block.timestamp + 2 hours);
        uint256 pendingBeforeHike = mainPool.pendingMainPoolReward(alice);
        assertEq(pendingBeforeHike, 36e18); // 2h * 18e18

        // Admin raises mainPoolBaseRatePerHour 10x to 180e18/hr at T+2h
        config.setMainPoolParams(180e18, config.mainPoolTotalCapacity(), config.mainPoolRegenBps());
        // Immediately at T+2h, pending MUST still be 36e18 (not 360e18!)
        assertEq(mainPool.pendingMainPoolReward(alice), 36e18, "rate hike must not retroactively inflate past 2h");
        // After 1 more hour at new rate, pending = 36e18 + 180e18 = 216e18
        vm.warp(block.timestamp + 1 hours);
        assertEq(mainPool.pendingMainPoolReward(alice), 216e18, "piecewise integration must sum old + new epoch");

        // Part C: DerelictIdleDays lowered from 30d to 7d does NOT retroactively mark already-idle fleet derelict
        GameConfig.Config memory cfg30 = config.getConfig();
        cfg30.derelictIdleDays = 30;
        config.setConfig(cfg30);

        uint256 fBob = _onboard(bob);
        vm.warp(block.timestamp + 10 days); // Bob idle for 10 days under 30d rule

        // Admin lowers derelictIdleDays back to 7d
        GameConfig.Config memory cfg7 = config.getConfig();
        cfg7.derelictIdleDays = 7;
        config.setConfig(cfg7);

        // Bob has been idle 10d, but his idle started under 30d epoch -> markDerelict MUST revert!
        vm.expectRevert();
        salvage.markDerelict(fBob);

        // Once 30 days total have elapsed, Bob can be marked derelict
        vm.warp(block.timestamp + 20 days + 1);
        salvage.markDerelict(fBob);
    }

    function test_S26a_3_NewbieAndGraduationMainBerthRedockCooldownAndFeeFloor() public {
        // Part A: Paid rolling fee floor > 0 when enabled
        vm.expectRevert(PlanetDockingHarvestLib.InvalidRollingDockParams.selector);
        docking.setRollingDockFeeParams(true, 14 days, 7 days, 24 hours, 0);

        // Part B: isInNewbieOrbit uses AND (hitting 800 FUEL immediately graduates even within 14 days)
        uint256 fAlice = _onboard(alice);
        vm.prank(alice);
        mainPool.startMining(fAlice);
        assertTrue(mainPool.isInNewbieOrbit(alice));

        // Claim 3x 18h (untruncated, ~972e18 >= 800e18 cap), still < 14 days -> MUST immediately graduate!
        for (uint256 i = 0; i < 3; ++i) {
            vm.warp(block.timestamp + 18 hours);
            vm.prank(alice);
            mainPool.claimMainPoolReward();
        }
        assertFalse(mainPool.isInNewbieOrbit(alice), "hitting 800 FUEL must immediately graduate newbie orbit");

        // Part C: Graduated player docks at main planet -> after 7d paid cap expires and evicted,
        // account-level main-berth redock cooldown blocks immediate re-dock for 6 hours!
        fuel.mint(alice, 500e18);
        vm.startPrank(alice);
        fuel.approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fAlice, 1, 1, 10e18);
        vm.stopPrank();

        // Warp past 7-day main-planet single-dock cap -> Charlie evicts Alice
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(charlie);
        docking.evictExpiredFleet(1, fAlice);

        uint64 cdUntil = docking.mainBerthRedockAvailableAt(alice);
        assertEq(cdUntil, uint64(block.timestamp) + docking.MAIN_BERTH_REDOCK_COOLDOWN());

        // Alice tries to immediately re-dock at main planet -> MUST revert MainBerthRedockCooldownActive
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.MainBerthRedockCooldownActive.selector, alice, cdUntil));
        docking.dockAtPlanet(fAlice, 1, 1, 10e18);

        // After 6-hour cooldown elapses, Alice can dock at main planet again
        vm.warp(uint256(cdUntil));
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 1, 10e18);
        assertTrue(docking.isDockedAt(fAlice, 1));
    }
}
