// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {PlanetNFT} from "./PlanetNFT.sol";

/// @title PlanetInfra
/// @notice Planet infrastructure Lv.0–Lv.3, per-address daily CargoWeight quota,
///         and O(1) blacklistEpoch-keyed blacklist unlocked at Lv.3 (T-204).
contract PlanetInfra {
    PlanetNFT public immutable planets;

    mapping(uint256 => uint8) public infraLevel; // 0..3
    mapping(uint256 => uint16) public planetTaxBps; // e.g., 500 = 5%

    // planetId => epoch => user => blacklisted
    mapping(uint256 => mapping(uint256 => mapping(address => bool))) private _blacklist;
    // planetId => day => user => used CargoWeight
    mapping(uint256 => mapping(uint256 => mapping(address => uint256))) public dailyQuotaUsed;

    error UnauthorizedPlanetOwner();
    error InvalidInfraLevel(uint8 level);
    error BlacklistRequiresLevel3(uint256 planetId);
    error DailyCargoQuotaExceeded(uint256 planetId, address user, uint256 used, uint256 limit);
    error TaxTooHigh(uint16 bps);

    event InfraUpgraded(uint256 indexed planetId, uint8 level);
    event PlanetTaxUpdated(uint256 indexed planetId, uint16 taxBps);
    event BlacklistUpdated(uint256 indexed planetId, uint256 indexed epoch, address indexed user, bool blocked);

    constructor(address _planets) {
        planets = PlanetNFT(_planets);
    }

    function dailyQuotaLimit(uint8 level) public pure returns (uint256) {
        if (level == 0) return 0;
        if (level == 1) return 1_000;
        if (level == 2) return 5_000;
        if (level == 3) return 25_000;
        revert InvalidInfraLevel(level);
    }

    function setInfraLevel(uint256 planetId, uint8 level) external {
        if (planets.ownerOf(planetId) != msg.sender) revert UnauthorizedPlanetOwner();
        if (level > 3) revert InvalidInfraLevel(level);
        infraLevel[planetId] = level;
        emit InfraUpgraded(planetId, level);
    }

    function setPlanetTaxBps(uint256 planetId, uint16 taxBps) external {
        if (planets.ownerOf(planetId) != msg.sender) revert UnauthorizedPlanetOwner();
        if (taxBps > 5_000) revert TaxTooHigh(taxBps);
        planetTaxBps[planetId] = taxBps;
        emit PlanetTaxUpdated(planetId, taxBps);
    }

    function setBlacklisted(uint256 planetId, address user, bool blocked) external {
        if (planets.ownerOf(planetId) != msg.sender) revert UnauthorizedPlanetOwner();
        if (infraLevel[planetId] < 3) revert BlacklistRequiresLevel3(planetId);
        uint256 epoch = planets.blacklistEpoch(planetId);
        _blacklist[planetId][epoch][user] = blocked;
        emit BlacklistUpdated(planetId, epoch, user, blocked);
    }

    /// @notice O(1) blacklist check: automatically invalidated on PlanetNFT transfer because blacklistEpoch increments.
    function isBlacklisted(uint256 planetId, address user) public view returns (bool) {
        uint256 epoch = planets.blacklistEpoch(planetId);
        return _blacklist[planetId][epoch][user];
    }

    function consumeDailyQuota(uint256 planetId, address user, uint256 weight) external {
        uint256 limit = dailyQuotaLimit(infraLevel[planetId]);
        uint256 day = block.timestamp / 1 days;
        uint256 nextUsed = dailyQuotaUsed[planetId][day][user] + weight;
        if (nextUsed > limit) {
            revert DailyCargoQuotaExceeded(planetId, user, nextUsed, limit);
        }
        dailyQuotaUsed[planetId][day][user] = nextUsed;
    }
}
