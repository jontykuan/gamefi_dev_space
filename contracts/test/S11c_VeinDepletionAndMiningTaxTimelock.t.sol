// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";
import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";

contract S11c_VeinDepletionAndMiningTaxTimelockTest is Test {
    GameConfig config;
    FleetStateMachine fsm;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PlanetNFT planets;
    PlanetInfra infra;
    FacilityRegistry facilities;
    PlanetDocking docking;

    address planetOwner = makeAddr("planetOwner");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    uint256 planetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        docking = new PlanetDocking(address(fsm), 8);

        facilities.setGameConfig(address(config));
        facilities.setAuthorizedVeinConsumer(address(docking), true);
        facilities.setAuthorizedVeinConsumer(address(this), true);
        fsm.setAuthorizedModule(address(docking), true);
        ledger.setAuthorizedModule(address(docking), true);
        tokens.setOperator(address(docking), true);
        tokens.setOperator(address(ledger), true);

        docking.setPlanets(address(planets));
        docking.setPlanetInfra(address(infra));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(config));
        docking.setResourceTokens(address(tokens));
        docking.setFacilityRegistry(address(facilities));

        // Planet with 1,000 initial Silicon reserve, scale 1
        planets.mintPlanet(makeAddr("main_planet_placeholder"), 0, 1, 1_000_000, 3);
        planetId = planets.mintPlanet(planetOwner, 2, 1, 1_000, 1);
    }

    function test_S11c_VeinRegenDecaysWithCumulativeExtractionToDepletion() public {
        // Initial consume initializes veinCap = 1,000; depletionCap = 3 * 1,000 = 3,000
        assertEq(facilities.currentVeinRegenBps(), 1_500);
        uint256 c1 = facilities.consumeVeinReserve(planetId, 1, 500);
        assertEq(c1, 500);
        assertEq(facilities.veinCumulativeExtracted(planetId, 1), 500);

        // At 500 / 3,000 extracted -> effective regen bps = 1500 * 2500 / 3000 = 1250
        assertEq(facilities.effectiveVeinRegenBps(planetId, 1), 1_250);

        // Let vein regenerate back up, then extract another 1,000 (total 1,500 = 50% depleted)
        vm.roll(block.number + 2_000_000);
        assertEq(facilities.getVeinRemaining(planetId, 1), 1_000);
        facilities.consumeVeinReserve(planetId, 1, 1_000);
        assertEq(facilities.effectiveVeinRegenBps(planetId, 1), 750); // exact 50% of 1,500

        // Regenerate & extract remaining 1,500 -> total 3,000 = 100% depleted!
        vm.roll(block.number + 5_000_000);
        facilities.consumeVeinReserve(planetId, 1, 1_000);
        vm.roll(block.number + 10_000_000);
        facilities.consumeVeinReserve(planetId, 1, 500);
        assertEq(facilities.veinCumulativeExtracted(planetId, 1), 3_000);
        assertEq(facilities.effectiveVeinRegenBps(planetId, 1), 0);

        // Once depleted, advancing 100M blocks yields ZERO regeneration!
        uint256 remAtDepletion = facilities.getVeinRemaining(planetId, 1);
        vm.roll(block.number + 100_000_000);
        assertEq(facilities.getVeinRemaining(planetId, 1), remAtDepletion);
    }

    /// @notice Adversarial: Planet owner tries to front-run Alice by hiking mining tax from 5% to 15%.
    ///         1) Out-of-bounds (<5% or >15%) reverts.
    ///         2) New 15% rate is timelocked for 24h.
    ///         3) Alice entered while active rate was 5%, so Alice stays locked at 5% even AFTER 24h passes!
    ///         4) Bob entering AFTER 24h gets the new 15% rate.
    function test_S11c_AdversarialOwnerFrontRunTaxHikeTimelockAndEntryLock() public {
        // Out-of-bounds tax reverts
        vm.startPrank(planetOwner);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.InvalidOwnerMiningTaxBps.selector, 499));
        docking.scheduleOwnerMiningTaxBps(planetId, 499);
        vm.expectRevert(abi.encodeWithSelector(PlanetDocking.InvalidOwnerMiningTaxBps.selector, 1_501));
        docking.scheduleOwnerMiningTaxBps(planetId, 1_501);
        vm.stopPrank();

        // Default active tax = 5% (500 bps)
        assertEq(docking.getActiveOwnerMiningTaxBps(planetId), 500);

        // Alice docks and starts harvest -> locks 5% (500 bps)
        uint256 fAlice = fsm.createFleet(alice, 2, keccak256("s11c_alice"));
        vm.startPrank(alice);
        LegacyDockAlign.align(vm, planets, fsm, fAlice, planetId);
        docking.dockAtPlanet(fAlice, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fAlice);
        vm.stopPrank();
        assertEq(docking.fleetLockedMiningTaxBps(fAlice), 500);

        // Planet owner immediately tries to hike tax to 15% (1,500 bps)
        vm.prank(planetOwner);
        docking.scheduleOwnerMiningTaxBps(planetId, 1_500);

        // 23h 59m later: still 5% (timelock not elapsed!)
        vm.warp(block.timestamp + 24 hours - 1);
        assertEq(docking.getActiveOwnerMiningTaxBps(planetId), 500);

        // Full 24h elapsed: active tax is now 15%, BUT Alice's locked rate is STILL 5%!
        vm.warp(block.timestamp + 1);
        assertEq(docking.getActiveOwnerMiningTaxBps(planetId), 1_500);
        assertEq(docking.fleetLockedMiningTaxBps(fAlice), 500);

        // Alice claims after 24h -> owner receives 5% (not 15%)!
        uint256 ownerBefore = tokens.balanceOf(planetOwner, 1);
        vm.prank(alice);
        uint256 aliceNet = docking.claimDockedHarvest(fAlice);
        uint256 ownerCutAlice = tokens.balanceOf(planetOwner, 1) - ownerBefore;
        // 5% system tax + 5% owner tax = 10% total -> ownerCut / (aliceNet / 0.9) == 5%
        assertGt(aliceNet, 0);
        assertGt(ownerCutAlice, 0);
        // Gross = aliceNet / 0.9 -> ownerCut should be ~5% of gross, strictly < 10% of aliceNet
        assertLt(ownerCutAlice * 10, aliceNet);

        // Bob enters AFTER 24h -> Bob locks the new 15% tax rate
        uint256 fBob = fsm.createFleet(bob, 2, keccak256("s11c_bob"));
        vm.startPrank(bob);
        LegacyDockAlign.align(vm, planets, fsm, fBob, planetId);
        docking.dockAtPlanet(fBob, planetId, 168, type(uint256).max);
        docking.startDockedHarvest(fBob);
        vm.stopPrank();
        assertEq(docking.fleetLockedMiningTaxBps(fBob), 1_500);
    }
}
