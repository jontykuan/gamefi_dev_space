// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {IRepairBayProvider} from "../src/interfaces/IRepairBayProvider.sol";

contract MockBayS14 is IRepairBayProvider {
    function hasRepairBay(uint256) external pure override returns (bool) {
        return true;
    }

    function getRepairBayLevel(uint256) external pure override returns (uint8) {
        return 1;
    }
}

/// @title S14_DeployDismantleFullChainTest
/// @notice S-14 deployment acceptance & adversarial tests:
///         1. Real DeployAether with ZERO manual shipyard permissions:
///            build ship -> wear & force scrap -> dismantle (<65% recovery) -> planet owner receives 10% FUEL tax
///            while 10% mineral tax stays burned -> rebuild new ship.
///         2. Adversarial unwired / missing minter or operator reverts dismantleShip atomically (no silent skip, no ship loss).
contract S14_DeployDismantleFullChainTest is Test {
    address planetOwner = makeAddr("planetOwner");
    address player = makeAddr("player");

    struct Snap {
        uint256 pFuel;
        uint256 pSil;
        uint256 pHex;
        uint256 pCry;
        uint256 oFuel;
        uint256 oSil;
        uint256 oHex;
        uint256 oCry;
    }

    function _verifyDismantleAndTaxes(
        Shipyard sy,
        FuelToken fuel,
        DirectionTokens tokens,
        uint256 outerPlanetId,
        uint256 fleetId
    ) internal {
        (
            uint256 recBps,
            uint256 qPlayerFuel,
            uint256 qOwnerTaxFuel,
            uint256 qPlayerSil,
            uint256 qPlayerHex,
            uint256 qPlayerCry
        ) = sy.quoteDismantle(outerPlanetId, 101);
        assertEq(recBps, 3_500); // 35%
        assertLt(recBps, 6_500); // strictly < 65% anti-arbitrage cap

        Snap memory b = Snap({
            pFuel: fuel.balanceOf(player),
            pSil: tokens.balanceOf(player, 1),
            pHex: tokens.balanceOf(player, 4),
            pCry: tokens.balanceOf(player, 2),
            oFuel: fuel.balanceOf(planetOwner),
            oSil: tokens.balanceOf(planetOwner, 1),
            oHex: tokens.balanceOf(planetOwner, 4),
            oCry: tokens.balanceOf(planetOwner, 2)
        });

        vm.prank(player);
        (uint256 pFuel, uint256 oTaxFuel) = sy.dismantleShip(fleetId, 1);

        assertEq(pFuel, qPlayerFuel);
        assertEq(oTaxFuel, qOwnerTaxFuel);
        assertGt(pFuel, 0);
        assertGt(oTaxFuel, 0);

        // Player receives post-tax FUEL & post-tax minerals
        assertEq(fuel.balanceOf(player) - b.pFuel, qPlayerFuel);
        assertEq(tokens.balanceOf(player, 1) - b.pSil, qPlayerSil);
        assertEq(tokens.balanceOf(player, 4) - b.pHex, qPlayerHex);
        assertEq(tokens.balanceOf(player, 2) - b.pCry, qPlayerCry);

        // Planet owner receives 10% FUEL dismantle tax; 10% mineral tax remains burned (0 minted to owner)
        assertEq(fuel.balanceOf(planetOwner) - b.oFuel, qOwnerTaxFuel);
        assertEq(tokens.balanceOf(planetOwner, 1), b.oSil);
        assertEq(tokens.balanceOf(planetOwner, 4), b.oHex);
        assertEq(tokens.balanceOf(planetOwner, 2), b.oCry);

        // Total FUEL recovered (player + owner tax) strictly < 65% of retail Assault cost (150 FUEL)
        assertLt(pFuel + oTaxFuel, (150e18 * 65) / 100);
    }

    /// @notice Real DeployAether full chain with ZERO manual shipyard permissions patched.
    function test_S14_RealDeployZeroManualPermissionsBuildScrapDismantleTaxAndRebuild() public {
        DeployAether deploy = new DeployAether();
        deploy.run(address(this));

        Shipyard sy = deploy.shipyard();
        FuelToken fuel = deploy.fuel();
        DirectionTokens tokens = deploy.tokens();
        FleetRoster roster = deploy.roster();
        PlanetNFT planets = deploy.planets();

        // 0. Verify DeployAether wired all three S-14 permissions automatically
        assertTrue(fuel.minters(address(sy)), "fuel minter not wired");
        assertEq(address(sy.resourceTokens()), address(tokens), "resourceTokens not wired");
        assertTrue(tokens.operators(address(sy)), "tokens operator not wired");

        // Fund test actors & mint an outer planet owned by planetOwner (NO shipyard permission changes!)
        address deployer = planets.owner();
        vm.startPrank(deployer);
        uint256 outerPlanetId = planets.mintPlanet(planetOwner, 2, 1, 50_000, 2);
        fuel.mint(planetOwner, 10_000e18);
        fuel.mint(player, 10_000e18);
        tokens.setOperator(deployer, true);
        tokens.mint(planetOwner, 1, 2_000);
        tokens.mint(planetOwner, 2, 2_000);
        tokens.mint(planetOwner, 4, 2_000);
        tokens.mint(player, 1, 2_000);
        tokens.mint(player, 2, 2_000);
        tokens.mint(player, 4, 2_000);
        vm.stopPrank();

        // Outer planet owner builds Infra Lv.2 + Repair Bay Lv.1 + Pro Shipyard Lv.1 (35% dismantle recovery)
        vm.startPrank(planetOwner);
        fuel.approve(address(deploy.ledger()), type(uint256).max);
        fuel.approve(address(sy), type(uint256).max);
        deploy.infra().setInfraLevel(outerPlanetId, 2);
        deploy.planetVaultAndRepairBay().buildOrUpgradeRepairBay(outerPlanetId);
        sy.buildOrUpgradeProShipyard(outerPlanetId, 1);
        vm.stopPrank();

        // Player claims starter pack, mints Pioneer fleet, and docks at outerPlanetId
        vm.startPrank(player);
        fuel.approve(address(deploy.ledger()), type(uint256).max);
        fuel.approve(address(sy), type(uint256).max);
        fuel.approve(address(deploy.shipRepair()), type(uint256).max);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fleetId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        LegacyDockAlign.align(vm, planets, deploy.fsm(), fleetId, outerPlanetId);
        deploy.docking().dockAtPlanet(fleetId, outerPlanetId, 168, type(uint256).max);

        // 1. Build Assault (101) at outer Pro Shipyard Lv.1 (8% discount -> 138 FUEL, 55 Sil, 27 Hex, 13 Cry)
        // S-19: Drain leftover starter bound FUEL so this S-14 test builds a 100% tradable ship
        uint256 leftoverBound = deploy.ledger().getBoundBalance(player, 0);
        if (leftoverBound > 0) {
            vm.stopPrank();
            address ledAddr = address(deploy.ledger());
            vm.prank(address(sy));
            (bool drained,) = ledAddr.call(abi.encodeWithSignature("consumeAssetBoundFirst(address,uint16,uint256)", player, uint16(0), leftoverBound));
            require(drained);
            vm.startPrank(player);
        }
        (uint256 lenAfterBuild,) = sy.buildShip(fleetId, 101);
        assertEq(lenAfterBuild, 2);
        vm.stopPrank();

        // 2. Wear & repair 5 times until forced scrap (S-11d)
        uint256 maxRepairs = roster.maxRepairCount();
        assertEq(maxRepairs, 5);
        for (uint256 r = 1; r <= maxRepairs; ++r) {
            // Apply real wear via authorized roster owner (simulating transit/explore wear between repairs)
            vm.prank(deployer);
            roster.applyExploreDurabilityWear(fleetId);
            vm.startPrank(player);
            deploy.shipRepair().repairShip(fleetId, 1);
            vm.stopPrank();
        }
        assertTrue(roster.shipScrapped(fleetId, 1), "warship should be force-scrapped at maxRepairCount");

        // 3. Dismantle scrapped Assault (101) at outer Pro Shipyard Lv.1 (35% recovery < 65% cap)
        _verifyDismantleAndTaxes(sy, fuel, tokens, outerPlanetId, fleetId);
        assertEq(roster.getFleetHullModels(fleetId).length, 1);

        // 4. Rebuild a fresh Assault (101) warship using recovered materials + player inventory
        vm.prank(player);
        (uint256 lenAfterRebuild,) = sy.buildShip(fleetId, 101);
        assertEq(lenAfterRebuild, 2);
        (CombatMath.ShipUnit memory freshShip,) = roster.getShipUnitAndHull(fleetId, 1);
        assertEq(freshShip.hp, freshShip.maxHp);
        assertGt(freshShip.maxHp, 0);
    }

    /// @notice Adversarial: Missing fuelToken/resourceTokens wiring or minter/operator permissions MUST revert
    ///         dismantleShip atomically without silently skipping payouts or removing the ship.
    function test_S14_AdversarialUnwiredDismantleRevertsAtomicallyNoSilentSkip() public {
        GameConfig config = new GameConfig();
        FleetStateMachine fsm = new FleetStateMachine();
        FuelToken fuel = new FuelToken();
        DirectionTokens tokens = new DirectionTokens();
        CargoLedger ledger = new CargoLedger(address(fsm), address(tokens));
        ShipHullRegistry hulls = new ShipHullRegistry();
        FleetRoster roster = new FleetRoster(address(fsm));
        Shipyard sy = new Shipyard(address(fsm), address(hulls), address(roster), address(ledger), address(config));
        PlanetNFT planets = new PlanetNFT();
        PlanetDocking docking = new PlanetDocking(address(fsm), 8);

        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(sy), true);
        roster.setShipHullRegistry(address(hulls));
        roster.setCargoLedger(address(ledger));
        roster.setAuthorizedModule(address(sy), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(sy), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(this), true);
        sy.setPlanets(address(planets));
        sy.setRepairBayProvider(address(new MockBayS14()));

        uint256 p1 = planets.mintPlanet(makeAddr("treasury"), 1, 1, 1_000_000, 3);
        sy.setMainPlanetId(p1);

        uint256 fId = fsm.createFleet(player, 1, keccak256("s14_adv"));
        fuel.mint(player, 5_000e18);
        tokens.mint(player, 1, 500);
        tokens.mint(player, 2, 500);
        tokens.mint(player, 4, 500);

        vm.startPrank(player);
        fuel.approve(address(ledger), type(uint256).max);
        LegacyDockAlign.align(vm, planets, fsm, fId, p1);
        docking.dockAtPlanet(fId, p1, 168, type(uint256).max);
        sy.buildShip(fId, 101);
        vm.stopPrank();
        assertEq(roster.getFleetHullModels(fId).length, 1);

        // Case 1: fuelToken not configured -> reverts FuelTokenNotConfigured, ship NOT removed
        vm.prank(player);
        vm.expectRevert(Shipyard.FuelTokenNotConfigured.selector);
        sy.dismantleShip(fId, 0);
        assertEq(roster.getFleetHullModels(fId).length, 1);

        // Case 2: fuelToken set, but shipyard not fuel minter -> reverts ShipyardNotFuelMinter
        sy.setFuelToken(address(fuel));
        vm.prank(player);
        vm.expectRevert(Shipyard.ShipyardNotFuelMinter.selector);
        sy.dismantleShip(fId, 0);
        assertEq(roster.getFleetHullModels(fId).length, 1);

        // Case 3: fuel minter granted, but resourceTokens not configured -> reverts ResourceTokensNotConfigured
        fuel.setMinter(address(sy), true);
        vm.prank(player);
        vm.expectRevert(Shipyard.ResourceTokensNotConfigured.selector);
        sy.dismantleShip(fId, 0);
        assertEq(roster.getFleetHullModels(fId).length, 1);

        // Case 4: resourceTokens set, but shipyard not tokens operator -> reverts ShipyardNotResourceOperator
        sy.setResourceTokens(address(tokens));
        vm.prank(player);
        vm.expectRevert(Shipyard.ShipyardNotResourceOperator.selector);
        sy.dismantleShip(fId, 0);
        assertEq(roster.getFleetHullModels(fId).length, 1);

        // Once all 3 wirings are complete -> dismantleShip succeeds and mints both FUEL & minerals
        tokens.setOperator(address(sy), true);
        uint256 fBefore = fuel.balanceOf(player);
        uint256 sBefore = tokens.balanceOf(player, 1);
        vm.prank(player);
        sy.dismantleShip(fId, 0);
        assertEq(roster.getFleetHullModels(fId).length, 0);
        assertGt(fuel.balanceOf(player), fBefore);
        assertGt(tokens.balanceOf(player, 1), sBefore);
    }
}
