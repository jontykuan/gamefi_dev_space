// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;
import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetDockingBerthLib} from "../src/libraries/PlanetDockingBerthLib.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";

contract NonTrivialVerifierLane4S34 {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}

contract Lane4S34DebtPrepaidTest is Test {
    DeployAether internal deploy;
    PlanetNFT internal planetsC;
    PlanetInfra internal infraC;
    FuelToken internal fuelC;
    FleetStateMachine internal fsmC;
    CargoLedger internal ledgerC;
    address internal deployer;
    address internal alice = makeAddr("l4_alice");
    address internal bob = makeAddr("l4_bob");
    address internal carol = makeAddr("l4_carol");
    address internal keeper = makeAddr("l4_keeper");

    function setUp() public {
        vm.warp(1_700_000_000);
        NonTrivialVerifierLane4S34 v = new NonTrivialVerifierLane4S34();
        deploy = new DeployAether();
        deploy.runWithVerifier(address(0x9001), address(v));
        deployer = deploy.fsm().owner();
        planetsC = deploy.planets(); infraC = deploy.infra(); fuelC = deploy.fuel(); fsmC = deploy.fsm(); ledgerC = deploy.ledger();
        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 100_000e18);
        deploy.fuel().mint(bob, 100_000e18);
        deploy.fuel().mint(carol, 100_000e18);
        vm.stopPrank();
    }

    function _mintOuter(address owner, int32 x, uint256 salt, uint256 fee)
        internal returns (uint256 pid, uint32 sectorId, bytes32 coordHash)
    {
        coordHash = deploy.coordHasher().hashCoord(x, 0, 0, bytes32(salt));
        sectorId = deploy.fsm().computeSectorId(x, 0, 0);
        vm.prank(address(deploy.exploration()));
        pid = planetsC.mintPlanetWithCoordHash(owner, 1, sectorId, 1, 50_000, 3, coordHash);
        vm.startPrank(owner);
        deploy.infra().setPlanetCoordsPublic(pid, true);
        deploy.infra().setPlanetDockingFeePerHour(pid, fee);
        vm.stopPrank();
    }

    function _spawnMove(address player, int32 x, uint32 sectorId, bytes32 coordHash) internal returns (uint256 fid) {
        FleetStateMachine fsm = deploy.fsm();
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fid) = deploy.pioneerShip().mintPioneerShip(fsm.spawnSectorId(), fsm.spawnCoordHash());
        deploy.fuel().approve(address(deploy.docking()), type(uint256).max);
        fsm.initiateMove(fid, sectorId, coordHash, uint64(uint32(x)), 0, 0, hex"01");
        vm.stopPrank();
        vm.warp(block.timestamp + 2 hours);
        vm.prank(player);
        fsm.completeMove(fid);
    }

    function _spawnMain(address player) internal returns (uint256 fid) {
        FleetStateMachine fsm = deploy.fsm();
        vm.startPrank(player);
        deploy.pioneerShip().claimStarterPack();
        (, fid) = deploy.pioneerShip().mintPioneerShip(fsm.spawnSectorId(), fsm.spawnCoordHash());
        deploy.fuel().approve(address(deploy.docking()), type(uint256).max);
        vm.stopPrank();
    }

    // 1a. Zero/dust/self: extend anchored, BUT undock+instant redock resets dockedAt (no outer cooldown)
    function test_L4_ZeroDustSelf_UndockRedockResetsCap() public {
        PlanetDocking docking = deploy.docking();
        (uint256 zeroPid, uint32 secZ, bytes32 hashZ) = _mintOuter(bob, 5, 501, 0);
        uint256 fA = _spawnMove(alice, 5, secZ, hashZ);
        vm.prank(alice); docking.dockAtPlanet(fA, zeroPid, 168, 0, 0);
        vm.warp(block.timestamp + 167 hours);
        vm.prank(alice); vm.expectRevert(); docking.extendDocking(fA, 2, 0);
        // undock + same-block redock another 168h, repeatable forever at 0 cost
        vm.startPrank(alice);
        docking.undock(fA);
        docking.dockAtPlanet(fA, zeroPid, 168, 0, 0);
        vm.stopPrank();
        assertEq(docking.getDockingStatus(fA).paidUntilTimestamp, uint64(block.timestamp + 168 hours));

        // self-dock same reset
        (uint256 ownPid, uint32 secO, bytes32 hashO) = _mintOuter(bob, 7, 701, 10e18);
        uint256 fB = _spawnMove(bob, 7, secO, hashO);
        vm.prank(bob); docking.dockAtPlanet(fB, ownPid, 168, type(uint256).max, 0);
        vm.warp(block.timestamp + 167 hours);
        vm.startPrank(bob);
        docking.undock(fB);
        docking.dockAtPlanet(fB, ownPid, 168, type(uint256).max, 0);
        vm.stopPrank();
        assertEq(docking.getDockingStatus(fB).paidUntilTimestamp, uint64(block.timestamp + 168 hours));
    }

    // 1b. Fee boundary: exactly 1e15/hr is NOT capped -> 8760h (365d) for 8.76 FUEL; 1e15-1 capped
    function test_L4_FeeBoundary1e15() public {
        PlanetDocking docking = deploy.docking();
        (uint256 pid, uint32 sec, bytes32 h) = _mintOuter(bob, 8, 801, 1e15);
        uint256 fA = _spawnMove(alice, 8, sec, h);
        uint256 before = deploy.fuel().balanceOf(alice);
        vm.prank(alice); docking.dockAtPlanet(fA, pid, 8760, 1e15, 0);
        assertEq(before - deploy.fuel().balanceOf(alice), 8760 * 1e15); // 8.76e18
        vm.prank(alice); docking.extendDocking(fA, 8760, 1e15); // another year, still uncapped
        assertGt(docking.getDockingStatus(fA).paidUntilTimestamp, uint64(block.timestamp + 700 days));

        (uint256 pid2, uint32 sec2, bytes32 h2) = _mintOuter(bob, 9, 901, 1e15 - 1);
        uint256 fC = _spawnMove(carol, 9, sec2, h2);
        vm.prank(carol); vm.expectRevert(); docking.dockAtPlanet(fC, pid2, 169, 1e15, 0);
    }

    // 1c. Expired zero berth cannot resurrect via extend; fee-drop after high-fee dock still anchored
    function test_L4_ExpiredExtendAndFeeDrop() public {
        PlanetDocking docking = deploy.docking();
        (uint256 pid, uint32 sec, bytes32 h) = _mintOuter(bob, 10, 1001, 0);
        uint256 fA = _spawnMove(alice, 10, sec, h);
        vm.prank(alice); docking.dockAtPlanet(fA, pid, 24, 0, 0);
        vm.warp(block.timestamp + 200 hours); // long expired, not evicted
        vm.prank(alice); vm.expectRevert(); docking.extendDocking(fA, 1, 0);

        (uint256 pid2, uint32 sec2, bytes32 h2) = _mintOuter(bob, 11, 1101, 10e18);
        uint256 fC = _spawnMove(carol, 11, sec2, h2);
        vm.prank(carol); docking.dockAtPlanet(fC, pid2, 24, 10e18, 0);
        vm.prank(bob); infraC.setPlanetDockingFeePerHour(pid2, 0); // owner drops to zero
        vm.warp(block.timestamp + 12 hours);
        vm.prank(carol); vm.expectRevert(); docking.extendDocking(fC, 200, 0); // dockedAt+224h > 168
        vm.prank(carol); docking.extendDocking(fC, 144, 0); // exactly dockedAt+168h, free
    }

    // 2a. Abandon mid-prepaid: unearned refunded to abandoner, earned to owner, berth freed, no debt
    function test_L4_AbandonPrepaidRefund() public {
        PlanetDocking docking = deploy.docking();
        (uint256 pid, uint32 sec, bytes32 h) = _mintOuter(bob, 12, 1201, 10e18);
        uint256 fA = _spawnMove(alice, 12, sec, h);
        vm.prank(alice); docking.dockAtPlanet(fA, pid, 24, 10e18, 0);
        vm.warp(block.timestamp + 6 hours);
        uint256 aBefore = deploy.fuel().balanceOf(alice);
        uint256 bBefore = deploy.fuel().balanceOf(bob);
        vm.prank(alice); fsmC.abandonFleet(fA);
        assertEq(deploy.fuel().balanceOf(alice) - aBefore, 180e18, "18h unearned refunded on abandon");
        assertEq(deploy.fuel().balanceOf(bob) - bBefore, 60e18, "6h earned to owner");
        assertEq(docking.getDockedFleets(pid).length, 0);
        (,, uint256 pending,,) = docking.getRollingDockInfo(fA);
        assertEq(pending, 0);
    }

    // 2b. Graduated virtual berth rolling overtime: collect what is available, remainder wiped
    function test_L4_GraduatedVirtualArrearsWiped() public {
        PlanetDocking docking = deploy.docking();
        uint256 fA = _spawnMain(alice);
        vm.prank(alice); docking.dockAtPlanet(fA, 1, 24, 0, 0);
        // drain tradable so collectable << due (bound starter may still be collected)
        uint256 bal = deploy.fuel().balanceOf(alice);
        vm.prank(alice); fuelC.transfer(keeper, bal);
        vm.warp(block.timestamp + 15 days);
        (,, uint256 pendingBefore,,) = docking.getRollingDockInfo(fA);
        emit log_named_uint("rolling pending before detach", pendingBefore);
        emit log_named_uint("alice bound fuel", deploy.ledger().getBoundBalance(alice, 0));
        vm.prank(keeper);
        bool detached = docking.detachGraduatedVirtualBerth(fA);
        assertTrue(detached);
        (,, uint256 pendingAfter,,) = docking.getRollingDockInfo(fA);
        assertEq(pendingAfter, 0, "arrears wiped after detach");
        emit log_named_uint("alice bound fuel after", deploy.ledger().getBoundBalance(alice, 0));
    }

    // 3. Evict: paidUntil future + idle>7d protected; exact paidUntil protected; +1s evictable
    function test_L4_EvictPaidUntilProtection() public {
        PlanetDocking docking = deploy.docking();
        (uint256 pid, uint32 sec, bytes32 h) = _mintOuter(bob, 13, 1301, 1e18);
        uint256 fA = _spawnMove(alice, 13, sec, h);
        vm.prank(alice); docking.dockAtPlanet(fA, pid, 240, 1e18, 0); // 10 days paid
        vm.warp(block.timestamp + 8 days); // idle 8d > 7d, still paid
        vm.prank(keeper); vm.expectRevert(); docking.evictExpiredFleet(pid, fA);
        vm.warp(block.timestamp + 2 days); // exactly paidUntil
        vm.prank(keeper); vm.expectRevert(); docking.evictExpiredFleet(pid, fA);
        vm.warp(block.timestamp + 1);
        vm.prank(keeper); docking.evictExpiredFleet(pid, fA);
        assertEq(deploy.fsm().getFleetInfo(fA).dockedPlanetId, 0);
    }

    // 3b. Graduated virtual: keeper evict imposes 6h main redock cooldown; detach does not
    function test_L4_GraduatedEvictCooldownGrief() public {
        PlanetDocking docking = deploy.docking();
        uint256 fA = _spawnMain(alice);
        vm.prank(alice); docking.dockAtPlanet(fA, 1, 24, 0, 0);
        uint256 fC = _spawnMain(carol);
        vm.prank(carol); docking.dockAtPlanet(fC, 1, 24, 0, 0);
        vm.warp(block.timestamp + 15 days);
        vm.prank(keeper); docking.evictExpiredFleet(1, fA); // evict path
        vm.prank(keeper); docking.detachGraduatedVirtualBerth(fC); // detach path
        // carol can redock main immediately (fee 0 default), alice blocked by cooldown
        vm.prank(carol); docking.dockAtPlanet(fC, 1, 24, type(uint256).max, 0);
        vm.prank(alice); vm.expectRevert(); docking.dockAtPlanet(fA, 1, 24, type(uint256).max, 0);
    }

    // 4+5. Main: over-cap extend atomic (payer AND owner AND escrow unchanged); expired extend blocked;
    //      graduated prepaid conservation incl bound-first payment
    struct Snap { uint256 aF; uint256 aB; uint256 oF; uint256 oB; }
    function _snap(address a, address o) internal view returns (Snap memory s) {
        s.aF = deploy.fuel().balanceOf(a);
        s.aB = deploy.ledger().getBoundBalance(a, 0);
        s.oF = deploy.fuel().balanceOf(o);
        s.oB = deploy.ledger().getBoundBalance(o, 0);
    }
    function test_L4_MainOverCapAtomicAndConservation() public {
        PlanetDocking docking = deploy.docking();
        address mainOwner = deploy.planets().ownerOf(1);
        vm.prank(mainOwner);
        infraC.setPlanetDockingFeePerHour(1, 2e18);
        uint256 fA = _spawnMain(alice);
        vm.prank(alice); docking.dockAtPlanet(fA, 1, 24, 0, 0);
        vm.warp(block.timestamp + 15 days);
        vm.prank(alice); assertTrue(docking.detachGraduatedVirtualBerth(fA));
        // restore bound balance (detach drained starter bound via rolling settle) to test bound-first prepaid
        vm.prank(deployer); ledgerC.setAuthorizedModule(address(this), true);
        ledgerC.creditBound(alice, 0, 100e18);
        Snap memory s0 = _snap(alice, mainOwner);
        vm.prank(alice); docking.dockAtPlanet(fA, 1, 120, type(uint256).max, 0);
        Snap memory s1 = _snap(alice, mainOwner);
        emit log_named_uint("main dock boundPaid", s0.aB - s1.aB);
        emit log_named_uint("main dock fuelPaid", s0.aF - s1.aF);
        assertEq((s0.aB - s1.aB) + (s0.aF - s1.aF), 240e18);
        vm.warp(block.timestamp + 30 hours);
        Snap memory s2 = _snap(alice, mainOwner);
        uint256 escSum = _escSum(docking, fA);
        vm.prank(alice); vm.expectRevert(PlanetDocking.InvalidDockingDuration.selector);
        docking.extendDocking(fA, 72, type(uint256).max);
        Snap memory s3 = _snap(alice, mainOwner);
        assertEq(s3.aF, s2.aF); assertEq(s3.aB, s2.aB);
        assertEq(s3.oF, s2.oF, "earned not settled on failed extend");
        assertEq(s3.oB, s2.oB);
        assertEq(_escSum(docking, fA), escSum);
        vm.prank(alice); docking.undock(fA);
        Snap memory s4 = _snap(alice, mainOwner);
        emit log_named_uint("alice refund nominal", (s4.aF - s3.aF) + (s4.aB - s3.aB));
        emit log_named_uint("mainOwner earned nominal", (s4.oF - s3.oF) + (s4.oB - s3.oB));
        assertEq((s4.aF - s3.aF) + (s4.aB - s3.aB), 180e18);
        assertEq((s4.oF - s3.oF) + (s4.oB - s3.oB), 60e18);
        assertEq(_escSum(docking, fA), 0);
        // main paidUntil protection + expired extend cannot resurrect
        vm.warp(block.timestamp + 6 hours + 1); // redock cooldown over
        vm.prank(alice); docking.dockAtPlanet(fA, 1, 24, type(uint256).max, 0);
        vm.prank(keeper); vm.expectRevert(); docking.evictExpiredFleet(1, fA);
        vm.warp(block.timestamp + 24 hours + 1);
        // expired short dock CAN extend while within dockedAt+7d main cap
        vm.prank(alice); docking.extendDocking(fA, 1, type(uint256).max);
        vm.warp(block.timestamp + 7 days);
        vm.prank(alice); vm.expectRevert(PlanetDocking.InvalidDockingDuration.selector);
        docking.extendDocking(fA, 1, type(uint256).max);
        vm.prank(keeper); docking.evictExpiredFleet(1, fA);
        assertEq(deploy.fsm().getFleetInfo(fA).dockedPlanetId, 0);
    }

    // 5b. Multi-segment fee-change conservation + wei rounding
    function test_L4_MultiSegmentConservation() public {
        PlanetDocking docking = deploy.docking();
        (uint256 pid, uint32 sec, bytes32 h) = _mintOuter(bob, 14, 1401, 5e18);
        uint256 fA = _spawnMove(alice, 14, sec, h);
        uint256 a0 = deploy.fuel().balanceOf(alice);
        uint256 b0 = deploy.fuel().balanceOf(bob);
        vm.prank(alice); docking.dockAtPlanet(fA, pid, 24, 5e18, 0); // 120
        vm.warp(block.timestamp + 12 hours);
        vm.prank(bob); infraC.setPlanetDockingFeePerHour(pid, 10e18);
        vm.prank(alice); docking.extendDocking(fA, 24, 10e18); // +240, settles 60 earned
        vm.warp(block.timestamp + 24 hours); // t=36h from dock
        vm.prank(alice); docking.undock(fA);
        uint256 aliceNet = a0 - deploy.fuel().balanceOf(alice);
        uint256 bobNet = deploy.fuel().balanceOf(bob) - b0;
        emit log_named_uint("alice net paid", aliceNet);
        emit log_named_uint("bob net earned", bobNet);
        assertEq(aliceNet, bobNet, "conservation: payer net == owner earned");
        assertEq(bobNet, 240e18); // 60 + 60 + 120

        // wei rounding: 3 wei/hr, undock after 20min -> earned 1, refund 2
        (uint256 pid2, uint32 sec2, bytes32 h2) = _mintOuter(bob, 15, 1501, 3);
        uint256 fC = _spawnMove(carol, 15, sec2, h2);
        uint256 c0 = deploy.fuel().balanceOf(carol);
        uint256 b1 = deploy.fuel().balanceOf(bob);
        vm.prank(carol); docking.dockAtPlanet(fC, pid2, 1, 3, 0);
        vm.warp(block.timestamp + 20 minutes);
        vm.prank(carol); docking.undock(fC);
        assertEq(c0 - deploy.fuel().balanceOf(carol), 1);
        assertEq(deploy.fuel().balanceOf(bob) - b1, 1);
    }

    function _escSum(PlanetDocking docking, uint256 fid) internal view returns (uint256) {
        (uint256 f, uint256 b,,,,,) = docking.prepaidEscrows(fid);
        return f + b;
    }
}
