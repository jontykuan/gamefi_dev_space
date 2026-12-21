// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";

contract AlwaysTrueMockVerifierS33a {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

contract NonTrivialMockVerifierS33a {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}

contract S33a_BoundIOU_Governance_NonRetroTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = makeAddr("s33a_alice");
    address internal bob = makeAddr("s33a_bob");

    function setUp() public {
        deploy = new DeployAether();
        vm.warp(1_700_000_000);
        deploy.run(address(0x9001));
        deployer = deploy.fsm().owner();

        NonTrivialMockVerifierS33a verifier = new NonTrivialMockVerifierS33a();
        FleetStateMachine fsmInit = deploy.fsm();
        vm.prank(deployer);
        fsmInit.setMoveVerifier(address(verifier));
    }

    function test_S33a_BoundPlanetVeinExhaustionEvictedIOUZeroTradableAndPreservesTax() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();

        // Mint a bound outer planet owned by bob with a small vein (50 units) so natural exhaustion triggers evictedPending IOU
        bytes32 pHash = deploy.coordHasher().hashCoord(7, 0, 0, bytes32(uint256(77)));
        uint32 pSector = fsm.computeSectorId(7, 0, 0);
        vm.startPrank(address(deploy.exploration()));
        uint256 boundPid = deploy.planets().mintPlanetWithCoordHash(bob, 1, pSector, 1, 50, 3, pHash);
        vm.stopPrank();

        vm.startPrank(deployer);
        deploy.planets().markBoundPlanet(boundPid);
        vm.stopPrank();
        assertTrue(deploy.planets().isBoundPlanet(boundPid), "planet must be bound");

        // Bob sets 10% mining tax (1000 bps) and makes coords public
        vm.startPrank(bob);
        deploy.infra().setPlanetCoordsPublic(boundPid, true);
        docking.scheduleOwnerMiningTaxBps(boundPid, 1000);
        vm.stopPrank();
        vm.warp(block.timestamp + 25 hours);

        // Alice mints pioneer ship, moves to boundPid, docks and starts harvesting
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(
            fsm.computeSectorId(0, 0, 0),
            fsm.spawnCoordHash()
        );
        fsm.initiateMove(fid, pSector, pHash, 7, 0, 0, hex"01");
        vm.stopPrank();

        vm.warp(block.timestamp + 2 hours);
        vm.startPrank(alice);
        fsm.completeMove(fid);
        docking.dockAtPlanet(fid, boundPid, 48, 0, 0);
        docking.startDockedHarvest(fid);
        vm.stopPrank();

        // Warp 24h so pending harvest > vein remaining (50), then undock -> settles & stores excess in evictedPending IOU
        vm.warp(block.timestamp + 5 hours);

        vm.prank(alice);
        docking.undock(fid);

        (uint256 iouAmt, uint16 iouResId) = docking.getEvictedHarvestPending(fid, boundPid);
        assertGt(iouAmt, 0, "natural vein exhaustion must store excess in evictedPending IOU");
        assertEq(iouResId, 1, "evictedPending resourceId must be 1");
        assertEq(deploy.tokens().balanceOf(alice, 1), 0, "player tradable delta must be 0 on bound harvest");
        assertEq(deploy.tokens().balanceOf(bob, 1), 0, "owner tradable delta must be 0 on bound harvest");

        {
            uint256 aliceBoundMid = ledger.boundBalance(alice, 1);
            uint256 bobBoundMid = ledger.boundBalance(bob, 1);
            vm.roll(block.number + 100_000);
            vm.prank(alice);
            docking.claimEvictedHarvestPending(fid, boundPid);

            assertEq(deploy.tokens().balanceOf(alice, 1), 0, "player tradable delta must remain 0 after IOU claim");
            assertEq(deploy.tokens().balanceOf(bob, 1), 0, "owner tradable delta must remain 0 after IOU claim");
            uint256 expectedTax = (iouAmt * 1000 + 9_999) / 10_000;
            assertEq(ledger.boundBalance(bob, 1) - bobBoundMid, expectedTax, "owner bound tax must match locked taxBps");
            assertGt(ledger.boundBalance(alice, 1) - aliceBoundMid, 0, "player bound net must be positive");
            assertLe(ledger.boundBalance(alice, 1) - aliceBoundMid, iouAmt - expectedTax, "player bound net <= IOU minus tax");
        }
    }

    function test_S33a_AllSevenMainPlanetIdSettersRejectZeroAndNonOne() public {
        address p1 = address(deploy.mainPool());
        address p2 = address(deploy.recipeEngine());
        address p3 = address(deploy.shipRepair());
        address p4 = address(deploy.shipyard());
        address p5 = address(deploy.market());
        address p6 = address(deploy.planetMarket());
        address p7 = address(deploy.infra());

        vm.startPrank(deployer);
        address[6] memory singleSetters = [p1, p2, p3, p4, p5, p6];
        for (uint256 i = 0; i < singleSetters.length; i++) {
            (bool ok0,) = singleSetters[i].call(abi.encodeWithSignature("setMainPlanetId(uint256)", 0));
            assertFalse(ok0, "setMainPlanetId(0) must revert");
            (bool ok9,) = singleSetters[i].call(abi.encodeWithSignature("setMainPlanetId(uint256)", 999));
            assertFalse(ok9, "setMainPlanetId(999) must revert");
            (bool ok1,) = singleSetters[i].call(abi.encodeWithSignature("setMainPlanetId(uint256)", 1));
            assertTrue(ok1, "setMainPlanetId(1) must succeed");
        }

        // 7. PlanetInfra.setMainPlanetCommFloor
        (bool i0,) = p7.call(abi.encodeWithSignature("setMainPlanetCommFloor(uint256,uint8)", 0, 2));
        assertFalse(i0, "setMainPlanetCommFloor(0,2) must revert");
        (bool i9,) = p7.call(abi.encodeWithSignature("setMainPlanetCommFloor(uint256,uint8)", 999, 2));
        assertFalse(i9, "setMainPlanetCommFloor(999,2) must revert");
        (bool i1,) = p7.call(abi.encodeWithSignature("setMainPlanetCommFloor(uint256,uint8)", 1, 2));
        assertTrue(i1, "setMainPlanetCommFloor(1,2) must succeed");
        vm.stopPrank();
    }

    function test_S33a_MoveVerifierRejectsZeroEOAAlwaysTrueAndFailsClosedWhenUnset() public {
        FleetStateMachine freshFsm = new FleetStateMachine();
        freshFsm.setFuelToken(address(deploy.fuel()));
        freshFsm.setDirectionTokens(address(deploy.tokens()));
        freshFsm.setAuthorizedModule(address(this), true);

        uint256 fId = freshFsm.createFleet(alice, 1, keccak256("start"));
        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 100e18);
        deploy.tokens().mint(alice, 1, 100);
        deploy.fuel().setMinter(address(freshFsm), true);
        deploy.tokens().setOperator(address(freshFsm), true);
        vm.stopPrank();

        // Unset verifier -> initiateMove fails closed
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSignature("InvalidMoveProof(uint256)", fId));
        freshFsm.initiateMove(fId, 1, keccak256("dest"), 1, 0, 0, hex"01");

        // Zero address rejected
        vm.expectRevert("zero verifier");
        freshFsm.setMoveVerifier(address(0));

        // EOA rejected
        vm.expectRevert("eoa verifier");
        freshFsm.setMoveVerifier(makeAddr("eoaVerifier"));

        // Always-true mock rejected
        AlwaysTrueMockVerifierS33a alwaysTrue = new AlwaysTrueMockVerifierS33a();
        vm.expectRevert("always-true verifier");
        freshFsm.setMoveVerifier(address(alwaysTrue));

        // Non-trivial mock accepted
        NonTrivialMockVerifierS33a nonTrivial = new NonTrivialMockVerifierS33a();
        freshFsm.setMoveVerifier(address(nonTrivial));
        assertEq(address(freshFsm.moveVerifier()), address(nonTrivial));
    }

    function test_S33a_NonRetroactiveHoverDecayAndHardCutoff() public {
        // 1. CargoLedger storage decay non-retroactive
        vm.startPrank(deployer);
        uint256 fleetId = deploy.fsm().createFleet(alice, 2, keccak256("s33a-decay"));
        vm.stopPrank();
        vm.startPrank(deployer);
        deploy.tokens().mint(alice, 1, 400);
        deploy.ledger().setAuthorizedModule(deployer, true);
        deploy.ledger().creditFleetCargo(fleetId, 1, 400);
        deploy.ledger().touchStorageDecayTimestamp(fleetId, 1);
        deploy.ledger().setStorageDecayParams(true, 500); // 5% per day
        vm.stopPrank();

        vm.warp(block.timestamp + 1 days);
        uint256 decayBeforeChange = deploy.ledger().pendingStorageDecay(fleetId, 1);
        assertEq(decayBeforeChange, 20, "1 day at 500 bps/day on 400 should be 20");

        // Crank decay to 500 bps/day -> pre-change pending MUST NOT change!
        vm.startPrank(deployer);
        deploy.ledger().setStorageDecayParams(true, 1000);
        vm.stopPrank();
        assertEq(deploy.ledger().pendingStorageDecay(fleetId, 1), decayBeforeChange, "decay rate hike must not retroactively change pending");

        // 1 more day at 500 bps/day -> +500 = 600 total
        vm.warp(block.timestamp + 1 days);
        assertEq(deploy.ledger().pendingStorageDecay(fleetId, 1), 60, "second day uses new 1000 bps/day rate");

        // 2. FleetStateMachine hover fuel & scale multiplier non-retroactive
        uint256 hoverBeforeChange = deploy.fsm().pendingHoverFuel(fleetId);
        assertGt(hoverBeforeChange, 0, "should have accrued hover fuel");
        vm.startPrank(deployer);
        deploy.fsm().setHoverFuelPerHour(50e18);
        deploy.fsm().setFleetScaleMaintenanceBps(20_000, 30_000);
        vm.stopPrank();
        assertEq(deploy.fsm().pendingHoverFuel(fleetId), hoverBeforeChange, "hover rate & scale change must not retroactively change pending");

        // 3. MainPlanetPool hardAgeCutoff toggle non-retroactive
        vm.startPrank(deployer);
        deploy.mainPool().setHardAgeCutoffEnabled(false);
        vm.stopPrank();

        vm.startPrank(bob);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 bobFleet) = deploy.pioneerShip().mintPioneerShip(
            deploy.fsm().computeSectorId(0, 0, 0),
            deploy.fsm().spawnCoordHash()
        );
        deploy.docking().dockAtPlanet(bobFleet, 1, 24, 0, 0);
        deploy.mainPool().startMining(bobFleet);
        vm.stopPrank();

        // Warp 50 days (past 45-day hard cutoff) while cutoff is disabled
        vm.warp(block.timestamp + 50 days);
        uint256 pendingFuelBefore = deploy.mainPool().pendingMainPoolReward(bob);
        assertGt(pendingFuelBefore, 0, "must have accrued pending before hardCutoff toggle");

        // Enable hardCutoff -> pre-toggle accrued pending MUST NOT be wiped!
        vm.startPrank(deployer);
        deploy.mainPool().setHardAgeCutoffEnabled(true);
        vm.stopPrank();
        uint256 pendingFuelAfter = deploy.mainPool().pendingMainPoolReward(bob);
        assertEq(pendingFuelAfter, pendingFuelBefore, "enabling hardCutoff must not retroactively wipe pre-toggle pending");
    }
}
