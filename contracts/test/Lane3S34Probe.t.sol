// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;
import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";
import {ShipRepair} from "../src/core/ShipRepair.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {PlanetMarket} from "../src/world/PlanetMarket.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {DeepSpaceTrade} from "../src/world/DeepSpaceTrade.sol";

contract MockRoster {
    uint256 public n = 3;
    function setN(uint256 _n) external { n = _n; }
    function getFleetHullModels(uint256) external view returns (uint16[] memory m) {
        m = new uint16[](n);
        for (uint256 i = 0; i < n; i++) m[i] = 101;
    }
}
contract DummyOnlyFalseVerifier {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00); // true for every real move
    }
}
contract RevertOnDummyVerifier {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        if (proof.length == 1 && proof[0] == 0x00) revert("dummy");
        return true;
    }
}

contract Lane3S34ProbeTest is Test {
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function _poolStack() internal returns (GameConfig cfg, FleetStateMachine fsm, FuelToken fuel, CargoLedger ledger, PioneerShipNFT pioneer, MainPlanetPool pool) {
        cfg = new GameConfig(); fsm = new FleetStateMachine(); fuel = new FuelToken();
        DirectionTokens tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        pioneer = new PioneerShipNFT(address(fsm), address(fuel));
        pool = new MainPlanetPool(address(pioneer), address(fsm), address(fuel), address(ledger), address(cfg));
        fsm.setFuelToken(address(fuel)); fsm.setGameConfig(address(cfg));
        fsm.setAuthorizedModule(address(pioneer), true); fsm.setAuthorizedModule(address(pool), true);
        fuel.setMinter(address(pioneer), true); fuel.setMinter(address(pool), true);
        ledger.setAuthorizedModule(address(pool), true); ledger.setGameConfig(address(cfg));
        pioneer.setCargoLedger(address(ledger)); ledger.setAuthorizedModule(address(pioneer), true);
        pioneer.setMainPlanetPool(address(pool));
    }
    function _onboard(PioneerShipNFT pioneer, FleetStateMachine fsm, FuelToken fuel, address p) internal returns (uint256 f) {
        vm.startPrank(p);
        pioneer.claimStarterPack();
        fuel.approve(address(pioneer), 20e18);
        // starter grant is bound; mint cost? try wallet fuel minted by test beforehand if needed
        (, f) = pioneer.mintPioneerShip(0, keccak256(abi.encodePacked(p, "pio")));
        vm.stopPrank();
        fsm.setDockedPlanet(f, 1);
    }

    // 1 hover layers
    function test_Hover() public {
        vm.warp(1_700_000_000);
        FleetStateMachine fsm = new FleetStateMachine();
        fsm.setHoverFuelPerHour(3e18); // once pre-fleet ok
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setHoverFuelPerHour(4e18);
        fsm.setFleetScaleMaintenanceBps(15_000, 25_000);
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setFleetScaleMaintenanceBps(20_000, 30_000);
        uint256 f = fsm.createFleet(alice, 1, keccak256("s"));
        vm.warp(block.timestamp + 10 hours);
        uint256 p0 = fsm.pendingHoverFuel(f);
        emit log_named_uint("hover pending 10h", p0);
        assertEq(p0, 30e18);
        // per-fleet burn bps override: no settle, no bound beyond uint16
        fsm.setFleetFuelBurnBps(f, 65_535);
        uint256 p1 = fsm.pendingHoverFuel(f);
        emit log_named_uint("hover pending after bps=65535", p1);
        assertGt(p1, p0 * 6);
        fsm.setFleetFuelBurnBps(f, 1);
        assertLt(fsm.pendingHoverFuel(f), p0 / 1000);
        fsm.setFleetFuelBurnBps(f, 0);
        assertEq(fsm.pendingHoverFuel(f), p0);
        // roster ship-count tier retroactive
        MockRoster roster = new MockRoster();
        fsm.setFuelBurnProviders(address(roster), address(0));
        assertEq(fsm.pendingHoverFuel(f), p0); // 3 ships 1.0x
        roster.setN(8);
        uint256 p2 = fsm.pendingHoverFuel(f);
        emit log_named_uint("hover pending after roster 3->8", p2);
        assertEq(p2, 75e18); // whole 10h repriced at 2.5x
        roster.setN(1);
        assertEq(fsm.pendingHoverFuel(f), p0);
    }

    // 2 storage decay
    function test_StorageDecay() public {
        vm.warp(1_700_000_000);
        FleetStateMachine fsm = new FleetStateMachine();
        DirectionTokens tokens = new DirectionTokens();
        CargoLedger ledger = new CargoLedger(address(fsm), address(tokens));
        ledger.setFleetCapacity(1, 100_000);
        ledger.creditFleetCargo(1, 1, 400);
        ledger.touchStorageDecayTimestamp(1, 1);
        vm.warp(block.timestamp + 30 days);
        ledger.setStorageDecayParams(true, 500); // enable after 30d idle
        assertEq(ledger.pendingStorageDecay(1, 1), 0, "no retro on enable");
        vm.warp(block.timestamp + 1 days);
        assertEq(ledger.pendingStorageDecay(1, 1), 20);
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setStorageDecayParams(true, 1000);
        assertEq(ledger.pendingStorageDecay(1, 1), 20);
        // new cargo credited now instantly bears past cum delta
        ledger.creditFleetCargo(1, 1, 400); // balance 800, snap still old
        uint256 p = ledger.pendingStorageDecay(1, 1);
        emit log_named_uint("pending after fresh credit 400", p);
        assertEq(p, 40, "fresh cargo decayed for period before it existed");
        // untouched slot escapes entirely
        ledger.creditFleetCargo(2, 1, 400);
        // fleet2 capacity default?
        vm.warp(block.timestamp + 10 days);
        assertEq(ledger.pendingStorageDecay(2, 1), 0, "never-touched slot pending 0");
        assertEq(ledger.settleStorageDecay(2, 1), 0, "first settle forgives all past decay");
        // vault reduction one-time but quote reprices any elapsed instantly
        uint256 v0 = ledger.computeVaultStorageDecay(1000, 10 days);
        ledger.setPlanetVaultDecayReductionBps(5_000);
        uint256 v1 = ledger.computeVaultStorageDecay(1000, 10 days);
        emit log_named_uint("vault quote before/after", v0); emit log_named_uint("vault after", v1);
        assertGt(v1, v0);
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setPlanetVaultDecayReductionBps(9_500);
    }

    // 3+4+8+9 pool: hardCutoff, halfLife, pool cap, newbie cap
    function test_PoolParams() public {
        vm.warp(1_700_000_000); vm.roll(100);
        (GameConfig cfg, FleetStateMachine fsm, FuelToken fuel, CargoLedger ledger, PioneerShipNFT pioneer, MainPlanetPool pool) = _poolStack();
        fuel.mint(alice, 100e18); fuel.mint(bob, 100e18);
        uint256 f = _onboard(pioneer, fsm, fuel, alice);
        vm.prank(alice); pool.startMining(f);
        vm.warp(block.timestamp + 10 hours);
        uint256 pend0 = pool.pendingMainPoolReward(alice);
        emit log_named_uint("pending 10h", pend0);
        // hardCutoff / newbie setters blocked while active miner
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setHardAgeCutoffEnabled(false);
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setNewbieAndCutoffParams(14 days, 100e18, 45 days, 1000);
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setNewbieOrbitEnabled(false);
        assertEq(pool.pendingMainPoolReward(alice), pend0);
        // halfLife change: pending (fromTs epoch) unchanged, rate view changes
        GameConfig.Config memory c = cfg.getConfig();
        uint256 rate0 = pool.getCurrentMainPoolRate(alice);
        c.halfLifeBlocks = 43_200;
        cfg.setConfig(c);
        emit log_named_uint("pending after halfLife cut", pool.pendingMainPoolReward(alice));
        assertEq(pool.pendingMainPoolReward(alice), pend0, "halfLife pending preserved");
        vm.roll(block.number + 604_800);
        emit log_named_uint("rate after roll+halfLife cut", pool.getCurrentMainPoolRate(alice));
        emit log_named_uint("pending after roll", pool.pendingMainPoolReward(alice));
        // pending uses old halfLife but current ageBlocks: whole period repriced by age
        // pool cap cut below reserve: reserve uncapped, pending preserved, cap not a ceiling
        uint256 reserve0 = pool.currentPoolReserve();
        cfg.setMainPoolParams(18e18, 1_000e18, 1000);
        emit log_named_uint("reserve before cap cut", reserve0);
        emit log_named_uint("reserve after cap=1000e18", pool.currentPoolReserve());
        assertEq(pool.currentPoolReserve(), reserve0, "reserve stays above new cap");
        assertGt(pool.currentPoolReserve(), cfg.mainPoolTotalCapacity());
    }

    function test_HalfLifePruning() public {
        vm.warp(1_700_000_000);
        GameConfig cfg = new GameConfig();
        uint64 t0 = uint64(block.timestamp);
        assertEq(cfg.effectiveHalfLifeBlocks(t0), 604_800);
        // 70 changes alternating small/large, 1 sec apart -> prune oldest
        for (uint256 i = 0; i < 70; i++) {
            vm.warp(block.timestamp + 1);
            GameConfig.Config memory c = cfg.getConfig();
            c.halfLifeBlocks = i % 2 == 0 ? 43_200 : 10_000_000;
            cfg.setConfig(c);
        }
        uint256 eff = cfg.effectiveHalfLifeBlocks(t0);
        emit log_named_uint("effectiveHalfLife at t0 after pruning (was 604800)", eff);
        assertTrue(eff != 604_800, "pruned valueAt not exact");
    }

    function test_PoolCapRegenRetroEquilibrium() public {
        vm.warp(1_700_000_000); vm.roll(100);
        (GameConfig cfg, FleetStateMachine fsm, FuelToken fuel,, PioneerShipNFT pioneer, MainPlanetPool pool) = _poolStack();
        fuel.mint(alice, 100e18);
        uint256 f = _onboard(pioneer, fsm, fuel, alice);
        // drain reserve via cap? reserve starts full 10M; claim small then regen elapsed repricing:
        vm.prank(alice); pool.startMining(f);
        vm.warp(block.timestamp + 100 hours);
        vm.prank(alice); pool.claimMainPoolReward(); // syncs pool, reserve slightly below cap
        uint256 r0 = pool.poolReserve();
        vm.warp(block.timestamp + 100 hours);
        uint256 live0 = pool.currentPoolReserve();
        // raise cap 10x: water factor flips high(0.5x)->low(1.5x) for whole elapsed
        cfg.setMainPoolParams(18e18, 100_000_000e18, 1000);
        uint256 live1 = pool.currentPoolReserve();
        emit log_named_uint("reserve synced", r0);
        emit log_named_uint("live reserve before cap raise", live0);
        emit log_named_uint("live reserve after cap raise (same ts)", live1);
        assertGt(live1, live0, "cap change reprices elapsed equilibrium regen");
    }

    function test_NewbieCapRetroWhenIdle() public {
        vm.warp(1_700_000_000); vm.roll(100);
        (, FleetStateMachine fsm, FuelToken fuel,, PioneerShipNFT pioneer, MainPlanetPool pool) = _poolStack();
        fuel.mint(alice, 100e18);
        uint256 f = _onboard(pioneer, fsm, fuel, alice);
        vm.prank(alice); pool.startMining(f);
        vm.warp(block.timestamp + 30 hours);
        vm.prank(alice); uint256 claimed = pool.claimMainPoolReward();
        emit log_named_uint("claimed", claimed);
        vm.prank(alice); pool.stopMining();
        assertTrue(pool.isInNewbieOrbit(alice));
        // nobody mining -> owner cuts cap to minimum 100e18; claimed ~540e18
        pool.setNewbieAndCutoffParams(14 days, 100e18, 45 days, 1000);
        assertFalse(pool.isInNewbieOrbit(alice), "retroactive graduation when idle");
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setNewbieAndCutoffParams(14 days, 800e18, 45 days, 1000);
        // shared lock: newbieOrbitEnabled also locked now
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setNewbieOrbitEnabled(false);
    }

    function test_HardCutoffEnableWhenIdle() public {
        vm.warp(1_700_000_000); vm.roll(100);
        (, FleetStateMachine fsm, FuelToken fuel,, PioneerShipNFT pioneer, MainPlanetPool pool) = _poolStack();
        fuel.mint(alice, 100e18);
        uint256 f = _onboard(pioneer, fsm, fuel, alice);
        // default enabled=true unlocked; disable once (locks forever)
        pool.setHardAgeCutoffEnabled(false);
        vm.warp(block.timestamp + 100 days);
        assertTrue(pool.isEligibleForMainPool(alice));
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setHardAgeCutoffEnabled(true);
        // fresh pool: aged account, cutoff default on, eligibility already false; start blocked
        (, FleetStateMachine fsm2, FuelToken fuel2,, PioneerShipNFT pioneer2, MainPlanetPool pool2) = _poolStack();
        fuel2.mint(bob, 100e18);
        uint256 f2 = _onboard(pioneer2, fsm2, fuel2, bob);
        vm.prank(bob); pool2.startMining(f2);
        vm.warp(block.timestamp + 1 hours);
        vm.prank(bob); pool2.stopMining();
        vm.warp(block.timestamp + 100 days);
        assertFalse(pool2.isEligibleForMainPool(bob));
        assertEq(pool2.getCurrentMainPoolRate(bob), 0);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(MainPlanetPool.MainPoolEligibilityExpired.selector, bob));
        pool2.startMining(f2);
    }

    // 5 mainPlanetId all setters + adjacent
    function test_MainPlanetIdSetters() public {
        vm.warp(1_700_000_000);
        (,, , CargoLedger ledger,, MainPlanetPool pool) = _poolStack();
        // construct others with dummy addrs where possible; use low-level on fresh instances via deploy-less constructors
        PlanetNFT planets = new PlanetNFT();
        PlanetInfra infra = new PlanetInfra(address(planets));
        address[6] memory targets;
        targets[0] = address(pool);
        targets[1] = address(new RecipeEngine(address(0x1), address(0x2), address(0x3), address(0x4), address(0x5)));
        targets[2] = address(new ShipRepair(address(0x1), address(0x2), address(0x3), address(0x4), address(0x5)));
        targets[3] = address(new Shipyard(address(0x1), address(0x2), address(0x3), address(0x4), address(0x5)));
        targets[4] = address(new OrderbookMarket(address(0x1), address(0x2), address(0x3), address(0x4)));
        targets[5] = address(new PlanetMarket(address(0x1), address(0x2), address(0x3), address(0x4), address(0x5)));
        for (uint256 i = 0; i < 6; i++) {
            (bool ok,) = targets[i].call(abi.encodeWithSignature("setMainPlanetId(uint256)", 999));
            assertFalse(ok);
            (bool ok1,) = targets[i].call(abi.encodeWithSignature("setMainPlanetId(uint256)", 1));
            assertFalse(ok1);
        }
        // PlanetInfra: only =1, once
        vm.expectRevert(bytes("invalid mainPlanetId"));
        infra.setMainPlanetCommFloor(999, 2);
        infra.setMainPlanetCommFloor(1, 3);
        assertEq(infra.mainPlanetId(), 1);
        vm.expectRevert(PlanetInfra.ParamLocked.selector);
        infra.setMainPlanetCommFloor(1, 0);
        // adjacent unlocked: CargoLedger defaultHomePlanet, DeepSpaceTrade sector
        ledger.setDefaultHomePlanet(999, 7, keccak256("x"));
        assertEq(ledger.defaultHomePlanetId(), 999);
        ledger.setDefaultHomePlanet(888, 8, keccak256("y"));
        assertEq(ledger.defaultHomePlanetId(), 888);
        DeepSpaceTrade dst = new DeepSpaceTrade(address(0x1), address(0x2), address(0x3), address(0x4));
        dst.setMainPlanetSectorId(42); assertEq(dst.mainPlanetSectorId(), 42);
        dst.setMainPlanetSectorId(43); assertEq(dst.mainPlanetSectorId(), 43);
    }

    // 6 moveVerifier
    function test_MoveVerifier() public {
        FleetStateMachine fsm = new FleetStateMachine();
        DummyOnlyFalseVerifier v1 = new DummyOnlyFalseVerifier();
        fsm.setMoveVerifier(address(v1)); // accepted though true for all non-dummy
        assertEq(address(fsm.moveVerifier()), address(v1));
        DummyOnlyFalseVerifier v1b = new DummyOnlyFalseVerifier();
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setMoveVerifier(address(v1b));
        FleetStateMachine fsm2 = new FleetStateMachine();
        RevertOnDummyVerifier v2 = new RevertOnDummyVerifier();
        fsm2.setMoveVerifier(address(v2)); // catch{} accepts reverting verifier
        assertEq(address(fsm2.moveVerifier()), address(v2));
    }

    // 7 stopMining settlement
    function test_StopMiningStealthAccruedDeletedOnRestart() public {
        vm.warp(1_700_000_000); vm.roll(100);
        (, FleetStateMachine fsm, FuelToken fuel, CargoLedger ledger, PioneerShipNFT pioneer, MainPlanetPool pool) = _poolStack();
        fuel.mint(alice, 100e18);
        uint256 f = _onboard(pioneer, fsm, fuel, alice);
        vm.prank(alice); pool.startMining(f);
        vm.warp(block.timestamp + 10 hours);
        uint256 pend = pool.pendingMainPoolReward(alice);
        emit log_named_uint("pending before stealth stop", pend);
        assertGt(pend, 0);
        fsm.transitionState(f, IFleetState.FleetState.Stealth);
        uint256 bound0 = ledger.getBoundBalance(alice, 0);
        vm.prank(alice); pool.stopMining(); // canCredit false (Stealth) -> accrued IOU
        emit log_named_uint("accruedBound after stop", pool.accruedBound(alice));
        emit log_named_uint("pending after stop", pool.pendingMainPoolReward(alice));
        assertGt(pool.accruedBound(alice), 0);
        assertEq(pool.pendingMainPoolReward(alice), 0);
        assertEq(ledger.getBoundBalance(alice, 0), bound0, "nothing credited");
        fsm.transitionState(f, IFleetState.FleetState.IdleExposed);
        vm.prank(alice); pool.startMining(f); // deletes accrued
        assertEq(pool.accruedBound(alice), 0, "IOU deleted on restart, confiscated");
        assertEq(ledger.getBoundBalance(alice, 0), bound0);
    }

    function test_StopMiningNormalSettles() public {
        vm.warp(1_700_000_000); vm.roll(100);
        (, FleetStateMachine fsm, FuelToken fuel, CargoLedger ledger, PioneerShipNFT pioneer, MainPlanetPool pool) = _poolStack();
        fuel.mint(alice, 100e18);
        uint256 f = _onboard(pioneer, fsm, fuel, alice);
        vm.prank(alice); pool.startMining(f);
        vm.warp(block.timestamp + 10 hours);
        uint256 pend = pool.pendingMainPoolReward(alice);
        uint256 bound0 = ledger.getBoundBalance(alice, 0);
        vm.prank(alice); pool.stopMining();
        emit log_named_uint("pend", pend);
        emit log_named_uint("bound delta", ledger.getBoundBalance(alice, 0) - bound0);
        assertEq(ledger.getBoundBalance(alice, 0) - bound0, pend);
        assertEq(pool.activeMinerCount(), 0);
    }

    function test_LegacyRegenBaseRateRetro() public {
        vm.warp(1_700_000_000); vm.roll(100);
        (GameConfig cfg, FleetStateMachine fsm, FuelToken fuel,, PioneerShipNFT pioneer, MainPlanetPool pool) = _poolStack();
        pool.setEquilibriumRegenEnabled(false); // triSplit false by default in bare stack
        fuel.mint(alice, 100e18);
        uint256 f = _onboard(pioneer, fsm, fuel, alice);
        vm.prank(alice); pool.startMining(f);
        vm.warp(block.timestamp + 100 hours);
        vm.prank(alice); pool.claimMainPoolReward();
        vm.warp(block.timestamp + 100 hours);
        uint256 live0 = pool.currentPoolReserve();
        cfg.setMainPoolParams(180e18, 10_000_000e18, 1000); // baseRate 10x, no pool sync
        uint256 live1 = pool.currentPoolReserve();
        emit log_named_uint("legacy live before baseRate 10x", live0);
        emit log_named_uint("legacy live after (same ts)", live1);
        assertGt(live1, live0, "elapsed legacy regen repriced by current baseRate");
    }
}
