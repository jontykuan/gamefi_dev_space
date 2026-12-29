// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IFleetRegistry,
    ICombatRadar,
    ICombatEngine,
    IEquipmentAndStations,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title CombatEngine
/// @notice Hardened v2.3.1 Layer-2 combat engine: scoped radar RBAC, MIN_COMBAT_DEPOSIT_FUEL anti-griefing floor,
///         pre-settlement cancelByEvade safety, K Ruling 2.1A 2:1 shield math, and equipment condition wear hook.
contract CombatEngine is ICombatEngine {
    uint8 public constant PHASE_NONE = 0;
    uint8 public constant PHASE_COMMIT = 1;
    uint8 public constant PHASE_REVEAL = 2;
    uint8 public constant PHASE_SETTLE_PAIRS = 3;
    uint8 public constant PHASE_SETTLE_TAIL = 4;
    uint8 public constant PHASE_SUM_RATIOS = 5;
    uint8 public constant PHASE_DONE = 6;

    uint64 public constant COMMIT_WINDOW = 10 minutes;
    uint64 public constant REVEAL_WINDOW = 10 minutes;
    uint16 public constant COUNTER_BPS = 14_000;
    uint16 public constant MAX_LOOT_BPS = 5_000;
    uint256 public constant MIN_COMBAT_DEPOSIT_FUEL = 200e18;

    struct Battle {
        uint256 attackerFleetId;
        uint256 defenderFleetId;
        address attacker;
        address defender;
        bytes32 attCommitHash;
        bytes32 defCommitHash;
        uint256 depositFuel;
        uint256 attMaxDur;
        uint256 defMaxDur;
        uint256 attRemDur;
        uint256 defRemDur;
        uint64 commitDeadline;
        uint64 revealDeadline;
        uint32 cursor;
        uint8 phase;
        bool attCommitted;
        bool defCommitted;
        bool attRevealed;
        bool defRevealed;
    }

    IWorldCore public immutable worldCore;

    mapping(uint16 => uint256) public shipDepositFuel;
    mapping(uint256 => Battle) private _battles;
    mapping(uint256 => uint256[]) private _attSorted;
    mapping(uint256 => uint256[]) private _defSorted;
    mapping(uint256 => uint256[]) private _attOrder;
    mapping(uint256 => uint256[]) private _defOrder;

    error GamePaused();
    error Unauthorized();
    error InvalidPhase();
    error WindowExpired();
    error WindowStillOpen();
    error AlreadySubmitted();
    error DisabledShipInFleet();
    error InvalidPermutation();
    error CommitHashMismatch();
    error InvalidSteps();

    event BattleRegistered(uint256 indexed challengeId, uint256 attackerFleetId, uint256 defenderFleetId, uint64 commitDeadline);
    event FormationCommitted(uint256 indexed challengeId, bool isAttacker, uint256 shipCount, uint256 depositFuel);
    event FormationRevealed(uint256 indexed challengeId, bool isAttacker, uint256 shipCount);
    event PairResolved(uint256 indexed challengeId, uint32 pairIndex, uint256 attShipId, uint256 defShipId, uint32 attDurAfter, uint32 defDurAfter);
    event TailHitResolved(uint256 indexed challengeId, uint32 extraIndex, uint256 strikerId, uint256 tailShipId, uint32 tailDurAfter);
    event BattleSettled(uint256 indexed challengeId, bool attackerWon, uint16 lootBps, uint256 depositPaidToWinner, uint256 totalLooted);

    modifier whenNotPaused() {
        _checkNotPaused();
        _;
    }

    modifier onlyRadar() {
        _checkRadar();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert GamePaused();
    }

    function _checkRadar() internal view {
        if (msg.sender != worldCore.modules(LastmoorKeys.COMBAT_RADAR)) revert Unauthorized();
    }

    function _mod(bytes32 key) internal view returns (address) {
        return worldCore.modules(key);
    }

    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        return 0xf23a6e61;
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
        shipDepositFuel[LastmoorKeys.SHIP_PIONEER] = 50e18;
        shipDepositFuel[LastmoorKeys.SHIP_ASSAULT] = 200e18;
        shipDepositFuel[LastmoorKeys.SHIP_SHIELD] = 200e18;
        shipDepositFuel[LastmoorKeys.SHIP_DISRUPTOR] = 200e18;
        shipDepositFuel[LastmoorKeys.SHIP_VANGUARD] = 300e18;
    }

    function setShipDepositFuel(uint16 shipType, uint256 amount) external {
        if (msg.sender != worldCore.owner()) revert Unauthorized();
        shipDepositFuel[shipType] = amount;
    }

    function getBattle(uint256 challengeId) external view returns (Battle memory) {
        return _battles[challengeId];
    }

    function isChallengeActive(uint256 challengeId) external view returns (bool) {
        uint8 ph = _battles[challengeId].phase;
        return ph != PHASE_NONE && ph != PHASE_DONE;
    }

    function getOrderedShips(uint256 challengeId, bool isAttacker) external view returns (uint256[] memory) {
        return isAttacker ? _attOrder[challengeId] : _defOrder[challengeId];
    }

    function registerChallenge(
        uint256 challengeId,
        uint256 attackerFleetId,
        uint256 defenderFleetId,
        address attacker,
        address defender,
        uint64 commitDeadline
    ) external onlyRadar {
        Battle storage b = _battles[challengeId];
        b.attackerFleetId = attackerFleetId;
        b.defenderFleetId = defenderFleetId;
        b.attacker = attacker;
        b.defender = defender;
        b.commitDeadline = commitDeadline;
        b.phase = PHASE_COMMIT;
        emit BattleRegistered(challengeId, attackerFleetId, defenderFleetId, commitDeadline);
    }

    /// @notice Allows radar evade/escape cancellation before settlement starts (G6-A05).
    function cancelByEvade(uint256 challengeId) external onlyRadar {
        Battle storage b = _battles[challengeId];
        if (b.phase == PHASE_NONE || b.phase >= PHASE_SETTLE_PAIRS || b.defCommitted) revert InvalidPhase();
        _abortBattle(challengeId, b, false);
    }

    function computeCommitHash(
        uint256 challengeId,
        address sideOwner,
        uint256[] memory orderedShipIds,
        bytes32 salt
    ) public view returns (bytes32) {
        return keccak256(abi.encode(challengeId, sideOwner, orderedShipIds, salt, block.chainid, address(this)));
    }

    function commitFormation(uint256 challengeId, uint256[] calldata sortedShipIds, bytes32 orderCommitHash)
        external
        whenNotPaused
    {
        Battle storage b = _battles[challengeId];
        if (b.phase != PHASE_COMMIT) revert InvalidPhase();
        uint64 gt = worldCore.gameTime();
        if (gt > b.commitDeadline) revert WindowExpired();

        bool isAtt = _resolveCallerSide(b);
        IShipRegistry ships = IShipRegistry(_mod(LastmoorKeys.SHIP_REGISTRY));

        if (isAtt) {
            if (b.attCommitted) revert AlreadySubmitted();
            if (ships.hasDisabledActiveShip(b.attacker)) revert DisabledShipInFleet();
            b.attMaxDur = ships.lockShipsForCombat(b.attacker, sortedShipIds, uint64(challengeId));
            uint256 dep = _sumDeposit(ships, sortedShipIds);
            if (dep < MIN_COMBAT_DEPOSIT_FUEL) dep = MIN_COMBAT_DEPOSIT_FUEL;
            b.depositFuel = dep;
            IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT))
                .transferResource(b.attacker, address(this), LastmoorKeys.ID_FUEL, dep);
            _attSorted[challengeId] = sortedShipIds;
            b.attCommitHash = orderCommitHash;
            b.attCommitted = true;
            address radar = _mod(LastmoorKeys.COMBAT_RADAR);
            if (radar != address(0)) ICombatRadar(radar).activateSpatialLock(challengeId, sortedShipIds.length);
            emit FormationCommitted(challengeId, true, sortedShipIds.length, dep);
        } else {
            if (b.defCommitted) revert AlreadySubmitted();
            b.defMaxDur = ships.lockShipsForCombat(b.defender, sortedShipIds, uint64(challengeId));
            _defSorted[challengeId] = sortedShipIds;
            b.defCommitHash = orderCommitHash;
            b.defCommitted = true;
            emit FormationCommitted(challengeId, false, sortedShipIds.length, 0);
        }

        if (b.attCommitted && b.defCommitted) {
            b.phase = PHASE_REVEAL;
            b.revealDeadline = gt + REVEAL_WINDOW;
        }
    }

    function revealFormation(uint256 challengeId, uint16[] calldata permIndices, bytes32 salt) external whenNotPaused {
        Battle storage b = _battles[challengeId];
        if (b.phase != PHASE_REVEAL) revert InvalidPhase();
        if (worldCore.gameTime() > b.revealDeadline) revert WindowExpired();

        bool isAtt = _resolveCallerSide(b);
        if (isAtt ? b.attRevealed : b.defRevealed) revert AlreadySubmitted();

        uint256[] storage sorted = isAtt ? _attSorted[challengeId] : _defSorted[challengeId];
        uint256[] memory ordered = _buildAndVerifyPermutation(sorted, permIndices);

        address sideOwner = isAtt ? b.attacker : b.defender;
        bytes32 expected = isAtt ? b.attCommitHash : b.defCommitHash;
        if (computeCommitHash(challengeId, sideOwner, ordered, salt) != expected) revert CommitHashMismatch();

        if (isAtt) {
            _attOrder[challengeId] = ordered;
            b.attRevealed = true;
        } else {
            _defOrder[challengeId] = ordered;
            b.defRevealed = true;
        }
        emit FormationRevealed(challengeId, isAtt, ordered.length);

        if (b.attRevealed && b.defRevealed) {
            b.phase = PHASE_SETTLE_PAIRS;
            b.cursor = 0;
        }
    }

    function resolveTimeout(uint256 challengeId) external whenNotPaused {
        Battle storage b = _battles[challengeId];
        uint64 gt = worldCore.gameTime();

        if (b.phase == PHASE_COMMIT) {
            if (gt <= b.commitDeadline) revert WindowStillOpen();
            bool attWon = b.attCommitted && !b.defCommitted;
            _finalizeChallenge(challengeId, attWon, attWon ? MAX_LOOT_BPS : 0, true);
            return;
        }
        if (b.phase == PHASE_REVEAL) {
            if (gt <= b.revealDeadline) revert WindowStillOpen();
            bool attWon = b.attRevealed && !b.defRevealed;
            _finalizeChallenge(challengeId, attWon, attWon ? MAX_LOOT_BPS : 0, true);
            return;
        }
        revert InvalidPhase();
    }

    function settleCombatBatch(uint256 challengeId, uint256 maxSteps) external whenNotPaused {
        if (maxSteps == 0) revert InvalidSteps();
        Battle storage b = _battles[challengeId];
        if (b.phase < PHASE_SETTLE_PAIRS || b.phase >= PHASE_DONE) revert InvalidPhase();

        IFleetRegistry.Fleet memory defFleet =
            IFleetRegistry(_mod(LastmoorKeys.FLEET_REGISTRY)).getFleet(b.defenderFleetId);
        if (defFleet.status == LastmoorKeys.STATUS_DOCKED) {
            _abortBattle(challengeId, b, true);
            return;
        }

        IShipRegistry ships = IShipRegistry(_mod(LastmoorKeys.SHIP_REGISTRY));
        address eq = _mod(LastmoorKeys.EQUIPMENT_AND_STATIONS);
        uint256 stepsLeft = maxSteps;

        if (b.phase == PHASE_SETTLE_PAIRS) {
            stepsLeft = _runPairsBatch(challengeId, b, ships, eq, stepsLeft);
        }
        if (stepsLeft > 0 && b.phase == PHASE_SETTLE_TAIL) {
            stepsLeft = _runTailBatch(challengeId, b, ships, eq, stepsLeft);
        }
        if (stepsLeft > 0 && b.phase == PHASE_SUM_RATIOS) {
            _runSumAndFinalize(challengeId, b, ships, stepsLeft);
        }
    }

    // ─── Internal Combat Math & Batched Execution Helpers ───

    event GMBattleRefunded(uint256 indexed challengeId, address indexed attacker, uint256 depositRefunded);

    /// @notice GM rescue: aborts a stuck battle, refunds attacker depositFuel, unlocks loot snapshot and spatial lock.
    error UnauthorizedGM();

    function gmForceRefundBattle(uint256 challengeId) external {
        if (!worldCore.isGM(msg.sender)) revert UnauthorizedGM();
        Battle storage b = _battles[challengeId];
        if (b.phase == PHASE_NONE || b.phase >= PHASE_DONE) revert InvalidPhase();
        uint256 dep = b.depositFuel;
        address att = b.attacker;
        _abortBattle(challengeId, b, true);
        emit GMBattleRefunded(challengeId, att, dep);
    }

    function _abortBattle(uint256 cid, Battle storage b, bool clearRadar) internal {
        uint256 dep = b.depositFuel;
        b.depositFuel = 0;
        b.phase = PHASE_DONE;
        IResourceVault vault = IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT));
        _payoutFuel(vault, b.attacker, dep);
        vault.unlockLootSnapshot(cid);
        if (clearRadar) {
            ICombatRadar(_mod(LastmoorKeys.COMBAT_RADAR)).clearChallengeOnSettlement(cid, b.defenderFleetId);
        }
    }

    function _payoutFuel(IResourceVault vault, address to, uint256 amount) internal {
        if (amount > 0) vault.transferResource(address(this), to, LastmoorKeys.ID_FUEL, amount);
    }

    function _computeStrike(
        IShipRegistry.Ship memory striker,
        IShipRegistry.Ship memory target,
        uint256 strikerId,
        uint256 targetId,
        address eq
    ) internal view returns (uint32) {
        if (_isDisabled(striker.durability, striker.maxDurability)) return 0;
        uint32 raw = _effectiveAtk(striker.shipType, target.shipType, striker.attack);
        if (eq == address(0) || raw == 0) return raw;
        (uint16 atkBps,) = IEquipmentAndStations(eq).getShipBonuses(strikerId);
        (, uint16 defBps) = IEquipmentAndStations(eq).getShipBonuses(targetId);
        uint256 v = (uint256(raw) * atkBps) / 10_000;
        if (defBps > 10_000) v = (v * 10_000) / defBps;
        return uint32(v);
    }

    function _runPairsBatch(uint256 cid, Battle storage b, IShipRegistry ships, address eq, uint256 stepsLeft)
        internal
        returns (uint256)
    {
        uint256[] storage att = _attOrder[cid];
        uint256[] storage def = _defOrder[cid];
        uint256 pairCount = att.length < def.length ? att.length : def.length;

        while (stepsLeft > 0 && b.cursor < pairCount) {
            uint32 idx = b.cursor;
            _resolveSinglePair(cid, idx, att[idx], def[idx], ships, eq);
            b.cursor = idx + 1;
            stepsLeft -= 1;
        }
        if (b.cursor >= pairCount) {
            b.phase = att.length == def.length ? PHASE_SUM_RATIOS : PHASE_SETTLE_TAIL;
            b.cursor = 0;
        }
        return stepsLeft;
    }

    function _resolveSinglePair(
        uint256 cid,
        uint32 idx,
        uint256 aId,
        uint256 dId,
        IShipRegistry ships,
        address eq
    ) internal {
        IShipRegistry.Ship memory sa = ships.getShip(aId);
        IShipRegistry.Ship memory sd = ships.getShip(dId);

        uint32 aRaw = _computeStrike(sa, sd, aId, dId, eq);
        uint32 dRaw = _computeStrike(sd, sa, dId, aId, eq);

        (uint32 newADur, uint32 newAShd) = _applyDamage(sa.durability, sa.shield, dRaw);
        (uint32 newDDur, uint32 newDShd) = _applyDamage(sd.durability, sd.shield, aRaw);

        ships.applyShipCombatResult(aId, newADur, newAShd);
        ships.applyShipCombatResult(dId, newDDur, newDShd);
        emit PairResolved(cid, idx, aId, dId, newADur, newDDur);
    }

    function _runTailBatch(uint256 cid, Battle storage b, IShipRegistry ships, address eq, uint256 stepsLeft)
        internal
        returns (uint256)
    {
        bool attLarger = _attOrder[cid].length > _defOrder[cid].length;
        uint256[] storage larger = attLarger ? _attOrder[cid] : _defOrder[cid];
        uint256[] storage smaller = attLarger ? _defOrder[cid] : _attOrder[cid];

        uint256 pairCount = smaller.length;
        uint256 extraCount = larger.length - pairCount;
        uint256 tailId = smaller[pairCount - 1];

        while (stepsLeft > 0 && b.cursor < extraCount) {
            if (!_resolveTailHit(cid, b.cursor, larger[pairCount + b.cursor], tailId, ships, eq)) {
                b.cursor = uint32(extraCount);
                break;
            }
            b.cursor += 1;
            stepsLeft -= 1;
        }

        if (b.cursor >= extraCount) {
            b.phase = PHASE_SUM_RATIOS;
            b.cursor = 0;
        }
        return stepsLeft;
    }

    function _resolveTailHit(
        uint256 cid,
        uint32 eIdx,
        uint256 strikerId,
        uint256 tailId,
        IShipRegistry ships,
        address eq
    ) internal returns (bool applied) {
        IShipRegistry.Ship memory tail = ships.getShip(tailId);
        if (tail.durability == 0) return false;
        IShipRegistry.Ship memory st = ships.getShip(strikerId);
        uint32 raw = _computeStrike(st, tail, strikerId, tailId, eq);
        (uint32 newDur, uint32 newShd) = _applyDamage(tail.durability, tail.shield, raw);
        ships.applyShipCombatResult(tailId, newDur, newShd);
        emit TailHitResolved(cid, eIdx, strikerId, tailId, newDur);
        return true;
    }

    function _runSumAndFinalize(uint256 cid, Battle storage b, IShipRegistry ships, uint256 stepsLeft) internal {
        uint256[] storage att = _attOrder[cid];
        uint256[] storage def = _defOrder[cid];
        uint256 total = att.length + def.length;

        while (stepsLeft > 0 && b.cursor < total) {
            uint32 idx = b.cursor;
            if (idx < att.length) {
                b.attRemDur += ships.getShip(att[idx]).durability;
            } else {
                b.defRemDur += ships.getShip(def[idx - att.length]).durability;
            }
            b.cursor = idx + 1;
            stepsLeft -= 1;
        }

        if (b.cursor >= total) {
            bool attWon = b.attRemDur * b.defMaxDur > b.defRemDur * b.attMaxDur;
            uint16 lootBps = 0;
            if (attWon) {
                uint256 attRatio = (b.attRemDur * 10_000) / b.attMaxDur;
                uint256 defRatio = (b.defRemDur * 10_000) / b.defMaxDur;
                uint256 diff = attRatio > defRatio ? attRatio - defRatio : 0;
                lootBps = diff > MAX_LOOT_BPS ? MAX_LOOT_BPS : uint16(diff);
            }
            _finalizeChallenge(cid, attWon, lootBps, false);
        }
    }

    function _finalizeChallenge(uint256 cid, bool attackerWon, uint16 lootBps, bool isTimeout) internal {
        Battle storage b = _battles[cid];
        uint256 dep = b.depositFuel;
        b.depositFuel = 0;
        b.phase = PHASE_DONE;

        IResourceVault vault = IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT));
        uint256 looted = 0;
        if (attackerWon) {
            _payoutFuel(vault, b.attacker, dep);
            looted = vault.settleLootSnapshot(cid, b.attackerFleetId, lootBps);
        } else {
            _payoutFuel(vault, b.defender, dep);
            vault.unlockLootSnapshot(cid);
        }

        // ShipRegistry.applyShipCombatResult already synced unified fleet durability SSOT

        address eq = _mod(LastmoorKeys.EQUIPMENT_AND_STATIONS);
        if (eq != address(0) && !isTimeout) {
            uint256[] storage loserShips = attackerWon
                ? (_defOrder[cid].length > 0 ? _defOrder[cid] : _defSorted[cid])
                : (_attOrder[cid].length > 0 ? _attOrder[cid] : _attSorted[cid]);
            if (loserShips.length > 0) {
                IEquipmentAndStations(eq).onBattleSettled(
                    cid,
                    attackerWon ? b.attacker : b.defender,
                    attackerWon ? b.defender : b.attacker,
                    loserShips,
                    isTimeout
                );
            }
        }

        ICombatRadar(_mod(LastmoorKeys.COMBAT_RADAR)).clearChallengeOnSettlement(cid, b.defenderFleetId);
        emit BattleSettled(cid, attackerWon, lootBps, dep, looted);
    }

    function _resolveCallerSide(Battle storage b) internal view returns (bool isAttacker) {
        if (msg.sender == b.attacker) return true;
        if (msg.sender == b.defender) return false;
        IFleetRegistry.Fleet memory df = IFleetRegistry(_mod(LastmoorKeys.FLEET_REGISTRY)).getFleet(b.defenderFleetId);
        if (msg.sender == df.radarDelegate && df.radarDelegate != address(0)) return false;
        revert Unauthorized();
    }

    function _sumDeposit(IShipRegistry ships, uint256[] calldata ids) internal view returns (uint256 total) {
        for (uint256 i = 0; i < ids.length; ++i) {
            total += shipDepositFuel[ships.getShip(ids[i]).shipType];
        }
    }

    function _buildAndVerifyPermutation(uint256[] storage sorted, uint16[] calldata perm)
        internal
        view
        returns (uint256[] memory ordered)
    {
        uint256 n = sorted.length;
        if (perm.length != n) revert InvalidPermutation();
        ordered = new uint256[](n);
        uint256[] memory seen = new uint256[]((n + 255) >> 8);
        for (uint256 i = 0; i < n; ++i) {
            uint256 pIdx = perm[i];
            if (pIdx >= n) revert InvalidPermutation();
            uint256 word = pIdx >> 8;
            uint256 mask = uint256(1) << (pIdx & 255);
            if ((seen[word] & mask) != 0) revert InvalidPermutation();
            seen[word] |= mask;
            ordered[i] = sorted[pIdx];
        }
    }

    function _isDisabled(uint32 dur, uint32 maxDur) internal pure returns (bool) {
        return maxDur > 0 && uint256(dur) * 100 <= uint256(maxDur) * 20;
    }

    function _effectiveAtk(uint16 atkType, uint16 defType, uint32 baseAtk) internal pure returns (uint32) {
        bool counter = (atkType == LastmoorKeys.SHIP_ASSAULT && defType == LastmoorKeys.SHIP_SHIELD)
            || (atkType == LastmoorKeys.SHIP_SHIELD && defType == LastmoorKeys.SHIP_DISRUPTOR)
            || (atkType == LastmoorKeys.SHIP_DISRUPTOR && defType == LastmoorKeys.SHIP_ASSAULT)
            || (atkType != LastmoorKeys.SHIP_PIONEER && defType == LastmoorKeys.SHIP_PIONEER);
        return counter ? uint32((uint256(baseAtk) * COUNTER_BPS) / 10_000) : baseAtk;
    }

    function _applyDamage(uint32 dur, uint32 shd, uint32 rawDmg) internal pure returns (uint32 newDur, uint32 newShd) {
        if (rawDmg == 0) return (dur, shd);
        uint256 maxShieldAbsorb = uint256(shd) * 2;
        if (uint256(rawDmg) <= maxShieldAbsorb) {
            newShd = shd - uint32(rawDmg / 2);
            newDur = dur;
        } else {
            newShd = 0;
            uint256 overflow = uint256(rawDmg) - maxShieldAbsorb;
            newDur = overflow >= dur ? 0 : dur - uint32(overflow);
        }
    }
}
