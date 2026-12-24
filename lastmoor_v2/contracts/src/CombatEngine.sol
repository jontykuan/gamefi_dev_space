// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC1155Holder} from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";
import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IFleetRegistry,
    ICombatRadar,
    ICombatEngine,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title CombatEngine
/// @notice Layer-2 combat engine: dual batch-stake commit-reveal, configurable FUEL deposit,
///         permissionless timeout & resumable batched settlement (pairwise simultaneous + tail-stop focus fire,
///         1.4x counter triangle, raw-damage 2:1 shield pool, <=20% disabled no-fire, immediate payout).
contract CombatEngine is ERC1155Holder, ICombatEngine {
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

    struct PairSnap {
        uint16 aType;
        uint32 aMaxDur;
        uint32 aDur;
        uint32 aShd;
        uint32 aAtk;
        uint16 dType;
        uint32 dMaxDur;
        uint32 dDur;
        uint32 dShd;
        uint32 dAtk;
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

    modifier onlyModule() {
        _checkModule();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert GamePaused();
    }

    function _checkModule() internal view {
        if (!worldCore.isModule(msg.sender)) revert Unauthorized();
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
        shipDepositFuel[LastmoorKeys.SHIP_PIONEER] = 50e18;
        shipDepositFuel[LastmoorKeys.SHIP_ASSAULT] = 200e18;
        shipDepositFuel[LastmoorKeys.SHIP_SHIELD] = 200e18;
        shipDepositFuel[LastmoorKeys.SHIP_DISRUPTOR] = 200e18;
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
    ) external onlyModule {
        Battle storage b = _battles[challengeId];
        b.attackerFleetId = attackerFleetId;
        b.defenderFleetId = defenderFleetId;
        b.attacker = attacker;
        b.defender = defender;
        b.commitDeadline = commitDeadline;
        b.phase = PHASE_COMMIT;
        emit BattleRegistered(challengeId, attackerFleetId, defenderFleetId, commitDeadline);
    }

    function cancelByEvade(uint256 challengeId) external onlyModule {
        Battle storage b = _battles[challengeId];
        if (b.phase != PHASE_COMMIT) revert InvalidPhase();
        uint256 dep = b.depositFuel;
        b.depositFuel = 0;
        b.phase = PHASE_DONE;
        if (dep > 0) {
            IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
                .transferResource(address(this), b.attacker, LastmoorKeys.ID_FUEL, dep);
        }
        IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT)).unlockLootSnapshot(challengeId);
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
        IShipRegistry ships = IShipRegistry(worldCore.modules(LastmoorKeys.SHIP_REGISTRY));

        if (isAtt) {
            if (b.attCommitted) revert AlreadySubmitted();
            if (ships.hasDisabledActiveShip(b.attacker)) revert DisabledShipInFleet();
            b.attMaxDur = ships.lockShipsForCombat(b.attacker, sortedShipIds, uint64(challengeId));
            uint256 dep = _sumDeposit(ships, sortedShipIds);
            b.depositFuel = dep;
            if (dep > 0) {
                IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
                    .transferResource(b.attacker, address(this), LastmoorKeys.ID_FUEL, dep);
            }
            _attSorted[challengeId] = sortedShipIds;
            b.attCommitHash = orderCommitHash;
            b.attCommitted = true;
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

    /// @notice O(N) bitmap-verified permutation reveal matching `orderCommitHash`.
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

    /// @notice Permissionless timeout resolution enforcing K's forfeit rules (50% loot or 100% deposit forfeit).
    function resolveTimeout(uint256 challengeId) external whenNotPaused {
        Battle storage b = _battles[challengeId];
        uint64 gt = worldCore.gameTime();

        if (b.phase == PHASE_COMMIT) {
            if (gt <= b.commitDeadline) revert WindowStillOpen();
            if (b.attCommitted && !b.defCommitted) {
                _finalizeChallenge(challengeId, true, MAX_LOOT_BPS);
            } else {
                // Attacker failed to commit -> cancel, refund if any, 0 loot
                _finalizeChallenge(challengeId, false, 0);
            }
            return;
        }
        if (b.phase == PHASE_REVEAL) {
            if (gt <= b.revealDeadline) revert WindowStillOpen();
            if (b.attRevealed && !b.defRevealed) {
                _finalizeChallenge(challengeId, true, MAX_LOOT_BPS);
            } else {
                // Attacker failed to reveal OR both failed to reveal -> Attacker loses deposit, 0 loot
                _finalizeChallenge(challengeId, false, 0);
            }
            return;
        }
        revert InvalidPhase();
    }

    /// @notice Permissionless resumable batched settlement supporting unbounded fleet sizes.
    function settleCombatBatch(uint256 challengeId, uint256 maxSteps) external whenNotPaused {
        if (maxSteps == 0) revert InvalidSteps();
        Battle storage b = _battles[challengeId];
        if (b.phase < PHASE_SETTLE_PAIRS || b.phase >= PHASE_DONE) revert InvalidPhase();

        // Defensive check: if defender somehow docked before lock, abort cleanly
        IFleetRegistry.Fleet memory defFleet =
            IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(b.defenderFleetId);
        if (defFleet.status == LastmoorKeys.STATUS_DOCKED) {
            uint256 dep = b.depositFuel;
            b.depositFuel = 0;
            b.phase = PHASE_DONE;
            if (dep > 0) {
                IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
                    .transferResource(address(this), b.attacker, LastmoorKeys.ID_FUEL, dep);
            }
            IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT)).unlockLootSnapshot(challengeId);
            ICombatRadar(worldCore.modules(LastmoorKeys.COMBAT_RADAR))
                .clearChallengeOnSettlement(challengeId, b.defenderFleetId);
            return;
        }

        IShipRegistry ships = IShipRegistry(worldCore.modules(LastmoorKeys.SHIP_REGISTRY));
        uint256 stepsLeft = maxSteps;

        if (b.phase == PHASE_SETTLE_PAIRS) {
            stepsLeft = _runPairsBatch(challengeId, b, ships, stepsLeft);
        }
        if (stepsLeft > 0 && b.phase == PHASE_SETTLE_TAIL) {
            stepsLeft = _runTailBatch(challengeId, b, ships, stepsLeft);
        }
        if (stepsLeft > 0 && b.phase == PHASE_SUM_RATIOS) {
            _runSumAndFinalize(challengeId, b, ships, stepsLeft);
        }
    }

    // ─── Internal Combat Math & Batched Execution Helpers ───

    function _runPairsBatch(uint256 cid, Battle storage b, IShipRegistry ships, uint256 stepsLeft)
        internal
        returns (uint256)
    {
        uint256[] storage att = _attOrder[cid];
        uint256[] storage def = _defOrder[cid];
        uint256 pairCount = att.length < def.length ? att.length : def.length;

        while (stepsLeft > 0 && b.cursor < pairCount) {
            uint32 idx = b.cursor;
            _resolveSinglePair(cid, idx, att[idx], def[idx], ships);
            b.cursor = idx + 1;
            stepsLeft -= 1;
        }
        if (b.cursor >= pairCount) {
            b.phase = att.length == def.length ? PHASE_SUM_RATIOS : PHASE_SETTLE_TAIL;
            b.cursor = 0;
        }
        return stepsLeft;
    }

    function _resolveSinglePair(uint256 cid, uint32 idx, uint256 aId, uint256 dId, IShipRegistry ships) internal {
        IShipRegistry.Ship memory sa = ships.getShip(aId);
        IShipRegistry.Ship memory sd = ships.getShip(dId);
        PairSnap memory p = PairSnap({
            aType: sa.shipType,
            aMaxDur: sa.maxDurability,
            aDur: sa.durability,
            aShd: sa.shield,
            aAtk: sa.attack,
            dType: sd.shipType,
            dMaxDur: sd.maxDurability,
            dDur: sd.durability,
            dShd: sd.shield,
            dAtk: sd.attack
        });

        // Simultaneous: compute both strikes from pre-pair state (disabled <=20% deals 0 damage)
        uint32 aRaw = _isDisabled(p.aDur, p.aMaxDur) ? 0 : _effectiveAtk(p.aType, p.dType, p.aAtk);
        uint32 dRaw = _isDisabled(p.dDur, p.dMaxDur) ? 0 : _effectiveAtk(p.dType, p.aType, p.dAtk);

        (uint32 newADur, uint32 newAShd) = _applyDamage(p.aDur, p.aShd, dRaw);
        (uint32 newDDur, uint32 newDShd) = _applyDamage(p.dDur, p.dShd, aRaw);

        ships.applyShipCombatResult(aId, newADur, newAShd);
        ships.applyShipCombatResult(dId, newDDur, newDShd);
        emit PairResolved(cid, idx, aId, dId, newADur, newDDur);
    }

    function _runTailBatch(uint256 cid, Battle storage b, IShipRegistry ships, uint256 stepsLeft)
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
            if (!_resolveTailHit(cid, b.cursor, larger[pairCount + b.cursor], tailId, ships)) {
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


    function _resolveTailHit(uint256 cid, uint32 eIdx, uint256 strikerId, uint256 tailId, IShipRegistry ships)
        internal
        returns (bool applied)
    {
        IShipRegistry.Ship memory tail = ships.getShip(tailId);
        if (tail.durability == 0) return false;
        IShipRegistry.Ship memory st = ships.getShip(strikerId);
        uint32 raw = _isDisabled(st.durability, st.maxDurability)
            ? 0
            : _effectiveAtk(st.shipType, tail.shipType, st.attack);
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
            // Exact cross-multiplication: attacker wins iff attRem / attMax > defRem / defMax
            bool attWon = b.attRemDur * b.defMaxDur > b.defRemDur * b.attMaxDur;
            uint16 lootBps = 0;
            if (attWon) {
                uint256 attRatio = (b.attRemDur * 10_000) / b.attMaxDur;
                uint256 defRatio = (b.defRemDur * 10_000) / b.defMaxDur;
                uint256 diff = attRatio > defRatio ? attRatio - defRatio : 0;
                lootBps = diff > MAX_LOOT_BPS ? MAX_LOOT_BPS : uint16(diff);
            }
            _finalizeChallenge(cid, attWon, lootBps);
        }
    }

    function _finalizeChallenge(uint256 cid, bool attackerWon, uint16 lootBps) internal {
        Battle storage b = _battles[cid];
        uint256 dep = b.depositFuel;
        b.depositFuel = 0;
        b.phase = PHASE_DONE;

        IResourceVault vault = IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT));
        uint256 looted = 0;
        if (attackerWon) {
            if (dep > 0) vault.transferResource(address(this), b.attacker, LastmoorKeys.ID_FUEL, dep);
            looted = vault.settleLootSnapshot(cid, b.attackerFleetId, lootBps);
        } else {
            if (dep > 0) vault.transferResource(address(this), b.defender, LastmoorKeys.ID_FUEL, dep);
            vault.unlockLootSnapshot(cid);
        }

        ICombatRadar(worldCore.modules(LastmoorKeys.COMBAT_RADAR))
            .clearChallengeOnSettlement(cid, b.defenderFleetId);
        emit BattleSettled(cid, attackerWon, lootBps, dep, looted);
    }

    function _resolveCallerSide(Battle storage b) internal view returns (bool isAttacker) {
        if (msg.sender == b.attacker) return true;
        if (msg.sender == b.defender) return false;
        // Scoped radarDelegate: authorized for defensive commit/reveal
        IFleetRegistry.Fleet memory df =
            IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(b.defenderFleetId);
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

    /// @notice Counter triangle: 101 > 201 > 301 > 101 (1.4x); all warships > 0 Pioneer (1.4x).
    function _effectiveAtk(uint16 atkType, uint16 defType, uint32 baseAtk) internal pure returns (uint32) {
        bool counter = (atkType == LastmoorKeys.SHIP_ASSAULT && defType == LastmoorKeys.SHIP_SHIELD)
            || (atkType == LastmoorKeys.SHIP_SHIELD && defType == LastmoorKeys.SHIP_DISRUPTOR)
            || (atkType == LastmoorKeys.SHIP_DISRUPTOR && defType == LastmoorKeys.SHIP_ASSAULT)
            || (atkType != LastmoorKeys.SHIP_PIONEER && defType == LastmoorKeys.SHIP_PIONEER);
        return counter ? uint32((uint256(baseAtk) * COUNTER_BPS) / 10_000) : baseAtk;
    }

    /// @notice Raw-damage 2:1 shield pool: 1 shield absorbs 2 raw damage (floor); excess raw hits durability.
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
