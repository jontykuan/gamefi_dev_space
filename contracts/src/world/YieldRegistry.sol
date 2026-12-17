// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {FacilityRegistry} from "./FacilityRegistry.sol";

/// @title YieldRegistry
/// @notice Deterministic planet size & vein reserve registry plus finalized v5.8 main-planet constants (R-06).
///         - Exploration hash -> Planet Size 1..3 with exact 60% / 30% / 10% distribution.
///         - Weighted vein selection across raw extractable resources (ID 1/2/3/5/7) with size-scaled reserves.
///         - Exposes finalized v5.8 main-planet parameters: safe zone 500, initial 2 comm facilities,
///           total pool capacity 129,600, 7-day 10% regeneration, and 6 FUEL + 8 Silicon + 4 Crystal / hr bound split.
contract YieldRegistry is Ownable {
    uint256 public constant MAIN_PLANET_SAFE_ZONE_RADIUS = 500;
    uint8 public constant MAIN_PLANET_INITIAL_COMM_COUNT = 2;
    uint256 public constant MAIN_POOL_TOTAL_CAPACITY = 129_600e18;
    uint256 public constant MAIN_POOL_REGEN_PERIOD = 7 days;
    uint256 public constant MAIN_POOL_REGEN_BPS = 1_000; // 10%
    uint256 public constant MAIN_POOL_FUEL_PER_HOUR = 6e18;
    uint256 public constant MAIN_POOL_SILICON_PER_HOUR = 8;
    uint256 public constant MAIN_POOL_CRYSTAL_PER_HOUR = 4;

    struct VeinConfig {
        uint16 resourceId;
        uint16 weight;
        uint256 baseReserves;
        bool enabled;
    }

    struct PlanetYieldProfile {
        uint8 size; // 1, 2, or 3
        uint16 resourceId;
        uint256 initialReserves;
        bytes32 entropyHash;
        bool initialized;
    }

    struct MainPlanetParams {
        uint256 safeZoneRadius;
        uint8 initialCommFacilities;
        uint256 totalPoolCapacity;
        uint256 regenPeriodSeconds;
        uint256 regenBps;
        uint256 fuelPerHour;
        uint256 siliconPerHour;
        uint256 crystalPerHour;
    }

    FacilityRegistry public facilityRegistry;

    uint16[] private _veinResourceIds;
    mapping(uint16 => VeinConfig) public veinConfigs;
    uint256 public totalVeinWeight;

    // Size 1..3 reserve multipliers (1x, 2x, 4x)
    mapping(uint8 => uint256) public sizeReserveMultiplier;
    mapping(uint256 => PlanetYieldProfile) public planetProfiles;
    mapping(address => bool) public authorizedRecorders;

    error UnauthorizedRecorder(address caller);
    error InvalidVeinConfig(uint16 resourceId);
    error NoEnabledVeins();
    error InvalidPlanetSize(uint8 size);

    event VeinConfigUpdated(uint16 indexed resourceId, uint16 weight, uint256 baseReserves, bool enabled);
    event PlanetProfileRecorded(
        uint256 indexed planetId, uint8 size, uint16 indexed resourceId, uint256 initialReserves, bytes32 entropyHash
    );

    constructor() Ownable(msg.sender) {
        sizeReserveMultiplier[1] = 1;
        sizeReserveMultiplier[2] = 2;
        sizeReserveMultiplier[3] = 4;

        // Default v5.8 extractable vein weights (sum = 100) and base depleted reserves
        _setVeinConfig(1, 35, 50_000, true); // 矽鐵礦
        _setVeinConfig(2, 30, 40_000, true); // 振晶
        _setVeinConfig(3, 15, 25_000, true); // 亞空間原液
        _setVeinConfig(5, 10, 12_000, true); // 重子核
        _setVeinConfig(7, 10, 15_000, true); // 超導晶簇
    }

    function setFacilityRegistry(address _facilityRegistry) external onlyOwner {
        facilityRegistry = FacilityRegistry(_facilityRegistry);
    }

    function setAuthorizedRecorder(address recorder, bool allowed) external onlyOwner {
        authorizedRecorders[recorder] = allowed;
    }

    function setVeinConfig(uint16 resourceId, uint16 weight, uint256 baseReserves, bool enabled) external onlyOwner {
        _setVeinConfig(resourceId, weight, baseReserves, enabled);
    }

    function setSizeReserveMultiplier(uint8 size, uint256 multiplier) external onlyOwner {
        if (size < 1 || size > 3 || multiplier == 0) revert InvalidPlanetSize(size);
        sizeReserveMultiplier[size] = multiplier;
    }

    /// @notice Finalized v5.8 main-planet constants view.
    function getMainPlanetParams() external pure returns (MainPlanetParams memory) {
        return MainPlanetParams({
            safeZoneRadius: MAIN_PLANET_SAFE_ZONE_RADIUS,
            initialCommFacilities: MAIN_PLANET_INITIAL_COMM_COUNT,
            totalPoolCapacity: MAIN_POOL_TOTAL_CAPACITY,
            regenPeriodSeconds: MAIN_POOL_REGEN_PERIOD,
            regenBps: MAIN_POOL_REGEN_BPS,
            fuelPerHour: MAIN_POOL_FUEL_PER_HOUR,
            siliconPerHour: MAIN_POOL_SILICON_PER_HOUR,
            crystalPerHour: MAIN_POOL_CRYSTAL_PER_HOUR
        });
    }

    /// @notice Deterministic size roll from exploration hash: Size 1 (60%), Size 2 (30%), Size 3 (10%).
    function rollPlanetSize(bytes32 entropyHash) public pure returns (uint8) {
        uint256 roll = uint256(entropyHash) % 100;
        if (roll < 60) return 1;
        if (roll < 90) return 2;
        return 3;
    }

    /// @notice Deterministic planet yield profile from exploration hash (size + weighted vein + reserves).
    function rollPlanetProfile(bytes32 entropyHash)
        public
        view
        returns (uint8 size, uint16 resourceId, uint256 totalReserves)
    {
        if (totalVeinWeight == 0) revert NoEnabledVeins();
        size = rollPlanetSize(entropyHash);

        uint256 veinRoll = uint256(keccak256(abi.encodePacked(entropyHash, "VEIN"))) % totalVeinWeight;
        uint256 acc = 0;
        uint256 len = _veinResourceIds.length;
        for (uint256 i = 0; i < len; ++i) {
            VeinConfig memory cfg = veinConfigs[_veinResourceIds[i]];
            if (!cfg.enabled || cfg.weight == 0) continue;
            acc += cfg.weight;
            if (veinRoll < acc) {
                resourceId = cfg.resourceId;
                totalReserves = cfg.baseReserves * sizeReserveMultiplier[size];
                return (size, resourceId, totalReserves);
            }
        }
        revert NoEnabledVeins();
    }

    /// @notice Records a planet's yield profile from its exploration hash and optionally syncs FacilityRegistry.
    function recordPlanetProfile(uint256 planetId, bytes32 entropyHash)
        external
        returns (uint8 size, uint16 resourceId, uint256 totalReserves)
    {
        if (!authorizedRecorders[msg.sender] && msg.sender != owner()) {
            revert UnauthorizedRecorder(msg.sender);
        }
        (size, resourceId, totalReserves) = rollPlanetProfile(entropyHash);
        planetProfiles[planetId] = PlanetYieldProfile({
            size: size,
            resourceId: resourceId,
            initialReserves: totalReserves,
            entropyHash: entropyHash,
            initialized: true
        });
        emit PlanetProfileRecorded(planetId, size, resourceId, totalReserves, entropyHash);
    }

    function getVeinResourceIds() external view returns (uint16[] memory) {
        return _veinResourceIds;
    }

    function _setVeinConfig(uint16 resourceId, uint16 weight, uint256 baseReserves, bool enabled) internal {
        if (resourceId == 0) revert InvalidVeinConfig(resourceId);
        VeinConfig storage existing = veinConfigs[resourceId];
        if (existing.resourceId == 0) {
            _veinResourceIds.push(resourceId);
        } else if (existing.enabled) {
            totalVeinWeight -= existing.weight;
        }

        veinConfigs[resourceId] = VeinConfig({
            resourceId: resourceId,
            weight: weight,
            baseReserves: baseReserves,
            enabled: enabled
        });

        if (enabled) {
            totalVeinWeight += weight;
        }
        emit VeinConfigUpdated(resourceId, weight, baseReserves, enabled);
    }
}
