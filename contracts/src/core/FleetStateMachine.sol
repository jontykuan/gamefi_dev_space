// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";

/// @title FleetStateMachine
/// @notice Enforces the strict FleetState transition matrix (T-101).
///         Make Impossible States Impossible: illegal transitions revert deterministically.
contract FleetStateMachine is IFleetState, Ownable {
    uint256 public nextFleetId = 1;
    mapping(uint256 => FleetInfo) private _fleets;
    mapping(address => bool) public authorizedModules;

    constructor() Ownable(msg.sender) {}

    modifier onlyModuleOrOwner() {
        if (msg.sender != owner() && !authorizedModules[msg.sender]) {
            revert UnauthorizedFleetCaller(msg.sender);
        }
        _;
    }

    function setAuthorizedModule(address module, bool allowed) external onlyOwner {
        authorizedModules[module] = allowed;
    }

    function createFleet(address fleetOwner, uint32 sectorId, bytes32 coordHash)
        external
        onlyModuleOrOwner
        returns (uint256 fleetId)
    {
        fleetId = nextFleetId++;
        _fleets[fleetId] = FleetInfo({
            owner: fleetOwner,
            state: FleetState.IdleExposed,
            lastActionAt: uint64(block.timestamp),
            moveNonce: 0,
            sectorId: sectorId,
            coordHash: coordHash,
            dockedPlanetId: 0,
            immuneUntil: 0
        });
        emit FleetCreated(fleetId, fleetOwner, sectorId, coordHash);
    }

    function getFleetState(uint256 fleetId) external view override returns (FleetState) {
        if (_fleets[fleetId].owner == address(0)) revert FleetNotFound(fleetId);
        return _fleets[fleetId].state;
    }

    function getFleetInfo(uint256 fleetId) external view override returns (FleetInfo memory) {
        if (_fleets[fleetId].owner == address(0)) revert FleetNotFound(fleetId);
        return _fleets[fleetId];
    }

    /// @notice Strict state transition matrix:
    ///         - IdleExposed -> Stealth, InTransit, CombatLocked, Derelict
    ///         - Stealth     -> IdleExposed, InTransit, SignalLost, CombatLocked, Derelict
    ///         - InTransit   -> IdleExposed, Stealth, Derelict
    ///         - SignalLost  -> Stealth, IdleExposed, Derelict (cannot enter InTransit or CombatLocked/InBattle)
    ///         - CombatLocked-> InBattle, Stealth, IdleExposed
    ///         - InBattle    -> IdleExposed, Stealth, Derelict
    ///         - Derelict    -> (none)
    function isTransitionAllowed(FleetState from, FleetState to) public pure override returns (bool) {
        if (from == to) return false;
        if (from == FleetState.IdleExposed) {
            return to == FleetState.Stealth
                || to == FleetState.InTransit
                || to == FleetState.CombatLocked
                || to == FleetState.Derelict;
        }
        if (from == FleetState.Stealth) {
            return to == FleetState.IdleExposed
                || to == FleetState.InTransit
                || to == FleetState.SignalLost
                || to == FleetState.CombatLocked
                || to == FleetState.Derelict;
        }
        if (from == FleetState.InTransit) {
            return to == FleetState.IdleExposed
                || to == FleetState.Stealth
                || to == FleetState.Derelict;
        }
        if (from == FleetState.SignalLost) {
            return to == FleetState.Stealth
                || to == FleetState.IdleExposed
                || to == FleetState.Derelict;
        }
        if (from == FleetState.CombatLocked) {
            return to == FleetState.InBattle
                || to == FleetState.Stealth
                || to == FleetState.IdleExposed;
        }
        if (from == FleetState.InBattle) {
            return to == FleetState.IdleExposed
                || to == FleetState.Stealth
                || to == FleetState.Derelict;
        }
        return false; // Derelict is terminal
    }

    /// @notice SignalLost, CombatLocked, InBattle, InTransit, IdleExposed, Derelict are NEVER targetable by gravity-wave radar.
    function isTargetableByRadar(uint256 fleetId) external view override returns (bool) {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) return false;
        return f.state == FleetState.Stealth && block.timestamp >= f.immuneUntil;
    }

    function transitionState(uint256 fleetId, FleetState to) external override onlyModuleOrOwner {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        FleetState from = f.state;
        if (!isTransitionAllowed(from, to)) {
            revert InvalidStateTransition(fleetId, from, to);
        }
        f.state = to;
        emit FleetStateChanged(fleetId, from, to);
    }

    function touchAction(uint256 fleetId) external override onlyModuleOrOwner {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        f.lastActionAt = uint64(block.timestamp);
        emit FleetActionTouched(fleetId, f.lastActionAt);
    }

    function setStealthCoord(uint256 fleetId, uint32 sectorId, bytes32 newCoordHash, uint64 newMoveNonce)
        external
        override
        onlyModuleOrOwner
    {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        f.sectorId = sectorId;
        f.coordHash = newCoordHash;
        f.moveNonce = newMoveNonce;
        emit FleetCoordUpdated(fleetId, sectorId, newCoordHash, newMoveNonce);
    }

    function setDockedPlanet(uint256 fleetId, uint256 planetId) external override onlyModuleOrOwner {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        f.dockedPlanetId = planetId;
        emit FleetDockedPlanetChanged(fleetId, planetId);
    }

    function setImmunity(uint256 fleetId, uint64 immuneUntil) external override onlyModuleOrOwner {
        FleetInfo storage f = _fleets[fleetId];
        if (f.owner == address(0)) revert FleetNotFound(fleetId);
        f.immuneUntil = immuneUntil;
    }
}
