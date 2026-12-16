// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {IFleetRoster} from "../src/interfaces/IFleetRoster.sol";
import {IMoveVerifier} from "../src/interfaces/IMoveVerifier.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {GravityWaveRadar} from "../src/combat/GravityWaveRadar.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";

/// @dev Mock verifier used strictly for contract integration tests; enforces all 10 MoveCircuit public inputs.
contract TenInputTestMoveVerifier is IMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external pure override returns (bool) {
        if (proof.length < 32 || publicInputs.length != 10) return false;
        if (proof[0] == 0xFF) return false;
        // Verify nonce monotonicity & non-zero hashes & non-zero bounds
        uint256 oldNonce = uint256(publicInputs[8]);
        uint256 newNonce = uint256(publicInputs[9]);
        return publicInputs[0] != bytes32(0)
            && publicInputs[1] != bytes32(0)
            && uint256(publicInputs[4]) > uint256(publicInputs[3])
            && newNonce == oldNonce + 1;
    }
}

contract RadarAndCombatTest is Test {
    LocalBlockhashBeacon public beacon;
    FleetStateMachine public fsm;
    FleetRoster public roster;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    TenInputTestMoveVerifier public verifier;
    GravityWaveRadar public radar;
    SnapshotCombat public combat;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public pool = address(0x9001);

    function setUp() public {
        vm.warp(1700000000);
        beacon = new LocalBlockhashBeacon();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        verifier = new TenInputTestMoveVerifier();
        radar = new GravityWaveRadar(address(beacon), address(fsm), address(ledger), address(fuel), pool, address(verifier));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));

        fsm.setAuthorizedModule(address(radar), true);
        fsm.setAuthorizedModule(address(combat), true);
        roster.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(combat), true);

        fuel.mint(alice, 10_000e18);
        fuel.mint(bob, 10_000e18);
    }

    function test_T301_StateAndSectorGuards() public {
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob-secret"));

        // Cannot registerStealth while IdleExposed
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(
                GravityWaveRadar.InvalidFleetStateForAction.selector,
                bobFleet,
                IFleetState.FleetState.IdleExposed,
                IFleetState.FleetState.Stealth
            )
        );
        radar.registerStealth(1, bobFleet);

        // Cannot registerStealth into mismatched sectorId
        fsm.transitionState(bobFleet, IFleetState.FleetState.Stealth);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.SectorMismatch.selector, uint32(1), uint32(99)));
        radar.registerStealth(99, bobFleet);

        // Cannot call recoverFromSignalLost while Stealth
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(
                GravityWaveRadar.InvalidFleetStateForAction.selector,
                bobFleet,
                IFleetState.FleetState.Stealth,
                IFleetState.FleetState.SignalLost
            )
        );
        radar.recoverFromSignalLost(bobFleet, new bytes(64), keccak256("c2"));
    }

    function test_T301_RadarTenPublicInputsAndSignalLostRecovery() public {
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob-secret"));
        fsm.transitionState(bobFleet, IFleetState.FleetState.Stealth);
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);

        vm.startPrank(alice);
        fuel.approve(address(radar), 10_000e18);
        uint64 r = beacon.currentRound();
        for (uint256 i = 0; i < 5; ++i) {
            radar.initiatePing(1, r, "");
        }
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.SectorRadarCooldown.selector, uint32(1)));
        radar.initiatePing(1, r, "");
        vm.stopPrank();

        vm.warp(block.timestamp + 6 minutes);
        radar.markSignalLost(1);
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.SignalLost));

        vm.startPrank(bob);
        fuel.approve(address(radar), 100e18);
        bytes memory validProof = new bytes(64);
        radar.recoverFromSignalLost(bobFleet, validProof, keccak256("new-coord"));
        vm.stopPrank();

        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.Stealth));
        assertEq(fsm.getFleetInfo(bobFleet).moveNonce, 1);
    }

    function test_T302_RosterCombatLockAndUnequalFleetSizes() public {
        uint256 attId = fsm.createFleet(alice, 1, keccak256("att"));
        uint256 defId = fsm.createFleet(bob, 1, keccak256("def"));

        // Fleet owners can register their own rosters
        CombatMath.ShipUnit[] memory attUnits = new CombatMath.ShipUnit[](2);
        attUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 50, 0);
        attUnits[1] = CombatMath.ShipUnit(IFleetState.ShipClass.Shield, 100, 100, 30, 10);
        vm.prank(alice);
        roster.setFleetRoster(attId, attUnits);

        CombatMath.ShipUnit[] memory defUnits = new CombatMath.ShipUnit[](1);
        defUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Disruptor, 20, 100, 10, 0);
        vm.prank(bob);
        roster.setFleetRoster(defId, defUnits);

        ledger.creditFleetCargo(defId, 1, 1000);

        uint8[] memory order = new uint8[](2);
        order[0] = 0;
        order[1] = 1;
        bytes32 salt = keccak256("order-salt");
        bytes32 commit = keccak256(abi.encodePacked(order, salt));

        vm.prank(alice);
        uint256 battleId = combat.initiateCombatLock(attId, defId, commit);

        // Mid-battle roster mutation MUST revert for both attacker & defender!
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IFleetRoster.RosterLockedForCombat.selector, defId));
        roster.setFleetRoster(defId, defUnits);

        // Unequal fleet sizes (2 vs 1) reveal cleanly
        combat.revealOrder(battleId, order, salt);
        ledger.creditFleetCargo(defId, 99, 5000);

        vm.roll(block.number + 2);
        vm.prank(bob);
        combat.claimLoot(battleId);

        assertFalse(roster.isCombatLocked(defId));
        assertFalse(ledger.isLootLocked(defId));
        assertEq(ledger.getFleetCargo(attId, 1), 1000);
        assertEq(ledger.getFleetCargo(attId, 99), 0);
    }
}
