// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {ShipRepair} from "../src/core/ShipRepair.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {IMoveVerifier} from "../src/interfaces/IMoveVerifier.sol";

contract StrictRejectVerifier is IMoveVerifier {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return false;
    }
}

contract S27b_BerthOptionA_BoundRouting_FirstMoveTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA501);

    function setUp() public {
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.ledger().owner();
    }

    function _onboard(address user) internal returns (uint256 fId) {
        vm.startPrank(user);
        deploy.pioneerShip().claimStarterPack();
        (, fId) = deploy.pioneerShip().mintPioneerShip(0, bytes32(0));
        vm.stopPrank();
    }

    /// @notice S-27b #1: Newbies use virtual docking (0 of 40 physical berths) and can still dock & claim when all 40 physical berths are full.
    function test_S27b_BerthOptionA_NewbieVirtualAndFull40Cap() public {
        PlanetDocking docking = deploy.docking();
        MainPlanetPool pool = deploy.mainPool();
        PlanetInfra infra = deploy.infra();

        // Main planet paid docking fee floor forbids 0 or 1 wei/hr
        vm.startPrank(deploy.planets().ownerOf(1));
        vm.expectRevert(abi.encodeWithSelector(PlanetInfra.MainPlanetDockingFeeTooLow.selector, uint256(0), uint256(1e17)));
        infra.setPlanetDockingFeePerHour(1, 0);
        vm.expectRevert(abi.encodeWithSelector(PlanetInfra.MainPlanetDockingFeeTooLow.selector, uint256(1), uint256(1e17)));
        infra.setPlanetDockingFeePerHour(1, 1);
        infra.setPlanetDockingFeePerHour(1, 1e17);
        vm.stopPrank();

        // Fill all 40 physical berths on planet 1 with graduated fleets
        uint256 cap = docking.berthCapForPlanet(1);
        assertEq(cap, 40, "Main planet physical berth cap is 40");

        uint256[] memory gradFleets = new uint256[](cap);
        for (uint256 i = 0; i < cap; ++i) {
            address p = address(uint160(0x10000 + i));
            uint256 fId = _onboard(p);
            gradFleets[i] = fId;
            vm.startPrank(p); pool.startMining(fId); vm.stopPrank();
        }
        // Warp past 14d newbie orbit so all 40 are graduated
        vm.warp(block.timestamp + pool.newbieOrbitDuration() + 1);

        for (uint256 i = 0; i < cap; ++i) {
            address p = address(uint160(0x10000 + i));
            vm.prank(address(deploy.mainPool())); deal(address(deploy.fuel()), p, deploy.fuel().balanceOf(p) + 10e18);
            vm.startPrank(p);
            deploy.fuel().approve(address(docking), type(uint256).max);
            docking.dockAtPlanet(gradFleets[i], 1, 24, 1e18);
            vm.stopPrank();
        }
        assertEq(docking.getDockedFleets(1).length, 40, "All 40 physical berths full");

        // Fresh newbie Alice can STILL dock virtually at planet 1 (even with 40/40 physical berths occupied!) and claim MainPool
        uint256 fAlice = _onboard(alice);
        vm.startPrank(alice);
        docking.dockAtPlanet(fAlice, 1, 1, 0);
        assertEq(docking.getDockedFleets(1).length, 40, "Newbie virtual dock must NOT consume physical berths");
        assertTrue(docking.isDockedAt(fAlice, 1), "Newbie fleet reports docked at planet 1");
        pool.startMining(fAlice);
        vm.warp(block.timestamp + 2 hours);
        uint256 claimed = pool.claimMainPoolReward();
        assertGt(claimed, 0, "Newbie can claim MainPool while 40 physical berths are full");
        vm.stopPrank();
    }

    /// @notice S-27b #2: Undock-frozen newbie reward stays in `accruedBound` and NEVER washes into tradable after graduation.
    function test_S27b_AccruedBoundNeverWashesToTradableAfterGraduation() public {
        PlanetDocking docking = deploy.docking();
        MainPlanetPool pool = deploy.mainPool();

        uint256 fAlice = _onboard(alice);
        vm.startPrank(alice);
        docking.dockAtPlanet(fAlice, 1, 1, 0);
        pool.startMining(fAlice);
        vm.warp(block.timestamp + 6 hours);

        // Undock during newbie orbit -> freezes reward into accruedBound
        docking.undock(fAlice);
        uint256 frozenBound = pool.accruedBound(alice);
        assertGt(frozenBound, 0, "Frozen newbie reward stored in accruedBound");
        assertEq(pool.accruedTradable(alice), 0, "accruedTradable must be 0");

        // Warp past 14d newbie orbit and settle hover fuel before redocking
        vm.stopPrank();
        vm.prank(address(deploy.mainPool())); deal(address(deploy.fuel()), alice, deploy.fuel().balanceOf(alice) + 50_000e18);
        vm.startPrank(alice);
        deploy.fuel().approve(address(deploy.fsm()), type(uint256).max);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        deploy.fuel().approve(address(docking), type(uint256).max);
        vm.warp(block.timestamp + pool.newbieOrbitDuration() + 10);
        deploy.fsm().settleHoverFuel(fAlice);
        assertFalse(pool.isInNewbieOrbit(alice), "Alice graduated");
        uint256 tradBefore = deploy.fuel().balanceOf(alice);
        uint256 boundBefore = deploy.ledger().getBoundBalance(alice, 0);

        docking.dockAtPlanet(fAlice, 1, 1, 1e18);
        pool.claimMainPoolReward();
        vm.stopPrank();

        assertEq(deploy.fuel().balanceOf(alice), tradBefore, "Frozen newbie reward must NOT wash into tradable FUEL");
        assertGt(deploy.ledger().getBoundBalance(alice, 0), boundBefore, "Frozen newbie reward credited to bound ledger");
    }

    /// @notice S-27b #3: Four contracts route `isBoundPlanet` owner revenue strictly to `creditBound`, and station reserve principal goes to depositor.
    function test_S27b_FourContractsBoundPlanetRoutingAndStationDepositor() public {
        // Create a bound planet owned by Alice
        vm.startPrank(deployer);
        uint256 bpId = deploy.planets().mintPlanetWithCoordHash(
            alice, 1, deploy.fsm().spawnSectorId(), 1, 50_000, 3, keccak256("s27b_bound_planet")
        );
        deploy.planets().markBoundPlanet(bpId);
        vm.stopPrank();

        vm.startPrank(alice);
        deploy.infra().setPlanetCoordsPublic(bpId, true);
        deploy.infra().setPlanetTaxBps(bpId, 1_000); // 10%
        deploy.infra().setInfraLevel(bpId, 2);
        vm.mockCall(address(deploy.facilityRegistry()), abi.encodeWithSignature("activeCommCount(uint256)", bpId), abi.encode(uint8(2)));
        vm.mockCall(address(deploy.shipRepair().repairBayProvider()), abi.encodeWithSignature("getRepairBayLevel(uint256)", bpId), abi.encode(uint8(1)));
        vm.stopPrank();

        // Create & dock fBob at bpId first so Bob has cargo/trade quota on bpId
        vm.startPrank(deployer); uint256 fBob = deploy.fsm().createFleet(bob, deploy.fsm().spawnSectorId(), keccak256("s27b_bound_planet")); vm.stopPrank();
        vm.startPrank(bob); deploy.docking().dockAtPlanet(fBob, bpId, 1, 0); vm.stopPrank();
        // 1) OrderbookMarket: planet tax on bound planet -> creditBound
        vm.startPrank(deployer); deploy.tokens().mint(bob, 1, 100); vm.stopPrank();
        deal(address(deploy.fuel()), bob, deploy.fuel().balanceOf(bob) + 100e18);
        deal(address(deploy.fuel()), carol, deploy.fuel().balanceOf(carol) + 1_000e18);
        vm.startPrank(bob);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        deploy.fuel().approve(address(deploy.market()), type(uint256).max);
        uint256 oid = deploy.market().placeOrder(bpId, 1, 10, 10e18, uint64(block.number + 100));
        vm.stopPrank();

        uint256 aliceTradBefore = deploy.fuel().balanceOf(alice);
        uint256 aliceBoundBefore = deploy.ledger().getBoundBalance(alice, 0);
        vm.startPrank(carol);
        deploy.fuel().approve(address(deploy.market()), type(uint256).max);
        deploy.market().fillOrder(oid, 10, 1_500);
        vm.stopPrank();

        assertEq(deploy.fuel().balanceOf(alice), aliceTradBefore, "Orderbook bound-planet tax must NOT pay tradable FUEL");
        assertGt(deploy.ledger().getBoundBalance(alice, 0), aliceBoundBefore, "Orderbook bound-planet tax credited to bound");

        // 2) ShipRepair: station fuel reserve principal goes to depositor (Carol), tax goes to bound planet owner (Alice) as bound FUEL
        vm.prank(address(deploy.mainPool())); deal(address(deploy.fuel()), carol, deploy.fuel().balanceOf(carol) + 500e18);
        vm.startPrank(carol);
        deploy.fuel().approve(address(deploy.shipRepair()), type(uint256).max);
        deploy.shipRepair().depositStationFuel(bpId, 200e18);
        vm.stopPrank();

        // fBob already docked at bpId above

        uint256 carolBefore = deploy.fuel().balanceOf(carol);
        aliceTradBefore = deploy.fuel().balanceOf(alice);
        aliceBoundBefore = deploy.ledger().getBoundBalance(alice, 0);

        vm.prank(address(deploy.mainPool())); deal(address(deploy.fuel()), bob, deploy.fuel().balanceOf(bob) + 200e18);
        vm.startPrank(bob);
        deploy.fuel().approve(address(deploy.shipRepair()), type(uint256).max);
        deploy.shipRepair().refuelAtStation(fBob, 100e18);
        vm.stopPrank();

        assertEq(deploy.fuel().balanceOf(carol) - carolBefore, 100e18, "Refuel principal paid to depositor Carol");
        assertEq(deploy.fuel().balanceOf(alice), aliceTradBefore, "Bound-planet refuel tax must NOT pay tradable FUEL");
        assertEq(deploy.ledger().getBoundBalance(alice, 0) - aliceBoundBefore, 5e18, "Bound-planet 5% refuel tax credited to bound");

        // 3) Shipyard: dismantle ownerTaxFuel on bound planet -> creditBound
        vm.startPrank(deployer); deploy.roster().appendShipUnit(fBob, 101, CombatMath.ShipUnit({shipClass: IFleetState.ShipClass.Civilian, hp: 100, maxHp: 100, attack: 5, shield: 2})); vm.stopPrank();
        aliceTradBefore = deploy.fuel().balanceOf(alice);
        aliceBoundBefore = deploy.ledger().getBoundBalance(alice, 0);
        vm.startPrank(bob); deploy.shipyard().dismantleShip(fBob, 0); vm.stopPrank();
        assertEq(deploy.fuel().balanceOf(alice), aliceTradBefore, "Bound-planet dismantle tax must NOT mint tradable FUEL");
        assertGt(deploy.ledger().getBoundBalance(alice, 0), aliceBoundBefore, "Bound-planet dismantle tax credited to bound");

        // 4) ShipModuleManager: tow beacon share on bound planet -> creditBound
        ShipModuleManager smm = deploy.shipModuleManager();
        vm.startPrank(deployer);
        smm.setPlanetCoord(bpId, 10, 0, 0, deploy.fsm().spawnSectorId(), keccak256("s27b_bound_planet"));
        bytes32 carHash = deploy.coordHasher().hashCoord(0, 0, 0, bytes32(0));
        uint256 fCar = deploy.fsm().createFleet(carol, deploy.fsm().spawnSectorId(), carHash);
        deploy.tokens().mint(carol, 4, 100);
        vm.stopPrank();
        deal(address(deploy.fuel()), carol, deploy.fuel().balanceOf(carol) + 500e18);
        vm.startPrank(carol);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        deploy.fuel().approve(address(smm), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(deployer); deploy.fsm().setDockedPlanet(fCar, 1); vm.stopPrank();
        vm.startPrank(carol);
        smm.installModule(fCar, smm.MODULE_TOW());
        smm.refillTowModule(fCar);
        vm.stopPrank();
        vm.startPrank(deployer); deploy.fsm().setDockedPlanet(fCar, 0); vm.stopPrank();
        vm.startPrank(carol);
        // Activate emergency tow toward bound planet bpId using mock-friendly distance
        smm.activateEmergencyTow(fCar, 0, 0, 0, bytes32(0), bpId);
        aliceTradBefore = deploy.fuel().balanceOf(alice);
        aliceBoundBefore = deploy.ledger().getBoundBalance(alice, 0);
        uint256 sharePaid = smm.payTowBalance(fCar);
        vm.stopPrank();

        assertGt(sharePaid, 0, "Beacon share computed");
        assertEq(deploy.fuel().balanceOf(alice), aliceTradBefore, "Bound-planet beacon share must NOT pay tradable FUEL");
        assertEq(deploy.ledger().getBoundBalance(alice, 0) - aliceBoundBefore, sharePaid, "Bound-planet beacon share credited to bound");
    }

    /// @notice S-27b #4: Freshly spawned fleet at `spawnCoordHash` can execute first move without origin Poseidon preimage proof.
    function test_S27b_FirstMoveSpawnCoordHashExemption() public {
        FleetStateMachine fsm = deploy.fsm();
        StrictRejectVerifier strictVerifier = new StrictRejectVerifier();
        vm.startPrank(deployer); fsm.setMoveVerifier(address(strictVerifier)); vm.stopPrank();

        uint256 fAlice = _onboard(alice);
        assertEq(fsm.getFleetInfo(fAlice).coordHash, fsm.spawnCoordHash(), "Fleet starts at spawnCoordHash");

        // Give Alice fuel & direction tokens for dx=1 move
        vm.prank(address(deploy.mainPool())); deal(address(deploy.fuel()), alice, deploy.fuel().balanceOf(alice) + 10e18);
        vm.startPrank(deployer); deploy.tokens().mint(alice, 10_001, 10e18); vm.stopPrank();
        vm.startPrank(alice);
        deploy.fuel().approve(address(fsm), type(uint256).max);

        // First move from spawnCoordHash succeeds even with empty zkProof
        bytes32 dest1 = keccak256("first_move_dest_1");
        (uint64 arrival,) = fsm.initiateMove(fAlice, fsm.spawnSectorId(), dest1, 1, 0, 0, "");
        vm.warp(arrival + 1);
        fsm.completeMove(fAlice);
        assertEq(fsm.getFleetInfo(fAlice).coordHash, dest1, "First move updated coordHash");

        // Second move (now NOT at spawnCoordHash) strictly enforces moveVerifier and reverts with empty proof
        bytes32 dest2 = keccak256("second_move_dest_2");
        uint32 spawnSec = fsm.spawnSectorId();
        vm.expectRevert(abi.encodeWithSelector(IFleetState.InvalidMoveProof.selector, fAlice));
        fsm.initiateMove(fAlice, spawnSec, dest2, 1, 0, 0, "");
        vm.stopPrank();
    }
}
