// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {FacilityRegistry} from "./FacilityRegistry.sol";

/// @title Extractor
/// @notice Duty-cycle overheating extractor with ERC-4907 renter maintenance (T-203, G-01, G-04a).
///         Lv.1 = 4h, Lv.2 = 12h, Lv.3 = 24h cap per maintenance cycle.
///         - G-01: ratePerHour is computed on-chain from GameConfig + PlanetNFT.maxScale + level.
///         - G-04a: Planet infrastructure auto-production credits directly to operator address (`claimInfraToAddress`),
///           separated from docked-fleet staking harvest (which credits `fleetCargo` in `PlanetDocking`).
contract Extractor is Ownable {
    struct ExtractorState {
        uint8 level; // 1, 2, 3
        uint256 ratePerHour;
        uint64 lastMaintainAt;
        uint64 lastClaimAt;
    }

    uint256 public constant DEFAULT_BASE_RATE_PER_HOUR = 10;

    PlanetNFT public immutable planets;
    IFleetState public immutable fleetState;
    ICargoLedger public immutable cargoLedger;
    GameConfig public gameConfig;
    DirectionTokens public resourceTokens;
    FacilityRegistry public facilityRegistry;

    mapping(uint256 => ExtractorState) public extractors;
    // S-15d: Snapshotted unclaimed output preserved across maintainExtractor / upgrades
    mapping(uint256 => uint256) public savedPendingOutput;
    // operator address => resourceId => cumulative auto-production credited to address
    mapping(address => mapping(uint16 => uint256)) public infraAccountBalance;

    error UnauthorizedPlanetOperator(address caller, uint256 planetId);
    error InvalidExtractorLevel(uint8 level);
    error FleetNotDockedAtPlanet(uint256 fleetId, uint256 planetId);
    error CallerCannotSpecifyRatePerHour();
    error LegacyExtractorDeprecated();

    event ExtractorInstalled(uint256 indexed planetId, uint8 level, uint256 ratePerHour);
    event ExtractorMaintained(uint256 indexed planetId, address indexed operator, uint64 timestamp);
    event ExtractorClaimed(uint256 indexed planetId, uint256 indexed fleetId, uint256 amount);
    event InfraOutputClaimedToAddress(
        uint256 indexed planetId, address indexed recipient, uint16 resourceId, uint256 amount
    );

    constructor(address _planets, address _fleetState, address _cargoLedger) Ownable(msg.sender) {
        planets = PlanetNFT(_planets);
        fleetState = IFleetState(_fleetState);
        cargoLedger = ICargoLedger(_cargoLedger);
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
    }

    function setResourceTokens(address _resourceTokens) external onlyOwner {
        resourceTokens = DirectionTokens(_resourceTokens);
    }

    function setFacilityRegistry(address _facilityRegistry) external onlyOwner {
        facilityRegistry = FacilityRegistry(_facilityRegistry);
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
        uint256 effLevel = (maxScale > 0 && level > maxScale) ? uint256(maxScale) : uint256(level);
        if (effLevel > 3) effLevel = 3;
        uint256 baseRate = address(gameConfig) != address(0)
            ? gameConfig.getConfig().extractorBaseRatePerHour
            : DEFAULT_BASE_RATE_PER_HOUR;
        return baseRate * effLevel;
    }

    /// @notice Installs or upgrades extractor; ratePerHour is determined strictly on-chain.
    function installExtractor(uint256, uint8) external pure {
        revert LegacyExtractorDeprecated();
    }
    function _legacyInstallDisabled(uint256 planetId, uint8 level) internal {
        if (!_isOwnerOrRenter(planetId, msg.sender)) revert UnauthorizedPlanetOperator(msg.sender, planetId);
        uint256 ratePerHour = computeRatePerHour(planetId, level);
        uint64 nowTs = uint64(block.timestamp);
        // S-15d: Preserve any legitimately accrued output before overwriting extractor state
        if (extractors[planetId].level != 0) {
            savedPendingOutput[planetId] = pendingOutput(planetId);
        }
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
        // S-15d: Force settle/snapshot accrued output and advance lastClaimAt before updating lastMaintainAt
        uint64 nowTs = uint64(block.timestamp);
        savedPendingOutput[planetId] = pendingOutput(planetId);
        ex.lastClaimAt = nowTs;
        ex.lastMaintainAt = nowTs;
        emit ExtractorMaintained(planetId, msg.sender, nowTs);
    }

    /// @notice Delayed settlement: output stops accruing once `block.timestamp > lastMaintainAt + dutyCycle`.
    function pendingOutput(uint256 planetId) public view returns (uint256) {
        ExtractorState memory ex = extractors[planetId];
        if (ex.level == 0) return savedPendingOutput[planetId];
        uint64 capTs = ex.lastMaintainAt + dutyCycleSeconds(ex.level);
        uint64 effectiveEnd = block.timestamp < capTs ? uint64(block.timestamp) : capTs;
        uint256 live = 0;
        if (effectiveEnd > ex.lastClaimAt) {
            uint256 elapsed = uint256(effectiveEnd - ex.lastClaimAt);
            live = (elapsed * ex.ratePerHour) / 1 hours;
        }
        return savedPendingOutput[planetId] + live;
    }

    /// @notice Planet infrastructure auto-production: credits directly to planet owner or ERC-4907 renter address
    ///         (does NOT require a docked fleet and does NOT enter fleet cargo).
    function claimInfraToAddress(uint256) external pure returns (uint256) {
        revert LegacyExtractorDeprecated();
    }
    function _legacyClaimInfraDisabled(uint256 planetId) internal returns (uint256 amount) {
        if (!_isOwnerOrRenter(planetId, msg.sender)) revert UnauthorizedPlanetOperator(msg.sender, planetId);
        ExtractorState storage ex = extractors[planetId];
        if (ex.level == 0) revert InvalidExtractorLevel(0);

        uint256 computed = pendingOutput(planetId);
        savedPendingOutput[planetId] = 0;
        ex.lastClaimAt = uint64(block.timestamp);

        (, uint16 resourceId,,) = planets.planetData(planetId);
        amount = address(facilityRegistry) != address(0)
            ? facilityRegistry.consumeVeinReserve(planetId, resourceId, computed)
            : computed;
        if (amount > 0) {
            infraAccountBalance[msg.sender][resourceId] += amount;
            if (address(resourceTokens) != address(0)) {
                resourceTokens.mint(msg.sender, uint256(resourceId), amount);
            }
        }
        emit InfraOutputClaimedToAddress(planetId, msg.sender, resourceId, amount);
    }

    function getInfraAccountBalance(address account, uint16 resourceId) external view returns (uint256) {
        return infraAccountBalance[account][resourceId];
    }

    function claimToFleet(uint256, uint256) external pure returns (uint256) {
        revert LegacyExtractorDeprecated();
    }
    function _legacyClaimFleetDisabled(uint256 planetId, uint256 fleetId) internal returns (uint256 amount) {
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

        uint256 computed = pendingOutput(planetId);
        savedPendingOutput[planetId] = 0;
        ExtractorState storage ex = extractors[planetId];
        ex.lastClaimAt = uint64(block.timestamp);

        (, uint16 resourceId,,) = planets.planetData(planetId);
        amount = address(facilityRegistry) != address(0)
            ? facilityRegistry.consumeVeinReserve(planetId, resourceId, computed)
            : computed;
        if (amount > 0) {
            cargoLedger.creditFleetCargo(fleetId, resourceId, amount);
        }
        fleetState.touchAction(fleetId);
        emit ExtractorClaimed(planetId, fleetId, amount);
    }
}
