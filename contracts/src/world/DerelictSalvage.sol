// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {GameConfig} from "../core/GameConfig.sol";

/// @title DerelictSalvage
/// @notice Lazy idle-to-Derelict transition (7d closed beta via GameConfig) & radar-scanned cargo salvage (G-06c).
///         - `FleetMarkedDerelict` emits ONLY `(fleetId, sectorId)` — never leaks exact coordinates or coordHash.
///         - Salvaging requires prior radar scan (`scanDerelict`) in the same sector before claiming cargo residual.
contract DerelictSalvage is Ownable {
    uint256 public constant SCAN_COST_FUEL = 10e18;

    IFleetState public immutable fleetState;
    ICargoLedger public immutable cargoLedger;
    FuelToken public immutable fuel;
    GameConfig public immutable gameConfig;

    // derelictFleetId => scanner address => scanned
    mapping(uint256 => mapping(address => bool)) public scannedBy;
    // derelictFleetId => whether residual cargo has been salvaged
    mapping(uint256 => bool) public salvaged;

    error AlreadyDerelict(uint256 fleetId);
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

    function isDerelictEligible(uint256 fleetId) external view returns (bool) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.state == IFleetState.FleetState.Derelict) return false;
        if (!fleetState.isTransitionAllowed(info.state, IFleetState.FleetState.Derelict)) return false;
        uint256 required = gameConfig.derelictIdleSeconds();
        return block.timestamp >= uint256(info.lastActionAt) + required;
    }

    /// @notice Permissionless lazy transition: marks a fleet `Derelict` once idle >= `GameConfig.derelictIdleDays`.
    ///         Emits ONLY `sectorId` without leaking exact coordinates.
    function markDerelict(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.state == IFleetState.FleetState.Derelict) revert AlreadyDerelict(fleetId);

        uint256 required = gameConfig.derelictIdleSeconds();
        uint256 idle = block.timestamp > info.lastActionAt ? block.timestamp - uint256(info.lastActionAt) : 0;
        if (idle < required) {
            revert FleetNotIdleLongEnough(fleetId, idle, required);
        }

        fleetState.transitionState(fleetId, IFleetState.FleetState.Derelict);
        if (info.dockedPlanetId != 0) {
            fleetState.setDockedPlanet(fleetId, 0);
        }

        emit FleetMarkedDerelict(fleetId, info.sectorId);
    }

    /// @notice Radar-scans and locates a `Derelict` fleet in the same sector (burns 10 FUEL).
    function scanDerelict(uint256 salvagerFleetId, uint256 derelictFleetId) external {
        IFleetState.FleetInfo memory sInfo = fleetState.getFleetInfo(salvagerFleetId);
        if (sInfo.owner != msg.sender) revert UnauthorizedSalvager(salvagerFleetId);
        _requireActiveSalvager(salvagerFleetId, sInfo.state);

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
    function salvageDerelict(uint256 salvagerFleetId, uint256 derelictFleetId)
        external
        returns (uint256 totalSalvaged)
    {
        if (salvaged[derelictFleetId]) revert DerelictAlreadySalvaged(derelictFleetId);
        if (!scannedBy[derelictFleetId][msg.sender]) revert DerelictNotScanned(derelictFleetId, msg.sender);

        IFleetState.FleetInfo memory sInfo = fleetState.getFleetInfo(salvagerFleetId);
        if (sInfo.owner != msg.sender) revert UnauthorizedSalvager(salvagerFleetId);
        _requireActiveSalvager(salvagerFleetId, sInfo.state);

        IFleetState.FleetInfo memory dInfo = fleetState.getFleetInfo(derelictFleetId);
        if (dInfo.state != IFleetState.FleetState.Derelict) {
            revert FleetNotDerelict(derelictFleetId, dInfo.state);
        }
        if (sInfo.sectorId != dInfo.sectorId) {
            revert SectorMismatchForSalvage(sInfo.sectorId, dInfo.sectorId);
        }

        salvaged[derelictFleetId] = true;

        (uint16[] memory rids, uint256[] memory amts) = cargoLedger.getFleetCargoSnapshot(derelictFleetId);
        (,, uint256 usedCap, uint256 maxCap) = cargoLedger.getCargoUsage(salvagerFleetId);
        uint256 remCap = maxCap > usedCap ? maxCap - usedCap : 0;

        for (uint256 i = 0; i < rids.length && remCap > 0; ++i) {
            uint256 amt = amts[i];
            if (amt == 0) continue;
            uint256 take = amt <= remCap ? amt : remCap;
            cargoLedger.debitFleetCargoForCombat(derelictFleetId, rids[i], take);
            cargoLedger.creditFleetCargo(salvagerFleetId, rids[i], take);
            remCap -= take;
            totalSalvaged += take;
        }

        fleetState.touchAction(salvagerFleetId);
        emit DerelictSalvaged(derelictFleetId, salvagerFleetId, msg.sender, dInfo.sectorId, totalSalvaged);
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
