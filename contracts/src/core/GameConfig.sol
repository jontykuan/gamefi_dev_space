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
                || next.pioneerMintCost == 0 || next.pioneerMintCost > 10_000e18
                || next.fleetBuildFuelCost == 0 || next.fleetBuildFuelCost > 100_000e18
        ) {
            revert InvalidConfigBounds();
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
        _commRadii = nextRadii;
        emit GameConfigUpdated(msg.sender);
    }

    function setDefaultCargoCapacity(uint256 nextCap) external onlyOwner {
        defaultCargoCapacity = nextCap;
        emit GameConfigUpdated(msg.sender);
    }

    function setTowCostFuel(uint256 nextCost) external onlyOwner {
        towCostFuel = nextCost;
        emit GameConfigUpdated(msg.sender);
    }

    function setMainPoolParams(uint256 baseRatePerHour, uint256 totalCapacity, uint256 regenBps) external onlyOwner {
        if (baseRatePerHour > 10_000e18 || totalCapacity > 100_000_000e18 || regenBps > 10_000) {
            revert InvalidConfigBounds();
        }
        mainPoolBaseRatePerHour = baseRatePerHour;
        mainPoolTotalCapacity = totalCapacity;
        mainPoolRegenBps = regenBps;
        emit GameConfigUpdated(msg.sender);
    }

    function setMaxDockingFeePerHour(uint256 nextMaxFee) external onlyOwner {
        maxDockingFeePerHour = nextMaxFee;
        emit GameConfigUpdated(msg.sender);
    }

    function setMaxRosterSize(uint256 nextMax) external onlyOwner {
        require(nextMax > 0 && nextMax <= 16, "invalid max roster size");
        maxRosterSize = nextMax;
        emit GameConfigUpdated(msg.sender);
    }

    function setVeinRegenBps(uint256 nextBps) external onlyOwner {
        require(nextBps <= 10_000, "invalid bps");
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
        require(nextBps <= 10_000, "invalid bps");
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
        require(nextBps <= 10_000, "invalid bps");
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
}
