// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {CargoLedger} from "../core/CargoLedger.sol";

interface IFleetHoverImpoundReader {
    function isHoverImpounded(uint256 fleetId) external view returns (bool);
    function requireActiveAndNotLocked(uint256 fleetId) external view;
}
import {PioneerShipNFT} from "../core/PioneerShipNFT.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {GameConfig} from "../core/GameConfig.sol";

/// @title MainPlanetPool
/// @notice Starting home-planet finite resource pool with Pioneer-only single-ship mining,
///         lazy 10% pool regeneration, integer age-decay formula, guarded abandon-reset (G-04b),
///         and v5.8 3-way bound split (6 FUEL + 8 Silicon + 4 Crystal / hr, 129,600 cap, 7d 10% regen, safe zone 500, 2 comm) (R-06).
///         - One ship per wallet, strictly restricted to the wallet's Pioneer Ship fleet.
///         - Integer age decay (PRD v5.7.2/v5.8): `rate = baseRate * H / (H + ageBlocks)`, H = 1,296,000.
///         - Abandon-reset precondition: caller must have zero Active/InTransit (non-Derelict) fleets;
///           all fleet cargo and unclaimed main-pool rewards are zeroed before resetting `createdBlock`.
interface IPlanetDockingBerthReleaseMPP {
    function releaseDerelictBerth(uint256 fleetId) external;
    function detachGraduatedVirtualBerth(uint256 fleetId) external returns (bool);
}

contract MainPlanetPool is Ownable {
    struct MinerSession {
        uint256 fleetId;
        uint64 startedAt;
        uint64 lastClaimAt;
        uint256 accruedReward;
        bool active;
    }

    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant SAFE_ZONE_RADIUS = 500;
    uint8 public constant INITIAL_COMM_FACILITIES = 2;
    uint256 public constant REGEN_PERIOD = 7 days;

    uint16 public constant RES_SILICON = 1; // unit weight 2
    uint16 public constant RES_CRYSTAL = 2; // unit weight 1
    uint256 public constant SILICON_WEIGHT = 2;
    uint256 public constant CRYSTAL_WEIGHT = 1;

    uint256 public constant TRI_FUEL_SHARE = 6;
    uint256 public constant TRI_SILICON_SHARE = 8;
    uint256 public constant TRI_CRYSTAL_SHARE = 4;
    uint256 public constant TRI_TOTAL_SHARES = 18;

    PioneerShipNFT public immutable pioneerShip;
    IFleetState public immutable fleetState;
    FuelToken public immutable fuel;
    ICargoLedger public immutable cargoLedger;
    GameConfig public immutable gameConfig;

    uint256 public poolReserve;
    uint64 public lastPoolUpdateAt;
    uint256 public mainPlanetId = 1;
    address public planetDocking;
    bool public boundOutputEnabled;
    bool public triSplitBoundEnabled;
    /// @notice S-09c: MainPlanetPool yields tradable FUEL (wallet) + tradable minerals (fleet cargo) by default.
    bool public tradableOutputEnabled = true;

    // S-10a: Parameterized equilibrium regen: hourlyRegen = activeMinerCount * regenBasePerActiveMinerPerHour * factorBps / 10_000
    uint256 public activeMinerCount;
    bool public equilibriumRegenEnabled = true;
    uint256 public regenBasePerActiveMinerPerHour = 18e18;
    uint256 public lowWaterThresholdBps = 2_000; // < 20% -> 1.5x
    uint256 public highWaterThresholdBps = 8_000; // > 80% -> 0.5x
    uint256 public lowWaterFactorBps = 15_000; // 1.5x
    uint256 public midWaterFactorBps = 10_000; // 1.0x
    uint256 public highWaterFactorBps = 5_000; // 0.5x

    // S-11a: Newbie Orbit (first 14d OR <800 FUEL equiv -> berth-exempt, strictly account-bound output) & Hard Age Cutoff (>45d OR rate <10%)
    bool public newbieOrbitEnabled = true;
    bool public hardAgeCutoffEnabled = true;
    uint256 public newbieOrbitDuration = 14 days;
    uint256 public newbieOrbitFuelCap = 800e18;
    uint256 public maxAccountAgeSeconds = 45 days;
    uint256 public minEligibilityRateBps = 1_000; // 10%
    uint256 public paramEpoch;

    struct PoolEpochSnapshot {
        uint64 startedAt;
        uint256 regenBasePerMinerPerHour;
        uint256 maxAccountAgeSeconds;
        uint256 minEligibilityRateBps;
    }

    mapping(uint256 => PoolEpochSnapshot) public epochSnapshots;
    error InvalidPoolParamBounds();
    error InvalidMainPlanetId(uint256 planetId);
    mapping(address => uint64) public accountFirstSeenAt;
    mapping(address => uint256) public accountTotalClaimed;

    /// @notice S-25a: Monotonic cumulative FUEL-equivalent claimed by player in MainPlanetPool (never decreases on spend).
    function cumulativeClaimed(address player) external view returns (uint256) {
        return accountTotalClaimed[player];
    }

    mapping(address => uint256) public accountCreatedBlock;
    mapping(address => MinerSession) public miners;
    mapping(address => uint256) public accruedBound;
    mapping(address => uint256) public accruedTradable;
    mapping(address => uint64) public sessionLockedNewbieEndAt;
    mapping(address => uint256) public sessionLockedMaxAgeSeconds;
    mapping(address => uint256) public sessionLockedMinRateBps;
    error CargoLedgerNotConfigured();

    error UnauthorizedFleetOwner(uint256 fleetId);
    error OnlyPioneerFleetAllowed(uint256 fleetId);
    error AlreadyMiningInMainPool(address player);
    error NotMiningInMainPool(address player);
    error FleetNotEligibleToMine(uint256 fleetId, IFleetState.FleetState currentState);
    error ActiveFleetsRemaining(address player, uint256 activeCount);
    error TowImpoundedCannotClaimMainPool(uint256 fleetId);
    error FleetNotDockedAtMainPlanet(uint256 fleetId, uint256 dockedPlanetId, uint256 requiredMainPlanetId);
    error UnauthorizedDockHookCaller(address caller);
    error InvalidWaterThresholds(uint256 lowBps, uint256 highBps);
    error MainPoolEligibilityExpired(address player);
    error EmptyFleet(uint256 fleetId);

    event MainPoolMiningStarted(address indexed player, uint256 indexed fleetId, uint256 createdBlock);
    event MainPoolMiningStopped(address indexed player, uint256 indexed fleetId, uint256 forfeitedPendingReward);
    event MainPoolRewardClaimed(
        address indexed player, uint256 indexed fleetId, uint256 reward, uint256 remainingPoolReserve
    );
    event MainPoolTriSplitClaimed(
        address indexed player,
        uint256 indexed fleetId,
        uint256 fuelBound,
        uint256 siliconBound,
        uint256 crystalBound,
        uint256 remainingPoolReserve,
        bool truncated
    );
    event AccountAbandonedAndReset(address indexed player, uint256 newCreatedBlock, uint256 forfeitedPendingReward);
    event EquilibriumRegenParamsUpdated(
        uint256 perMinerPerHour,
        uint256 lowThreshBps,
        uint256 highThreshBps,
        uint256 lowFactorBps,
        uint256 midFactorBps,
        uint256 highFactorBps
    );
    event NewbieOrbitParamsUpdated(
        bool newbieEnabled,
        bool hardCutoffEnabled,
        uint256 newbieDuration,
        uint256 newbieFuelCap,
        uint256 maxAgeSeconds,
        uint256 minRateBps
    );

    constructor(
        address _pioneerShip,
        address _fleetState,
        address _fuel,
        address _cargoLedger,
        address _gameConfig
    ) Ownable(msg.sender) {
        pioneerShip = PioneerShipNFT(_pioneerShip);
        fleetState = IFleetState(_fleetState);
        fuel = FuelToken(_fuel);
        cargoLedger = ICargoLedger(_cargoLedger);
        gameConfig = GameConfig(_gameConfig);

        poolReserve = gameConfig.mainPoolTotalCapacity();
        lastPoolUpdateAt = uint64(block.timestamp);
    }

    error ParamLocked();
    bool public hardCutoffLocked;
    bool public newbieOrbitLocked;

    function setBoundOutputEnabled(bool enabled) external onlyOwner {
        if (activeMinerCount > 0) revert ParamLocked();
        boundOutputEnabled = enabled;
    }

    function setTriSplitBoundEnabled(bool enabled) external onlyOwner {
        if (activeMinerCount > 0) revert ParamLocked();
        triSplitBoundEnabled = enabled;
    }

    function setTradableOutputEnabled(bool enabled) external onlyOwner {
        if (activeMinerCount > 0) revert ParamLocked();
        tradableOutputEnabled = enabled;
    }

    function setPlanetDocking(address _docking) external onlyOwner {
        planetDocking = _docking;
    }

    function setMainPlanetId(uint256) external onlyOwner {
        revert ParamLocked();
    }

    function setEquilibriumRegenEnabled(bool enabled) external onlyOwner {
        _syncPool();
        equilibriumRegenEnabled = enabled;
    }

    function setNewbieOrbitEnabled(bool enabled) external onlyOwner {
        if (newbieOrbitLocked || activeMinerCount > 0) revert ParamLocked();
        newbieOrbitLocked = true;
        _syncPool();
        newbieOrbitEnabled = enabled;
        paramEpoch += 1;
        epochSnapshots[paramEpoch] = PoolEpochSnapshot({
            startedAt: uint64(block.timestamp),
            regenBasePerMinerPerHour: regenBasePerActiveMinerPerHour,
            maxAccountAgeSeconds: maxAccountAgeSeconds,
            minEligibilityRateBps: minEligibilityRateBps
        });
        emit NewbieOrbitParamsUpdated(
            newbieOrbitEnabled, hardAgeCutoffEnabled, newbieOrbitDuration, newbieOrbitFuelCap, maxAccountAgeSeconds, minEligibilityRateBps
        );
    }

    uint64 public hardCutoffEnabledAt;

    function setHardAgeCutoffEnabled(bool enabled) external onlyOwner {
        if (hardCutoffLocked || activeMinerCount > 0) revert ParamLocked();
        hardCutoffLocked = true;
        _syncPool();
        if (enabled && !hardAgeCutoffEnabled) {
            hardCutoffEnabledAt = uint64(block.timestamp);
        }
        hardAgeCutoffEnabled = enabled;
        paramEpoch += 1;
        epochSnapshots[paramEpoch] = PoolEpochSnapshot({
            startedAt: uint64(block.timestamp),
            regenBasePerMinerPerHour: regenBasePerActiveMinerPerHour,
            maxAccountAgeSeconds: maxAccountAgeSeconds,
            minEligibilityRateBps: minEligibilityRateBps
        });
        emit NewbieOrbitParamsUpdated(
            newbieOrbitEnabled, hardAgeCutoffEnabled, newbieOrbitDuration, newbieOrbitFuelCap, maxAccountAgeSeconds, minEligibilityRateBps
        );
    }

    function setNewbieAndCutoffParams(
        uint256 _newbieDuration,
        uint256 _newbieFuelCap,
        uint256 _maxAgeSeconds,
        uint256 _minRateBps
    ) external onlyOwner {
        if (newbieOrbitLocked || activeMinerCount > 0) revert ParamLocked();
        newbieOrbitLocked = true;
        if (
            _newbieDuration < 1 days || _newbieDuration > 90 days || _newbieFuelCap < 100e18 || _newbieFuelCap > 100_000e18
                || _maxAgeSeconds < 1 days || _maxAgeSeconds > 365 days
                || _minRateBps > BPS_DENOMINATOR
        ) {
            revert InvalidPoolParamBounds();
        }
        _syncPool();
        newbieOrbitDuration = _newbieDuration;
        newbieOrbitFuelCap = _newbieFuelCap;
        maxAccountAgeSeconds = _maxAgeSeconds;
        minEligibilityRateBps = _minRateBps;
        paramEpoch += 1;
        epochSnapshots[paramEpoch] = PoolEpochSnapshot({
            startedAt: uint64(block.timestamp),
            regenBasePerMinerPerHour: regenBasePerActiveMinerPerHour,
            maxAccountAgeSeconds: _maxAgeSeconds,
            minEligibilityRateBps: _minRateBps
        });
        emit NewbieOrbitParamsUpdated(
            newbieOrbitEnabled, hardAgeCutoffEnabled, _newbieDuration, _newbieFuelCap, _maxAgeSeconds, _minRateBps
        );
    }

    /// @notice S-28b: Records accountFirstSeenAt on first ship mint to block non-mining virtual berth hoarding.
    function recordAccountFirstSeen(address player) external {
        if (msg.sender != owner() && msg.sender != address(pioneerShip) && msg.sender != address(fleetState)) {
            revert UnauthorizedDockHookCaller(msg.sender);
        }
        if (accountFirstSeenAt[player] == 0) {
            accountFirstSeenAt[player] = uint64(block.timestamp);
        }
    }

    /// @notice S-26a: True only while address is in first 14 days AND cumulative main-pool claim < 800 FUEL equiv.
    function isInNewbieOrbit(address player) public view returns (bool) {
        if (!newbieOrbitEnabled) return false;
        uint64 firstSeen = accountFirstSeenAt[player];
        if (firstSeen == 0) return true;
        return (block.timestamp < uint256(firstSeen) + newbieOrbitDuration)
            && (accountTotalClaimed[player] < newbieOrbitFuelCap);
    }

    function _effectiveNewbieEndAt(address player) internal view returns (uint256) {
        uint64 firstSeen = accountFirstSeenAt[player];
        uint256 curEnd = (!newbieOrbitEnabled || firstSeen == 0) ? 0 : uint256(firstSeen) + newbieOrbitDuration;
        uint256 lockedEnd = uint256(sessionLockedNewbieEndAt[player]);
        return lockedEnd > curEnd ? lockedEnd : curEnd;
    }

    function _isSessionNewbieEligible(address player) internal view returns (bool) {
        if (isInNewbieOrbit(player)) return true;
        if (!miners[player].active) return false;
        uint64 lockedEnd = sessionLockedNewbieEndAt[player];
        return lockedEnd != 0 && block.timestamp < uint256(lockedEnd) && accountTotalClaimed[player] < newbieOrbitFuelCap;
    }

    /// @notice S-11a: False once account age > 45 days OR decayed rate < 10% of base rate.
    function isEligibleForMainPool(address player) public view returns (bool) {
        if (!hardAgeCutoffEnabled) return true;
        uint64 firstSeen = accountFirstSeenAt[player];
        if (firstSeen > 0 && block.timestamp > uint256(firstSeen) + maxAccountAgeSeconds) {
            return false;
        }
        uint256 baseRate = gameConfig.mainPoolBaseRatePerHour();
        if (baseRate > 0) {
            uint256 rawRate = _computeRawRate(player);
            if (rawRate * BPS_DENOMINATOR < baseRate * minEligibilityRateBps) {
                return false;
            }
        }
        return true;
    }

    function setEquilibriumRegenParams(
        uint256,
        uint256,
        uint256,
        uint256,
        uint256,
        uint256
    ) external onlyOwner {
        revert ParamLocked();
    }

    /// @notice S-10a: Water-level factor in bps (<20% => 1.5x, >80% => 0.5x, otherwise 1.0x).
    function getCurrentRegenFactorBps() public view returns (uint256) {
        uint256 totalCap = gameConfig.mainPoolTotalCapacity();
        if (totalCap == 0) return midWaterFactorBps;
        uint256 reserve = Math.min(poolReserve, totalCap);
        if (reserve * BPS_DENOMINATOR < totalCap * lowWaterThresholdBps) {
            return lowWaterFactorBps;
        }
        if (reserve * BPS_DENOMINATOR > totalCap * highWaterThresholdBps) {
            return highWaterFactorBps;
        }
        return midWaterFactorBps;
    }

    /// @notice S-10a: Hourly pool regeneration under the parameterized equilibrium formula.
    function getCurrentRegenPerHour() public view returns (uint256) {
        if (equilibriumRegenEnabled) {
            if (activeMinerCount == 0 || regenBasePerActiveMinerPerHour == 0) return 0;
            uint256 baseHourly = activeMinerCount * regenBasePerActiveMinerPerHour;
            return Math.mulDiv(baseHourly, getCurrentRegenFactorBps(), BPS_DENOMINATOR);
        }
        uint256 regenBps = gameConfig.mainPoolRegenBps();
        if (triSplitBoundEnabled) {
            uint256 totalCap = gameConfig.mainPoolTotalCapacity();
            uint256 regenPerPeriod = Math.mulDiv(totalCap, regenBps, BPS_DENOMINATOR);
            return Math.mulDiv(regenPerPeriod, 1 hours, REGEN_PERIOD);
        }
        return Math.mulDiv(gameConfig.mainPoolBaseRatePerHour(), regenBps, BPS_DENOMINATOR);
    }

    /// @notice R-08 docking hook invoked by `FleetStateMachine` whenever a fleet's `dockedPlanetId` changes.
    ///         Freezes accrual upon leaving `mainPlanetId` and resumes from `block.timestamp` upon returning,
    ///         so time spent docked at outer planets or in space never accrues main-pool rewards.
    function onFleetDockedPlanetChanged(uint256 fleetId, uint256 prevPlanetId, uint256 newPlanetId) external {
        if (msg.sender != address(fleetState)) revert UnauthorizedDockHookCaller(msg.sender);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        MinerSession storage s = miners[info.owner];
        if (!s.active || s.fleetId != fleetId) return;

        if (prevPlanetId == mainPlanetId && newPlanetId != mainPlanetId) {
            _syncPool();
            uint256 delta = _computeElapsedRewardTo(info.owner, s.lastClaimAt, uint64(block.timestamp), poolReserve);
            if (delta > 0) {
                poolReserve -= delta;
                bool inNewbie = _isSessionNewbieEligible(info.owner)
                    || (accountFirstSeenAt[info.owner] != 0 && uint256(s.lastClaimAt) < _effectiveNewbieEndAt(info.owner));
                if (inNewbie) {
                    accruedBound[info.owner] += delta;
                } else {
                    accruedTradable[info.owner] += delta;
                }
                s.accruedReward = accruedBound[info.owner] + accruedTradable[info.owner];
            }
            s.lastClaimAt = uint64(block.timestamp);
        } else if (prevPlanetId != mainPlanetId && newPlanetId == mainPlanetId) {
            uint256 newbieEnd = _effectiveNewbieEndAt(info.owner);
            if (newbieEnd > s.lastClaimAt && accountTotalClaimed[info.owner] < newbieOrbitFuelCap && block.timestamp > s.lastClaimAt) {
                _syncPool();
                uint64 clampedTo = block.timestamp < newbieEnd ? uint64(block.timestamp) : uint64(newbieEnd);
                uint256 delta = _computeElapsedRewardTo(info.owner, s.lastClaimAt, clampedTo, poolReserve);
                if (delta > 0) {
                    poolReserve -= delta;
                    accruedBound[info.owner] += delta;
                    s.accruedReward = accruedBound[info.owner] + accruedTradable[info.owner];
                }
            }
            s.lastClaimAt = uint64(block.timestamp);
        }
    }

    /// @notice Pure lazy view of current main-pool reserve.
    ///         - Legacy mode: regenerates `mainPoolRegenBps` of `mainPoolBaseRatePerHour` per hour.
    ///         - R-06 v5.8 tri-split mode: regenerates 10% (`mainPoolRegenBps`) of `mainPoolTotalCapacity` per 7 days,
    ///           using overflow-safe `Math.mulDiv`.
    function currentPoolReserve() public view returns (uint256) {
        uint256 totalCap = gameConfig.mainPoolTotalCapacity();
        if (poolReserve >= totalCap || block.timestamp <= lastPoolUpdateAt) {
            return poolReserve;
        }
        uint256 elapsed = block.timestamp - uint256(lastPoolUpdateAt);
        uint256 maxNeeded = totalCap - poolReserve;
        uint256 regenerated;
        if (equilibriumRegenEnabled) {
            uint256 regenPerHour = getCurrentRegenPerHour();
            if (regenPerHour == 0) return poolReserve;
            uint256 maxUsefulElapsed = Math.mulDiv(maxNeeded, 1 hours, regenPerHour) + 1 hours;
            uint256 boundedElapsed = Math.min(elapsed, maxUsefulElapsed);
            regenerated = Math.mulDiv(regenPerHour, boundedElapsed, 1 hours);
        } else {
            if (triSplitBoundEnabled) {
                uint256 capBpsSec = gameConfig.integrateMainPoolCapRegen(lastPoolUpdateAt, uint64(block.timestamp));
                regenerated = Math.mulDiv(capBpsSec, 1e18, BPS_DENOMINATOR * REGEN_PERIOD);
            } else {
                uint256 bpsSeconds = gameConfig.integrateMainPoolRegenBps(lastPoolUpdateAt, uint64(block.timestamp));
                uint256 baseRate = gameConfig.mainPoolBaseRatePerHour();
                regenerated = Math.mulDiv(baseRate, bpsSeconds, BPS_DENOMINATOR * 1 hours);
            }
        }
        if (regenerated >= maxNeeded) {
            return totalCap;
        }
        return poolReserve + regenerated;
    }

    /// @notice Observable view (PRD v5.7.2/v5.8): `rate = baseRate * H / (H + ageBlocks)` using overflow-safe integer math.
    function _computeRawRate(address player) internal view returns (uint256) {
        uint256 baseRate = gameConfig.mainPoolBaseRatePerHour();
        uint256 halfLife = gameConfig.getConfig().halfLifeBlocks;
        uint256 created = accountCreatedBlock[player];
        if (created == 0 || block.number <= created || halfLife == 0) {
            return baseRate;
        }
        uint256 ageBlocks = block.number - created;
        return Math.mulDiv(baseRate, halfLife, halfLife + ageBlocks);
    }

    function getCurrentMainPoolRate(address player) public view returns (uint256) {
        if (!isEligibleForMainPool(player)) return 0;
        return _computeRawRate(player);
    }

    /// @notice Pure lazy view of pending main-pool reward for `player`, capped by live pool reserve.
    ///         R-08: only accrues live time while the Pioneer fleet is docked at `mainPlanetId`.
    function _effectiveMaxAgeSeconds(address player) internal view returns (uint256) {
        uint256 locked = sessionLockedMaxAgeSeconds[player];
        return locked > maxAccountAgeSeconds ? locked : maxAccountAgeSeconds;
    }

    function _isRateEligibleNonRetroactive(address player, uint64 fromTs) internal view returns (bool) {
        if (!hardAgeCutoffEnabled) return true;
        uint256 effMinBps = sessionLockedMinRateBps[player] > 0 && sessionLockedMinRateBps[player] < minEligibilityRateBps
            ? sessionLockedMinRateBps[player]
            : minEligibilityRateBps;
        uint256 halfLife = gameConfig.effectiveHalfLifeBlocks(fromTs);
        uint256 created = accountCreatedBlock[player];
        if (created == 0 || block.number <= created || halfLife == 0) return true;
        uint256 ageBlocks = block.number - created;
        return halfLife * BPS_DENOMINATOR >= (halfLife + ageBlocks) * effMinBps;
    }

    function _computeBerthClampedElapsed(address player, uint256 fleetId, uint64 fromTs, uint256 reserveCap)
        internal
        view
        returns (uint256)
    {
        if (block.timestamp <= fromTs || reserveCap == 0) return 0;
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.dockedPlanetId == mainPlanetId) {
            return _computeElapsedRewardTo(player, fromTs, uint64(block.timestamp), reserveCap);
        }
        uint256 newbieEnd = _effectiveNewbieEndAt(player);
        if (newbieEnd > fromTs && accountTotalClaimed[player] < newbieOrbitFuelCap) {
            uint64 clampedTo = block.timestamp < newbieEnd ? uint64(block.timestamp) : uint64(newbieEnd);
            return _computeElapsedRewardTo(player, fromTs, clampedTo, reserveCap);
        }
        return 0;
    }

    function _isHardCutoffReached(address player, uint64 fromTs) internal view returns (bool) {
        if (!hardAgeCutoffEnabled) return false;
        uint64 firstSeen = accountFirstSeenAt[player];
        if (firstSeen > 0) {
            uint256 cutoff = uint256(firstSeen) + _effectiveMaxAgeSeconds(player);
            if (hardCutoffEnabledAt > cutoff) cutoff = uint256(hardCutoffEnabledAt);
            if (block.timestamp > cutoff) return true;
        }
        return !_isRateEligibleNonRetroactive(player, fromTs);
    }

    function pendingMainPoolReward(address player) public view returns (uint256) {
        MinerSession memory s = miners[player];
        if (!s.active) return 0;
        if (_isHardCutoffReached(player, s.lastClaimAt)) return 0;
        uint256 liveReserve = currentPoolReserve();
        uint256 live = _computeBerthClampedElapsed(player, s.fleetId, s.lastClaimAt, liveReserve);
        return s.accruedReward + live;
    }

    function _computeElapsedRewardTo(address player, uint64 fromTs, uint64 toTs, uint256 reserveCap) internal view returns (uint256) {
        if (toTs <= fromTs || reserveCap == 0) return 0;
        if (!_isRateEligibleNonRetroactive(player, fromTs)) return 0;
        if (hardAgeCutoffEnabled) {
            uint64 firstSeen = accountFirstSeenAt[player];
            if (firstSeen > 0) {
                uint256 cutoff = uint256(firstSeen) + _effectiveMaxAgeSeconds(player);
                if (hardCutoffEnabledAt > cutoff) cutoff = uint256(hardCutoffEnabledAt);
                if (fromTs >= cutoff) return 0;
                if (toTs > cutoff) toTs = uint64(cutoff);
            }
        }
        uint256 rateSeconds = gameConfig.integrateMainPoolBaseRate(fromTs, toTs);
        if (rateSeconds == 0) return 0;
        uint256 halfLife = gameConfig.effectiveHalfLifeBlocks(fromTs);
        uint256 created = accountCreatedBlock[player];
        uint256 rawReward;
        if (created == 0 || block.number <= created || halfLife == 0) {
            rawReward = rateSeconds / 1 hours;
        } else {
            uint256 ageBlocks = block.number - created;
            rawReward = Math.mulDiv(rateSeconds, halfLife, (halfLife + ageBlocks) * 1 hours);
        }
        return Math.min(rawReward, reserveCap);
    }

    /// @notice Pure lazy view of R-06 v5.8 3-way bound split (6 FUEL + 8 Silicon + 4 Crystal / hr)
    ///         with automatic truncation to remaining Pioneer cargo weight cap (1,000) so claims never deadlock.
    function pendingTriSplitReward(address player)
        public
        view
        returns (uint256 fuelOut, uint256 siliconOut, uint256 crystalOut, uint256 poolUnits)
    {
        MinerSession memory s = miners[player];
        poolUnits = pendingMainPoolReward(player);
        if (poolUnits == 0) return (0, 0, 0, 0);

        fuelOut = Math.mulDiv(poolUnits, TRI_FUEL_SHARE, TRI_TOTAL_SHARES);
        uint256 rawSilicon = Math.mulDiv(poolUnits, TRI_SILICON_SHARE, TRI_TOTAL_SHARES * 1e18);
        uint256 rawCrystal = Math.mulDiv(poolUnits, TRI_CRYSTAL_SHARE, TRI_TOTAL_SHARES * 1e18);

        (siliconOut, crystalOut) = _truncateMineralsToCargoCap(s.fleetId, rawSilicon, rawCrystal);
    }

    /// @notice Starts main-pool mining: one ship per wallet, strictly restricted to the caller's Pioneer Ship fleet.
    function startMining(uint256 fleetId) external {
        if (address(cargoLedger) != address(0) && CargoLedger(address(cargoLedger)).isTowImpoundZone(fleetId)) {
            revert TowImpoundedCannotClaimMainPool(fleetId);
        }
        if (IFleetHoverImpoundReader(address(fleetState)).isHoverImpounded(fleetId)) {
            revert TowImpoundedCannotClaimMainPool(fleetId);
        }
        IFleetHoverImpoundReader(address(fleetState)).requireActiveAndNotLocked(fleetId);
        if (miners[msg.sender].active) revert AlreadyMiningInMainPool(msg.sender);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);

        uint256 pioneerToken = pioneerShip.pioneerTokenOf(msg.sender);
        uint256 pioneerFleet = pioneerShip.pioneerFleetOf(msg.sender);
        if (pioneerToken == 0 || fleetId != pioneerFleet) {
            revert OnlyPioneerFleetAllowed(fleetId);
        }

        if (!isEligibleForMainPool(msg.sender)) {
            revert MainPoolEligibilityExpired(msg.sender);
        }
        if (accountFirstSeenAt[msg.sender] == 0) {
            accountFirstSeenAt[msg.sender] = uint64(block.timestamp);
        }
        if (!isInNewbieOrbit(msg.sender) && info.dockedPlanetId != mainPlanetId) {
            revert FleetNotDockedAtMainPlanet(fleetId, info.dockedPlanetId, mainPlanetId);
        }
        if (info.state == IFleetState.FleetState.Stealth) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        } else if (info.state != IFleetState.FleetState.IdleExposed) {
            revert FleetNotEligibleToMine(fleetId, info.state);
        }

        _syncPool();

        if (accountCreatedBlock[msg.sender] == 0) {
            accountCreatedBlock[msg.sender] = block.number;
        }

        uint64 nowTs = uint64(block.timestamp);
        delete accruedBound[msg.sender];
        delete accruedTradable[msg.sender];
        sessionLockedNewbieEndAt[msg.sender] = isInNewbieOrbit(msg.sender)
            ? uint64(uint256(accountFirstSeenAt[msg.sender]) + newbieOrbitDuration)
            : 0;
        sessionLockedMaxAgeSeconds[msg.sender] = maxAccountAgeSeconds;
        sessionLockedMinRateBps[msg.sender] = minEligibilityRateBps;
        miners[msg.sender] = MinerSession({
            fleetId: fleetId,
            startedAt: nowTs,
            lastClaimAt: nowTs,
            accruedReward: 0,
            active: true
        });
        activeMinerCount += 1;

        fleetState.touchAction(fleetId);
        emit MainPoolMiningStarted(msg.sender, fleetId, accountCreatedBlock[msg.sender]);
    }

    /// @notice Claims accrued main-pool yield. When `triSplitBoundEnabled` is true, credits 3-way bound
    ///         (6 FUEL + 8 Silicon + 4 Crystal / hr) with cargo-cap auto-truncation.
    function claimMainPoolReward() external returns (uint256 reward) {
        (reward,,,) = _claimCore(msg.sender);
    }

    /// @notice Explicit R-06 v5.8 3-way bound claim returning `(fuelBound, siliconBound, crystalBound)`.
    function claimTriSplitReward() external returns (uint256 fuelBound, uint256 siliconBound, uint256 crystalBound) {
        (, fuelBound, siliconBound, crystalBound) = _claimCore(msg.sender);
    }

    function stopMining() external {
        MinerSession storage s = miners[msg.sender];
        if (!s.active) revert NotMiningInMainPool(msg.sender);
        IFleetHoverImpoundReader(address(fleetState)).requireActiveAndNotLocked(s.fleetId);
        uint256 fid = s.fleetId;
        bool inNewbie = _isSessionNewbieEligible(msg.sender);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fid);
        bool canCredit = (inNewbie || info.dockedPlanetId == mainPlanetId)
            && info.state == IFleetState.FleetState.IdleExposed
            && (pioneerShip.pioneerTokenOf(msg.sender) != 0 && fid == pioneerShip.pioneerFleetOf(msg.sender))
            && !IFleetHoverImpoundReader(address(fleetState)).isHoverImpounded(fid)
            && (address(cargoLedger) == address(0) || !CargoLedger(address(cargoLedger)).isTowImpoundZone(fid));
        uint256 settled = 0;
        if (canCredit && pendingMainPoolReward(msg.sender) > 0) {
            (settled,,,) = _claimCore(msg.sender);
        } else {
            // S-36: Settle only already-reserved saved accrual + berth-clamped pre-graduation elapsed (never undocked post-graduation time)
            (settled,,,) = _settleAndCreditDirect(msg.sender, fid, inNewbie);
            if (!isInNewbieOrbit(msg.sender) && planetDocking != address(0)) {
                IPlanetDockingBerthReleaseMPP(planetDocking).detachGraduatedVirtualBerth(fid);
            }
        }
        delete accruedBound[msg.sender];
        delete accruedTradable[msg.sender];
        delete miners[msg.sender];
        delete sessionLockedNewbieEndAt[msg.sender];
        if (activeMinerCount > 0) activeMinerCount -= 1;
        emit MainPoolMiningStopped(msg.sender, fid, settled);
    }

    function _settleAndCreditDirect(address player, uint256 fleetId, bool inNewbie)
        internal
        returns (uint256 reward, uint256 fuelBound, uint256 siliconBound, uint256 crystalBound)
    {
        _syncPool();
        uint256 boundPart;
        uint256 tradablePart;
        (boundPart, tradablePart) = _consumeClaimAccrual(player, fleetId, inNewbie);
        reward = boundPart + tradablePart;
        miners[player].lastClaimAt = uint64(block.timestamp);
        if (reward > 0) {
            if (triSplitBoundEnabled) {
                bool truncated;
                (fuelBound, siliconBound, crystalBound, truncated) =
                    _creditTriSplit(player, fleetId, reward, tradablePart);
                if (truncated) {
                    uint256 creditedSum = fuelBound + (siliconBound + crystalBound) * 1e18;
                    uint256 actualCredited = creditedSum < reward ? creditedSum : reward;
                    accountTotalClaimed[player] += actualCredited;
                    // S-36: Return uncredited truncation delta back to poolReserve (no reserve deletion)
                    uint256 uncredited = reward - actualCredited;
                    if (uncredited > 0) {
                        uint256 cap = gameConfig.mainPoolTotalCapacity();
                        poolReserve = poolReserve + uncredited > cap ? cap : poolReserve + uncredited;
                    }
                } else {
                    accountTotalClaimed[player] += reward;
                }
                emit MainPoolTriSplitClaimed(
                    player, fleetId, fuelBound, siliconBound, crystalBound, poolReserve, truncated
                );
            } else {
                accountTotalClaimed[player] += reward;
                fuelBound = reward;
                uint256 effBound = (boundOutputEnabled && !tradableOutputEnabled) ? reward : boundPart;
                uint256 effTrad = reward - effBound;
                if (effBound > 0) {
                    if (address(cargoLedger) == address(0)) revert CargoLedgerNotConfigured();
                    CargoLedger(address(cargoLedger)).creditBound(player, 0, effBound);
                }
                if (effTrad > 0) {
                    fuel.mint(player, effTrad);
                }
            }
            emit MainPoolRewardClaimed(player, fleetId, reward, poolReserve);
        }
    }

    /// @notice Abandon-reset (PRD v5.7.2): resets `accountCreatedBlock` to recover base rate ONLY when
    ///         caller has zero Active/InTransit (non-Derelict) fleets; zeroes all fleet cargo & forfeits unclaimed yield.
    function abandonAndResetAccount() external {
        uint256 activeCount = fleetState.getActiveFleetCount(msg.sender);
        if (activeCount > 0) {
            revert ActiveFleetsRemaining(msg.sender, activeCount);
        }

        uint256[] memory fleetIds = fleetState.getOwnerFleets(msg.sender);
        for (uint256 i = 0; i < fleetIds.length; ++i) {
            cargoLedger.clearFleetCargo(fleetIds[i]);
            if (planetDocking != address(0)) {
                IPlanetDockingBerthReleaseMPP(planetDocking).releaseDerelictBerth(fleetIds[i]);
            }
        }

        uint256 forfeited = pendingMainPoolReward(msg.sender);
        if (miners[msg.sender].active) {
            _syncPool();
            uint256 reserved = miners[msg.sender].accruedReward;
            if (reserved > 0) {
                uint256 cap = gameConfig.mainPoolTotalCapacity();
                poolReserve = poolReserve + reserved > cap ? cap : poolReserve + reserved;
            }
            delete miners[msg.sender];
            delete accruedBound[msg.sender];
            delete accruedTradable[msg.sender];
            if (activeMinerCount > 0) activeMinerCount -= 1;
        }

        accountCreatedBlock[msg.sender] = block.number;
        if (pioneerShip.mainPlanetPool() == address(this)) {
            pioneerShip.resetOnboardingAfterAbandon(msg.sender);
        }
        emit AccountAbandonedAndReset(msg.sender, block.number, forfeited);
    }


    function _consumeClaimAccrual(address player, uint256 fleetId, bool inNewbie)
        internal
        returns (uint256 boundPart, uint256 tradablePart)
    {
        MinerSession storage s = miners[player];
        if (_isHardCutoffReached(player, s.lastClaimAt)) {
            uint256 voided = accruedBound[player] + accruedTradable[player];
            if (voided > 0) {
                uint256 cap = gameConfig.mainPoolTotalCapacity();
                poolReserve = poolReserve + voided > cap ? cap : poolReserve + voided;
            }
            accruedBound[player] = 0;
            accruedTradable[player] = 0;
            s.accruedReward = 0;
            return (0, 0);
        }
        bool forceBound = inNewbie
            || (accountFirstSeenAt[player] != 0 && uint256(s.lastClaimAt) < _effectiveNewbieEndAt(player));
        uint256 savedBound = accruedBound[player];
        uint256 savedTrad = accruedTradable[player];
        uint256 liveDelta = _computeBerthClampedElapsed(player, fleetId, s.lastClaimAt, poolReserve);
        if (liveDelta > 0) {
            poolReserve -= liveDelta;
        }
        boundPart = savedBound + (forceBound ? liveDelta : 0);
        tradablePart = savedTrad + (forceBound ? 0 : liveDelta);
        accruedBound[player] = 0;
        accruedTradable[player] = 0;
        s.accruedReward = 0;
    }

    function _claimCore(address player)
        internal
        returns (uint256 reward, uint256 fuelBound, uint256 siliconBound, uint256 crystalBound)
    {
        MinerSession storage s = miners[player];
        if (!s.active) revert NotMiningInMainPool(player);
        if (address(cargoLedger) != address(0) && CargoLedger(address(cargoLedger)).isTowImpoundZone(s.fleetId)) {
            revert TowImpoundedCannotClaimMainPool(s.fleetId);
        }
        if (IFleetHoverImpoundReader(address(fleetState)).isHoverImpounded(s.fleetId)) {
            revert TowImpoundedCannotClaimMainPool(s.fleetId);
        }
        IFleetHoverImpoundReader(address(fleetState)).requireActiveAndNotLocked(s.fleetId);

        if (!isEligibleForMainPool(player) && pendingMainPoolReward(player) == 0) {
            revert MainPoolEligibilityExpired(player);
        }
        if (pioneerShip.pioneerTokenOf(player) == 0 || s.fleetId != pioneerShip.pioneerFleetOf(player)) {
            revert EmptyFleet(s.fleetId);
        }
        bool inNewbie = _isSessionNewbieEligible(player);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(s.fleetId);
        bool detachedGraduatedVirtual = false;
        if (!inNewbie && info.dockedPlanetId == mainPlanetId && planetDocking != address(0)) {
            detachedGraduatedVirtual = IPlanetDockingBerthReleaseMPP(planetDocking).detachGraduatedVirtualBerth(s.fleetId);
            if (detachedGraduatedVirtual) {
                info = fleetState.getFleetInfo(s.fleetId);
            }
        }
        if (!inNewbie && info.dockedPlanetId != mainPlanetId && !detachedGraduatedVirtual) {
            revert FleetNotDockedAtMainPlanet(s.fleetId, info.dockedPlanetId, mainPlanetId);
        }
        if (info.state != IFleetState.FleetState.IdleExposed) {
            revert FleetNotEligibleToMine(s.fleetId, info.state);
        }

        (reward, fuelBound, siliconBound, crystalBound) = _settleAndCreditDirect(player, s.fleetId, inNewbie);

        if (!isInNewbieOrbit(player) && planetDocking != address(0)) {
            IPlanetDockingBerthReleaseMPP(planetDocking).detachGraduatedVirtualBerth(s.fleetId);
        }

        fleetState.touchAction(s.fleetId);
        if (reward == 0) {
            emit MainPoolRewardClaimed(player, s.fleetId, 0, poolReserve);
        }
    }

    function _creditTriSplit(address player, uint256 fleetId, uint256 reward, uint256 tradablePart)
        internal
        returns (uint256 fuelOut, uint256 silOut, uint256 cryOut, bool truncated)
    {
        fuelOut = Math.mulDiv(reward, TRI_FUEL_SHARE, TRI_TOTAL_SHARES);
        {
            uint256 rawSil = Math.mulDiv(reward, TRI_SILICON_SHARE, TRI_TOTAL_SHARES * 1e18);
            uint256 rawCry = Math.mulDiv(reward, TRI_CRYSTAL_SHARE, TRI_TOTAL_SHARES * 1e18);
            (silOut, cryOut) = _truncateMineralsToCargoCap(fleetId, rawSil, rawCry);
            truncated = (silOut < rawSil || cryOut < rawCry);
        }

        uint256 tradRatioNum = tradableOutputEnabled ? tradablePart : 0;
        uint256 tradFuel = Math.mulDiv(fuelOut, tradRatioNum, reward);
        uint256 tradSil = Math.mulDiv(silOut, tradRatioNum, reward);
        uint256 tradCry = Math.mulDiv(cryOut, tradRatioNum, reward);

        if (fuelOut > tradFuel || silOut > tradSil || cryOut > tradCry) {
            if (address(cargoLedger) == address(0)) revert CargoLedgerNotConfigured();
            CargoLedger ledger = CargoLedger(address(cargoLedger));
            if (fuelOut > tradFuel) ledger.creditBound(player, 0, fuelOut - tradFuel);
            if (silOut > tradSil) ledger.creditBound(player, RES_SILICON, silOut - tradSil);
            if (cryOut > tradCry) ledger.creditBound(player, RES_CRYSTAL, cryOut - tradCry);
        }
        if (tradFuel > 0) fuel.mint(player, tradFuel);
        if (tradSil > 0 || tradCry > 0) {
            if (address(cargoLedger) == address(0)) revert CargoLedgerNotConfigured();
            if (tradSil > 0) cargoLedger.creditFleetCargo(fleetId, RES_SILICON, tradSil);
            if (tradCry > 0) cargoLedger.creditFleetCargo(fleetId, RES_CRYSTAL, tradCry);
        }
    }

    /// @dev Auto-truncates mineral output against the Pioneer ship's remaining cargo weight cap (1,000)
    ///      so claiming never reverts / deadlocks when the cargo hold is near or at capacity.
    function _truncateMineralsToCargoCap(uint256 fleetId, uint256 rawSilicon, uint256 rawCrystal)
        internal
        view
        returns (uint256 siliconOut, uint256 crystalOut)
    {
        (,, uint256 usedWeight, uint256 maxWeight) = cargoLedger.getCargoUsage(fleetId);
        uint256 remWeight = maxWeight > usedWeight ? maxWeight - usedWeight : 0;
        if (remWeight == 0) return (0, 0);

        uint256 maxSilByWeight = remWeight / SILICON_WEIGHT;
        siliconOut = Math.min(rawSilicon, maxSilByWeight);
        remWeight -= siliconOut * SILICON_WEIGHT;

        uint256 maxCryByWeight = remWeight / CRYSTAL_WEIGHT;
        crystalOut = Math.min(rawCrystal, maxCryByWeight);
    }

    function _syncPool() internal {
        poolReserve = currentPoolReserve();
        lastPoolUpdateAt = uint64(block.timestamp);
    }
}
