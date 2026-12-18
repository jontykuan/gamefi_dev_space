// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IFleetRoster} from "../interfaces/IFleetRoster.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {CombatMath} from "../libraries/CombatMath.sol";
import {FuelToken} from "../core/FuelToken.sol";

interface ICombatRosterExtended {
    function hasCrippledShip(uint256 fleetId) external view returns (bool);
    function writeBackCombatHp(uint256 fleetId, uint256[] calldata newHps) external;
}

interface IFleetStateLockGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
}

interface IOuterMinerStatusReader {
    function harvestSessions(uint256 fleetId)
        external
        view
        returns (uint256 planetId, uint64 startedAt, uint64 lastClaimAt, bool active);
}

/// @title SnapshotCombat
/// @notice Two-phase snapshot & LootLocked combat contract (T-302, S-06).
///         - Reads authentic `FleetRoster` `ShipUnit[]` (hull/HP/Shield/Atk & shipClass 1.4x RPS counter).
///         - Writes back post-battle residual HP & crippled state (HP <= 20%) to both attacker & defender rosters.
///         - Blocks fleets containing any crippled ship (HP <= 20%) or actively dispatched outer-planet miners from engaging.
///         - Strictly excludes account-bound assets (`boundBalance`) from defeated loot snapshots.
contract SnapshotCombat is Ownable {
    uint64 public constant REVEAL_WINDOW_BLOCKS = 100;
    uint64 public constant CLAIM_DELAY_BLOCKS = 2;
    uint64 public constant CLAIM_DEADLINE_BLOCKS = 200;
    uint256 public constant MIN_LOOT_RATIO_BPS = 1_000; // S-09g: 10% floor
    uint256 public constant MAX_LOOT_RATIO_BPS = 5_000; // S-09g: 50% ceiling

    IFleetState public immutable fleetState;
    IFleetRoster public immutable fleetRoster;
    ICargoLedger public immutable cargoLedger;
    FuelToken public immutable fuel;

    IOuterMinerStatusReader public planetDocking;
    /// @notice S-10c: Minimum 1-unit loot floor when defender has >0 stock and lootRatioBps > 0 (toggleable).
    bool public lootMinOneEnabled = true;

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
    error CrippledShipCannotEngage(uint256 fleetId);
    error DispatchedMinerCannotEngage(uint256 fleetId);
    error CombatSectorMismatch(uint32 attackerSectorId, uint32 defenderSectorId);
    error CannotAttackSelf(uint256 fleetId);
    error DefenderImmune(uint256 defenderFleetId, uint64 immuneUntil);

    event BattleLocked(uint256 indexed battleId, uint256 indexed attackerFleetId, uint256 indexed defenderFleetId);
    event BattleRevealed(uint256 indexed battleId, uint256 lootRatioBps, uint256 snapshotSlots);
    event CombatHpWrittenBack(uint256 indexed battleId, uint256 indexed attackerFleetId, uint256 indexed defenderFleetId);
    event LootClaimed(uint256 indexed battleId, address indexed claimer);
    event CargoUnlockedOnTimeout(uint256 indexed battleId);
    event LootMinOneUpdated(bool enabled);

    constructor(address _fleetState, address _fleetRoster, address _cargoLedger, address _fuel) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        fleetRoster = IFleetRoster(_fleetRoster);
        cargoLedger = ICargoLedger(_cargoLedger);
        fuel = FuelToken(_fuel);
    }

    function setPlanetDocking(address _planetDocking) external onlyOwner {
        planetDocking = IOuterMinerStatusReader(_planetDocking);
    }

    function setLootMinOneEnabled(bool enabled) external onlyOwner {
        lootMinOneEnabled = enabled;
        emit LootMinOneUpdated(enabled);
    }

    /// @notice S-10c: Computes loot amount for a single resource stack, applying min(1) floor when enabled.
    function computeLootAmount(uint256 snapAmount, uint256 lootRatioBps) public view returns (uint256) {
        if (snapAmount == 0 || lootRatioBps == 0) return 0;
        uint256 raw = (snapAmount * lootRatioBps) / CombatMath.BPS_DENOM;
        if (lootMinOneEnabled && raw == 0) {
            return 1;
        }
        return raw;
    }

    function initiateCombatLock(
        uint256 attackerFleetId,
        uint256 defenderFleetId,
        bytes32 orderCommitment
    ) external returns (uint256 battleId) {
        IFleetState.FleetInfo memory att = fleetState.getFleetInfo(attackerFleetId);
        IFleetState.FleetInfo memory def = fleetState.getFleetInfo(defenderFleetId);
        if (attackerFleetId == defenderFleetId) revert CannotAttackSelf(attackerFleetId);
        if (att.owner != msg.sender) revert UnauthorizedBattleCaller();
        if (block.timestamp < def.immuneUntil) revert DefenderImmune(defenderFleetId, def.immuneUntil);
        if (att.state == IFleetState.FleetState.InTransit) revert FleetInTransitImmune(attackerFleetId);
        if (def.state == IFleetState.FleetState.InTransit) revert FleetInTransitImmune(defenderFleetId);
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(attackerFleetId);
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(defenderFleetId);
        if (att.sectorId != def.sectorId) {
            revert CombatSectorMismatch(att.sectorId, def.sectorId);
        }

        // S-06: Block actively dispatched outer-planet miners from engaging in combat
        if (_isDispatchedMiner(attackerFleetId)) revert DispatchedMinerCannotEngage(attackerFleetId);

        // Ensure both fleets have valid non-empty rosters and attacker has zero crippled ships (HP <= 20%)
        fleetRoster.getFleetRoster(attackerFleetId);
        fleetRoster.getFleetRoster(defenderFleetId);
        if (ICombatRosterExtended(address(fleetRoster)).hasCrippledShip(attackerFleetId)) {
            revert CrippledShipCannotEngage(attackerFleetId);
        }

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

    /// @notice 100-block revealOrder supporting unequal fleet sizes (attLen != defLen),
    ///         authentic FleetRoster ShipUnit[] 1.4x RPS counter math, and post-battle residual HP writeback (S-06).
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

        _validatePermutation(orderIndices, attLen);

        fleetState.transitionState(b.attackerFleetId, IFleetState.FleetState.InBattle);
        fleetState.transitionState(b.defenderFleetId, IFleetState.FleetState.InBattle);

        uint256 xBps = _resolveAndWriteBack(b.attackerFleetId, b.defenderFleetId, attackers, defenders, orderIndices);
        emit CombatHpWrittenBack(battleId, b.attackerFleetId, b.defenderFleetId);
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
            uint256 lootAmt = computeLootAmount(b.snapAmounts[i], b.lootRatioBps);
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

    function canEngageCombat(uint256 attackerFleetId, uint256 defenderFleetId) external view returns (bool) {
        if (attackerFleetId == defenderFleetId) return false;
        if (block.timestamp < fleetState.getFleetInfo(defenderFleetId).immuneUntil) return false;
        IFleetState.FleetState attState = fleetState.getFleetState(attackerFleetId);
        IFleetState.FleetState defState = fleetState.getFleetState(defenderFleetId);
        if (attState == IFleetState.FleetState.InTransit || defState == IFleetState.FleetState.InTransit) {
            return false;
        }
        if (_isDispatchedMiner(attackerFleetId)) return false;
        if (ICombatRosterExtended(address(fleetRoster)).hasCrippledShip(attackerFleetId)) return false;
        return fleetState.isTransitionAllowed(attState, IFleetState.FleetState.CombatLocked)
            && fleetState.isTransitionAllowed(defState, IFleetState.FleetState.CombatLocked);
    }

    /// @notice S-09g pure loot ratio formula: clamp(winnerRemaining/winnerDispatched - loserRemaining/loserDispatched, 10%, 50%).
    function computeLootRatioBps(
        uint256 winnerRemaining,
        uint256 winnerDispatched,
        uint256 loserRemaining,
        uint256 loserDispatched
    ) public pure returns (uint256) {
        uint256 winnerRatioBps = winnerDispatched == 0 ? 0 : (winnerRemaining * CombatMath.BPS_DENOM) / winnerDispatched;
        uint256 loserRatioBps = loserDispatched == 0 ? 0 : (loserRemaining * CombatMath.BPS_DENOM) / loserDispatched;
        uint256 diffBps = winnerRatioBps > loserRatioBps ? winnerRatioBps - loserRatioBps : 0;
        if (diffBps < MIN_LOOT_RATIO_BPS) return MIN_LOOT_RATIO_BPS;
        if (diffBps > MAX_LOOT_RATIO_BPS) return MAX_LOOT_RATIO_BPS;
        return diffBps;
    }

    function _resolveAndWriteBack(
        uint256 attackerFleetId,
        uint256 defenderFleetId,
        CombatMath.ShipUnit[] memory attackers,
        CombatMath.ShipUnit[] memory defenders,
        uint8[] calldata orderIndices
    ) internal returns (uint256 xBps) {
        uint256[] memory attNewHps = new uint256[](attackers.length);
        uint256[] memory defNewHps = new uint256[](defenders.length);

        uint256 attDispatchedHp = 0;
        uint256 defDispatchedHp = 0;
        for (uint256 i = 0; i < attackers.length; ++i) {
            attDispatchedHp += attackers[i].hp;
        }
        for (uint256 i = 0; i < defenders.length; ++i) {
            defDispatchedHp += defenders[i].hp;
        }

        uint256 pairs = attackers.length < defenders.length ? attackers.length : defenders.length;
        for (uint256 i = 0; i < pairs; ++i) {
            (CombatMath.ShipUnit memory aOut, CombatMath.ShipUnit memory dOut) =
                CombatMath.resolveDuelPair(attackers[orderIndices[i]], defenders[i]);
            attNewHps[orderIndices[i]] = aOut.hp;
            defNewHps[i] = dOut.hp;
        }
        for (uint256 i = pairs; i < attackers.length; ++i) {
            attNewHps[orderIndices[i]] = attackers[orderIndices[i]].hp;
        }
        for (uint256 i = pairs; i < defenders.length; ++i) {
            defNewHps[i] = defenders[i].hp;
        }

        uint256 attRemainingHp = 0;
        uint256 defRemainingHp = 0;
        for (uint256 i = 0; i < attNewHps.length; ++i) {
            attRemainingHp += attNewHps[i];
        }
        for (uint256 i = 0; i < defNewHps.length; ++i) {
            defRemainingHp += defNewHps[i];
        }

        ICombatRosterExtended(address(fleetRoster)).writeBackCombatHp(attackerFleetId, attNewHps);
        ICombatRosterExtended(address(fleetRoster)).writeBackCombatHp(defenderFleetId, defNewHps);

        xBps = computeLootRatioBps(attRemainingHp, attDispatchedHp, defRemainingHp, defDispatchedHp);
    }

    function _validatePermutation(uint8[] calldata orderIndices, uint256 attLen) internal pure {
        uint256 mask = 0;
        for (uint256 i = 0; i < attLen; ++i) {
            uint8 idx = orderIndices[i];
            if (idx >= attLen) revert InvalidOrderPermutation();
            uint256 bit = 1 << idx;
            if ((mask & bit) != 0) revert InvalidOrderPermutation();
            mask |= bit;
        }
    }

    function _isDispatchedMiner(uint256 fleetId) internal view returns (bool) {
        if (address(planetDocking) == address(0)) return false;
        (,,, bool active) = planetDocking.harvestSessions(fleetId);
        return active;
    }

    function _unlockBattle(Battle storage b) internal {
        cargoLedger.setLootLocked(b.defenderFleetId, false);
        fleetRoster.setCombatLock(b.attackerFleetId, false);
        fleetRoster.setCombatLock(b.defenderFleetId, false);
        fleetState.transitionState(b.attackerFleetId, IFleetState.FleetState.IdleExposed);
        fleetState.transitionState(b.defenderFleetId, IFleetState.FleetState.IdleExposed);
    }
}
