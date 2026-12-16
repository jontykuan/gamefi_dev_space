// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {GameConfig} from "../core/GameConfig.sol";

/// @title Extractor
/// @notice Duty-cycle overheating extractor with ERC-4907 renter maintenance (T-203).
///         Lv.1 = 4h, Lv.2 = 12h, Lv.3 = 24h cap per maintenance cycle.
///         G-01: ratePerHour is computed on-chain from GameConfig + PlanetNFT.maxScale + level.
contract Extractor is Ownable {
    struct ExtractorState {
        uint8 level; // 1, 2, 3
        uint256 ratePerHour;
        uint64 lastMaintainAt;
        uint64 lastClaimAt;
    }

    uint256 public constant DEFAULT_BASE_RATE_PER_HOUR = 100;

    PlanetNFT public immutable planets;
    IFleetState public immutable fleetState;
    ICargoLedger public immutable cargoLedger;
    GameConfig public gameConfig;

    mapping(uint256 => ExtractorState) public extractors;

    error UnauthorizedPlanetOperator(address caller, uint256 planetId);
    error InvalidExtractorLevel(uint8 level);
    error FleetNotDockedAtPlanet(uint256 fleetId, uint256 planetId);
    error CallerCannotSpecifyRatePerHour();

    event ExtractorInstalled(uint256 indexed planetId, uint8 level, uint256 ratePerHour);
    event ExtractorMaintained(uint256 indexed planetId, address indexed operator, uint64 timestamp);
    event ExtractorClaimed(uint256 indexed planetId, uint256 indexed fleetId, uint256 amount);

    constructor(address _planets, address _fleetState, address _cargoLedger) Ownable(msg.sender) {
        planets = PlanetNFT(_planets);
        fleetState = IFleetState(_fleetState);
        cargoLedger = ICargoLedger(_cargoLedger);
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
    }

    function dutyCycleSeconds(uint8 level) public pure returns (uint64) {
        if (level == 1) return 4 hours;
        if (level == 2) return 12 hours;
        if (level == 3) return 24 hours;
        revert InvalidExtractorLevel(level);
    }

    function _isOwnerOrRenter(uint256 planetId, address caller) internal view returns (bool) {
        return planets.ownerOf(planetId) == caller || planets.userOf(planetId) == caller;
    }

    function computeRatePerHour(uint256 planetId, uint8 level) public view returns (uint256) {
        dutyCycleSeconds(level);
        (,,, uint8 maxScale) = planets.planetData(planetId);
        uint256 scale = maxScale == 0 ? 1 : uint256(maxScale);
        uint256 baseRate = address(gameConfig) != address(0)
            ? gameConfig.getConfig().extractorBaseRatePerHour
            : DEFAULT_BASE_RATE_PER_HOUR;
        return baseRate * uint256(level) * scale;
    }

    /// @notice Installs or upgrades extractor; ratePerHour is determined strictly on-chain.
    function installExtractor(uint256 planetId, uint8 level) external {
        if (!_isOwnerOrRenter(planetId, msg.sender)) revert UnauthorizedPlanetOperator(msg.sender, planetId);
        uint256 ratePerHour = computeRatePerHour(planetId, level);
        uint64 nowTs = uint64(block.timestamp);
        extractors[planetId] = ExtractorState({
            level: level,
            ratePerHour: ratePerHour,
            lastMaintainAt: nowTs,
            lastClaimAt: nowTs
        });
        emit ExtractorInstalled(planetId, level, ratePerHour);
    }

    /// @notice Legacy 3-arg signature permanently disabled: callers cannot specify custom ratePerHour.
    function installExtractor(uint256, uint8, uint256) external pure {
        revert CallerCannotSpecifyRatePerHour();
    }

    function maintainExtractor(uint256 planetId) external {
        if (!_isOwnerOrRenter(planetId, msg.sender)) revert UnauthorizedPlanetOperator(msg.sender, planetId);
        ExtractorState storage ex = extractors[planetId];
        if (ex.level == 0) revert InvalidExtractorLevel(0);
        ex.lastMaintainAt = uint64(block.timestamp);
        emit ExtractorMaintained(planetId, msg.sender, ex.lastMaintainAt);
    }

    /// @notice Delayed settlement: output stops accruing once `block.timestamp > lastMaintainAt + dutyCycle`.
    function pendingOutput(uint256 planetId) public view returns (uint256) {
        ExtractorState memory ex = extractors[planetId];
        if (ex.level == 0) return 0;
        uint64 capTs = ex.lastMaintainAt + dutyCycleSeconds(ex.level);
        uint64 effectiveEnd = block.timestamp < capTs ? uint64(block.timestamp) : capTs;
        if (effectiveEnd <= ex.lastClaimAt) return 0;
        uint256 elapsed = uint256(effectiveEnd - ex.lastClaimAt);
        return (elapsed * ex.ratePerHour) / 1 hours;
    }

    function claimToFleet(uint256 planetId, uint256 fleetId) external returns (uint256 amount) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.dockedPlanetId != planetId) revert FleetNotDockedAtPlanet(fleetId, planetId);
        if (info.owner != msg.sender && !_isOwnerOrRenter(planetId, msg.sender)) {
            revert UnauthorizedPlanetOperator(msg.sender, planetId);
        }
        if (info.state == IFleetState.FleetState.Stealth || info.state == IFleetState.FleetState.InTransit) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        } else if (info.state != IFleetState.FleetState.IdleExposed) {
            revert IFleetState.InvalidStateTransition(fleetId, info.state, IFleetState.FleetState.IdleExposed);
        }

        amount = pendingOutput(planetId);
        ExtractorState storage ex = extractors[planetId];
        ex.lastClaimAt = uint64(block.timestamp);

        if (amount > 0) {
            (, uint16 resourceId,,) = planets.planetData(planetId);
            cargoLedger.creditFleetCargo(fleetId, resourceId, amount);
        }
        fleetState.touchAction(fleetId);
        emit ExtractorClaimed(planetId, fleetId, amount);
    }
}
