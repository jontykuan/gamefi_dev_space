// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {PlanetInfra} from "./PlanetInfra.sol";

/// @title PlanetDocking
/// @notice Planet berth capacity, prepaid docking with anti-frontrunning `maxFeePerHour`, O(1) lazy eviction
///         to orbital safe zone, docked staking harvest, planet vault, and tow-beacon blacklist grandfathering (T-202, G-04a, S-02).
///         - Prepaid docking locks `paidUntilTimestamp`; subsequent fee hikes never affect paid hours; planet owner's own ships are free.
///         - Lazy eviction triggers when berths are full and candidate's `paidUntilTimestamp` expired OR idle > 7 days:
///           stops harvest, frees berth, moves fleet to orbital safe zone with immunity, preserves all onboard cargo.
///         - Blacklist grandfathering: blocks only NEW actions (`dockAtPlanet`, `extendDocking`, `depositToVault`, `bindTowBeacon`);
///           guarantees existing docked harvest/undock, `withdrawFromVault` (unless LootLocked), and final grandfathered tow beacon use.
contract PlanetDocking is Ownable {
    struct DockedHarvestSession {
        uint256 planetId;
        uint64 startedAt;
        uint64 lastClaimAt;
        bool active;
    }

    struct DockingStatus {
        uint256 planetId;
        uint64 dockedAt;
        uint64 paidUntilTimestamp;
        uint256 lockedFeePerHour;
        bool isDocked;
        bool inOrbitalSafeZone;
        uint256 orbitalSafePlanetId;
    }

    uint256 public constant IDLE_EVICTION_AGE = 7 days;
    uint256 public constant DEFAULT_HARVEST_BASE_RATE = 100;
    uint64 public constant ORBITAL_SAFE_IMMUNITY = 24 hours;

    uint256 public immutable maxBerthsPerPlanet;
    IFleetState public immutable fleetState;

    PlanetNFT public planets;
    ICargoLedger public cargoLedger;
    GameConfig public gameConfig;
    PlanetInfra public planetInfra;
    FuelToken public fuelToken;
    DirectionTokens public resourceTokens;

    // planetId => docked fleetIds
    mapping(uint256 => uint256[]) private _planetBerths;
    // fleetId => index+1 in _planetBerths[planetId]
    mapping(uint256 => uint256) private _berthIndexPlusOne;
    // fleetId => active docked staking harvest session
    mapping(uint256 => DockedHarvestSession) public harvestSessions;
    // fleetId => S-02 prepaid docking & orbital safe zone state
    mapping(uint256 => DockingStatus) private _dockingStatus;
    // planetId => user => resourceId => escrowed vault balance (S-02 blacklist grandfathering)
    mapping(uint256 => mapping(address => mapping(uint16 => uint256))) public vaultBalance;
    // fleetId => planetId bound as tow beacon (S-02 blacklist grandfathering)
    mapping(uint256 => uint256) public boundTowBeaconPlanet;

    error UnauthorizedFleetOwner();
    error AlreadyDocked(uint256 fleetId, uint256 planetId);
    error FleetNotDocked(uint256 fleetId);
    error BerthsFullCandidateRequired(uint256 planetId);
    error CandidateNotDockedHere(uint256 candidateId, uint256 planetId);
    error CandidateStillActive(uint256 candidateId, uint256 lastActionAt);
    error HarvestModulesNotConfigured();
    error HarvestSessionAlreadyActive(uint256 fleetId);
    error HarvestSessionNotActive(uint256 fleetId);
    error InvalidDockingDuration();
    error BlacklistedByPlanet(uint256 planetId, address user);
    error DockingFeeExceedsMax(uint256 planetId, uint256 currentFeePerHour, uint256 maxFeePerHour);
    error BoundFuelForbiddenForDockingFee(address payer, uint256 required, uint256 unboundBalance, uint256 boundBalance);
    error FuelTokenNotConfigured();
    error ResourceTokensNotConfigured();
    error ZeroAmount();
    error InsufficientVaultBalance(uint256 planetId, address user, uint16 resourceId, uint256 available, uint256 requested);
    error VaultWithdrawLootLocked(uint256 fleetId);
    error NoBoundTowBeacon(uint256 fleetId);

    event FleetDocked(uint256 indexed planetId, uint256 indexed fleetId);
    event FleetDockedPrepaid(
        uint256 indexed planetId,
        uint256 indexed fleetId,
        uint64 paidUntilTimestamp,
        uint256 feePerHour,
        uint256 totalFeePaid
    );
    event DockingExtended(
        uint256 indexed planetId,
        uint256 indexed fleetId,
        uint64 newPaidUntilTimestamp,
        uint256 feePerHour,
        uint256 totalFeePaid
    );
    event FleetUndocked(uint256 indexed planetId, uint256 indexed fleetId);
    event ZombieFleetEvicted(uint256 indexed planetId, uint256 indexed evictedFleetId, address indexed by);
    event FleetEvictedToOrbitalSafeZone(
        uint256 indexed planetId, uint256 indexed evictedFleetId, address indexed by, uint64 immuneUntil
    );
    event DockedHarvestStarted(uint256 indexed planetId, uint256 indexed fleetId, uint64 startedAt);
    event DockedHarvestClaimed(uint256 indexed planetId, uint256 indexed fleetId, uint16 resourceId, uint256 amount);
    event DockedHarvestStopped(uint256 indexed planetId, uint256 indexed fleetId);
    event VaultDeposited(uint256 indexed planetId, address indexed user, uint16 indexed resourceId, uint256 amount);
    event VaultWithdrawn(uint256 indexed planetId, address indexed user, uint16 indexed resourceId, uint256 amount);
    event TowBeaconBound(uint256 indexed fleetId, uint256 indexed planetId);
    event TowBeaconCompletedAndUnbound(uint256 indexed fleetId, uint256 indexed planetId, bool wasBlacklisted);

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

    function setFuelToken(address _fuelToken) external onlyOwner {
        fuelToken = FuelToken(_fuelToken);
    }

    function setResourceTokens(address _resourceTokens) external onlyOwner {
        resourceTokens = DirectionTokens(_resourceTokens);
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

    /// @notice S-02 observable view: returns full prepaid docking & orbital safe zone status for `fleetId`.
    function getDockingStatus(uint256 fleetId) external view returns (DockingStatus memory) {
        return _dockingStatus[fleetId];
    }

    /// @notice S-02 prepaid docking (4-arg spec signature, no eviction candidate).
    function dockAtPlanet(uint256 fleetId, uint256 planetId, uint256 durationHours, uint256 maxFeePerHour) external {
        _dockPrepaid(fleetId, planetId, durationHours, maxFeePerHour, 0);
    }

    /// @notice S-02 prepaid docking with optional O(1) lazy eviction candidate when berths are full.
    function dockAtPlanet(
        uint256 fleetId,
        uint256 planetId,
        uint256 durationHours,
        uint256 maxFeePerHour,
        uint256 evictCandidateId
    ) external {
        _dockPrepaid(fleetId, planetId, durationHours, maxFeePerHour, evictCandidateId);
    }

    /// @notice Legacy 3-arg docking preserved for backwards compatibility (free / zero-hour legacy tests).
    function dockAtPlanet(uint256 fleetId, uint256 planetId, uint256 evictCandidateId) external {
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        _dockCore(fleetId, planetId, evictCandidateId, 0, 0);
    }

    /// @notice S-02: extends prepaid docking duration; blocks blacklisted users and guards against mempool fee hikes.
    function extendDocking(uint256 fleetId, uint256 additionalHours, uint256 maxFeePerHour) external {
        if (additionalHours == 0) revert InvalidDockingDuration();
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        uint256 planetId = info.dockedPlanetId;
        if (planetId == 0) revert FleetNotDocked(fleetId);

        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }

        (uint256 feePerHour, uint256 totalFee) = _collectDockingFee(planetId, additionalHours, maxFeePerHour);

        DockingStatus storage st = _dockingStatus[fleetId];
        uint64 baseTs = st.paidUntilTimestamp > uint64(block.timestamp)
            ? st.paidUntilTimestamp
            : uint64(block.timestamp);
        uint64 newPaidUntil = uint64(uint256(baseTs) + additionalHours * 1 hours);
        st.paidUntilTimestamp = newPaidUntil;
        st.lockedFeePerHour = feePerHour;

        fleetState.touchAction(fleetId);
        emit DockingExtended(planetId, fleetId, newPaidUntil, feePerHour, totalFee);
    }

    /// @notice S-02 Planet Vault deposit: blocked for blacklisted users.
    function depositToVault(uint256 planetId, uint16 resourceId, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        if (address(resourceTokens) == address(0)) revert ResourceTokensNotConfigured();
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        resourceTokens.burn(msg.sender, uint256(resourceId), amount);
        vaultBalance[planetId][msg.sender][resourceId] += amount;
        emit VaultDeposited(planetId, msg.sender, resourceId, amount);
    }

    /// @notice S-02 Planet Vault withdrawal (Grandfathered): NEVER blocked by blacklist; blocked only if fleet is LootLocked.
    function withdrawFromVault(uint256 planetId, uint256 fleetId, uint16 resourceId, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        if (address(resourceTokens) == address(0)) revert ResourceTokensNotConfigured();
        if (fleetId != 0 && address(cargoLedger) != address(0) && cargoLedger.isLootLocked(fleetId)) {
            revert VaultWithdrawLootLocked(fleetId);
        }
        uint256 cur = vaultBalance[planetId][msg.sender][resourceId];
        if (cur < amount) {
            revert InsufficientVaultBalance(planetId, msg.sender, resourceId, cur, amount);
        }
        vaultBalance[planetId][msg.sender][resourceId] = cur - amount;
        resourceTokens.mint(msg.sender, uint256(resourceId), amount);
        emit VaultWithdrawn(planetId, msg.sender, resourceId, amount);
    }

    /// @notice S-02 Tow Beacon binding: blocked for blacklisted users.
    function bindTowBeacon(uint256 fleetId, uint256 planetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        boundTowBeaconPlanet[fleetId] = planetId;
        emit TowBeaconBound(fleetId, planetId);
    }

    /// @notice S-02 Tow Beacon completion (Grandfathered): even if caller was blacklisted after binding,
    ///         allows completing the final tow to the bound planet, then automatically unbinds the beacon.
    function completeTowToBeacon(uint256 fleetId) external returns (uint256 targetPlanetId) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        targetPlanetId = boundTowBeaconPlanet[fleetId];
        if (targetPlanetId == 0) revert NoBoundTowBeacon(fleetId);

        bool wasBlacklisted = address(planetInfra) != address(0) && planetInfra.isBlacklisted(targetPlanetId, msg.sender);
        // Auto-unbind after completing the grandfathered tow (no subsequent uses if blacklisted)
        boundTowBeaconPlanet[fleetId] = 0;

        emit TowBeaconCompletedAndUnbound(fleetId, targetPlanetId, wasBlacklisted);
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

    /// @notice Claims docked staking harvest directly into `fleetCargo[fleetId]` (Grandfathered: allowed even if blacklisted while still docked).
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

    /// @notice Hook called on initiateMove / abandonFleet / voluntary undock (Grandfathered: never blocked by blacklist).
    function undock(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner();
        _clearHarvestSession(fleetId);
        _undockInternal(fleetId, info.dockedPlanetId);
    }

    function _dockPrepaid(
        uint256 fleetId,
        uint256 planetId,
        uint256 durationHours,
        uint256 maxFeePerHour,
        uint256 evictCandidateId
    ) internal {
        if (durationHours == 0) revert InvalidDockingDuration();
        if (address(planetInfra) != address(0) && planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }

        (uint256 feePerHour, uint256 totalFee) = _collectDockingFee(planetId, durationHours, maxFeePerHour);
        uint64 paidUntil = uint64(block.timestamp + durationHours * 1 hours);

        _dockCore(fleetId, planetId, evictCandidateId, paidUntil, feePerHour);
        emit FleetDockedPrepaid(planetId, fleetId, paidUntil, feePerHour, totalFee);
    }

    function _collectDockingFee(uint256 planetId, uint256 durationHours, uint256 maxFeePerHour)
        internal
        returns (uint256 feePerHour, uint256 totalFee)
    {
        bool isOwner = address(planets) != address(0) && planets.ownerOf(planetId) == msg.sender;
        if (isOwner) {
            return (0, 0);
        }
        feePerHour = address(planetInfra) != address(0) ? planetInfra.planetDockingFeePerHour(planetId) : 0;
        if (feePerHour > maxFeePerHour) {
            revert DockingFeeExceedsMax(planetId, feePerHour, maxFeePerHour);
        }
        totalFee = feePerHour * durationHours;
        if (totalFee > 0) {
            if (address(fuelToken) == address(0)) revert FuelTokenNotConfigured();
            uint256 unboundBal = fuelToken.balanceOf(msg.sender);
            if (unboundBal < totalFee && address(cargoLedger) != address(0)) {
                uint256 boundBal = cargoLedger.getBoundBalance(msg.sender, 0);
                if (boundBal > 0) {
                    revert BoundFuelForbiddenForDockingFee(msg.sender, totalFee, unboundBal, boundBal);
                }
            }
            address planetOwner = planets.ownerOf(planetId);
            fuelToken.transferFrom(msg.sender, planetOwner, totalFee);
        }
    }

    function _dockCore(
        uint256 fleetId,
        uint256 planetId,
        uint256 evictCandidateId,
        uint64 paidUntil,
        uint256 lockedFeePerHour
    ) internal {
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
            _evictToOrbitalSafeZone(planetId, evictCandidateId);
        }

        berths.push(fleetId);
        _berthIndexPlusOne[fleetId] = berths.length;
        fleetState.setDockedPlanet(fleetId, planetId);
        fleetState.touchAction(fleetId);

        _dockingStatus[fleetId] = DockingStatus({
            planetId: planetId,
            dockedAt: uint64(block.timestamp),
            paidUntilTimestamp: paidUntil,
            lockedFeePerHour: lockedFeePerHour,
            isDocked: true,
            inOrbitalSafeZone: false,
            orbitalSafePlanetId: 0
        });

        emit FleetDocked(planetId, fleetId);
    }

    /// @dev O(1) lazy eviction to the planet's orbital safe zone when prepaid period expired OR idle > 7 days.
    ///      Stops harvesting, frees berth, maintains immunity, and keeps all onboard cargo untouched.
    function _evictToOrbitalSafeZone(uint256 planetId, uint256 candidateId) internal {
        IFleetState.FleetInfo memory cand = fleetState.getFleetInfo(candidateId);
        if (cand.dockedPlanetId != planetId) revert CandidateNotDockedHere(candidateId, planetId);

        DockingStatus storage st = _dockingStatus[candidateId];
        bool paidExpired = st.paidUntilTimestamp != 0 && block.timestamp > st.paidUntilTimestamp;
        bool idleExpired = block.timestamp - cand.lastActionAt > idleEvictionAge();
        if (!paidExpired && !idleExpired) {
            revert CandidateStillActive(candidateId, cand.lastActionAt);
        }

        _clearHarvestSession(candidateId);
        _removeFromBerth(planetId, candidateId);
        fleetState.setDockedPlanet(candidateId, 0);

        uint64 targetImmune = uint64(block.timestamp + ORBITAL_SAFE_IMMUNITY);
        uint64 finalImmune = cand.immuneUntil > targetImmune ? cand.immuneUntil : targetImmune;
        fleetState.setImmunity(candidateId, finalImmune);

        st.planetId = 0;
        st.isDocked = false;
        st.inOrbitalSafeZone = true;
        st.orbitalSafePlanetId = planetId;

        emit ZombieFleetEvicted(planetId, candidateId, msg.sender);
        emit FleetEvictedToOrbitalSafeZone(planetId, candidateId, msg.sender, finalImmune);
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
        DockingStatus storage st = _dockingStatus[fleetId];
        st.planetId = 0;
        st.isDocked = false;
        st.paidUntilTimestamp = 0;
        st.lockedFeePerHour = 0;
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
