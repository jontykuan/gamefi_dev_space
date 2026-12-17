// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {PlanetInfra} from "./PlanetInfra.sol";

/// @title PlanetDocking
/// @notice Planet berth capacity, lazy zombie-fleet eviction (T-202), and docked staking harvest into fleet cargo (G-04a).
///         - Only physically docked fleets can stake-harvest into `fleetCargo` (subject to cargo capacity & haul-back friction).
///         - Fleets merely within comm radius (not docked) cannot stake-harvest or load/unload cargo.
///         - Idle threshold defaults to 7 days (or `GameConfig.derelictIdleSeconds()` when configured).
contract PlanetDocking is Ownable {
    struct DockedHarvestSession {
        uint256 planetId;
        uint64 startedAt;
        uint64 lastClaimAt;
        bool active;
    }

    uint256 public constant IDLE_EVICTION_AGE = 7 days;
    uint256 public constant DEFAULT_HARVEST_BASE_RATE = 100;

    uint256 public immutable maxBerthsPerPlanet;
    IFleetState public immutable fleetState;

    PlanetNFT public planets;
    ICargoLedger public cargoLedger;
    GameConfig public gameConfig;
    PlanetInfra public planetInfra;

    // planetId => docked fleetIds
    mapping(uint256 => uint256[]) private _planetBerths;
    // fleetId => index+1 in _planetBerths[planetId]
    mapping(uint256 => uint256) private _berthIndexPlusOne;
    // fleetId => active docked staking harvest session
    mapping(uint256 => DockedHarvestSession) public harvestSessions;

    error UnauthorizedFleetOwner();
    error AlreadyDocked(uint256 fleetId, uint256 planetId);
    error FleetNotDocked(uint256 fleetId);
    error BerthsFullCandidateRequired(uint256 planetId);
    error CandidateNotDockedHere(uint256 candidateId, uint256 planetId);
    error CandidateStillActive(uint256 candidateId, uint256 lastActionAt);
    error HarvestModulesNotConfigured();
    error HarvestSessionAlreadyActive(uint256 fleetId);
    error HarvestSessionNotActive(uint256 fleetId);

    event FleetDocked(uint256 indexed planetId, uint256 indexed fleetId);
    event FleetUndocked(uint256 indexed planetId, uint256 indexed fleetId);
    event ZombieFleetEvicted(uint256 indexed planetId, uint256 indexed evictedFleetId, address indexed by);
    event DockedHarvestStarted(uint256 indexed planetId, uint256 indexed fleetId, uint64 startedAt);
    event DockedHarvestClaimed(uint256 indexed planetId, uint256 indexed fleetId, uint16 resourceId, uint256 amount);
    event DockedHarvestStopped(uint256 indexed planetId, uint256 indexed fleetId);

    constructor(address _fleetState, uint256 _maxBerthsPerPlanet) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        maxBerthsPerPlanet = _maxBerthsPerPlanet;
    }

    function setPlanets(address _planets) external onlyOwner {
        planets = PlanetNFT(_planets);
    }

    function setCargoLedger(address _cargoLedger) external onlyOwner {
        cargoLedger = ICargoLedger(_cargoLedger);
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
    }

    function setPlanetInfra(address _planetInfra) external onlyOwner {
        planetInfra = PlanetInfra(_planetInfra);
    }

    function berthCapForPlanet(uint256 planetId) public view returns (uint256) {
        if (address(planetInfra) != address(0)) {
            return planetInfra.getBerthCap(planetId);
        }
        return maxBerthsPerPlanet;
    }

    function idleEvictionAge() public view returns (uint256) {
        return address(gameConfig) != address(0) ? gameConfig.derelictIdleSeconds() : IDLE_EVICTION_AGE;
    }

    function getDockedFleets(uint256 planetId) external view returns (uint256[] memory) {
        return _planetBerths[planetId];
    }

    function isDockedAt(uint256 fleetId, uint256 planetId) external view returns (bool) {
        if (planetId == 0) return false;
        return fleetState.getFleetInfo(fleetId).dockedPlanetId == planetId;
    }

    function dockAtPlanet(uint256 fleetId, uint256 planetId, uint256 evictCandidateId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (info.dockedPlanetId != 0) revert AlreadyDocked(fleetId, info.dockedPlanetId);

        if (info.state == IFleetState.FleetState.Stealth || info.state == IFleetState.FleetState.InTransit) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        } else if (info.state != IFleetState.FleetState.IdleExposed) {
            revert IFleetState.InvalidStateTransition(fleetId, info.state, IFleetState.FleetState.IdleExposed);
        }

        uint256[] storage berths = _planetBerths[planetId];
        if (berths.length >= berthCapForPlanet(planetId)) {
            if (evictCandidateId == 0) revert BerthsFullCandidateRequired(planetId);
            IFleetState.FleetInfo memory cand = fleetState.getFleetInfo(evictCandidateId);
            if (cand.dockedPlanetId != planetId) revert CandidateNotDockedHere(evictCandidateId, planetId);
            if (block.timestamp - cand.lastActionAt <= idleEvictionAge()) {
                revert CandidateStillActive(evictCandidateId, cand.lastActionAt);
            }
            _clearHarvestSession(evictCandidateId);
            _removeFromBerth(planetId, evictCandidateId);
            fleetState.setDockedPlanet(evictCandidateId, 0);
            emit ZombieFleetEvicted(planetId, evictCandidateId, msg.sender);
        }

        berths.push(fleetId);
        _berthIndexPlusOne[fleetId] = berths.length;
        fleetState.setDockedPlanet(fleetId, planetId);
        fleetState.touchAction(fleetId);
        emit FleetDocked(planetId, fleetId);
    }

    /// @notice Starts docked staking harvest for a physically docked fleet (yield credits directly to fleet cargo).
    function startDockedHarvest(uint256 fleetId) external {
        if (address(planets) == address(0) || address(cargoLedger) == address(0)) {
            revert HarvestModulesNotConfigured();
        }
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (info.dockedPlanetId == 0) revert FleetNotDocked(fleetId);
        if (info.state != IFleetState.FleetState.IdleExposed) {
            revert IFleetState.InvalidStateTransition(fleetId, info.state, IFleetState.FleetState.IdleExposed);
        }
        if (harvestSessions[fleetId].active) revert HarvestSessionAlreadyActive(fleetId);

        uint64 nowTs = uint64(block.timestamp);
        harvestSessions[fleetId] = DockedHarvestSession({
            planetId: info.dockedPlanetId,
            startedAt: nowTs,
            lastClaimAt: nowTs,
            active: true
        });
        fleetState.touchAction(fleetId);
        emit DockedHarvestStarted(info.dockedPlanetId, fleetId, nowTs);
    }

    /// @notice Pure lazy view of accrued docked staking harvest for `fleetId`.
    function pendingDockedHarvest(uint256 fleetId) public view returns (uint256 amount, uint16 resourceId) {
        DockedHarvestSession memory s = harvestSessions[fleetId];
        if (!s.active || address(planets) == address(0)) return (0, 0);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.dockedPlanetId != s.planetId) return (0, 0);

        (, uint16 rid,, uint8 maxScale) = planets.planetData(s.planetId);
        resourceId = rid;
        if (block.timestamp <= s.lastClaimAt) return (0, resourceId);

        uint256 scale = maxScale == 0 ? 1 : uint256(maxScale);
        uint256 baseRate = address(gameConfig) != address(0)
            ? gameConfig.getConfig().extractorBaseRatePerHour
            : DEFAULT_HARVEST_BASE_RATE;
        uint256 elapsed = block.timestamp - uint256(s.lastClaimAt);
        amount = (elapsed * baseRate * scale) / 1 hours;
    }

    /// @notice Claims docked staking harvest directly into `fleetCargo[fleetId]` (subject to cargo hull & slot caps).
    function claimDockedHarvest(uint256 fleetId) external returns (uint256 amount) {
        if (address(planets) == address(0) || address(cargoLedger) == address(0)) {
            revert HarvestModulesNotConfigured();
        }
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();

        DockedHarvestSession storage s = harvestSessions[fleetId];
        if (!s.active) revert HarvestSessionNotActive(fleetId);
        if (info.dockedPlanetId != s.planetId) revert FleetNotDocked(fleetId);

        uint16 resourceId;
        (amount, resourceId) = pendingDockedHarvest(fleetId);
        s.lastClaimAt = uint64(block.timestamp);

        if (amount > 0) {
            cargoLedger.creditFleetCargo(fleetId, resourceId, amount);
        }
        fleetState.touchAction(fleetId);
        emit DockedHarvestClaimed(s.planetId, fleetId, resourceId, amount);
    }

    function stopDockedHarvest(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (!harvestSessions[fleetId].active) revert HarvestSessionNotActive(fleetId);
        _clearHarvestSession(fleetId);
        fleetState.touchAction(fleetId);
    }

    /// @notice Hook called on initiateMove / abandonFleet.
    function undock(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        _clearHarvestSession(fleetId);
        _undockInternal(fleetId, info.dockedPlanetId);
    }

    function _clearHarvestSession(uint256 fleetId) internal {
        DockedHarvestSession storage s = harvestSessions[fleetId];
        if (!s.active) return;
        uint256 pid = s.planetId;
        delete harvestSessions[fleetId];
        emit DockedHarvestStopped(pid, fleetId);
    }

    function _undockInternal(uint256 fleetId, uint256 planetId) internal {
        if (planetId == 0) return;
        _removeFromBerth(planetId, fleetId);
        fleetState.setDockedPlanet(fleetId, 0);
        emit FleetUndocked(planetId, fleetId);
    }

    function _removeFromBerth(uint256 planetId, uint256 fleetId) internal {
        uint256 idxPlusOne = _berthIndexPlusOne[fleetId];
        if (idxPlusOne == 0) return;
        uint256 idx = idxPlusOne - 1;
        uint256[] storage berths = _planetBerths[planetId];
        uint256 lastIdx = berths.length - 1;
        if (idx != lastIdx) {
            uint256 movedId = berths[lastIdx];
            berths[idx] = movedId;
            _berthIndexPlusOne[movedId] = idx + 1;
        }
        berths.pop();
        delete _berthIndexPlusOne[fleetId];
    }
}
