// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;
import {Test, console} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";

contract Lane1BoundExitsTest is Test {
    DeployAether deploy; address deployer;
    address alice = address(0xA11CE); address bob = address(0xB0B); address carol = address(0xCA501);
    uint256 bpId; uint256 fBob;
    function setUp() public {
        deploy = new DeployAether(); deploy.run(address(0x9001));
        deployer = deploy.ledger().owner();
        vm.startPrank(deployer);
        bpId = deploy.planets().mintPlanetWithCoordHash(alice, 1, deploy.fsm().spawnSectorId(), 1, 100_000, 3, keccak256("lane1_bound"));
        deploy.planets().markBoundPlanet(bpId);
        fBob = deploy.fsm().createFleet(bob, deploy.fsm().spawnSectorId(), keccak256("lane1_bound"));
        deploy.roster().appendShipUnit(fBob, 101, CombatMath.ShipUnit({shipClass: IFleetState.ShipClass.Civilian, hp: 50, maxHp: 100, attack: 5, shield: 2}));
        vm.stopPrank();
        vm.startPrank(alice);
        deploy.infra().setPlanetCoordsPublic(bpId, true);
        deploy.infra().setPlanetTaxBps(bpId, 1_000);
        deploy.infra().setInfraLevel(bpId, 2);
        vm.mockCall(address(deploy.facilityRegistry()), abi.encodeWithSignature("activeCommCount(uint256)", bpId), abi.encode(uint8(2)));
        vm.mockCall(address(deploy.shipRepair().repairBayProvider()), abi.encodeWithSignature("getRepairBayLevel(uint256)", bpId), abi.encode(uint8(1)));
        vm.stopPrank();
        vm.startPrank(bob); deploy.docking().dockAtPlanet(fBob, bpId, 100, 0); vm.stopPrank();
    }
    function _snap() internal view returns (uint256 trad, uint256 bound) {
        return (deploy.fuel().balanceOf(alice), deploy.ledger().getBoundBalance(alice, 0));
    }
    function test_Lane1_FiveExits() public {
        // 5) owner priority yield
        vm.startPrank(bob); deploy.docking().startDockedHarvest(fBob); vm.stopPrank();
        vm.warp(block.timestamp + 10 hours);
        uint256 tradResB = deploy.tokens().balanceOf(alice, 1);
        uint256 boundResB = deploy.ledger().getBoundBalance(alice, 1);
        vm.startPrank(alice); uint256 prio = deploy.docking().claimOwnerPriorityYield(bpId); vm.stopPrank();
        console.log("EXIT5 prio", prio); console.log("EXIT5 tradDelta", deploy.tokens().balanceOf(alice,1)-tradResB); console.log("EXIT5 boundDelta", deploy.ledger().getBoundBalance(alice,1)-boundResB);
        assertGt(prio, 0); assertEq(deploy.tokens().balanceOf(alice,1), tradResB);
        assertEq(deploy.ledger().getBoundBalance(alice,1)-boundResB, prio);
        vm.startPrank(bob); deploy.docking().stopDockedHarvest(fBob); vm.stopPrank();

        // 1) Orderbook planet tax 30%
        vm.startPrank(deployer); deploy.tokens().mint(bob, 1, 100); vm.stopPrank();
        deal(address(deploy.fuel()), bob, 100e18); deal(address(deploy.fuel()), carol, 1000e18);
        vm.startPrank(bob);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        deploy.fuel().approve(address(deploy.market()), type(uint256).max);
        uint256 oid = deploy.market().placeOrder(bpId, 1, 10, 10e18, uint64(block.number + 100));
        vm.stopPrank();
        (uint256 t0, uint256 b0) = _snap();
        vm.startPrank(carol); deploy.fuel().approve(address(deploy.market()), type(uint256).max);
        deploy.market().fillOrder(oid, 10, 1_500); vm.stopPrank();
        (uint256 t1, uint256 b1) = _snap();
        console.log("EXIT1 tradDelta", t1-t0); console.log("EXIT1 boundDelta", b1-b0);
        assertEq(t1, t0); assertGt(b1, b0);

        // 2a) repair bay fee (hp50->100)
        deal(address(deploy.fuel()), bob, deploy.fuel().balanceOf(bob) + 1000e18);
        vm.startPrank(deployer); deploy.tokens().mint(bob, 1, 1000); vm.stopPrank();
        vm.startPrank(bob);
        deploy.fuel().approve(address(deploy.shipRepair()), type(uint256).max);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        vm.stopPrank();
        (t0, b0) = _snap();
        vm.startPrank(bob); deploy.shipRepair().repairShip(fBob, 0); vm.stopPrank();
        (t1, b1) = _snap();
        console.log("EXIT2a tradDelta", t1-t0); console.log("EXIT2a boundDelta", b1-b0);
        assertEq(t1, t0); assertGt(b1, b0);

        // 2b) refuel tax + principal to depositor
        vm.startPrank(carol); deploy.fuel().approve(address(deploy.shipRepair()), type(uint256).max);
        deploy.shipRepair().depositStationFuel(bpId, 200e18); vm.stopPrank();
        uint256 carolB = deploy.fuel().balanceOf(carol);
        (t0, b0) = _snap();
        vm.startPrank(bob); deploy.shipRepair().refuelAtStation(fBob, 100e18); vm.stopPrank();
        (t1, b1) = _snap();
        console.log("EXIT2b tradDelta", t1-t0); console.log("EXIT2b boundDelta", b1-b0); console.log("EXIT2b depositorDelta", deploy.fuel().balanceOf(carol)-carolB);
        assertEq(t1, t0); assertEq(b1-b0, 5e18); assertEq(deploy.fuel().balanceOf(carol)-carolB, 100e18);

        // 3) dismantle tax mint
        (t0, b0) = _snap();
        vm.startPrank(bob); deploy.shipyard().dismantleShip(fBob, 0); vm.stopPrank();
        (t1, b1) = _snap();
        console.log("EXIT3 tradDelta", t1-t0); console.log("EXIT3 boundDelta", b1-b0);
        assertEq(t1, t0); assertGt(b1, b0);

        // 4) tow beacon share
        ShipModuleManager smm = deploy.shipModuleManager();
        vm.startPrank(deployer);
        smm.setPlanetCoord(bpId, 10, 0, 0, deploy.fsm().spawnSectorId(), keccak256("lane1_bound"));
        uint256 fCar = deploy.fsm().createFleet(carol, deploy.fsm().spawnSectorId(), deploy.coordHasher().hashCoord(0,0,0,bytes32(0)));
        deploy.tokens().mint(carol, 4, 100);
        deploy.fsm().setDockedPlanet(fCar, 1);
        vm.stopPrank();
        deal(address(deploy.fuel()), carol, deploy.fuel().balanceOf(carol) + 500e18);
        vm.startPrank(carol);
        deploy.fuel().approve(address(deploy.ledger()), type(uint256).max);
        deploy.fuel().approve(address(smm), type(uint256).max);
        smm.installModule(fCar, smm.MODULE_TOW()); smm.refillTowModule(fCar);
        vm.stopPrank();
        vm.startPrank(deployer); deploy.fsm().setDockedPlanet(fCar, 0); vm.stopPrank();
        (t0, b0) = _snap();
        vm.startPrank(carol);
        smm.activateEmergencyTow(fCar, 0, 0, 0, bytes32(0), bpId);
        uint256 share = smm.payTowBalance(fCar);
        vm.stopPrank();
        (t1, b1) = _snap();
        console.log("EXIT4 share", share); console.log("EXIT4 tradDelta", t1-t0); console.log("EXIT4 boundDelta", b1-b0);
        assertGt(share, 0); assertEq(t1, t0); assertEq(b1-b0, share);
    }
}
