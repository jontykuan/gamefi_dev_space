// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title GameConfig
/// @notice Centralized configurable storage for Project Aether economic and gameplay parameters.
///         Defaults reflect the 2026-12-17 finalized owner rulings; only owner can update.
contract GameConfig is Ownable {
    uint256 public constant MAX_ROSTER_SIZE = 10;

    struct Config {
        uint256 starterFuelGrant;
        uint256 pioneerMintCost;
        uint256 fleetBuildFuelCost;
        uint256 halfLifeBlocks;
        uint256 commRadius;
        uint256[4] dailyQuotas;
        uint256 timeFactor;
        uint256 derelictIdleDays;
        uint256 extractorBaseRatePerHour;
    }

    Config private _config;

    // Additional finalized parameters (2026-12-17)
    uint256[4] private _commRadii;
    uint256 public defaultCargoCapacity;
    uint256 public towCostFuel;
    uint256 public mainPoolBaseRatePerHour;
    uint256 public mainPoolTotalCapacity;
    uint256 public mainPoolRegenBps;
    uint256 public maxDockingFeePerHour;
    uint256 public maxRosterSize;
    // R-08 Economic Calibration parameters
    uint256 public veinRegenBps;
    uint256 public marketBaseTaxBps;
    uint256 public mainPlanetTradeTaxBps;
    bool public mainPlanetTradeEnabled;

    struct RateEpoch {
        uint64 effectiveAt;
        uint256 value;
    }

    RateEpoch[] private _mainPoolRateEpochs;
    RateEpoch[] private _extractorRateEpochs;
    RateEpoch[] private _derelictIdleDaysEpochs;
    RateEpoch[] private _halfLifeBlocksEpochs;
    RateEpoch[] private _mainPoolRegenBpsEpochs;
    RateEpoch[] private _veinRegenBpsEpochs;
    RateEpoch[] private _mainPoolCapRegenEpochs;
    uint256 public constant MAX_EPOCHS = 64;

    // S-28d/S-30b: Exact pruned-epoch prefix-sum archive so pruning oldest epochs preserves exact piecewise integrals
    struct PrunedEpoch {
        uint64 effectiveAt;
        uint256 value;
        uint256 cumIntegral;
    }
    mapping(uint8 => uint64) private _prunedStart;
    mapping(uint8 => uint64) private _prunedUntil;
    mapping(uint8 => uint256) private _prunedIntegral;
    mapping(uint8 => uint256) private _prunedMaxVal;
    mapping(uint8 => PrunedEpoch[]) private _prunedHistory;

    event GameConfigUpdated(address indexed updater);

    constructor() Ownable(msg.sender) {
        _config = Config({
            starterFuelGrant: 100e18,
            pioneerMintCost: 20e18,
            fleetBuildFuelCost: 150e18,
            halfLifeBlocks: 604_800, // S-11a: compressed to 14 days (14-21d window at Base 2s/block)
            commRadius: 100,
            dailyQuotas: [uint256(0), 1_000, 5_000, 25_000],
            timeFactor: 6, // 100 units * 6s = 600s (10 min)
            derelictIdleDays: 7, // Closed beta 7 days; mainnet 30 days via config update
            extractorBaseRatePerHour: 10
        });
        _commRadii = [uint256(50), 100, 500, 1_200];
        defaultCargoCapacity = 1_000;
        towCostFuel = 50e18;
        mainPoolBaseRatePerHour = 18e18; // ~18 FUEL mixed value / hr
        mainPoolTotalCapacity = 10_000_000e18; // S-10a: 10,000,000 main pool total capacity
        mainPoolRegenBps = 1_000; // 10% of base rate
        maxDockingFeePerHour = 10e18; // S-02 protocol cap: 10 FUEL / hr
        maxRosterSize = MAX_ROSTER_SIZE; // S-04a fleet roster cap: 10 ships
        veinRegenBps = 1_500; // R-08: 15% of extraction rate
        marketBaseTaxBps = 200; // R-08: 2% base market trade tax burned
        mainPlanetTradeTaxBps = 7_000; // R-08: 70% main-planet bound trade tax burned
        mainPlanetTradeEnabled = true; // R-08: enabled initially for observation, toggleable off anytime
        uint64 nowTs = uint64(block.timestamp);
        _mainPoolRateEpochs.push(RateEpoch({effectiveAt: nowTs, value: mainPoolBaseRatePerHour}));
        _extractorRateEpochs.push(RateEpoch({effectiveAt: nowTs, value: _config.extractorBaseRatePerHour}));
        _derelictIdleDaysEpochs.push(RateEpoch({effectiveAt: nowTs, value: _config.derelictIdleDays}));
        _halfLifeBlocksEpochs.push(RateEpoch({effectiveAt: nowTs, value: _config.halfLifeBlocks}));
        _mainPoolRegenBpsEpochs.push(RateEpoch({effectiveAt: nowTs, value: mainPoolRegenBps}));
        _veinRegenBpsEpochs.push(RateEpoch({effectiveAt: uint64(block.number), value: veinRegenBps}));
        _mainPoolCapRegenEpochs.push(RateEpoch({effectiveAt: nowTs, value: (mainPoolTotalCapacity / 1e18) * mainPoolRegenBps}));
    }

    function getConfig() external view returns (Config memory) {
        return _config;
    }

    uint256 public constant MIN_DERELICT_IDLE_DAYS = 7;
    uint256 public constant MIN_HALF_LIFE_BLOCKS = 43_200;
    uint256 public constant MIN_TIME_FACTOR = 1;

    error InvalidDerelictIdleDays(uint256 daysValue);
    error InvalidConfigBounds();

    function setConfig(Config calldata next) external onlyOwner {
        if (next.derelictIdleDays < MIN_DERELICT_IDLE_DAYS || next.derelictIdleDays > 365) {
            revert InvalidDerelictIdleDays(next.derelictIdleDays);
        }
        if (
            next.halfLifeBlocks < MIN_HALF_LIFE_BLOCKS || next.halfLifeBlocks > 10_000_000
                || next.timeFactor < MIN_TIME_FACTOR || next.timeFactor > 3_600
                || next.starterFuelGrant > 10_000e18
                || next.pioneerMintCost == 0 || next.pioneerMintCost > 10_000e18
                || next.fleetBuildFuelCost == 0 || next.fleetBuildFuelCost > 100_000e18
                || next.commRadius == 0 || next.commRadius > 100_000
                || next.extractorBaseRatePerHour == 0 || next.extractorBaseRatePerHour > 10_000
        ) {
            revert InvalidConfigBounds();
        }
        for (uint256 i = 0; i < 4; ++i) {
            if (next.dailyQuotas[i] > 10_000_000) revert InvalidConfigBounds();
        }
        uint64 nowTs = uint64(block.timestamp);
        if (next.extractorBaseRatePerHour != _config.extractorBaseRatePerHour) {
            _pushEpoch(1, _extractorRateEpochs, nowTs, next.extractorBaseRatePerHour);
        }
        if (next.derelictIdleDays != _config.derelictIdleDays) {
            _pushEpoch(2, _derelictIdleDaysEpochs, nowTs, next.derelictIdleDays);
        }
        if (next.halfLifeBlocks != _config.halfLifeBlocks) {
            _pushEpoch(3, _halfLifeBlocksEpochs, nowTs, next.halfLifeBlocks);
        }
        _config = next;
        emit GameConfigUpdated(msg.sender);
    }

    function dailyQuotaForLevel(uint8 level) external view returns (uint256) {
        require(level <= 3, "invalid infra level");
        return _config.dailyQuotas[level];
    }

    function commRadiusForLevel(uint8 level) external view returns (uint256) {
        require(level <= 3, "invalid infra level");
        return _commRadii[level];
    }

    function getCommRadii() external view returns (uint256[4] memory) {
        return _commRadii;
    }

    function setCommRadii(uint256[4] calldata nextRadii) external onlyOwner {
        for (uint256 i = 0; i < 4; ++i) {
            if (nextRadii[i] == 0 || nextRadii[i] > 100_000) revert InvalidConfigBounds();
        }
        _commRadii = nextRadii;
        emit GameConfigUpdated(msg.sender);
    }

    function setDefaultCargoCapacity(uint256 nextCap) external onlyOwner {
        if (nextCap == 0 || nextCap > 1_000_000) revert InvalidConfigBounds();
        defaultCargoCapacity = nextCap;
        emit GameConfigUpdated(msg.sender);
    }

    function setTowCostFuel(uint256 nextCost) external onlyOwner {
        if (nextCost > 10_000e18) revert InvalidConfigBounds();
        towCostFuel = nextCost;
        emit GameConfigUpdated(msg.sender);
    }

    function setMainPoolParams(uint256 baseRatePerHour, uint256 totalCapacity, uint256 regenBps) external onlyOwner {
        if (
            baseRatePerHour < 1e18 || baseRatePerHour > 10_000e18
                || totalCapacity < 1_000e18 || totalCapacity > 100_000_000e18
                || regenBps < 100 || regenBps > 10_000
        ) {
            revert InvalidConfigBounds();
        }
        uint64 nowTs = uint64(block.timestamp);
        if (baseRatePerHour != mainPoolBaseRatePerHour) {
            _pushEpoch(0, _mainPoolRateEpochs, nowTs, baseRatePerHour);
        }
        if (regenBps != mainPoolRegenBps) {
            _pushEpoch(4, _mainPoolRegenBpsEpochs, nowTs, regenBps);
        }
        if (totalCapacity != mainPoolTotalCapacity || regenBps != mainPoolRegenBps) {
            _pushEpoch(6, _mainPoolCapRegenEpochs, nowTs, (totalCapacity / 1e18) * regenBps);
        }
        mainPoolBaseRatePerHour = baseRatePerHour;
        mainPoolTotalCapacity = totalCapacity;
        mainPoolRegenBps = regenBps;
        emit GameConfigUpdated(msg.sender);
    }

    function setMaxDockingFeePerHour(uint256 nextMaxFee) external onlyOwner {
        if (nextMaxFee > 1_000e18) revert InvalidConfigBounds();
        maxDockingFeePerHour = nextMaxFee;
        emit GameConfigUpdated(msg.sender);
    }

    function setMaxRosterSize(uint256 nextMax) external onlyOwner {
        _validateBounds(nextMax > 0 && nextMax <= 16);
        maxRosterSize = nextMax;
        emit GameConfigUpdated(msg.sender);
    }

    function setVeinRegenBps(uint256 nextBps) external onlyOwner {
        _validateBounds(nextBps <= 10_000);
        if (nextBps != veinRegenBps) {
            _pushEpoch(5, _veinRegenBpsEpochs, uint64(block.number), nextBps);
        }
        veinRegenBps = nextBps;
        emit GameConfigUpdated(msg.sender);
    }

    uint64 public constant ADMIN_TAX_TIMELOCK = 24 hours;
    uint256 public pendingMarketBaseTaxBps;
    uint64 public pendingMarketBaseTaxEffectiveAt;
    bool public hasPendingMarketBaseTax;

    uint256 public pendingMainPlanetTradeTaxBps;
    uint64 public pendingMainPlanetTradeTaxEffectiveAt;
    bool public hasPendingMainPlanetTradeTax;

    error NoPendingTaxChange();
    error TaxTimelockNotElapsed(uint64 effectiveAt);

    event MarketBaseTaxScheduled(uint256 nextBps, uint64 effectiveAt);
    event MainPlanetTradeTaxScheduled(uint256 nextBps, uint64 effectiveAt);

    /// @notice S-16: Admin market base tax change requires a 24h timelock before applyMarketBaseTaxBps().
    function setMarketBaseTaxBps(uint256 nextBps) external onlyOwner {
        _validateBounds(nextBps <= 10_000);
        uint64 effectiveAt = uint64(block.timestamp) + ADMIN_TAX_TIMELOCK;
        pendingMarketBaseTaxBps = nextBps;
        pendingMarketBaseTaxEffectiveAt = effectiveAt;
        hasPendingMarketBaseTax = true;
        emit MarketBaseTaxScheduled(nextBps, effectiveAt);
    }

    function applyMarketBaseTaxBps() external onlyOwner {
        if (!hasPendingMarketBaseTax) revert NoPendingTaxChange();
        if (block.timestamp < pendingMarketBaseTaxEffectiveAt) {
            revert TaxTimelockNotElapsed(pendingMarketBaseTaxEffectiveAt);
        }
        marketBaseTaxBps = pendingMarketBaseTaxBps;
        hasPendingMarketBaseTax = false;
        emit GameConfigUpdated(msg.sender);
    }

    /// @notice S-16: Admin main-planet trade tax change requires a 24h timelock before applyMainPlanetTradeTaxBps().
    function setMainPlanetTradeTaxBps(uint256 nextBps) external onlyOwner {
        _validateBounds(nextBps <= 10_000);
        uint64 effectiveAt = uint64(block.timestamp) + ADMIN_TAX_TIMELOCK;
        pendingMainPlanetTradeTaxBps = nextBps;
        pendingMainPlanetTradeTaxEffectiveAt = effectiveAt;
        hasPendingMainPlanetTradeTax = true;
        emit MainPlanetTradeTaxScheduled(nextBps, effectiveAt);
    }

    function applyMainPlanetTradeTaxBps() external onlyOwner {
        if (!hasPendingMainPlanetTradeTax) revert NoPendingTaxChange();
        if (block.timestamp < pendingMainPlanetTradeTaxEffectiveAt) {
            revert TaxTimelockNotElapsed(pendingMainPlanetTradeTaxEffectiveAt);
        }
        mainPlanetTradeTaxBps = pendingMainPlanetTradeTaxBps;
        hasPendingMainPlanetTradeTax = false;
        emit GameConfigUpdated(msg.sender);
    }

    function setMainPlanetTradeEnabled(bool enabled) external onlyOwner {
        mainPlanetTradeEnabled = enabled;
        emit GameConfigUpdated(msg.sender);
    }

    function derelictIdleSeconds() external view returns (uint256) {
        return _config.derelictIdleDays * 1 days;
    }

    /// @notice S-26a: Non-retroactive derelict idle threshold for a fleet idle since `idleSince`.
    ///         Lowering `derelictIdleDays` never retroactively marks already-idle fleets derelict.
    function _validateBounds(bool ok) internal pure {
        if (!ok) revert InvalidConfigBounds();
    }

    function effectiveDerelictIdleSeconds(uint64 idleSince) external view returns (uint256) {
        uint256 atStart = _epochValueAt(2, _derelictIdleDaysEpochs, idleSince, _config.derelictIdleDays);
        uint256 cur = _config.derelictIdleDays;
        uint256 effDays = atStart > cur ? atStart : cur;
        return effDays * 1 days;
    }

    /// @notice S-26a/S-28d: Piecewise integral of `mainPoolBaseRatePerHour * seconds` over `[fromTs, toTs]` (pruning-safe).
    function integrateMainPoolBaseRate(uint64 fromTs, uint64 toTs) external view returns (uint256) {
        return _integrateEpochs(0, _mainPoolRateEpochs, fromTs, toTs, mainPoolBaseRatePerHour);
    }

    /// @notice S-26a/S-28d: Piecewise integral of `extractorBaseRatePerHour * seconds` over `[fromTs, toTs]` (pruning-safe).
    function integrateExtractorBaseRate(uint64 fromTs, uint64 toTs) external view returns (uint256) {
        return _integrateEpochs(1, _extractorRateEpochs, fromTs, toTs, _config.extractorBaseRatePerHour);
    }

    /// @notice S-27c/S-28d: Non-retroactive half-life blocks for an accrual starting at `fromTs` (pruning-safe).
    function effectiveHalfLifeBlocks(uint64 fromTs) external view returns (uint256) {
        uint256 atStart = _epochValueAt(3, _halfLifeBlocksEpochs, fromTs, _config.halfLifeBlocks);
        uint256 cur = _config.halfLifeBlocks;
        return atStart > cur ? atStart : cur;
    }

    /// @notice S-27c/S-28d: Piecewise integral of `mainPoolRegenBps * seconds` over `[fromTs, toTs]` (pruning-safe).
    function integrateMainPoolRegenBps(uint64 fromTs, uint64 toTs) external view returns (uint256) {
        return _integrateEpochs(4, _mainPoolRegenBpsEpochs, fromTs, toTs, mainPoolRegenBps);
    }

    /// @notice S-27c/S-28d: Piecewise integral of `veinRegenBps * blocks` over `[fromBlock, toBlock]` (pruning-safe).
    function integrateVeinRegenBps(uint64 fromBlock, uint64 toBlock) external view returns (uint256) {
        return _integrateEpochs(5, _veinRegenBpsEpochs, fromBlock, toBlock, veinRegenBps);
    }

    /// @notice S-28d: Piecewise integral of `(mainPoolTotalCapacity / 1e18) * mainPoolRegenBps * seconds` over `[fromTs, toTs]`.
    function integrateMainPoolCapRegen(uint64 fromTs, uint64 toTs) external view returns (uint256) {
        return _integrateEpochs(6, _mainPoolCapRegenEpochs, fromTs, toTs, (mainPoolTotalCapacity / 1e18) * mainPoolRegenBps);
    }

    function epochCount(uint8 which) external view returns (uint256) {
        if (which == 0) return _mainPoolRateEpochs.length;
        if (which == 1) return _extractorRateEpochs.length;
        if (which == 2) return _derelictIdleDaysEpochs.length;
        if (which == 3) return _halfLifeBlocksEpochs.length;
        if (which == 4) return _mainPoolRegenBpsEpochs.length;
        if (which == 5) return _veinRegenBpsEpochs.length;
        return _mainPoolCapRegenEpochs.length;
    }

    function _pushEpoch(uint8 which, RateEpoch[] storage epochs, uint64 ts, uint256 val) internal {
        uint256 len = epochs.length;
        if (len > 0 && epochs[len - 1].effectiveAt == ts) {
            epochs[len - 1].value = val;
        } else if (len >= MAX_EPOCHS) {
            RateEpoch memory dropped = epochs[0];
            uint64 nextEff = epochs[1].effectiveAt;
            if (_prunedStart[which] == 0) {
                _prunedStart[which] = dropped.effectiveAt;
            }
            if (nextEff > dropped.effectiveAt) {
                _prunedHistory[which].push(PrunedEpoch({
                    effectiveAt: dropped.effectiveAt,
                    value: dropped.value,
                    cumIntegral: _prunedIntegral[which]
                }));
                _prunedIntegral[which] += uint256(nextEff - dropped.effectiveAt) * dropped.value;
            }
            _prunedUntil[which] = nextEff;
            if (dropped.value > _prunedMaxVal[which]) {
                _prunedMaxVal[which] = dropped.value;
            }
            for (uint256 i = 0; i < len - 1; ++i) {
                epochs[i] = epochs[i + 1];
            }
            epochs[len - 1] = RateEpoch({effectiveAt: ts, value: val});
        } else {
            epochs.push(RateEpoch({effectiveAt: ts, value: val}));
        }
    }

    function _epochValueAt(uint8 which, RateEpoch[] storage epochs, uint64 ts, uint256 fallbackVal) internal view returns (uint256) {
        uint256 len = epochs.length;
        if (len == 0) return fallbackVal;
        if (_prunedUntil[which] > 0 && ts < _prunedUntil[which]) {
            uint256 pMax = _prunedMaxVal[which];
            return pMax > epochs[0].value ? pMax : epochs[0].value;
        }
        uint256 val = epochs[0].value;
        for (uint256 i = 0; i < len; ++i) {
            if (epochs[i].effectiveAt <= ts) {
                val = epochs[i].value;
            } else {
                break;
            }
        }
        return val;
    }

    function _evalPrunedCum(uint8 which, uint64 t) internal view returns (uint256) {
        if (t >= _prunedUntil[which]) return _prunedIntegral[which];
        PrunedEpoch[] storage hist = _prunedHistory[which];
        uint256 hLen = hist.length;
        if (hLen == 0 || t <= hist[0].effectiveAt) return 0;
        uint256 lo = 0;
        uint256 hi = hLen;
        while (lo + 1 < hi) {
            uint256 mid = (lo + hi) >> 1;
            if (hist[mid].effectiveAt <= t) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        PrunedEpoch storage e = hist[lo];
        return e.cumIntegral + uint256(t - e.effectiveAt) * e.value;
    }

    function _integrateEpochs(uint8 which, RateEpoch[] storage epochs, uint64 fromTs, uint64 toTs, uint256 fallbackVal)
        internal
        view
        returns (uint256 total)
    {
        if (toTs <= fromTs) return 0;
        uint256 len = epochs.length;
        if (len == 0) return uint256(toTs - fromTs) * fallbackVal;

        // S-30b: Clamp start to deployStart so pre-deploy intervals strictly yield 0
        uint64 deployStart = _prunedStart[which] != 0 ? _prunedStart[which] : epochs[0].effectiveAt;
        if (toTs <= deployStart) return 0;
        uint64 cursor = fromTs < deployStart ? deployStart : fromTs;

        uint64 pUntil = _prunedUntil[which];
        if (pUntil > 0 && cursor < pUntil) {
            uint64 segEnd = toTs < pUntil ? toTs : pUntil;
            total += _evalPrunedCum(which, segEnd) - _evalPrunedCum(which, cursor);
            cursor = segEnd;
            if (cursor >= toTs) return total;
        }

        uint256 curVal = epochs[0].value;
        for (uint256 i = 0; i < len; ++i) {
            uint64 eff = epochs[i].effectiveAt;
            if (eff <= cursor) {
                curVal = epochs[i].value;
                continue;
            }
            if (eff >= toTs) break;
            total += uint256(eff - cursor) * curVal;
            cursor = eff;
            curVal = epochs[i].value;
        }
        total += uint256(toTs - cursor) * curVal;
    }
}
