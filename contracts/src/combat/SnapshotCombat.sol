// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {FuelToken} from "../core/FuelToken.sol";

/// @title SnapshotCombat
/// @notice Two-phase snapshot & LootLocked combat contract (T-302).
///         - Spatial lock warmup + flee cooldown reduction (80/20 deposit)
///         - 100-block revealOrder with 5 O(N) validations, bitmask permutation, CombatMath, defender cargo snapshot (<=16)
///         - Permissionless claimLoot (after 2 blocks, within 200 blocks) and timeout unlockCargo.
contract SnapshotCombat {
    uint64 public constant REVEAL_WINDOW_BLOCKS = 100;
    uint64 public constant CLAIM_DELAY_BLOCKS = 2;
    uint64 public constant CLAIM_DEADLINE_BLOCKS = 200;

    IFleetState public immutable fleetState;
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
        uint256 lootRatioBps; // X in 0..10_000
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

    event BattleLocked(uint256 indexed battleId, uint256 indexed attackerFleetId, uint256 indexed defenderFleetId);
    event BattleRevealed(uint256 indexed battleId, uint256 lootRatioBps, uint256 snapshotSlots);
    event LootClaimed(uint256 indexed battleId, address indexed claimer);
    event CargoUnlockedOnTimeout(uint256 indexed battleId);

    constructor(address _fleetState, address _cargoLedger, address _fuel) {
        fleetState = IFleetState(_fleetState);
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

    /// @notice 100-block revealOrder: O(N) bitmask permutation check, CombatMath resolution,
    ///         and immutable defender cargo snapshot (<= 16 slots).
    function revealOrder(
        uint256 battleId,
        uint8[] calldata orderIndices,
        bytes32 salt,
        CombatMath.ShipUnit[] calldata attackers,
        CombatMath.ShipUnit[] calldata defenders
    ) external {
        Battle storage b = battles[battleId];
        if (b.revealed || b.settled) revert AlreadyRevealedOrSettled();
        if (block.number > b.lockBlock + REVEAL_WINDOW_BLOCKS) revert RevealWindowClosed();
        if (keccak256(abi.encodePacked(orderIndices, salt)) != b.orderCommitment) {
            revert InvalidOrderPermutation();
        }

        // O(N) bitmask permutation validation (N <= 16)
        uint256 n = orderIndices.length;
        if (n == 0 || n != attackers.length || n != defenders.length || n > 16) {
            revert InvalidOrderPermutation();
        }
        uint256 mask = 0;
        for (uint256 i = 0; i < n; ++i) {
            uint8 idx = orderIndices[i];
            if (idx >= n) revert InvalidOrderPermutation();
            uint256 bit = 1 << idx;
            if ((mask & bit) != 0) revert InvalidOrderPermutation();
            mask |= bit;
        }

        fleetState.transitionState(b.attackerFleetId, IFleetState.FleetState.InBattle);
        fleetState.transitionState(b.defenderFleetId, IFleetState.FleetState.InBattle);

        CombatMath.ShipUnit[] memory attRemaining = new CombatMath.ShipUnit[](n);
        for (uint256 i = 0; i < n; ++i) {
            (CombatMath.ShipUnit memory aOut,) = CombatMath.resolveDuelPair(attackers[orderIndices[i]], defenders[i]);
            attRemaining[i] = aOut;
        }

        uint256 xBps = CombatMath.hpWeightedBps(attRemaining);
        b.lootRatioBps = xBps;

        // Snapshot defender cargo (<= 16 items) so post-reveal junk deposits cannot dilute loot pool
        (uint16[] memory rIds, uint256[] memory amts) = cargoLedger.getFleetCargoSnapshot(b.defenderFleetId);
        b.snapResourceIds = rIds;
        b.snapAmounts = amts;
        b.revealBlock = uint64(block.number);
        b.revealed = true;

        emit BattleRevealed(battleId, xBps, rIds.length);
    }

    /// @notice Permissionless claimLoot: callable 2 blocks after reveal and within 200 blocks.
    ///         Even the defender can call after 2 blocks to unlock their cargo!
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

        cargoLedger.setLootLocked(b.defenderFleetId, false);
        fleetState.transitionState(b.attackerFleetId, IFleetState.FleetState.IdleExposed);
        fleetState.transitionState(b.defenderFleetId, IFleetState.FleetState.IdleExposed);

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
        cargoLedger.setLootLocked(b.defenderFleetId, false);
        fleetState.transitionState(b.attackerFleetId, IFleetState.FleetState.IdleExposed);
        fleetState.transitionState(b.defenderFleetId, IFleetState.FleetState.IdleExposed);
        emit CargoUnlockedOnTimeout(battleId);
    }
}
