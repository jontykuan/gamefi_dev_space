// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "../interfaces/IFleetState.sol";
import {IFleetRoster} from "../interfaces/IFleetRoster.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {FuelToken} from "../core/FuelToken.sol";

/// @title SnapshotCombat
/// @notice Two-phase snapshot & LootLocked combat contract (T-302).
///         - Locks both attacker & defender rosters in IFleetRoster at initiateCombatLock (no mid-battle mutation)
///         - Supports unequal fleet sizes (min(attLen, defLen) paired duels; unopposed attacker ships survive intact)
contract SnapshotCombat {
    uint64 public constant REVEAL_WINDOW_BLOCKS = 100;
    uint64 public constant CLAIM_DELAY_BLOCKS = 2;
    uint64 public constant CLAIM_DEADLINE_BLOCKS = 200;

    IFleetState public immutable fleetState;
    IFleetRoster public immutable fleetRoster;
    ICargoLedger public immutable cargoLedger;
    FuelToken public immutable fuel;

    struct Battle {
        uint256 attackerFleetId;
        uint256 defenderFleetId;
        address attacker;
        address defender;
        bytes32 orderCommitment;
        uint64 lockBlock;
        uint64 revealBlock;
        uint256 lootRatioBps;
        uint16[] snapResourceIds;
        uint256[] snapAmounts;
        bool revealed;
        bool settled;
    }

    uint256 public nextBattleId = 1;
    mapping(uint256 => Battle) public battles;

    error InvalidOrderPermutation();
    error RevealWindowClosed();
    error ClaimTooEarly();
    error ClaimWindowExpired();
    error AlreadyRevealedOrSettled();
    error UnauthorizedBattleCaller();
    error FleetInTransitImmune(uint256 fleetId);

    event BattleLocked(uint256 indexed battleId, uint256 indexed attackerFleetId, uint256 indexed defenderFleetId);
    event BattleRevealed(uint256 indexed battleId, uint256 lootRatioBps, uint256 snapshotSlots);
    event LootClaimed(uint256 indexed battleId, address indexed claimer);
    event CargoUnlockedOnTimeout(uint256 indexed battleId);

    constructor(address _fleetState, address _fleetRoster, address _cargoLedger, address _fuel) {
        fleetState = IFleetState(_fleetState);
        fleetRoster = IFleetRoster(_fleetRoster);
        cargoLedger = ICargoLedger(_cargoLedger);
        fuel = FuelToken(_fuel);
    }

    function initiateCombatLock(
        uint256 attackerFleetId,
        uint256 defenderFleetId,
        bytes32 orderCommitment
    ) external returns (uint256 battleId) {
        IFleetState.FleetInfo memory att = fleetState.getFleetInfo(attackerFleetId);
        IFleetState.FleetInfo memory def = fleetState.getFleetInfo(defenderFleetId);
        if (att.owner != msg.sender) revert UnauthorizedBattleCaller();
        if (att.state == IFleetState.FleetState.InTransit) revert FleetInTransitImmune(attackerFleetId);
        if (def.state == IFleetState.FleetState.InTransit) revert FleetInTransitImmune(defenderFleetId);

        // Ensure both fleets have valid non-empty rosters and freeze them for combat duration
        fleetRoster.getFleetRoster(attackerFleetId);
        fleetRoster.getFleetRoster(defenderFleetId);
        fleetRoster.setCombatLock(attackerFleetId, true);
        fleetRoster.setCombatLock(defenderFleetId, true);

        fleetState.transitionState(attackerFleetId, IFleetState.FleetState.CombatLocked);
        fleetState.transitionState(defenderFleetId, IFleetState.FleetState.CombatLocked);
        cargoLedger.setLootLocked(defenderFleetId, true);

        battleId = nextBattleId++;
        Battle storage b = battles[battleId];
        b.attackerFleetId = attackerFleetId;
        b.defenderFleetId = defenderFleetId;
        b.attacker = att.owner;
        b.defender = def.owner;
        b.orderCommitment = orderCommitment;
        b.lockBlock = uint64(block.number);

        emit BattleLocked(battleId, attackerFleetId, defenderFleetId);
    }

    /// @notice 100-block revealOrder supporting unequal fleet sizes (attLen != defLen).
    function revealOrder(
        uint256 battleId,
        uint8[] calldata orderIndices,
        bytes32 salt
    ) external {
        Battle storage b = battles[battleId];
        if (b.revealed || b.settled) revert AlreadyRevealedOrSettled();
        if (block.number > b.lockBlock + REVEAL_WINDOW_BLOCKS) revert RevealWindowClosed();
        if (keccak256(abi.encodePacked(orderIndices, salt)) != b.orderCommitment) {
            revert InvalidOrderPermutation();
        }

        CombatMath.ShipUnit[] memory attackers = fleetRoster.getFleetRoster(b.attackerFleetId);
        CombatMath.ShipUnit[] memory defenders = fleetRoster.getFleetRoster(b.defenderFleetId);

        uint256 attLen = attackers.length;
        uint256 defLen = defenders.length;
        if (attLen == 0 || defLen == 0 || orderIndices.length != attLen || attLen > 16) {
            revert InvalidOrderPermutation();
        }

        uint256 mask = 0;
        for (uint256 i = 0; i < attLen; ++i) {
            uint8 idx = orderIndices[i];
            if (idx >= attLen) revert InvalidOrderPermutation();
            uint256 bit = 1 << idx;
            if ((mask & bit) != 0) revert InvalidOrderPermutation();
            mask |= bit;
        }

        fleetState.transitionState(b.attackerFleetId, IFleetState.FleetState.InBattle);
        fleetState.transitionState(b.defenderFleetId, IFleetState.FleetState.InBattle);

        CombatMath.ShipUnit[] memory attRemaining = new CombatMath.ShipUnit[](attLen);
        uint256 pairs = attLen < defLen ? attLen : defLen;
        for (uint256 i = 0; i < pairs; ++i) {
            (CombatMath.ShipUnit memory aOut,) = CombatMath.resolveDuelPair(attackers[orderIndices[i]], defenders[i]);
            attRemaining[i] = aOut;
        }
        // Unopposed extra attacker ships survive intact
        for (uint256 i = pairs; i < attLen; ++i) {
            attRemaining[i] = attackers[orderIndices[i]];
        }

        uint256 xBps = CombatMath.hpWeightedBps(attRemaining);
        b.lootRatioBps = xBps;

        (uint16[] memory rIds, uint256[] memory amts) = cargoLedger.getFleetCargoSnapshot(b.defenderFleetId);
        b.snapResourceIds = rIds;
        b.snapAmounts = amts;
        b.revealBlock = uint64(block.number);
        b.revealed = true;

        emit BattleRevealed(battleId, xBps, rIds.length);
    }

    function claimLoot(uint256 battleId) external {
        Battle storage b = battles[battleId];
        if (!b.revealed || b.settled) revert AlreadyRevealedOrSettled();
        if (block.number < b.revealBlock + CLAIM_DELAY_BLOCKS) revert ClaimTooEarly();
        if (block.number > b.revealBlock + CLAIM_DEADLINE_BLOCKS) revert ClaimWindowExpired();

        b.settled = true;
        for (uint256 i = 0; i < b.snapResourceIds.length; ++i) {
            uint256 lootAmt = (b.snapAmounts[i] * b.lootRatioBps) / CombatMath.BPS_DENOM;
            if (lootAmt > 0) {
                cargoLedger.debitFleetCargoForCombat(b.defenderFleetId, b.snapResourceIds[i], lootAmt);
                cargoLedger.creditFleetCargo(b.attackerFleetId, b.snapResourceIds[i], lootAmt);
            }
        }

        _unlockBattle(b);
        emit LootClaimed(battleId, msg.sender);
    }

    function unlockCargoOnTimeout(uint256 battleId) external {
        Battle storage b = battles[battleId];
        if (b.settled) revert AlreadyRevealedOrSettled();
        if (b.revealed && block.number <= b.revealBlock + CLAIM_DEADLINE_BLOCKS) {
            revert ClaimWindowExpired();
        }
        if (!b.revealed && block.number <= b.lockBlock + REVEAL_WINDOW_BLOCKS) {
            revert RevealWindowClosed();
        }

        b.settled = true;
        _unlockBattle(b);
        emit CargoUnlockedOnTimeout(battleId);
    }

    function _unlockBattle(Battle storage b) internal {
        cargoLedger.setLootLocked(b.defenderFleetId, false);
        fleetRoster.setCombatLock(b.attackerFleetId, false);
        fleetRoster.setCombatLock(b.defenderFleetId, false);
        fleetState.transitionState(b.attackerFleetId, IFleetState.FleetState.IdleExposed);
        fleetState.transitionState(b.defenderFleetId, IFleetState.FleetState.IdleExposed);
    }

    function canEngageCombat(uint256 attackerFleetId, uint256 defenderFleetId) external view returns (bool) {
        IFleetState.FleetState attState = fleetState.getFleetState(attackerFleetId);
        IFleetState.FleetState defState = fleetState.getFleetState(defenderFleetId);
        if (attState == IFleetState.FleetState.InTransit || defState == IFleetState.FleetState.InTransit) {
            return false;
        }
        return fleetState.isTransitionAllowed(attState, IFleetState.FleetState.CombatLocked)
            && fleetState.isTransitionAllowed(defState, IFleetState.FleetState.CombatLocked);
    }
}
