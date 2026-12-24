// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";


/// Round4 Blast1: bound-asset laundering ("witch wash") adversarial variants beyond S20.
/// Passing assertion = observed behaviour (BLOCKED = attack reverted/no tradable minted;
/// HOLE = attack succeeded as asserted). No contract changes.
contract Round4Blast1Test is Test {
    DeployAether internal deploy;
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal deployer;
    PioneerShipNFT internal pioneerShip_;
    PlanetDocking internal docking_;
    CargoLedger internal ledger_;
    MainPlanetPool internal mainPool_;
    PlanetNFT internal planets_;
    PlanetInfra internal infra_;
    DirectionTokens internal tokens_;
    FuelToken internal fuel_;
    RecipeEngine internal recipeEngine_;
    OrderbookMarket internal market_;
    FleetStateMachine internal fsm_;
    Shipyard internal shipyard_;
    FleetRoster internal roster_;

    function setUp() public {
        vm.warp(1692803367 + 998 * 3);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        pioneerShip_ = deploy.pioneerShip();
        docking_ = deploy.docking();
        ledger_ = deploy.ledger();
        mainPool_ = deploy.mainPool();
        planets_ = deploy.planets();
        infra_ = deploy.infra();
        tokens_ = deploy.tokens();
        fuel_ = deploy.fuel();
        recipeEngine_ = deploy.recipeEngine();
        market_ = deploy.market();
        fsm_ = deploy.fsm();
        shipyard_ = deploy.shipyard();
        roster_ = deploy.roster();
        deployer = ledger_.owner();
    }

    function _dockMain(address p, bytes32 tag) internal returns (uint256 fId) {
        vm.startPrank(p);
        pioneerShip_.claimStarterPack();
        (, fId) = pioneerShip_.mintPioneerShip(0, keccak256(abi.encodePacked(tag)));
        docking_.dockAtPlanet(fId, 1, 1, 1e18);
        vm.stopPrank();
    }

    function _drainBoundFuel(address p) internal {
        uint256 b = ledger_.getBoundBalance(p, 0);
        if (b > 0) {
            vm.prank(address(mainPool_));
            ledger_.debitBound(p, 0, b);
        }
    }

    function _outerPlanet() internal returns (uint256 pid) {
        vm.prank(deployer);
        pid = planets_.mintPlanet(bob, 1, 1, 50_000, 3);
        vm.startPrank(bob);
        infra_.setPlanetCoordsPublic(pid, true);
        infra_.setPlanetDockingFeePerHour(pid, 5e18);
        vm.stopPrank();
    }

    /// 1. unloadCargo mixed: tradable fleetCargo 10 + bound 100 -> 11 reverts, 10 ok, +1 reverts.
    ///    Also bound AXIS_X unload reverts.
    function test_B1_UnloadMixedPartial() public {
        uint256 fId = _dockMain(alice, "b1");
        vm.startPrank(deployer);
        ledger_.creditBound(alice, 1, 100);
        ledger_.creditBound(alice, 10_001, 500);
        tokens_.mint(alice, 1, 10);
        vm.stopPrank();
        vm.startPrank(alice);
        ledger_.loadCargo(fId, 1, 1, 10);
        vm.expectRevert(); // 11 > tradable 10 despite bound 100
        ledger_.unloadCargo(fId, 1, 1, 11);
        ledger_.unloadCargo(fId, 1, 1, 10);
        vm.expectRevert();
        ledger_.unloadCargo(fId, 1, 1, 1);
        vm.expectRevert();
        ledger_.unloadCargo(fId, 1, 10_001, 500);
        vm.stopPrank();
        assertEq(tokens_.balanceOf(alice, 1), 10);
        assertEq(ledger_.getBoundBalance(alice, 1), 100);
        console.log("B1 unloadCargo mixed/axis: BLOCKED");
    }

    /// 2. craft: 1 wei bound FUEL contaminates; toFleetCargo=true does NOT divert bound output
    ///    into fleetCargo (would be unloadable = wash).
    function test_B2_CraftOneWeiBoundFuel_ToFleetCargo() public {
        uint256 fId = _dockMain(alice, "b2");
        _drainBoundFuel(alice);
        vm.startPrank(deployer);
        ledger_.creditBound(alice, 0, 1); // 1 wei
        tokens_.mint(alice, 1, 3);
        tokens_.mint(alice, 2, 1);
        fuel_.mint(alice, 2e18);
        vm.stopPrank();
        vm.startPrank(alice);
        fuel_.approve(address(ledger_), type(uint256).max);
        (uint256 out, bool bound) = recipeEngine_.craft(5, fId, 1, true);
        vm.stopPrank();
        assertEq(out, 1);
        assertTrue(bound, "1 wei bound fuel must contaminate");
        assertEq(ledger_.getBoundBalance(alice, 4), 1);
        assertEq(ledger_.getFleetCargo(fId, 4), 0, "not in fleetCargo");
        assertEq(tokens_.balanceOf(alice, 4), 0);
        console.log("B2 craft 1wei-bound + toFleetCargo: BLOCKED");
    }

    /// 3. craft axis from bound crystal with toFleetCargo=true; then unload axis attempt.
    function test_B3_CraftAxisBoundToFleetCargo() public {
        uint256 fId = _dockMain(alice, "b3");
        vm.prank(deployer);
        ledger_.creditBound(alice, 2, 1);
        vm.startPrank(alice);
        (uint256 out, bool bound) = recipeEngine_.craft(1, fId, 1, true);
        assertTrue(bound);
        assertEq(ledger_.getFleetCargo(fId, 10_001), 0);
        assertEq(ledger_.getBoundBalance(alice, 10_001), out);
        vm.expectRevert();
        ledger_.unloadCargo(fId, 1, 10_001, out);
        vm.stopPrank();
        console.log("B3 craft axis bound->fleetCargo/unload: BLOCKED");
    }

    /// 4. 70% channels: transferBound / transferBoundAtMainPlanet (self, 0 amt) / treasury.
    function test_B4_SeventyPctDirectChannels() public {
        uint256 fId = _dockMain(alice, "b4");
        vm.prank(deployer);
        ledger_.creditBound(alice, 1, 100);
        vm.startPrank(alice);
        vm.expectRevert();
        ledger_.transferBound(bob, 1, 30);
        vm.expectRevert();
        ledger_.transferBoundAtMainPlanet(fId, alice, 1, 100); // self-wash
        vm.expectRevert();
        ledger_.transferBoundAtMainPlanet(fId, bob, 1, 0);
        vm.expectRevert();
        ledger_.depositBoundToTreasury(1, 100);
        vm.stopPrank();
        assertEq(tokens_.balanceOf(bob, 1), 0);
        console.log("B4 70pct direct/self/zero/treasury: BLOCKED");
    }

    /// 5. Orderbook partial-bound listing: tradable 4 + bound 100, list 5 reverts;
    ///    list 5 with tradable 5 succeeds but bound untouched; cancel refunds tradable only.
    ///    Buyer paying with bound FUEL only reverts.
    function test_B5_OrderbookPartialBoundAndBoundPayment() public {
        _dockMain(alice, "b5a");
        _dockMain(bob, "b5b");
        vm.startPrank(deployer);
        ledger_.creditBound(alice, 1, 100);
        tokens_.mint(alice, 1, 4);
        tokens_.mint(bob, 1, 10);
        fuel_.mint(bob, 20e18);
        vm.stopPrank();

        vm.startPrank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(OrderbookMarket.BoundAssetForbiddenForOrder.selector, alice, uint16(1))
        );
        market_.placeOrder(1, 1, 5, 1e18, uint64(block.number + 100));
        vm.stopPrank();
        // listing-fee bound fuel was NOT consumed (whole tx reverted) - bound silicon intact
        assertEq(ledger_.getBoundBalance(alice, 1), 100);

        vm.prank(deployer);
        tokens_.mint(alice, 1, 1); // now tradable 5
        vm.startPrank(alice);
        uint256 oid = market_.placeOrder(1, 1, 5, 1e18, uint64(block.number + 100));
        market_.cancelOrder(oid);
        vm.stopPrank();
        assertEq(tokens_.balanceOf(alice, 1), 5, "cancel refunds tradable only");
        assertEq(ledger_.getBoundBalance(alice, 1), 100, "bound untouched");

        // Bob lists tradable; Alice (0 tradable FUEL, bound FUEL >0) tries to fill
        vm.startPrank(bob);
        fuel_.approve(address(market_), type(uint256).max);
        fuel_.approve(address(ledger_), type(uint256).max);
        uint256 oid2 = market_.placeOrder(1, 1, 5, 1e18, uint64(block.number + 100));
        vm.stopPrank();
        assertEq(fuel_.balanceOf(alice), 0);
        assertGt(ledger_.getBoundBalance(alice, 0), 0);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(OrderbookMarket.BoundAssetForbiddenForPayment.selector, alice, uint16(0))
        );
        market_.fillOrder(oid2, 5, type(uint16).max);
        console.log("B5 orderbook partial-bound list + bound payment: BLOCKED");
    }

    /// 6. Bound ship via 1 wei bound FUEL (rest tradable): flagged, list reverts,
    ///    splitShipFromFleet to same-owner alt fleet SUCCEEDS (no isBoundShip check there),
    ///    but list/dismantle at alt fleet still bound -> no wash, only mobility.
    function test_B6_BoundShipOneWei_SplitHole() public {
        uint256 fId = _dockMain(alice, "b6");
        _drainBoundFuel(alice);
        vm.startPrank(deployer);
        ledger_.creditBound(alice, 0, 1);
        fuel_.mint(alice, 200e18);
        tokens_.mint(alice, 1, 60);
        tokens_.mint(alice, 4, 30);
        tokens_.mint(alice, 2, 15);
        vm.stopPrank();
        vm.prank(deployer);
        uint256 fAlt = fsm_.createFleet(alice, 0, keccak256("b6-alt"));

        vm.startPrank(alice);
        fuel_.approve(address(ledger_), type(uint256).max);
        shipyard_.buildShip(fId, 101);
        assertTrue(roster_.isShipBound(fId, 1), "1 wei bound -> bound ship");
        vm.expectRevert();
        shipyard_.listShipForSale(fId, 1, 50e18);
        // HOLE?: split does not check isBoundShip
        roster_.splitShipFromFleet(fId, 1, fAlt);
        vm.stopPrank();
        assertEq(roster_.getRosterLength(fAlt), 1);
        assertTrue(roster_.isShipBound(fAlt, 0), "bound flag follows unitId");
        console.log("B6a bound ship list: BLOCKED");
        console.log("B6b splitShipFromFleet bound ship: SUCCEEDED (mobility only, flag follows)");

        // Dock alt fleet at main, try list + dismantle there
        vm.startPrank(alice);
        fuel_.approve(address(docking_), type(uint256).max);
        docking_.dockAtPlanet(fAlt, 1, 1, 1e18);
        vm.expectRevert();
        shipyard_.listShipForSale(fAlt, 0, 50e18);
        uint256 tradFuelBefore = fuel_.balanceOf(alice);
        shipyard_.dismantleShip(fAlt, 0);
        vm.stopPrank();
        assertEq(fuel_.balanceOf(alice), tradFuelBefore, "dismantle after split: 0 tradable");
        assertEq(tokens_.balanceOf(alice, 1), 0);
        console.log("B6c list/dismantle after split: BLOCKED (no wash)");
    }

    /// 7. Bound ship dismantle at OUTER planet: owner tax portion burned, bob gets 0 tradable.
    function test_B7_BoundDismantleOuterOwnerTax() public {
        uint256 pid = _outerPlanet();
        uint256 fId = _dockMain(alice, "b7");
        vm.startPrank(deployer);
        ledger_.creditBound(alice, 0, 250e18);
        ledger_.creditBound(alice, 1, 60);
        ledger_.creditBound(alice, 2, 15);
        ledger_.creditBound(alice, 4, 30);
        fuel_.mint(alice, 20e18);
        vm.stopPrank();
        vm.startPrank(alice);
        shipyard_.buildShip(fId, 101);
        docking_.undock(fId);
        fuel_.approve(address(docking_), type(uint256).max);
        docking_.dockAtPlanet(fId, pid, 1, 5e18); // tradable fee to bob
        vm.stopPrank();
        uint256 bobBefore = fuel_.balanceOf(bob);
        uint256 boundFuelBefore = ledger_.getBoundBalance(alice, 0);
        vm.prank(alice);
        (uint256 playerFuel, uint256 ownerTax) = shipyard_.dismantleShip(fId, 1);
        assertEq(ownerTax, 0);
        assertEq(fuel_.balanceOf(bob), bobBefore, "outer owner gets 0 from bound dismantle");
        assertEq(ledger_.getBoundBalance(alice, 0) - boundFuelBefore, playerFuel);
        assertEq(tokens_.balanceOf(alice, 1), 0);
        console.log("B7 bound dismantle at outer (owner tax): BLOCKED, playerFuel", playerFuel);
    }

    /// 8. Docking fee: extendDocking at outer with bound-only reverts;
    ///    HOLE: legacy 3-arg dockAtPlanet(fleet,planet,evict) docks at fee planet for FREE.
    function test_B8_DockingExtendBound_AndFreeLegacyDock() public {
        uint256 pid = _outerPlanet();
        uint256 fId = _dockMain(alice, "b8");
        vm.startPrank(deployer);
        fuel_.mint(alice, 5e18);
        vm.stopPrank();
        vm.startPrank(alice);
        docking_.undock(fId);
        fuel_.approve(address(docking_), type(uint256).max);
        docking_.dockAtPlanet(fId, pid, 1, 5e18); // pays 5 tradable
        assertEq(fuel_.balanceOf(alice), 0);
        assertGt(ledger_.getBoundBalance(alice, 0), 0);
        vm.expectRevert(); // extend with bound only
        docking_.extendDocking(fId, 1, 5e18);
        docking_.undock(fId);
        // HOLE: 3-arg overload, no fee collection at all
        uint256 boundBefore = ledger_.getBoundBalance(alice, 0);
        uint256 bobBefore = fuel_.balanceOf(bob);
        docking_.dockAtPlanet(fId, pid, 0);
        vm.stopPrank();
        assertEq(fsm_.getFleetInfo(fId).dockedPlanetId, pid, "docked at fee planet");
        assertEq(ledger_.getBoundBalance(alice, 0), boundBefore, "no bound fee");
        assertEq(fuel_.balanceOf(bob), bobBefore, "owner paid 0");
        console.log("B8a extendDocking outer bound-only: BLOCKED");
        console.log("B8b 3-arg dockAtPlanet at 5FUEL/hr outer planet: SUCCEEDED FREE (fee evasion)");
    }

    /// 9. Rolling overtime fee at outer planet IS payable in bound FUEL (burned, owner gets 0)
    ///    unlike prepaid fee. Sink, not wash; inconsistency vs S20 #5 policy.
    function test_B9_RollingFeeOuterBoundBurn() public {
        uint256 pid = _outerPlanet();
        uint256 fId = _dockMain(alice, "b9");
        vm.prank(deployer);
        docking_.setRollingDockFeeParams(true, 30 days, 1 hours, 1 days, 1e18);
        vm.startPrank(alice);
        docking_.undock(fId);
        docking_.dockAtPlanet(fId, pid, 0); // free legacy dock
        vm.stopPrank();
        vm.warp(block.timestamp + 3 hours); // 2h overtime
        uint256 boundBefore = ledger_.getBoundBalance(alice, 0);
        uint256 bobBefore = fuel_.balanceOf(bob);
        vm.prank(alice);
        uint256 fee = docking_.settleRollingDockFee(fId);
        assertGt(fee, 0);
        assertEq(boundBefore - ledger_.getBoundBalance(alice, 0), fee, "paid in bound");
        assertEq(fuel_.balanceOf(bob), bobBefore, "owner gets 0 (burned)");
        assertEq(fuel_.balanceOf(alice), 0);
        console.log("B9 rolling overtime outer bound-burn: SUCCEEDED fee", fee);
    }

    /// 10. Silent Harbor partial bound: bound 1e18 + tradable, fee 4e18 -> bound burned first,
    ///     remainder tradable to main owner; bound never reaches owner as tradable beyond remainder.
    function test_B10_SilentHarborPartialBound() public {
        vm.prank(deployer);
        infra_.setPlanetDockingFeePerHour(1, 2e18);
        vm.startPrank(alice);
        pioneerShip_.claimStarterPack();
        (, uint256 fId) = pioneerShip_.mintPioneerShip(0, keccak256("b10"));
        vm.stopPrank();
        _drainBoundFuel(alice);
        vm.startPrank(deployer);
        ledger_.creditBound(alice, 0, 1e18);
        fuel_.mint(alice, 10e18);
        vm.stopPrank();
        address mainOwner = planets_.ownerOf(1);
        uint256 ownerBefore = fuel_.balanceOf(mainOwner);
        vm.startPrank(alice);
        fuel_.approve(address(docking_), type(uint256).max);
        docking_.dockAtPlanet(fId, 1, 2, 10e18); // 4 FUEL total
        vm.stopPrank();
        assertEq(ledger_.getBoundBalance(alice, 0), 0, "1 bound burned");
        assertEq(fuel_.balanceOf(alice), 7e18, "3 tradable paid");
        assertEq(fuel_.balanceOf(mainOwner) - ownerBefore, 3e18, "owner gets tradable part only");
        console.log("B10 SilentHarbor partial bound: bound burned, owner tradable-only");
    }
}
