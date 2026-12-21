// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {ShipHullRegistry} from "../core/ShipHullRegistry.sol";

/// @title DerelictSalvage
/// @notice Lazy idle-to-Derelict transition (7d closed beta via GameConfig), radar-scanned cargo salvage (G-06c),
///         and v5.8 linear derelict decay (70% -> 0% over 10 days from `becameDerelictAt`, capped at 90% with hull bonus) (R-06).
///         - `FleetMarkedDerelict` emits ONLY `(fleetId, sectorId)` — never leaks exact coordinates or coordHash.
///         - Salvaging requires prior radar scan (`scanDerelict`) in the same sector before claiming cargo residual.
interface IFleetStateLockGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
    function requireNotLockedOrImpounded(uint256 fleetId) external view;
    function forceClearMothball(uint256 fleetId) external;
}

interface IPlanetDockingBerthReleaseDS {
    function releaseDerelictBerth(uint256 fleetId) external;
}

contract DerelictSalvage is Ownable {
    uint256 public constant SCAN_COST_FUEL = 10e18;
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant DECAY_INITIAL_BPS = 7_000; // 70% at becameDerelictAt
    uint256 public constant DECAY_DURATION = 10 days; // 70% -> 0% linearly over 10 days
    uint256 public constant SALVAGE_CAP_BPS = 9_000; // 90% absolute cap

    IFleetState public immutable fleetState;
    ICargoLedger public immutable cargoLedger;
    FuelToken public immutable fuel;
    GameConfig public immutable gameConfig;

    ShipHullRegistry public shipHullRegistry;
    address public planetDocking;
    bool public decayEnabled;
    bool public decayToggleLocked;
    error ParamLocked();

    // derelictFleetId => timestamp when marked Derelict (R-06 decay anchor)
    mapping(uint256 => uint64) public becameDerelictAt;
    // optional fleetId => hullModelId for salvageRecoveryBps bonus
    mapping(uint256 => uint16) public fleetHullModel;
    // derelictFleetId => scanner address => scanned
    mapping(uint256 => mapping(address => bool)) public scannedBy;
    // derelictFleetId => whether residual cargo has been salvaged
    mapping(uint256 => bool) public salvaged;

    error AlreadyDerelict(uint256 fleetId);
    error PlanetDockingNotConfigured();
    error FleetNotIdleLongEnough(uint256 fleetId, uint256 idleSeconds, uint256 requiredSeconds);
    error FleetNotDerelict(uint256 fleetId, IFleetState.FleetState currentState);
    error UnauthorizedSalvager(uint256 fleetId);
    error SalvagerStateInvalid(uint256 fleetId, IFleetState.FleetState currentState);
    error SectorMismatchForSalvage(uint32 salvagerSector, uint32 derelictSector);
    error DerelictNotScanned(uint256 derelictFleetId, address salvager);
    error DerelictAlreadySalvaged(uint256 derelictFleetId);

    /// @notice Strictly exposes ONLY `fleetId` and `sectorId` — no plaintext coordinates or coordHash.
    event FleetMarkedDerelict(uint256 indexed fleetId, uint32 indexed sectorId);
    event DerelictScanned(
        uint256 indexed derelictFleetId, uint256 indexed salvagerFleetId, address indexed scanner, uint32 sectorId
    );
    event DerelictSalvaged(
        uint256 indexed derelictFleetId,
        uint256 indexed salvagerFleetId,
        address indexed salvager,
        uint32 sectorId,
        uint256 totalUnitsSalvaged
    );

    constructor(address _fleetState, address _cargoLedger, address _fuel, address _gameConfig) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        cargoLedger = ICargoLedger(_cargoLedger);
        fuel = FuelToken(_fuel);
        gameConfig = GameConfig(_gameConfig);
    }

    function setDecayEnabled(bool enabled) external onlyOwner {
        if (decayToggleLocked) revert ParamLocked();
        decayToggleLocked = true;
        decayEnabled = enabled;
    }

    function setPlanetDocking(address _docking) external onlyOwner {
        planetDocking = _docking;
    }

    function setShipHullRegistry(address _shipHullRegistry) external onlyOwner {
        shipHullRegistry = ShipHullRegistry(_shipHullRegistry);
    }

    function setFleetHullModel(uint256 fleetId, uint16 hullModelId) external onlyOwner {
        fleetHullModel[fleetId] = hullModelId;
    }

    function isDerelictEligible(uint256 fleetId) external view returns (bool) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.state == IFleetState.FleetState.Derelict) return false;
        if (!fleetState.isTransitionAllowed(info.state, IFleetState.FleetState.Derelict)) return false;
        uint256 required = gameConfig.effectiveDerelictIdleSeconds(info.lastActionAt);
        return block.timestamp >= uint256(info.lastActionAt) + required;
    }

    /// @notice R-06 v5.8 linear derelict decay view: starts at 70% (`7000` bps) at `becameDerelictAt`,
    ///         decays linearly to 0% over 10 days, optionally multiplied by salvager hull `salvageRecoveryBps`,
    ///         and strictly capped at 90% (`9000` bps).
    function getSalvageRatioBps(uint256 derelictFleetId, uint256 salvagerFleetId) public view returns (uint256) {
        uint64 markedAt = becameDerelictAt[derelictFleetId];
        if (markedAt == 0) {
            IFleetState.FleetInfo memory dInfo = fleetState.getFleetInfo(derelictFleetId);
            if (dInfo.state == IFleetState.FleetState.Derelict && dInfo.lastActionAt > 0) {
                markedAt = dInfo.lastActionAt;
            }
        }
        uint256 baseBps;
        if (markedAt == 0) {
            baseBps = DECAY_INITIAL_BPS;
        } else {
            uint256 elapsed = block.timestamp > markedAt ? block.timestamp - uint256(markedAt) : 0;
            if (elapsed >= DECAY_DURATION) {
                return 0;
            }
            baseBps = (DECAY_INITIAL_BPS * (DECAY_DURATION - elapsed)) / DECAY_DURATION;
        }

        uint256 recoveryBps = BPS_DENOMINATOR;
        if (address(shipHullRegistry) != address(0)) {
            uint16 modelId = fleetHullModel[salvagerFleetId];
            try shipHullRegistry.getShipHull(modelId) returns (ShipHullRegistry.ShipHull memory hull) {
                if (hull.salvageRecoveryBps > 0) {
                    recoveryBps = uint256(hull.salvageRecoveryBps);
                }
            } catch {}
        }

        uint256 effectiveBps = (baseBps * recoveryBps) / BPS_DENOMINATOR;
        return effectiveBps > SALVAGE_CAP_BPS ? SALVAGE_CAP_BPS : effectiveBps;
    }

    /// @notice S-16 Derelict Decay UI view: returns remaining salvageable percentage (0..70, for `廢棄飛船（尚餘 X%）`).
    function getDerelictRemainingPercent(uint256 derelictFleetId) external view returns (uint256) {
        uint64 markedAt = becameDerelictAt[derelictFleetId];
        if (markedAt == 0) {
            IFleetState.FleetInfo memory dInfo = fleetState.getFleetInfo(derelictFleetId);
            if (dInfo.state != IFleetState.FleetState.Derelict) return 0;
            markedAt = dInfo.lastActionAt;
        }
        if (markedAt == 0) return DECAY_INITIAL_BPS / 100;
        uint256 elapsed = block.timestamp > markedAt ? block.timestamp - uint256(markedAt) : 0;
        if (elapsed >= DECAY_DURATION) return 0;
        uint256 baseBps = (DECAY_INITIAL_BPS * (DECAY_DURATION - elapsed)) / DECAY_DURATION;
        return baseBps / 100;
    }

    /// @notice Permissionless lazy transition: marks a fleet `Derelict` once idle >= `GameConfig.derelictIdleDays`.
    ///         Emits ONLY `sectorId` without leaking exact coordinates.
    function markDerelict(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.state == IFleetState.FleetState.Derelict) revert AlreadyDerelict(fleetId);
        IFleetStateLockGuard(address(fleetState)).requireNotLockedOrImpounded(fleetId);

        uint256 required = gameConfig.effectiveDerelictIdleSeconds(info.lastActionAt);
        uint256 idle = block.timestamp > info.lastActionAt ? block.timestamp - uint256(info.lastActionAt) : 0;
        if (idle < required) {
            revert FleetNotIdleLongEnough(fleetId, idle, required);
        }

        IFleetStateLockGuard(address(fleetState)).forceClearMothball(fleetId);
        fleetState.transitionState(fleetId, IFleetState.FleetState.Derelict);
        becameDerelictAt[fleetId] = uint64(block.timestamp);
        if (info.dockedPlanetId != 0) {
            if (planetDocking == address(0)) revert PlanetDockingNotConfigured();
            fleetState.setDockedPlanet(fleetId, 0);
            IPlanetDockingBerthReleaseDS(planetDocking).releaseDerelictBerth(fleetId);
        } else if (planetDocking != address(0)) {
            IPlanetDockingBerthReleaseDS(planetDocking).releaseDerelictBerth(fleetId);
        }

        emit FleetMarkedDerelict(fleetId, info.sectorId);
    }

    /// @notice Radar-scans and locates a `Derelict` fleet in the same sector (burns 10 FUEL).
    function scanDerelict(uint256 salvagerFleetId, uint256 derelictFleetId) external {
        IFleetState.FleetInfo memory sInfo = fleetState.getFleetInfo(salvagerFleetId);
        if (sInfo.owner != msg.sender) revert UnauthorizedSalvager(salvagerFleetId);
        _requireActiveSalvager(salvagerFleetId, sInfo.state);
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(salvagerFleetId);

        IFleetState.FleetInfo memory dInfo = fleetState.getFleetInfo(derelictFleetId);
        if (dInfo.state != IFleetState.FleetState.Derelict) {
            revert FleetNotDerelict(derelictFleetId, dInfo.state);
        }
        if (sInfo.sectorId != dInfo.sectorId) {
            revert SectorMismatchForSalvage(sInfo.sectorId, dInfo.sectorId);
        }

        fuel.burnFrom(msg.sender, SCAN_COST_FUEL);
        scannedBy[derelictFleetId][msg.sender] = true;
        fleetState.touchAction(salvagerFleetId);

        emit DerelictScanned(derelictFleetId, salvagerFleetId, msg.sender, dInfo.sectorId);
    }

    /// @notice Claims residual cargo from a radar-scanned `Derelict` fleet into `salvagerFleetId`.
    ///         When `decayEnabled` is true, applies `getSalvageRatioBps` (70%->0% over 10d, 90% cap) and clears derelict cargo.
    function salvageDerelict(uint256 salvagerFleetId, uint256 derelictFleetId)
        external
        returns (uint256 totalSalvaged)
    {
        if (salvaged[derelictFleetId]) revert DerelictAlreadySalvaged(derelictFleetId);
        if (!scannedBy[derelictFleetId][msg.sender]) revert DerelictNotScanned(derelictFleetId, msg.sender);

        IFleetState.FleetInfo memory sInfo = fleetState.getFleetInfo(salvagerFleetId);
        if (sInfo.owner != msg.sender) revert UnauthorizedSalvager(salvagerFleetId);
        _requireActiveSalvager(salvagerFleetId, sInfo.state);
        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(salvagerFleetId);

        IFleetState.FleetInfo memory dInfo = fleetState.getFleetInfo(derelictFleetId);
        if (dInfo.state != IFleetState.FleetState.Derelict) {
            revert FleetNotDerelict(derelictFleetId, dInfo.state);
        }
        if (sInfo.sectorId != dInfo.sectorId) {
            revert SectorMismatchForSalvage(sInfo.sectorId, dInfo.sectorId);
        }

        salvaged[derelictFleetId] = true;

        uint256 ratioBps = decayEnabled ? getSalvageRatioBps(derelictFleetId, salvagerFleetId) : BPS_DENOMINATOR;
        totalSalvaged = _transferSalvageCargo(salvagerFleetId, derelictFleetId, ratioBps);

        fleetState.touchAction(salvagerFleetId);
        emit DerelictSalvaged(derelictFleetId, salvagerFleetId, msg.sender, dInfo.sectorId, totalSalvaged);
    }

    function _transferSalvageCargo(uint256 salvagerFleetId, uint256 derelictFleetId, uint256 ratioBps)
        internal
        returns (uint256 totalSalvaged)
    {
        (uint16[] memory rids, uint256[] memory amts) = cargoLedger.getFleetCargoSnapshot(derelictFleetId);
        (,, uint256 usedCap, uint256 maxCap) = cargoLedger.getCargoUsage(salvagerFleetId);
        uint256 remCap = maxCap > usedCap ? maxCap - usedCap : 0;
        bool useDecay = decayEnabled;

        for (uint256 i = 0; i < rids.length; ++i) {
            uint256 amt = amts[i];
            if (amt == 0) continue;

            if (useDecay) {
                uint256 recoverable = (amt * ratioBps) / BPS_DENOMINATOR;
                uint256 take = recoverable <= remCap ? recoverable : remCap;
                cargoLedger.debitFleetCargoForCombat(derelictFleetId, rids[i], amt);
                if (take > 0) {
                    cargoLedger.creditFleetCargo(salvagerFleetId, rids[i], take);
                    remCap -= take;
                    totalSalvaged += take;
                }
            } else {
                if (remCap == 0) break;
                uint256 take = amt <= remCap ? amt : remCap;
                cargoLedger.debitFleetCargoForCombat(derelictFleetId, rids[i], take);
                cargoLedger.creditFleetCargo(salvagerFleetId, rids[i], take);
                remCap -= take;
                totalSalvaged += take;
            }
        }
    }

    function _requireActiveSalvager(uint256 fleetId, IFleetState.FleetState state) internal pure {
        if (
            state == IFleetState.FleetState.InTransit || state == IFleetState.FleetState.CombatLocked
                || state == IFleetState.FleetState.InBattle || state == IFleetState.FleetState.Derelict
        ) {
            revert SalvagerStateInvalid(fleetId, state);
        }
    }
}
