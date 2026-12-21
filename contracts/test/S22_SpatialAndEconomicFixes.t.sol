// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDeedNFT} from "../src/world/PlanetDeedNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {PlanetDockingHarvestLib} from "../src/libraries/PlanetDockingHarvestLib.sol";

/// @title S22_SpatialAndEconomicFixesTest
/// @notice Regression suite for S-22 P0 spatial & economic vulnerability fixes:
///         1. Self-filled coordinate teleport / dock coord & sector check / remote recall coord verification
///         2. Empty fleet (0 ships) banned from outer docked harvest and main planet pool claim
///         3. Free/bound facility output forced to boundBalance + linear rate + maxScale <= 3 cap
///         4. MainPlanetPool cross-newbie-orbit delayed claim (Day 0 -> Day 15) forced 100% into boundBalance
contract S22_SpatialAndEconomicFixesTest is Test {
    DeployAether internal deploy;
    FleetStateMachine internal fsm;
    FuelToken internal fuel;
    DirectionTokens internal tokens;
    CargoLedger internal ledger;
    PioneerShipNFT internal pioneerShip;
    PlanetNFT internal planets;
    PlanetDeedNFT internal planetDeeds;
    PlanetInfra internal infra;
    PlanetDocking internal docking;
    FacilityRegistry internal facilityRegistry;
    MainPlanetPool internal mainPool;

    address internal deployer = address(0xD001);
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    function setUp() public {
        vm.warp(1_700_000_000);
        deploy = new DeployAether();
        deploy.run(deployer);

        fsm = deploy.fsm();
        fuel = deploy.fuel();
        tokens = deploy.tokens();
        ledger = deploy.ledger();
        pioneerShip = deploy.pioneerShip();
        planets = deploy.planets();
        planetDeeds = deploy.planetDeeds();
        infra = deploy.infra();
        docking = deploy.docking();
        facilityRegistry = deploy.facilityRegistry();
        mainPool = deploy.mainPool();

        deployer = fuel.owner();
        vm.startPrank(deployer);
        fuel.setMinter(deployer, true);
        tokens.setOperator(deployer, true);
        planets.setMinter(deployer, true);
        ledger.setAuthorizedModule(deployer, true);
        vm.stopPrank();
    }

    function _onboard(address player, uint32 sectorId, bytes32 coordHash) internal returns (uint256 fleetId) {
        vm.startPrank(player);
        pioneerShip.claimStarterPack();
        (, fleetId) = pioneerShip.mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
    }

    /// @notice S-22 #1: Block zero-distance coord teleport, cross-sector/coord dock, and forged remote recall delta.
    function test_S22_1_SpatialTeleportAndDockCoordMismatchRevert() public {
        bytes32 h0 = keccak256("origin_coord");
        bytes32 h1 = keccak256("forged_coord");
        uint256 fAlice = _onboard(alice, 0, h0);

        // 1a. Zero-distance initiateMove attempting to change coordHash MUST revert InvalidMoveProof
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IFleetState.InvalidMoveProof.selector, fAlice));
        fsm.initiateMove(fAlice, 0, h1, 0, 0, 0, "");

        // 1b. Mint outer planet at (1200, 800, 0) (different sector from 0)
        vm.prank(deployer);
        uint256 deedId = planetDeeds.mintDeed(bob, 1, 50_000, 3);
        vm.startPrank(bob);
        (uint256 outerPlanetId,) = planets.mintPlanetWithDeed(deedId, 25000, 800, 0);
        docking.setPublicPlanet(outerPlanetId, true);
        vm.stopPrank();

        (,,, uint32 outerSector,) = planets.planetCoord(outerPlanetId);
        assertTrue(outerSector != 0);

        // Fleet at spawnSectorId attempting to dock at outerPlanetId MUST revert FleetNotAtPlanetSector
        uint32 spawnSec = pioneerShip.spawnSectorId();
        bytes32 outerHash = planets.planetCoordHash(outerPlanetId);
        bytes32 spHash0 = pioneerShip.spawnCoordHash();
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDockingHarvestLib.FleetNotAtPlanetCoord.selector, fAlice, outerPlanetId, spHash0, outerHash
            )
        );
        docking.dockAtPlanet(fAlice, outerPlanetId, 2, 10e18);

        // 1c. Mint planet with locked coordHash -> fleet with different coordHash in same sector MUST revert FleetNotAtPlanetCoord
        bytes32 lockedPlanetHash = keccak256("secret_planet_coord");
        vm.prank(deployer);
        uint256 hashedPlanetId = planets.mintPlanetWithCoordHash(bob, 1, 1, 50_000, 2, 0, lockedPlanetHash);
        vm.prank(bob);
        docking.setPublicPlanet(hashedPlanetId, true);

        bytes32 spawnHash = pioneerShip.spawnCoordHash();
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                PlanetDockingHarvestLib.FleetNotAtPlanetCoord.selector, fAlice, hashedPlanetId, spawnHash, lockedPlanetHash
            )
        );
        docking.dockAtPlanet(fAlice, hashedPlanetId, 2, 10e18);

        // 1d. Move fleet legitimately to outerSector, dock, then attempt forged remote recall delta (1,0,0 instead of 1200,800,0)
        vm.startPrank(deployer);
        fuel.mint(alice, 10_000e18);
        tokens.mint(alice, 10001, 10_000e18);
        tokens.mint(alice, 10002, 10_000e18);
        vm.stopPrank();

        vm.startPrank(alice);
        vm.mockCall(address(fsm.moveVerifier()), abi.encodeWithSignature("verify(bytes,bytes32[])"), abi.encode(true));
        (uint64 arr,) = fsm.initiateMove(fAlice, outerSector, outerHash, 1, 0, 0, hex"01");
        vm.clearMockedCalls();
        vm.warp(uint256(arr) + 1);
        fsm.completeMove(fAlice);
        docking.dockAtPlanet(fAlice, outerPlanetId, 2, 10e18);

        vm.expectRevert(
            abi.encodeWithSelector(PlanetDockingHarvestLib.RemoteRecallCoordMismatch.selector, outerPlanetId, uint256(1))
        );
        docking.initiateRemoteRecall(fAlice, 1, 1, 0, 0);
        vm.stopPrank();
    }

    /// @notice S-22 #2: Empty fleet (0 ships) cannot start outer docked harvest or claim from MainPlanetPool.
    function test_S22_2_EmptyFleetZeroShipsCannotHarvestOrClaim() public {
        vm.startPrank(deployer);
        fuel.mint(alice, 1_000e18);
        uint256 deedId = planetDeeds.mintDeed(bob, 1, 50_000, 2);
        vm.stopPrank();

        vm.startPrank(bob);
        (uint256 outerPlanetId,) = planets.mintPlanetWithDeed(deedId, 200, 0, 0);
        docking.setPublicPlanet(outerPlanetId, true);
        vm.stopPrank();

        (,,, uint32 outerSector,) = planets.planetCoord(outerPlanetId);

        // Alice creates an empty fleet (0 ships, no pioneer hull) directly at outerSector
        vm.startPrank(alice);
        fuel.approve(address(fsm), type(uint256).max);
        vm.stopPrank();
        bytes32 outerHash2 = planets.planetCoordHash(outerPlanetId);
        vm.prank(address(pioneerShip));
        uint256 emptyFleet = fsm.createFleet(alice, outerSector, outerHash2);
        vm.startPrank(alice);
        docking.dockAtPlanet(emptyFleet, outerPlanetId, 2, 10e18);

        // Attempting to startDockedHarvest with 0 ships MUST revert EmptyFleet
        vm.expectRevert(abi.encodeWithSelector(PlanetDockingHarvestLib.EmptyFleet.selector, emptyFleet));
        docking.startDockedHarvest(emptyFleet);
        vm.stopPrank();

        // MainPlanetPool: non-pioneer empty fleet cannot startMining / claim
        vm.startPrank(alice);
        uint256 emptyMainFleet = fsm.createFleetForSelf(pioneerShip.spawnSectorId(), planets.planetCoordHash(1));
        docking.dockAtPlanet(emptyMainFleet, 1, 2, 10e18);
        vm.expectRevert();
        mainPool.startMining(emptyMainFleet);
        vm.stopPrank();
    }

    /// @notice S-22 #3: Free/bound facilities credit boundBalance only, maxScale clamped to 3, linear rate blocks 12,960/day minting.
    function test_S22_3_FreeAndBoundFacilityOutputGoesToBoundAndMaxScaleCapped() public {
        // 3a. PlanetNFT clamps maxScale > 3 down to MAX_PLANET_SCALE (3)
        vm.prank(deployer);
        uint256 planetId = planets.mintPlanet(alice, 1, 1, 500_000, 10);
        (,,, uint8 storedScale) = planets.planetData(planetId);
        assertEq(storedScale, planets.MAX_PLANET_SCALE());
        assertEq(storedScale, 3);

        uint8 extSil = facilityRegistry.EXT_SILICON();
        vm.startPrank(alice);
        infra.setInfraLevel(planetId, 3);
        // Free EXT_SILICON Lv.3 -> linear rate = 10 * 3 = 30/hr (720/day, strictly << 12,960/day)
        uint256 freeInst = facilityRegistry.buildExtractor(planetId, extSil, 3);
        vm.stopPrank();

        assertTrue(facilityRegistry.isExtractorBound(freeInst));
        assertEq(facilityRegistry.getExtractorInstance(freeInst).ratePerHour, 30);

        vm.warp(block.timestamp + 24 hours);
        assertEq(facilityRegistry.computedPendingOutput(freeInst), 720);

        // Pay claim maintenance fee and claim -> 100% credited to boundBalance, 0 tradable minted
        (uint256 silFee, uint256 fuelFee) = facilityRegistry.computeClaimMaintenanceFee(720);
        vm.startPrank(deployer);
        tokens.mint(alice, 1, silFee);
        fuel.mint(alice, fuelFee);
        vm.stopPrank();

        vm.prank(alice);
        uint256 claimed = facilityRegistry.claimExtractorOutput(freeInst);

        assertEq(claimed, 720);
        assertEq(tokens.balanceOf(alice, 1), 0, "Free extractor must NOT mint tradable Silicon");
        assertEq(ledger.getBoundBalance(alice, 1), 720, "Free extractor must credit boundBalance");

        // 3b. Paid EXT_CRYSTAL built with bound FUEL -> also marked bound and outputs to boundBalance only
        vm.startPrank(deployer);
        uint256 cryPlanetId = planets.mintPlanet(bob, 1, 2, 500_000, 3);
        ledger.creditBound(bob, 0, 50e18); // bound FUEL
        tokens.mint(bob, 1, 100);
        fuel.mint(bob, 100e18);
        vm.stopPrank();

        uint8 extCry = facilityRegistry.EXT_CRYSTAL();
        vm.startPrank(bob);
        infra.setInfraLevel(cryPlanetId, 2);
        uint256 boundCryInst = facilityRegistry.buildExtractor(cryPlanetId, extCry, 1);
        vm.stopPrank();

        assertTrue(facilityRegistry.isExtractorBound(boundCryInst));
        vm.warp(block.timestamp + 3 hours);

        vm.prank(bob);
        uint256 cryClaimed = facilityRegistry.claimExtractorOutput(boundCryInst);
        assertGt(cryClaimed, 0);
        assertEq(tokens.balanceOf(bob, 2), 0, "Bound-funded extractor must NOT mint tradable Crystal");
        assertEq(ledger.getBoundBalance(bob, 2), cryClaimed, "Bound-funded extractor must credit boundBalance");
    }

    /// @notice S-22 #4: MainPlanetPool 14-day newbie orbit no-claim -> Day 15 claim MUST route 100% to boundBalance (0 tradable).
    function test_S22_4_MainPoolCrossNewbieOrbitDelayedClaimForcesBound() public {
        uint256 fAlice = _onboard(alice, 0, keccak256("newbie_washer"));

        vm.startPrank(alice);
        docking.dockAtPlanet(fAlice, 1, 24, 10e18);
        mainPool.startMining(fAlice);
        vm.stopPrank();

        // Verify Alice is inside newbie orbit on Day 0
        assertTrue(mainPool.isInNewbieOrbit(alice));
        uint256 tradableBefore = fuel.balanceOf(alice);
        uint256 boundBefore = ledger.getBoundBalance(alice, 0);
        assertEq(tradableBefore, 0);

        // Skip claiming for entire 14-day newbie orbit, warp to Day 15 (past newbieOrbitDuration)
        vm.warp(block.timestamp + 15 days);

        // Claim on Day 15 -> window spanned newbie orbit (lastClaimAt < newbieOrbitEnd), MUST force 100% bound
        vm.prank(alice);
        (uint256 claimedFuel,,) = mainPool.claimTriSplitReward();
        assertGt(claimedFuel, 800e18, "Day 15 claim should exceed 800 FUEL graduation threshold");
        assertFalse(mainPool.isInNewbieOrbit(alice), "Alice has now graduated past 14d AND 800 FUEL");

        uint256 tradableAfterDay15 = fuel.balanceOf(alice);
        uint256 boundAfterDay15 = ledger.getBoundBalance(alice, 0);

        assertEq(tradableAfterDay15, tradableBefore, "Cross-newbie-orbit delayed claim must grant 0 tradable FUEL");
        assertEq(boundAfterDay15, boundBefore + claimedFuel, "Cross-newbie-orbit delayed claim credits 100% bound FUEL with zero rolling fee deduction");

        // S-28b: graduation detaches virtual berth; re-dock into a physical berth for post-graduation tradable claim
        assertEq(fsm.getFleetInfo(fAlice).dockedPlanetId, 0, "Virtual berth detached on graduation");
        vm.prank(alice);
        docking.dockAtPlanet(fAlice, 1, 48, 10e18);
        // Now post-graduation: warp 1 more day (Day 16) -> lastClaimAt >= newbieOrbitEnd -> tradable FUEL works normally
        vm.warp(block.timestamp + 1 days);
        vm.prank(alice);
        (uint256 postGradFuel,,) = mainPool.claimTriSplitReward();
        assertGt(postGradFuel, 0);
        assertEq(fuel.balanceOf(alice) - tradableAfterDay15, postGradFuel, "Post-graduation claim credits tradable FUEL");
    }
}
