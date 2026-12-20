// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";

contract S19BoundLoopAndRecoveryTest is Test {
    DeployAether deploy;
    address rewardPool = address(0x9001);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        vm.warp(1692803367 + 998 * 3);
        deploy = new DeployAether();
        deploy.run(rewardPool);
    }

    /// @notice (a) Pure bound resources build 2nd ship; ship is marked bound-built (cannot list/transfer; dismantle refunds strictly to bound ledger).
    function test_S19a_PureBoundBuildSecondShip_NonTransferableAndDismantleToBound() public {
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.docking().dockAtPlanet(fId, 1, 1, 1e18);
        vm.stopPrank();

        // Credit pure bound resources (0 tradable FUEL or ERC-1155 tokens)
        vm.startPrank(deploy.ledger().owner());
        deploy.ledger().creditBound(alice, 0, 200e18); // bound FUEL
        deploy.ledger().creditBound(alice, 1, 100);    // bound Silicon
        deploy.ledger().creditBound(alice, 4, 50);     // bound HexSteel
        deploy.ledger().creditBound(alice, 2, 30);     // bound Crystal
        vm.stopPrank();

        assertEq(deploy.fuel().balanceOf(alice), 0);
        assertEq(deploy.tokens().balanceOf(alice, 1), 0);

        // Build Assault T1 (101) purely from bound balances
        vm.startPrank(alice);
        (uint256 newLen,) = deploy.shipyard().buildShip(fId, 101);
        assertEq(newLen, 2, "Pioneer + Assault T1");
        assertTrue(deploy.roster().isShipBound(fId, 1), "2nd ship must be marked bound-built");

        // Anti-sybil: bound-built ship CANNOT be listed on ship market
        Shipyard sy = deploy.shipyard();
        vm.expectRevert(abi.encodeWithSelector(Shipyard.FirstPurchaseShipNonTransferable.selector, fId, 1));
        sy.listShipForSale(fId, 1, 50e18);

        // Dismantle bound-built ship -> refunds go strictly to bound ledger, 0 tradable minted
        uint256 boundFuelBefore = deploy.ledger().getBoundBalance(alice, 0);
        uint256 boundSilBefore = deploy.ledger().getBoundBalance(alice, 1);
        (uint256 playerFuel, uint256 ownerTaxFuel) = deploy.shipyard().dismantleShip(fId, 1);
        vm.stopPrank();

        assertGt(playerFuel, 0);
        assertEq(ownerTaxFuel, 0, "No tradable owner tax minted from bound-built dismantle");
        assertEq(deploy.fuel().balanceOf(alice), 0, "Zero tradable FUEL minted from bound-built dismantle");
        assertEq(deploy.tokens().balanceOf(alice, 1), 0, "Zero tradable Silicon minted");
        assertEq(deploy.ledger().getBoundBalance(alice, 0), boundFuelBefore + playerFuel);
        assertGt(deploy.ledger().getBoundBalance(alice, 1), boundSilBefore);
    }

    /// @notice (b) DerelictSalvage.markDerelict releases planet berth cleanly & releaseDerelictBerth is idempotent.
    function test_S19b_MarkDerelict_ReleasesBerthIdempotently() public {
        // S-27b Berth Option A: test physical berth release with newbie virtual orbit disabled
        address mpOwner = deploy.mainPool().owner();
        vm.startPrank(mpOwner);
        deploy.mainPool().setNewbieOrbitEnabled(false);
        vm.stopPrank();
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.docking().dockAtPlanet(fId, 1, 1, 1e18);
        vm.stopPrank();

        assertEq(deploy.docking().getDockedFleets(1).length, 1);

        // Warp past derelict idle threshold
        vm.warp(vm.getBlockTimestamp() + deploy.gameConfig().derelictIdleSeconds() + 1);

        // Permissionless markDerelict by Bob
        vm.prank(bob);
        deploy.derelictSalvage().markDerelict(fId);

        assertEq(uint8(deploy.fsm().getFleetInfo(fId).state), uint8(IFleetState.FleetState.Derelict));
        assertEq(deploy.fsm().getFleetInfo(fId).dockedPlanetId, 0);
        assertEq(deploy.docking().getDockedFleets(1).length, 0, "markDerelict must release berth");

        // Idempotent cleanup call succeeds without revert
        deploy.docking().releaseDerelictBerth(fId);
        assertEq(deploy.docking().getDockedFleets(1).length, 0);
    }

    /// @notice (c) After abandoning all fleets & calling abandonAndResetAccount, player can re-mint Pioneer Ship (no permanent bricking) without farming 100 FUEL.
    function test_S19c_AbandonAndReset_RestoresOnboardingWithoutBricking() public {
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 f1) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        deploy.docking().dockAtPlanet(f1, 1, 1, 1e18);

        // Spend all remaining bound FUEL via exploration (55 FUEL) + manual drain to simulate wiped-out player
        vm.stopPrank();
        uint256 remBound = deploy.ledger().getBoundBalance(alice, 0);
        address syAddr = address(deploy.shipyard());
        address ledAddr = address(deploy.ledger());
        vm.prank(syAddr);
        (bool drained,) = ledAddr.call(abi.encodeWithSignature("consumeAssetBoundFirst(address,uint16,uint256)", alice, uint16(0), remBound));
        require(drained);
        assertEq(deploy.ledger().getBoundBalance(alice, 0), 0);

        // Abandon fleet & reset account
        vm.startPrank(alice);
        deploy.fsm().abandonFleet(f1);
        deploy.mainPool().abandonAndResetAccount();

        // Onboarding reset: old Pioneer NFT cleared & bound FUEL topped up strictly to mint cost (20 FUEL)
        assertEq(deploy.pioneerShip().pioneerTokenOf(alice), 0);
        assertEq(deploy.pioneerShip().pioneerFleetOf(alice), 0);
        assertEq(deploy.ledger().getBoundBalance(alice, 0), deploy.pioneerShip().effectivePioneerMintCost());

        // Cannot re-claim 100 FUEL starter pack (anti-sybil)
        address psAddr = address(deploy.pioneerShip());
        vm.expectRevert();
        (bool ok,) = psAddr.call(abi.encodeWithSignature("claimStarterPack()"));
        ok;

        // CAN mint a fresh Pioneer Ship & resume playing!
        (uint256 t2, uint256 f2) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();

        assertGt(t2, 0);
        assertGt(f2, f1);
        assertEq(deploy.fsm().getActiveFleetCount(alice), 1);
    }

    /// @notice (d) Exploration.commits returns exact 7-tuple (explorer, fleetId, zoneId, sectorId, targetRound, coordHash, finalized).
    function test_S19d_ExplorationCommitsStructLayoutMatchesFrontendAndKeeper() public {
        bytes32 ch = deploy.coordHasher().hashCoord(300, 400, 0, bytes32(uint256(12345)));
        uint32 sec = deploy.planets().computeSectorId(300, 400, 0);

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        vm.stopPrank();
        uint256 fId;
        {
            FleetStateMachine fsmRef = deploy.fsm();
            vm.prank(fsmRef.owner());
            fId = fsmRef.createFleet(alice, sec, ch);
        }
        bytes32 chunkId;
        uint32 zoneId;
        {
            Exploration expRef = deploy.exploration();
            vm.prank(alice);
            (chunkId, zoneId) = expRef.exploreChunk(fId, ch);
        }

        (
            address explorer,
            uint256 cFleetId,
            uint32 cZoneId,
            uint32 cSectorId,
            uint64 cTargetRound,
            ,
            ,
            bytes32 cCoordHash,
            bool cFinalized
        ) = deploy.exploration().commits(chunkId);

        assertEq(explorer, alice);
        assertEq(cFleetId, fId);
        assertEq(cZoneId, zoneId);
        assertEq(cSectorId, sec);
        assertEq(cTargetRound, 1000);
        assertEq(cCoordHash, ch);
        assertFalse(cFinalized);
    }
}
