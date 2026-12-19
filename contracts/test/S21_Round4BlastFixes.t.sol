// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {ShipRepair} from "../src/core/ShipRepair.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";
import {Poseidon2CoordHasher} from "../src/verifier/Poseidon2CoordHasher.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

/// @title S21_Round4BlastFixesTest
/// @notice Reversed PoC & structural regression suite for S-21 (Round 4 Blast P0/P1 fixes).
contract S21_Round4BlastFixesTest is Test {
    DeployAether internal deploy;
    FleetStateMachine internal fsm;
    FleetRoster internal roster;
    FuelToken internal fuel;
    DirectionTokens internal tokens;
    CargoLedger internal ledger;
    ShipModuleManager internal shipModuleManager;
    Shipyard internal shipyard;
    ShipRepair internal shipRepair;
    PlanetNFT internal planets;
    PlanetInfra internal infra;
    PlanetDocking internal docking;
    FacilityRegistry internal facilityRegistry;
    Exploration internal exploration;
    DerelictSalvage internal derelictSalvage;
    SnapshotCombat internal combat;
    Poseidon2CoordHasher internal coordHasher;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal planetOwner = address(0x0A11);
    address internal deployer;
    uint256 internal outerPlanetId;

    function setUp() public {
        vm.warp(1692803367 + 998 * 3);
        deploy = new DeployAether();
        deploy.run(address(0x9001));

        fsm = deploy.fsm();
        roster = deploy.roster();
        fuel = deploy.fuel();
        tokens = deploy.tokens();
        ledger = deploy.ledger();
        shipModuleManager = deploy.shipModuleManager();
        shipyard = deploy.shipyard();
        shipRepair = deploy.shipRepair();
        planets = deploy.planets();
        infra = deploy.infra();
        docking = deploy.docking();
        facilityRegistry = deploy.facilityRegistry();
        exploration = deploy.exploration();
        derelictSalvage = deploy.derelictSalvage();
        combat = deploy.combat();
        coordHasher = deploy.coordHasher();

        deployer = ledger.owner();

        vm.startPrank(deployer);
        planets.setMinter(deployer, true);
        outerPlanetId = planets.mintPlanetWithCoordHash(planetOwner, 2, 1, 1, 100_000, 2, keccak256("s21_outer"));
        fuel.mint(alice, 100_000e18);
        fuel.mint(bob, 100_000e18);
        fuel.mint(planetOwner, 100_000e18);
        tokens.setOperator(deployer, true);
        tokens.mintAxis(alice, tokens.AXIS_X(), 100e18);
        tokens.mintAxis(alice, tokens.AXIS_Y(), 100e18);
        tokens.mintAxis(alice, tokens.AXIS_Z(), 100e18);
        fsm.setAuthorizedModule(deployer, true);
        roster.setAuthorizedModule(deployer, true);
        vm.stopPrank();

        vm.prank(planetOwner);
        infra.setInfraLevel(outerPlanetId, 2);
    }

    function _spawnFleet(address player, uint32 sectorId, bytes32 coordHash) internal returns (uint256 fid) {
        vm.startPrank(deployer);
        fid = fsm.createFleet(player, sectorId, coordHash);
        roster.appendShipUnit(
            fid,
            101,
            CombatMath.ShipUnit({shipClass: IFleetState.ShipClass.Assault, hp: 100, maxHp: 100, attack: 30, shield: 10})
        );
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Item 1a: InTransit forbids explore and instant dock
    // -------------------------------------------------------------------------
    function test_S21_1_InTransitBlocksExploreAndInstantDock() public {
        uint256 fAlice = _spawnFleet(alice, 1, keccak256("s21_transit"));

        vm.prank(deployer);
        fsm.transitionState(fAlice, IFleetState.FleetState.InTransit);
        assertEq(uint256(fsm.getFleetState(fAlice)), uint256(IFleetState.FleetState.InTransit));

        vm.startPrank(alice);
        fuel.approve(address(exploration), type(uint256).max);
        fuel.approve(address(docking), type(uint256).max);

        // 1. InTransit cannot exploreChunk
        vm.expectRevert(
            abi.encodeWithSelector(
                FleetStateMachine.FleetStateLocked.selector, fAlice, IFleetState.FleetState.InTransit
            )
        );
        exploration.exploreChunk(fAlice, keccak256("c_transit"));

        // 2. InTransit cannot instant-dock to cancel travel time
        vm.expectRevert(
            abi.encodeWithSelector(
                FleetStateMachine.FleetStateLocked.selector, fAlice, IFleetState.FleetState.InTransit
            )
        );
        docking.dockAtPlanet(fAlice, outerPlanetId, 1, type(uint256).max);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Item 1b: SignalLost blocks all non-ZK unfreeze bypasses
    // -------------------------------------------------------------------------
    function test_S21_1_SignalLostBlocksAllNonZkUnfreezeBypasses() public {
        uint256 fAlice = _spawnFleet(alice, 5, keccak256("s21_siglost"));

        vm.startPrank(deployer);
        fsm.transitionState(fAlice, IFleetState.FleetState.Stealth);
        fsm.transitionState(fAlice, IFleetState.FleetState.SignalLost);

        // Direct SignalLost -> IdleExposed is illegal
        vm.expectRevert(
            abi.encodeWithSelector(
                IFleetState.InvalidStateTransition.selector,
                fAlice,
                IFleetState.FleetState.SignalLost,
                IFleetState.FleetState.IdleExposed
            )
        );
        fsm.transitionState(fAlice, IFleetState.FleetState.IdleExposed);

        // Non-radar authorized module CANNOT unfreeze SignalLost -> Stealth
        vm.expectRevert(
            abi.encodeWithSelector(
                IFleetState.InvalidStateTransition.selector,
                fAlice,
                IFleetState.FleetState.SignalLost,
                IFleetState.FleetState.Stealth
            )
        );
        fsm.transitionState(fAlice, IFleetState.FleetState.Stealth);
        vm.stopPrank();

        // Player-facing bypasses (explore, dock, towFleetToDefaultPlanet, broadcastDistressSignal) all revert
        vm.startPrank(alice);
        fuel.approve(address(exploration), type(uint256).max);
        fuel.approve(address(docking), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);

        vm.expectRevert(
            abi.encodeWithSelector(
                FleetStateMachine.FleetStateLocked.selector, fAlice, IFleetState.FleetState.SignalLost
            )
        );
        exploration.exploreChunk(fAlice, keccak256("c_sig"));

        vm.expectRevert(
            abi.encodeWithSelector(
                FleetStateMachine.FleetStateLocked.selector, fAlice, IFleetState.FleetState.SignalLost
            )
        );
        docking.dockAtPlanet(fAlice, 1, 1, type(uint256).max);

        vm.expectRevert();
        ledger.towFleetToDefaultPlanet(fAlice);

        vm.expectRevert();
        ledger.broadcastDistressSignal(fAlice, 1, 2, 3, keccak256("s"));
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Item 1c: CombatLocked & InBattle forbid mothball and abandon
    // -------------------------------------------------------------------------
    function test_S21_1_CombatLockedAndInBattleBlockMothballAndAbandon() public {
        uint256 fAtt = _spawnFleet(alice, 7, keccak256("s21_att"));
        uint256 fDef = _spawnFleet(bob, 7, keccak256("s21_def"));

        uint8[] memory order = new uint8[](1);
        order[0] = 0;
        bytes32 commit = keccak256(abi.encodePacked(order, keccak256("salt")));

        vm.prank(alice);
        combat.initiateCombatLock(fAtt, fDef, commit);
        assertEq(uint256(fsm.getFleetState(fAtt)), uint256(IFleetState.FleetState.CombatLocked));
        assertEq(uint256(fsm.getFleetState(fDef)), uint256(IFleetState.FleetState.CombatLocked));

        // CombatLocked blocks mothball & both abandonFleet paths
        vm.startPrank(bob);
        vm.expectRevert();
        fsm.mothballFleet(fDef);

        vm.expectRevert();
        fsm.abandonFleet(fDef);

        vm.expectRevert();
        shipModuleManager.abandonFleet(fDef);
        vm.stopPrank();

        // Transition to InBattle -> also blocks mothball & abandon
        vm.prank(deployer);
        fsm.transitionState(fDef, IFleetState.FleetState.InBattle);

        vm.startPrank(bob);
        vm.expectRevert();
        fsm.mothballFleet(fDef);

        vm.expectRevert();
        fsm.abandonFleet(fDef);

        vm.expectRevert();
        shipModuleManager.abandonFleet(fDef);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Item 1d: TowImpounded blocks dock, dismantle, and abandon
    // -------------------------------------------------------------------------
    function test_S21_1_TowImpoundedBlocksAllEscapePaths() public {
        int32 ox = 10;
        int32 oy = 0;
        int32 oz = 0;
        bytes32 salt = bytes32(uint256(12345));
        bytes32 originHash = coordHasher.hashCoord(ox, oy, oz, salt);
        uint32 mainSec = planets.computeSectorId(0, 0, 0);
        bytes32 mainHash = planets.planetCoordHash(1);
        uint256 fAlice = _spawnFleet(alice, mainSec, mainHash);

        vm.prank(deployer);
        shipModuleManager.setPlanetCoord(1, 0, 0, 0, mainSec, mainHash);

        vm.startPrank(alice);
        fuel.approve(address(shipModuleManager), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        fuel.approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fAlice, 1, 1, type(uint256).max);
        shipModuleManager.installModule(fAlice, 1); // MODULE_TOW
        shipModuleManager.refillTowModule(fAlice);
        docking.undock(fAlice);
        vm.mockCall(address(fsm.moveVerifier()), abi.encodeWithSignature("verify(bytes,bytes32[])"), abi.encode(true));
        (uint64 arr,) = fsm.initiateMove(fAlice, mainSec, originHash, 1, 0, 0, hex"01");
        vm.clearMockedCalls();
        vm.warp(uint256(arr) + 1);
        fsm.completeMove(fAlice);
        shipModuleManager.activateEmergencyTow(fAlice, ox, oy, oz, salt, 1);
        assertTrue(shipModuleManager.isTowImpounded(fAlice));

        // 1. TowImpounded blocks dockAtPlanet
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsLootLocked.selector, fAlice));
        docking.dockAtPlanet(fAlice, 1, 1, type(uint256).max);

        // 2. TowImpounded blocks dismantleShip (undocked impound zone -> FleetMustBeDocked, and even if docked -> FleetIsLootLocked)
        vm.expectRevert(abi.encodeWithSelector(Shipyard.FleetMustBeDocked.selector, fAlice));
        shipyard.dismantleShip(fAlice, 0);

        // 3. TowImpounded blocks both abandonFleet paths
        vm.expectRevert(abi.encodeWithSelector(FleetStateMachine.FleetIsLootLocked.selector, fAlice));
        fsm.abandonFleet(fAlice);

        vm.expectRevert(abi.encodeWithSelector(ShipModuleManager.FleetIsTowImpounded.selector, fAlice));
        shipModuleManager.abandonFleet(fAlice);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Item 2: Derelict guards & finalize pre-state checks
    // -------------------------------------------------------------------------
    function test_S21_2_DerelictGuardsAndFinalizePreStateChecks() public {
        uint256 fTransit = _spawnFleet(alice, 1, keccak256("s21_der_tr"));
        uint256 fBattle = _spawnFleet(alice, 1, keccak256("s21_der_bt"));
        bytes32 derHash = planets.planetCoordHash(1);
        uint256 fDerelict = _spawnFleet(alice, planets.computeSectorId(0, 0, 0), derHash);

        vm.startPrank(deployer);
        fsm.transitionState(fTransit, IFleetState.FleetState.InTransit);
        fsm.transitionState(fBattle, IFleetState.FleetState.CombatLocked);
        fsm.transitionState(fBattle, IFleetState.FleetState.InBattle);
        vm.stopPrank();

        // Start an exploration with fDerelict before abandoning it
        vm.startPrank(alice);
        fuel.approve(address(exploration), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        fuel.approve(address(docking), type(uint256).max);
        (bytes32 chunkId,) = exploration.exploreChunk(fDerelict, derHash);
        docking.dockAtPlanet(fDerelict, 1, 1, type(uint256).max);
        fsm.abandonFleet(fDerelict);
        vm.stopPrank();

        // Warp 8 days -> markDerelict MUST revert on InTransit and InBattle
        vm.warp(block.timestamp + 8 days);
        vm.expectRevert();
        derelictSalvage.markDerelict(fTransit);

        vm.expectRevert();
        derelictSalvage.markDerelict(fBattle);

        // Derelict fleet cannot dismantleShip, repairShip, or deepSpaceEmergencyRepair
        vm.startPrank(alice);
        vm.expectRevert();
        shipyard.dismantleShip(fDerelict, 0);

        vm.expectRevert();
        shipRepair.repairShip(fDerelict, 0);

        vm.expectRevert();
        shipRepair.deepSpaceEmergencyRepair(fDerelict, 0);
        vm.stopPrank();

        // finalizeExplore MUST revert FleetIsDerelict when exploring fleet became Derelict
        vm.expectRevert(abi.encodeWithSelector(Exploration.FleetIsDerelict.selector, fDerelict));
        exploration.finalizeExplore(chunkId, "");
    }

    // -------------------------------------------------------------------------
    // Item 3 & 4: Delete 3-arg dockAtPlanet & delete owner tax fallback backdoor
    // -------------------------------------------------------------------------
    function test_S21_3_And_4_ThreeArgDockDeletedAndOwnerTaxFallbackRemoved() public {
        uint256 fAlice = _spawnFleet(alice, 1, keccak256("s21_dock3"));

        // Item 3: 3-arg dockAtPlanet(uint256,uint256,uint256) selector must not exist
        vm.prank(alice);
        (bool ok,) = address(docking).call(
            abi.encodeWithSignature("dockAtPlanet(uint256,uint256,uint256)", fAlice, outerPlanetId, 0)
        );
        assertFalse(ok, "3-arg dockAtPlanet must be deleted");

        // Item 4: infra.setPlanetTaxBps must NOT immediately override getActiveOwnerMiningTaxBps
        assertEq(docking.getActiveOwnerMiningTaxBps(outerPlanetId), 500);
        vm.prank(planetOwner);
        infra.setPlanetTaxBps(outerPlanetId, 1_500);
        assertEq(
            docking.getActiveOwnerMiningTaxBps(outerPlanetId),
            500,
            "planetInfra.planetTaxBps fallback must be removed"
        );

        // Must go through 24h timelock scheduleOwnerMiningTaxBps
        vm.prank(planetOwner);
        docking.scheduleOwnerMiningTaxBps(outerPlanetId, 1_200);
        assertEq(docking.getActiveOwnerMiningTaxBps(outerPlanetId), 500);
        vm.warp(block.timestamp + 24 hours);
        assertEq(docking.getActiveOwnerMiningTaxBps(outerPlanetId), 1_200);
    }

    // -------------------------------------------------------------------------
    // Item 5: Rolling dock fee rate snapshot & eviction arrears settlement
    // -------------------------------------------------------------------------
    function test_S21_5_RollingDockRateSnapshotAndEvictionSettlement() public {
        uint256 fAlice = _spawnFleet(alice, 1, keccak256("s21_outer"));
        uint256 fBob = _spawnFleet(bob, 1, keccak256("s21_outer"));

        // Disable hover fuel to isolate rolling dock fee arrears; enable rolling dock fee: 1h free, 1 FUEL/hr base
        vm.startPrank(deployer);
        fsm.setHoverFuelPerHour(0);
        docking.setRollingDockFeeParams(true, 7 days, 1 hours, 24 hours, 1e18);
        vm.stopPrank();

        // Alice docks at t0 -> locks 1 FUEL/hr
        vm.startPrank(alice);
        fuel.approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fAlice, outerPlanetId, 4, type(uint256).max);
        vm.stopPrank();

        // Admin raises rollingBaseFeePerHour 10x to 10 FUEL/hr mid-dock
        vm.prank(deployer);
        docking.setRollingDockFeeParams(true, 7 days, 1 hours, 24 hours, 10e18);

        // Advance 2 hours (1h free + 1h overtime): Alice's fee MUST use locked 1 FUEL/hr, NOT 10 FUEL/hr!
        vm.warp(block.timestamp + 2 hours);
        (,, uint256 pendingFee,,) = docking.getRollingDockInfo(fAlice);
        assertEq(pendingFee, 1e18, "Rate hike must not apply retroactively to docked fleet");

        // Undock pays 1 FUEL (locked rate)
        uint256 aliceFuelBefore = fuel.balanceOf(alice);
        vm.prank(alice);
        docking.undock(fAlice);
        assertEq(aliceFuelBefore - fuel.balanceOf(alice), 1e18);

        // Eviction arrears settlement: Bob docks for 1h prepaid, has 0 FUEL approved & 0 bound
        uint256 bobBal = fuel.balanceOf(bob);
        vm.prank(bob);
        fuel.transfer(address(0xDEAD), bobBal);

        vm.prank(bob);
        docking.dockAtPlanet(fBob, outerPlanetId, 1, type(uint256).max);

        // Warp 3 hours (paidUntil expired, 2h overtime at locked 10 FUEL/hr = 20 FUEL due)
        vm.warp(block.timestamp + 3 hours);

        // Permissionless eviction STILL succeeds (no berth DoS), recording 20 FUEL unpaid debt!
        docking.evictExpiredFleet(outerPlanetId, fBob);
        assertEq(fsm.getFleetInfo(fBob).dockedPlanetId, 0);
        (,, uint256 bobUnpaid,, bool canReset) = docking.getRollingDockInfo(fBob);
        assertEq(bobUnpaid, 20e18, "Eviction must record unpaid rolling fee debt");
        assertFalse(canReset);

        // Even after 24h undocked, debt is NOT wiped and blocks re-dock until Bob pays
        vm.warp(block.timestamp + 25 hours);
        vm.prank(bob);
        vm.expectRevert();
        docking.dockAtPlanet(fBob, outerPlanetId, 1, type(uint256).max);

        // Fund & approve Bob -> re-dock settles 20 FUEL arrears first and clears debt
        vm.prank(deployer);
        fuel.mint(bob, 25e18);
        vm.startPrank(bob);
        fuel.approve(address(docking), type(uint256).max);
        docking.dockAtPlanet(fBob, outerPlanetId, 1, type(uint256).max);
        vm.stopPrank();
        (,, uint256 bobUnpaidAfter,,) = docking.getRollingDockInfo(fBob);
        assertEq(bobUnpaidAfter, 0);
        assertEq(fuel.balanceOf(bob), 5e18);
    }

    // -------------------------------------------------------------------------
    // Item 6: FacilityRegistry.demolishExtractor charges claim maintenance fee
    // -------------------------------------------------------------------------
    function test_S21_6_DemolishExtractorChargesClaimMaintenanceFee() public {
        vm.startPrank(planetOwner);
        fuel.approve(address(facilityRegistry), type(uint256).max);
        fuel.approve(address(ledger), type(uint256).max);
        uint256 instId = facilityRegistry.buildExtractor(outerPlanetId, facilityRegistry.EXT_SILICON(), 1);
        vm.stopPrank();

        // Advance 3 hours -> pending yield > 0
        vm.warp(block.timestamp + 3 hours);
        uint256 pending = facilityRegistry.pendingOutput(instId);
        assertGt(pending, 0);
        (uint256 silFee, uint256 fuelFee) = facilityRegistry.computeClaimMaintenanceFee(pending);
        assertGt(silFee, 0);
        assertGt(fuelFee, 0);

        // With 0 Silicon, demolishExtractor MUST revert (cannot dodge claim maintenance fee)
        assertEq(tokens.balanceOf(planetOwner, 1), 0);
        vm.prank(planetOwner);
        vm.expectRevert();
        facilityRegistry.demolishExtractor(instId);

        // Mint exact silFee -> demolish succeeds and charges BOTH DEMOLISH_FUEL_COST + fuelFee + silFee
        vm.prank(deployer);
        tokens.mint(planetOwner, 1, silFee);

        uint256 fuelBefore = fuel.balanceOf(planetOwner);
        vm.prank(planetOwner);
        uint256 settled = facilityRegistry.demolishExtractor(instId);
        assertEq(settled, pending);
        assertEq(fuelBefore - fuel.balanceOf(planetOwner), facilityRegistry.DEMOLISH_FUEL_COST() + fuelFee);
        assertEq(tokens.balanceOf(planetOwner, 1), 0); // S-22: free EXT_SILICON credits boundBalance, not tradable
        assertEq(ledger.getBoundBalance(planetOwner, 1), pending);
    }

    // -------------------------------------------------------------------------
    // Item 7: SnapshotCombat mutual wipeout 0% loot & no min-1 floor
    // -------------------------------------------------------------------------
    function test_S21_7_SnapshotCombatMutualWipeoutZeroLootAndNoMinOneFloor() public view {
        // Mutual wipeout / winnerRemaining == 0 -> strictly 0 bps (never clamped to 10%)
        assertEq(combat.computeLootRatioBps(0, 100, 0, 100), 0);
        assertEq(combat.computeLootRatioBps(0, 500, 100, 500), 0);

        // No min-1 floor: 1-unit stack at 10% (1000 bps) yields 0 (blocks 100% loot exploit)
        assertFalse(combat.lootMinOneEnabled());
        assertEq(combat.computeLootAmount(1, 1_000), 0);
        assertEq(combat.computeLootAmount(9, 1_000), 0);
        assertEq(combat.computeLootAmount(10, 1_000), 1);
    }
}
