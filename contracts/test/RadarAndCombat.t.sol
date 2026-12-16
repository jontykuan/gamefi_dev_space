// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {GravityWaveRadar} from "../src/combat/GravityWaveRadar.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";

contract RadarAndCombatTest is Test {
    LocalBlockhashBeacon public beacon;
    FleetStateMachine public fsm;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    GravityWaveRadar public radar;
    SnapshotCombat public combat;

    address public alice = address(0xA11CE);
    address public bob = address(0xB0B);
    address public pool = address(0x9001);

    function setUp() public {
        vm.warp(1700000000);
        beacon = new LocalBlockhashBeacon();
        fsm = new FleetStateMachine();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        radar = new GravityWaveRadar(address(beacon), address(fsm), address(ledger), address(fuel), pool);
        combat = new SnapshotCombat(address(fsm), address(ledger), address(fuel));

        fsm.setAuthorizedModule(address(radar), true);
        fsm.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(combat), true);

        fuel.mint(alice, 10_000e18);
        fuel.mint(bob, 10_000e18);
    }

    // T-301: 6th radar scan reverts; SignalLost recovers via delayed safety proof without revealing coords
    function test_T301_RadarSixthPingRevertsAndSignalLostRecovery() public {
        uint256 bobFleet = fsm.createFleet(bob, 1, keccak256("bob-secret"));
        fsm.transitionState(bobFleet, IFleetState.FleetState.Stealth);
        radar.registerStealth(1, bobFleet);

        vm.startPrank(alice);
        fuel.approve(address(radar), 10_000e18);
        uint64 r = beacon.currentRound();
        for (uint256 i = 0; i < 5; ++i) {
            (uint256 pingId,) = radar.initiatePing(1, r, "");
            if (i < 4) {
                // Warp past 5m response window and mark SignalLost on 1st? No, keep Stealth for 5 pings by warping 0 and responding?
                // If Bob responds, he gets 8h immunity. So test 5 pings across 5 stealth fleets or check 6th ping revert!
                pingId;
            }
        }
        // 6th ping in same 10-min window reverts!
        vm.expectRevert(abi.encodeWithSelector(GravityWaveRadar.SectorRadarCooldown.selector, uint32(1)));
        radar.initiatePing(1, r, "");
        vm.stopPrank();

        // Timeout ping #1 -> SignalLost -> recover without revealing coordinates
        vm.warp(block.timestamp + 6 minutes);
        radar.markSignalLost(1);
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.SignalLost));

        vm.startPrank(bob);
        fuel.approve(address(radar), 100e18);
        radar.recoverFromSignalLost(bobFleet, keccak256("delayed-safety-zk-proof"));
        vm.stopPrank();
        assertEq(uint256(fsm.getFleetState(bobFleet)), uint256(IFleetState.FleetState.Stealth));
    }

    // T-302: Post-reveal junk deposits do not affect snapshot loot pool; defender can self-unlock after 2 blocks
    function test_T302_SnapshotCombatLootPoolAndSelfUnlock() public {
        uint256 attId = fsm.createFleet(alice, 1, keccak256("att"));
        uint256 defId = fsm.createFleet(bob, 1, keccak256("def"));

        ledger.creditFleetCargo(defId, 1, 1000);

        uint8[] memory order = new uint8[](1);
        order[0] = 0;
        bytes32 salt = keccak256("order-salt");
        bytes32 commit = keccak256(abi.encodePacked(order, salt));

        vm.prank(alice);
        uint256 battleId = combat.initiateCombatLock(attId, defId, commit);
        assertTrue(ledger.isLootLocked(defId));

        CombatMath.ShipUnit[] memory attUnits = new CombatMath.ShipUnit[](1);
        attUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 50, 0);
        CombatMath.ShipUnit[] memory defUnits = new CombatMath.ShipUnit[](1);
        defUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Disruptor, 20, 100, 10, 0);

        combat.revealOrder(battleId, order, salt, attUnits, defUnits);

        // Post-reveal junk resource deposit into defender cargo does NOT enter snapshot loot pool
        ledger.creditFleetCargo(defId, 99, 5000);

        // Advance 2 blocks; defender (Bob) himself calls claimLoot to settle & unlock
        vm.roll(block.number + 2);
        vm.prank(bob);
        combat.claimLoot(battleId);

        assertFalse(ledger.isLootLocked(defId));
        assertEq(ledger.getFleetCargo(attId, 1), 1000); // 100% HP surviving -> 1000 looted
        assertEq(ledger.getFleetCargo(attId, 99), 0);   // Post-reveal junk untouched
        assertEq(ledger.getFleetCargo(defId, 99), 5000);
    }
}
