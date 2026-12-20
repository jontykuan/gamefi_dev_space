// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {ICargoLedger} from "../src/interfaces/ICargoLedger.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

/// @title S20_BoundWashAndBoundaryTest
/// @notice Regression suite for T1 (finalizeExplore pays explorer), T6 (markDerelict berth release without silent skip),
///         and S-20 (Option A: P0 wash-hole closures & strict boolean bound boundary).
contract S20_BoundWashAndBoundaryTest is Test {
    DeployAether internal deploy;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal keeper = address(0xCAFE);
    address internal deployer;

    bytes internal constant ROUND_1000_SIG =
        hex"00000000000000000000000000000000144679b9a59af2ec876b1a6b1ad52ea9b1615fc3982b19576350f93447cb1125e342b73a8dd2bacbe47e4b6b63ed5e39"
        hex"0000000000000000000000000000000011f92e4521ef54f047b64b85fa98db2d46f0f44add1f60b93f8a0dbddd63b34f238657c2d93aed18b90bddd60a01b6d2";

    function setUp() public {
        vm.warp(1692803367 + 998 * 3);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.ledger().owner();
    }

    function _onboardAndDockAtSilentHarbor(address player, bytes32) internal returns (uint256 fleetId) {
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fleetId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.docking().dockAtPlanet(fleetId, 1, 1, 1e18);
        vm.stopPrank();
    }

    /// @notice S-20 #1: unloadCargo strictly debits tradable fleetCargo; attempting to unload bound minerals MUST revert.
    ///         Meanwhile, RecipeEngine.craft and Shipyard.buildShip consume boundBalance directly without unloading.
    function test_S20_1_UnloadCargoBoundReverts_CraftAndBuildConsumeBoundDirectly() public {
        uint256 fId = _onboardAndDockAtSilentHarbor(alice, "s20-1");
        CargoLedger ledger = deploy.ledger();

        vm.startPrank(alice);
        deploy.mainPool().startMining(fId);
        vm.stopPrank();
        vm.warp(block.timestamp + 2 hours);

        vm.startPrank(alice);
        (, uint256 silBound, uint256 cryBound) = deploy.mainPool().claimTriSplitReward();
        assertGt(silBound, 0, "newbie orbit outputs bound Silicon");
        assertGt(cryBound, 0, "newbie orbit outputs bound Crystal");
        assertEq(ledger.getFleetCargo(fId, 1), 0, "fleetCargo tradable silicon is 0");

        // Attempting to unload bound mineral must revert with InsufficientFleetCargo
        vm.expectRevert(
            abi.encodeWithSelector(ICargoLedger.InsufficientFleetCargo.selector, fId, uint16(1), uint256(0), silBound)
        );
        ledger.unloadCargo(fId, 1, 1, silBound);

        // Craft consumes boundBalance directly without needing unloadCargo
        (uint256 axisOut, bool outBound) = deploy.recipeEngine().craft(1, fId, 1, false);
        assertEq(axisOut, 100);
        assertTrue(outBound, "craft from bound Crystal produces bound Axis X");
        assertEq(ledger.getBoundBalance(alice, deploy.recipeEngine().AXIS_X()), deploy.pioneerShip().STARTER_AXIS_GRANT() + 100);
        assertEq(deploy.tokens().balanceOf(alice, deploy.recipeEngine().AXIS_X()), 0);
        vm.stopPrank();
    }

    /// @notice S-20 #2: Mixing even 1 unit of bound Resonance Crystal in craft forces 100% of output into boundBalance.
    function test_S20_2_CraftBooleanBoundContaminationOn1BoundCrystal() public {
        uint256 fId = _onboardAndDockAtSilentHarbor(alice, "s20-2");
        CargoLedger ledger = deploy.ledger();

        // Give Alice 1 bound Crystal + 9 tradable Crystals + 30 tradable Silicon + 20 tradable FUEL
        vm.startPrank(deployer);
        ledger.creditBound(alice, 2, 1);
        deploy.tokens().mint(alice, 2, 9);
        deploy.tokens().mint(alice, 1, 30);
        deploy.fuel().mint(alice, 20e18);
        vm.stopPrank();

        // Drain starter bound FUEL via authorized module (mainPool) so ONLY the 1 bound Crystal triggers contamination
        uint256 remBoundFuel = ledger.getBoundBalance(alice, 0);
        vm.prank(address(deploy.mainPool()));
        ledger.debitBound(alice, 0, remBoundFuel);
        assertEq(ledger.getBoundBalance(alice, 0), 0);

        vm.startPrank(alice);
        deploy.fuel().approve(address(ledger), type(uint256).max);
        // Craft 5 batches of REC-05 (Hex Steel: 15 Silicon + 5 Crystal + 10 FUEL -> 5 Hex Steel).
        // Input uses 1 bound Crystal + 4 tradable Crystal -> boolean contamination forces all 5 Hex Steel to bound!
        (uint256 outAmt, bool outBound) = deploy.recipeEngine().craft(5, fId, 5, false);
        vm.stopPrank();

        assertEq(outAmt, 5);
        assertTrue(outBound, "mixing 1 bound crystal must contaminate entire output");
        assertEq(ledger.getBoundBalance(alice, 4), 5, "all 5 Hex Steel must enter boundBalance");
        assertEq(deploy.tokens().balanceOf(alice, 4), 0, "zero tradable Hex Steel minted");
    }

    /// @notice S-20 #3: 70% conversion channels (transferBoundAtMainPlanet & bound orderbook listing) strictly revert.
    function test_S20_3_Disable70PctTransferAndBoundOrderbookListing() public {
        uint256 fId = _onboardAndDockAtSilentHarbor(alice, "s20-3");
        CargoLedger ledger = deploy.ledger();
        OrderbookMarket market = deploy.market();

        vm.startPrank(deployer);
        ledger.creditBound(alice, 1, 200);
        ledger.creditBound(alice, 0, 100e18);
        vm.stopPrank();

        // 1) transferBoundAtMainPlanet must revert BoundAssetNonTransferable
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CargoLedger.BoundAssetNonTransferable.selector, alice, uint16(1)));
        ledger.transferBoundAtMainPlanet(fId, bob, 1, 100);

        // 2) OrderbookMarket.placeOrder using bound minerals must revert BoundAssetForbiddenForOrder
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(OrderbookMarket.BoundAssetForbiddenForOrder.selector, alice, uint16(1))
        );
        market.placeOrder(1, 1, 100, 1e18, uint64(block.number + 100));
    }

    /// @notice S-20 #4: Building 2nd ship with any bound material sets unitId-keyed isBoundShip=true,
    ///         blocks listShipForSale, and dismantles 100% into boundBalance (outer owner tax burned, never minted tradable).
    function test_S20_4_BoundBuildSecondShipFlagNoResaleAndDismantleToBound() public {
        uint256 fId = _onboardAndDockAtSilentHarbor(alice, "s20-4");
        CargoLedger ledger = deploy.ledger();
        Shipyard shipyard = deploy.shipyard();

        // Provide bound resources for hull #101 (Corvette: 200 FUEL, 60 Silicon, 30 HexSteel, 15 Crystal)
        vm.startPrank(deployer);
        ledger.creditBound(alice, 0, 250e18);
        ledger.creditBound(alice, 1, 60);
        ledger.creditBound(alice, 2, 15);
        ledger.creditBound(alice, 4, 30);
        vm.stopPrank();

        vm.startPrank(alice);
        shipyard.buildShip(fId, 101);
        uint256 unitId = deploy.roster().getShipUnitId(fId, 1);
        assertTrue(deploy.roster().isBoundShip(unitId), "unitId-keyed isBoundShip must be true");
        assertTrue(deploy.roster().isShipBound(fId, 1), "isShipBound(fleetId, 1) must be true");
        assertFalse(deploy.roster().isFirstPurchaseBoundShip(fId, 1), "must not reuse index-keyed first-purchase flag");

        // Listing bound ship for sale must revert
        vm.expectRevert(abi.encodeWithSelector(Shipyard.FirstPurchaseShipNonTransferable.selector, fId, uint256(1)));
        shipyard.listShipForSale(fId, 1, 50e18);

        // Dismantle recovers 100% into boundBalance, 0 tradable minted
        uint256 boundFuelBefore = ledger.getBoundBalance(alice, 0);
        uint256 boundSilBefore = ledger.getBoundBalance(alice, 1);
        uint256 boundHexBefore = ledger.getBoundBalance(alice, 4);
        uint256 tradableFuelBefore = deploy.fuel().balanceOf(alice);

        (uint256 playerFuel, uint256 ownerTaxFuel) = shipyard.dismantleShip(fId, 1);
        vm.stopPrank();

        assertGt(playerFuel, 0);
        assertEq(ownerTaxFuel, 0, "bound ship dismantle never mints tradable owner tax");
        assertEq(ledger.getBoundBalance(alice, 0) - boundFuelBefore, playerFuel);
        assertGt(ledger.getBoundBalance(alice, 1), boundSilBefore);
        assertGt(ledger.getBoundBalance(alice, 4), boundHexBefore);
        assertEq(deploy.fuel().balanceOf(alice), tradableFuelBefore, "zero tradable FUEL minted");
        assertEq(deploy.tokens().balanceOf(alice, 1), 0, "zero tradable Silicon minted");
        assertEq(deploy.tokens().balanceOf(alice, 4), 0, "zero tradable HexSteel minted");
    }

    /// @notice S-20 #5: Silent Harbor (planetId == 1) accepts bound FUEL for docking fee (burned);
    ///         outer player planets strictly reject bound FUEL and require tradable FUEL.
    function test_S20_5_DockingFeeBoundAllowedAtSilentHarborOnlyOuterRequiresTradable() public {
        PlanetDocking docking = deploy.docking();
        CargoLedger ledger = deploy.ledger();

        // Mint outer planet #2 owned by bob and make it public with docking fee 5 FUEL/hr
        vm.startPrank(deployer);
        uint256 outerPlanetId = deploy.planets().mintPlanetWithCoordHash(bob, 1, deploy.fsm().spawnSectorId(), 1, 50_000, 3, keccak256("s20_outer"));
        deploy.infra().setPlanetDockingFeePerHour(1, 2e18);
        vm.stopPrank();

        vm.startPrank(bob);
        deploy.infra().setPlanetCoordsPublic(outerPlanetId, true);
        deploy.infra().setPlanetDockingFeePerHour(outerPlanetId, 5e18);
        vm.stopPrank();

        // Onboard Alice (80 bound FUEL remaining after minting Pioneer, 0 tradable FUEL)
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        assertEq(deploy.fuel().balanceOf(alice), 0);
        uint256 boundBefore = ledger.getBoundBalance(alice, 0);
        assertGe(boundBefore, 80e18);

        // S-27b Berth Option A: disable newbie virtual orbit so Silent Harbor charges graduated paid docking fee
        vm.stopPrank();
        address mpOwner = deploy.mainPool().owner();
        vm.startPrank(mpOwner);
        deploy.mainPool().setNewbieOrbitEnabled(false);
        vm.stopPrank();
        vm.startPrank(alice);
        // 1) Silent Harbor (planetId == 1): bound FUEL docking fee succeeds and burns bound FUEL (0 sent to planet owner)
        address mainOwner = deploy.planets().ownerOf(1);
        uint256 mainOwnerBefore = deploy.fuel().balanceOf(mainOwner);
        docking.dockAtPlanet(fId, 1, 2, 10e18); // 2 hrs * 2 FUEL = 4 FUEL
        assertEq(boundBefore - ledger.getBoundBalance(alice, 0), 4e18, "4 bound FUEL burned at Silent Harbor");
        assertEq(deploy.fuel().balanceOf(mainOwner), mainOwnerBefore, "Silent Harbor bound fee burned, not transferred");

        // Undock and try docking at outer planet #2 with ONLY bound FUEL -> MUST revert BoundFuelForbiddenForDockingFee
        docking.undock(fId);
        vm.stopPrank();
        address pAddr = address(deploy.pioneerShip());
        FleetStateMachine fsmC = deploy.fsm();
        uint32 spSec = fsmC.spawnSectorId();
        vm.prank(pAddr);
        fId = fsmC.createFleet(alice, spSec, keccak256("s20_outer"));
        vm.startPrank(alice);
        uint256 remBound = ledger.getBoundBalance(alice, 0);
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDocking.BoundFuelForbiddenForDockingFee.selector, alice, uint256(10e18), uint256(0), remBound
            )
        );
        docking.dockAtPlanet(fId, outerPlanetId, 2, 10e18); // 2 hrs * 5 FUEL = 10 FUEL
        vm.stopPrank();

        // Give Alice tradable FUEL -> outer planet docking succeeds and transfers tradable FUEL to bob
        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 10e18);
        vm.stopPrank();
        uint256 bobFuelBefore = deploy.fuel().balanceOf(bob);
        vm.startPrank(alice);
        deploy.fuel().approve(address(docking), 10e18);
        docking.dockAtPlanet(fId, outerPlanetId, 2, 10e18);
        // S-26b: escrow settles to owner after prepaid window elapses & undock
        vm.warp(block.timestamp + 2 hours);
        docking.undock(fId);
        vm.stopPrank();
        assertEq(deploy.fuel().balanceOf(bob) - bobFuelBefore, 10e18, "outer planet receives tradable FUEL");
    }

    /// @notice T1: finalizeExplore pays RELAY_REWARD to c.explorer, NEVER hijacked by keeper msg.sender.
    function test_T1_FinalizeExplorePaysExplorerNotKeeper() public {
        CargoLedger ledger = deploy.ledger();
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        vm.stopPrank();
        bytes32 salt = keccak256("t1-salt");
        bytes32 coordHash = deploy.coordHasher().hashCoord(100, 200, 300, salt);
        uint32 sec = deploy.fsm().computeSectorId(100, 200, 300);
        address fsmOwner = deploy.fsm().owner();
        FleetStateMachine fsmRef = deploy.fsm();
        vm.prank(fsmOwner);
        uint256 fId = fsmRef.createFleet(alice, sec, coordHash);
        Exploration expRef = deploy.exploration();
        vm.prank(alice);
        (bytes32 chunkId,) = expRef.exploreChunk(fId, coordHash);

        uint256 aliceBoundBefore = ledger.getBoundBalance(alice, 0);
        uint256 keeperBoundBefore = ledger.getBoundBalance(keeper, 0);
        uint256 keeperFuelBefore = deploy.fuel().balanceOf(keeper);

        vm.warp(1692803367 + 1001 * 3);

        // Keeper calls finalizeExplore on Alice's behalf with valid round-1000 drand proof
        vm.startPrank(keeper);
        deploy.exploration().finalizeExplore(chunkId, ROUND_1000_SIG);
        vm.stopPrank();

        assertEq(ledger.getBoundBalance(keeper, 0), keeperBoundBefore, "keeper must NOT receive bound reward");
        assertEq(deploy.fuel().balanceOf(keeper), keeperFuelBefore, "keeper must NOT receive tradable reward");
        assertGe(
            ledger.getBoundBalance(alice, 0) - aliceBoundBefore,
            deploy.exploration().RELAY_REWARD(),
            "explorer must receive RELAY_REWARD"
        );
    }

    /// @notice T6: DerelictSalvage.markDerelict must revert if planetDocking is unwired on a docked fleet (no silent skip).
    function test_T6_MarkDerelictRevertsIfPlanetDockingUnwired() public {
        uint256 fId = _onboardAndDockAtSilentHarbor(alice, "t6-unwired");
        DerelictSalvage ds = deploy.derelictSalvage();

        // Unwire planetDocking on DerelictSalvage to simulate misconfigured deploy
        vm.prank(deployer);
        ds.setPlanetDocking(address(0));

        vm.warp(block.timestamp + deploy.gameConfig().derelictIdleSeconds() + 1);

        vm.expectRevert(DerelictSalvage.PlanetDockingNotConfigured.selector);
        ds.markDerelict(fId);

        // Re-wire planetDocking -> markDerelict succeeds and releases berth
        address dockingAddr = address(deploy.docking());
        vm.prank(deployer);
        ds.setPlanetDocking(dockingAddr);
        ds.markDerelict(fId);
        assertEq(deploy.docking().getDockedFleets(1).length, 0, "berth released after markDerelict");
        assertEq(uint8(deploy.fsm().getFleetInfo(fId).state), uint8(IFleetState.FleetState.Derelict));
    }
}
