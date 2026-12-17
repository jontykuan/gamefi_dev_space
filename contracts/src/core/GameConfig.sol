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
        uint256 fakeTradeCost;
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

    event GameConfigUpdated(address indexed updater);

    constructor() Ownable(msg.sender) {
        _config = Config({
            starterFuelGrant: 100e18,
            pioneerMintCost: 20e18,
            fleetBuildFuelCost: 150e18,
            halfLifeBlocks: 1_296_000,
            commRadius: 100,
            dailyQuotas: [uint256(0), 1_000, 5_000, 25_000],
            fakeTradeCost: 10e18,
            timeFactor: 6, // 100 units * 6s = 600s (10 min)
            derelictIdleDays: 7, // Closed beta 7 days; mainnet 30 days via config update
            extractorBaseRatePerHour: 100
        });
        _commRadii = [uint256(50), 100, 500, 1_200];
        defaultCargoCapacity = 1_000;
        towCostFuel = 50e18;
        mainPoolBaseRatePerHour = 18e18; // ~18 FUEL mixed value / hr
        mainPoolTotalCapacity = 129_600e18; // 10 players * 18/hr * 24h * 30d
        mainPoolRegenBps = 1_000; // 10% of base rate
        maxDockingFeePerHour = 10e18; // S-02 protocol cap: 10 FUEL / hr
        maxRosterSize = MAX_ROSTER_SIZE; // S-04a fleet roster cap: 10 ships
    }

    function getConfig() external view returns (Config memory) {
        return _config;
    }

    function setConfig(Config calldata next) external onlyOwner {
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

    function derelictIdleSeconds() external view returns (uint256) {
        return _config.derelictIdleDays * 1 days;
    }
}
