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
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDeedNFT} from "../src/world/PlanetDeedNFT.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";

contract Lane4Round3Test is Test {
    DeployAether deploy; FleetStateMachine fsm; FleetRoster roster; CargoLedger cargo;
    GameConfig config; PlanetDocking docking; PlanetNFT planets; PlanetDeedNFT deeds;
    MainPlanetPool mainPool; DerelictSalvage derelict; PlanetInfra infra; FuelToken fuel;
    address deployer = makeAddr("lane4_deployer");
    address alice = makeAddr("alice"); address bob = makeAddr("bob"); address charlie = makeAddr("charlie");
    address owner;
    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether(); deploy.run(deployer);
        fsm = deploy.fsm(); roster = deploy.roster(); cargo = deploy.ledger(); config = deploy.gameConfig();
        docking = deploy.docking(); planets = deploy.planets(); deeds = deploy.planetDeeds();
        mainPool = deploy.mainPool(); derelict = deploy.derelictSalvage(); infra = deploy.infra(); fuel = deploy.fuel();
        owner = fuel.owner();
        vm.startPrank(owner);
        fuel.setMinter(address(this), true);
        fsm.setAuthorizedModule(address(this), true);
        cargo.setAuthorizedModule(address(this), true);
        roster.setAuthorizedModule(address(this), true);
        planets.setMinter(address(this), true);
        vm.stopPrank();
        fuel.mint(alice, 1_000_000e18); fuel.mint(charlie, 1_000_000e18);
        vm.prank(alice); fuel.approve(address(docking), type(uint256).max);
        vm.prank(charlie); fuel.approve(address(docking), type(uint256).max);
    }
    function _fleet(address p) internal returns (uint256 fid) {
        fid = fsm.createFleet(p, fsm.spawnSectorId(), fsm.spawnCoordHash());
        roster.appendShipUnit(fid, 101, CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 10, 10));
    }
    function _outer(address p, uint256 reserves, uint8 scale, int32 x) internal returns (uint256 pid, uint256 fid) {
        pid = planets.mintPlanet(bob, 1, 1, reserves, scale);
        fid = _fleet(p);
        LegacyDockAlign.alignAt(vm, planets, fsm, fid, pid, x, 0, 0);
    }
    function _setExtractorRate(uint256 r) internal {
        GameConfig.Config memory c = config.getConfig(); c.extractorBaseRatePerHour = r;
        vm.prank(owner); config.setConfig(c);
    }
    function _setDerelictDays(uint256 d) internal {
        GameConfig.Config memory c = config.getConfig(); c.derelictIdleDays = d;
        vm.prank(owner); config.setConfig(c);
    }

    // A: main-pool baseRate instant change reprices whole elapsed period
    function test_L4_MainBaseRateRetroactiveUpAndDown() public {
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        mainPool.startMining(fid);
        vm.stopPrank();
        vm.warp(block.timestamp + 10 hours);
        uint256 before = mainPool.pendingMainPoolReward(alice);
        emit log_named_uint("main pending @18e18 10h", before);
        assertApproxEqRel(before, 180e18, 0.02e18);
        vm.prank(owner); config.setMainPoolParams(180e18, 10_000_000e18, 1_000);
        uint256 up = mainPool.pendingMainPoolReward(alice);
        emit log_named_uint("main pending after instant 10x", up);
        assertApproxEqRel(up, before * 10, 0.02e18, "past 10h repriced at new rate");
        vm.prank(owner); config.setMainPoolParams(0, 10_000_000e18, 1_000);
        assertEq(mainPool.pendingMainPoolReward(alice), 0, "instant zero wipes pending");
        vm.prank(alice);
        assertEq(mainPool.claimMainPoolReward(), 0);
    }

    // B: docked-harvest extractor baseRate instant change reprices whole elapsed; no bound in setConfig
    function test_L4_HarvestBaseRateRetroactiveAndUnbounded() public {
        (uint256 pid, uint256 fid) = _outer(alice, 10_000_000, 2, 100);
        vm.prank(alice); docking.dockAtPlanet(fid, pid, 100, type(uint256).max);
        vm.prank(alice); docking.startDockedHarvest(fid);
        vm.warp(block.timestamp + 10 hours);
        (uint256 before,) = docking.pendingDockedHarvest(fid);
        emit log_named_uint("harvest pending @10 scale2 10h gross-ish", before);
        _setExtractorRate(1000); // 100x, setConfig has no bound on this field
        (uint256 up,) = docking.pendingDockedHarvest(fid);
        emit log_named_uint("harvest pending after instant 100x", up);
        assertEq(up, before * 100, "past 10h repriced 100x");
        _setExtractorRate(0);
        (uint256 zeroed,) = docking.pendingDockedHarvest(fid);
        assertEq(zeroed, 0, "instant zero wipes pending harvest");
    }

    // C: derelictIdleDays 30 -> 7 instantly makes 8d-idle fleet derelict/evictable
    function test_L4_DerelictIdleDaysRetroactive() public {
        _setDerelictDays(30);
        (uint256 pid, uint256 fid) = _outer(alice, 100_000, 2, 200);
        vm.prank(alice); docking.dockAtPlanet(fid, pid, 24 * 60, type(uint256).max); // paid 60d
        vm.warp(block.timestamp + 8 days);
        assertFalse(derelict.isDerelictEligible(fid));
        vm.prank(charlie); vm.expectRevert(); docking.evictExpiredFleet(pid, fid);
        _setDerelictDays(7);
        assertTrue(derelict.isDerelictEligible(fid), "instantly eligible, no grace/epoch");
        vm.prank(charlie); docking.evictExpiredFleet(pid, fid);
        assertEq(fsm.getFleetInfo(fid).dockedPlanetId, 0);
    }

    // D: rolling freeDuration locked for settlement (pass) but view quotes current params (fail)
    function test_L4_RollingFreeDurationLockedButViewRetroactive() public {
        vm.prank(owner); docking.setRollingDockFeeParams(true, 7 days, 24 hours, 6 hours, 1e18);
        uint256 fid = _fleet(alice);
        cargo.creditBound(alice, 0, 100e18);
        vm.prank(alice); docking.dockAtPlanet(fid, 1, 1, type(uint256).max);
        vm.warp(block.timestamp + 26 hours); // 2h overtime at locked terms
        vm.prank(owner); docking.setRollingDockFeeParams(true, 7 days, 1 hours, 6 hours, 50e18);
        (,, uint256 viewFee,,) = docking.getRollingDockInfo(fid);
        emit log_named_uint("rolling view pendingFee after param slash", viewFee);
        uint256 boundBefore = cargo.getBoundBalance(alice, 0);
        vm.prank(alice); docking.undock(fid);
        uint256 charged = boundBefore - cargo.getBoundBalance(alice, 0);
        emit log_named_uint("rolling actually charged", charged);
        assertEq(charged, 2e18, "settlement uses locked 24h free / 1e18");
        assertGt(viewFee, charged * 10, "view retroactively quotes new 1h/50e18 terms");
    }

    // E: evict/undock/claim trap when pending > cargo cap (clamp compares units to weight cap) + no prepaid refund
    function test_L4_EvictTrapAndKeepsPrepaid() public {
        // E1 prepaid: pay 30d, evicted on idle at 8d, owner keeps all 720
        (uint256 pid, uint256 fid) = _outer(alice, 10_000_000, 2, 300);
        vm.prank(bob); infra.setPlanetDockingFeePerHour(pid, 1e18);
        uint256 bobBefore = fuel.balanceOf(bob);
        vm.prank(alice); docking.dockAtPlanet(fid, pid, 24 * 30, type(uint256).max);
        assertEq(fuel.balanceOf(bob) - bobBefore, 720e18);
        vm.warp(block.timestamp + 8 days);
        vm.prank(charlie); docking.evictExpiredFleet(pid, fid);
        assertEq(fuel.balanceOf(bob) - bobBefore, 720e18, "no refund for ~22 unused prepaid days");
        // E2 harvest trap: 100h pending net >> 300 units (600 weight cap / weight2)
        (uint256 pid2, uint256 fid2) = _outer(alice, 10_000_000, 2, 301);
        vm.prank(alice); docking.dockAtPlanet(fid2, pid2, 24 * 30, type(uint256).max);
        vm.prank(alice); docking.startDockedHarvest(fid2);
        vm.warp(block.timestamp + 100 hours);
        (uint256 pending,) = docking.pendingDockedHarvest(fid2);
        emit log_named_uint("pending net units 100h", pending);
        assertGt(pending, 300);
        vm.prank(alice); vm.expectRevert(); docking.claimDockedHarvest(fid2);
        vm.prank(alice); vm.expectRevert(); docking.undock(fid2);
        vm.warp(block.timestamp + 4 days); // idle-expired now
        vm.prank(charlie); vm.expectRevert(); docking.evictExpiredFleet(pid2, fid2);
        assertEq(docking.getDockedFleets(pid2).length, 1, "berth stuck: evict reverts on harvest settlement");
        (,,, bool active) = docking.harvestSessions(fid2);
        assertTrue(active);
    }

    // F: shared vein claim race - first claimer drains, second accrued claim collapses; third-party claim blocked
    function test_L4_ClaimRaceSharedVein() public {
        uint256 pid = planets.mintPlanet(bob, 1, 1, 100, 2); // vein only 100
        uint256 fA = _fleet(alice); LegacyDockAlign.alignAt(vm, planets, fsm, fA, pid, 400, 0, 0);
        uint256 fC = _fleet(charlie); LegacyDockAlign.alignAt(vm, planets, fsm, fC, pid, 400, 0, 0);
        vm.prank(alice); docking.dockAtPlanet(fA, pid, 100, type(uint256).max);
        vm.prank(charlie); docking.dockAtPlanet(fC, pid, 100, type(uint256).max);
        vm.prank(alice); docking.startDockedHarvest(fA);
        vm.prank(charlie); docking.startDockedHarvest(fC);
        vm.warp(block.timestamp + 20 hours);
        (uint256 pA,) = docking.pendingDockedHarvest(fA);
        (uint256 pC,) = docking.pendingDockedHarvest(fC);
        emit log_named_uint("pending A (vein-capped view)", pA);
        emit log_named_uint("pending C (vein-capped view)", pC);
        // third party cannot claim alice's harvest
        vm.prank(charlie); vm.expectRevert(); docking.claimDockedHarvest(fA);
        vm.prank(alice); uint256 gotA = docking.claimDockedHarvest(fA);
        vm.prank(charlie); uint256 gotC = docking.claimDockedHarvest(fC);
        emit log_named_uint("got A first", gotA);
        emit log_named_uint("got C second", gotC);
        assertGt(gotA, 50);
        assertLt(gotC, gotA / 4, "second claimer loses accrued share to vein race");
    }

    // G: deed plaintext coord front-run with attacker's own deed
    function test_L4_DeedPlaintextFrontRun() public {
        vm.startPrank(owner);
        uint256 deedAlice = deeds.mintDeed(alice, 1, 100_000, 2);
        uint256 deedCharlie = deeds.mintDeed(charlie, 1, 100_000, 2);
        vm.stopPrank();
        // charlie sees alice mintPlanetWithDeed(deedAlice, 12345,-678,42) in mempool, front-runs same coords
        vm.prank(charlie);
        (uint256 pidC,) = planets.mintPlanetWithDeed(deedCharlie, 12345, -678, 42);
        assertEq(planets.ownerOf(pidC), charlie);
        (int32 x, int32 y, int32 z,, bool has) = planets.planetCoord(pidC);
        assertTrue(has); assertEq(x, 12345); assertEq(y, -678); assertEq(z, 42); // plaintext stored public
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PlanetNFT.CoordinateAlreadyOccupied.selector, int32(12345), int32(-678), int32(42)));
        planets.mintPlanetWithDeed(deedAlice, 12345, -678, 42);
        assertFalse(deeds.isRedeemed(deedAlice), "victim deed not consumed, but location lost");
    }

    // H: owner-priority claim vs staker claim ordering on shared vein
    function test_L4_OwnerPriorityClaimRace() public {
        (uint256 pid, uint256 fid) = _outer(alice, 100, 2, 500); // vein 100, bob owner
        vm.prank(alice); docking.dockAtPlanet(fid, pid, 100, type(uint256).max);
        vm.prank(alice); docking.startDockedHarvest(fid);
        vm.warp(block.timestamp + 20 hours);
        (uint256 pStaker,) = docking.pendingDockedHarvest(fid);
        (uint256 pOwner,) = docking.pendingOwnerPriorityYield(pid);
        emit log_named_uint("staker pending view", pStaker);
        emit log_named_uint("owner pending view", pOwner);
        vm.prank(bob); uint256 ownerGot = docking.claimOwnerPriorityYield(pid);
        vm.prank(alice); uint256 stakerGot = docking.claimDockedHarvest(fid);
        emit log_named_uint("owner got first", ownerGot);
        emit log_named_uint("staker got after", stakerGot);
        assertGt(ownerGot, 0);
        assertLt(stakerGot, pStaker, "staker view not reserved; owner claim eats vein first");
    }
}
