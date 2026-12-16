// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title GameConfig
/// @notice Centralized configurable storage for Project Aether economic and gameplay parameters.
///         All pending-decision parameters live here with provisional defaults; only owner can update.
contract GameConfig is Ownable {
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
            timeFactor: 1,
            derelictIdleDays: 7,
            extractorBaseRatePerHour: 100
        });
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

    function derelictIdleSeconds() external view returns (uint256) {
        return _config.derelictIdleDays * 1 days;
    }
}
