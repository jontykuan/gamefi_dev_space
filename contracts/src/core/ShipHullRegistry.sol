// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {CombatMath} from "../libraries/CombatMath.sol";

/// @title ShipHullRegistry
/// @notice Decouples ship class from hull model ID (`hullModelId` primary key, R-02).
///         - Stores class, tier, moduleSlots, base combat stats (hp/shield/attack), speedBps,
///           fuelBurnBps, cargoCapacity, isSoulbound, and enabled status per model.
///         - Closed beta pre-registers and enables 4 models:
///           0 (Pioneer / Civilian, soulbound), 101 (Assault T1), 201 (Shield T1, 1,600 cargo), 301 (Disruptor T1).
///         - Connects directly to `CombatMath.ShipUnit` and `CargoLedger` total weight capacity.
contract ShipHullRegistry is Ownable {
    uint16 public constant HULL_PIONEER = 0;
    uint16 public constant HULL_ASSAULT_T1 = 101;
    uint16 public constant HULL_SHIELD_T1 = 201;
    uint16 public constant HULL_DISRUPTOR_T1 = 301;

    struct ShipHull {
        uint16 hullModelId;
        string code;
        string name;
        IFleetState.ShipClass shipClass;
        uint8 tier;
        uint8 moduleSlots;
        uint256 hp;
        uint256 shield;
        uint256 attack;
        uint16 speedBps;
        uint16 fuelBurnBps;
        uint256 cargoCapacity;
        bool isSoulbound;
        bool enabled;
        bool exists;
    }

    mapping(uint16 => ShipHull) private _hulls;
    uint16[] private _registeredHullIds;

    error HullModelNotRegistered(uint16 hullModelId);
    error HullModelDisabled(uint16 hullModelId);
    error InvalidHullStats(uint16 hullModelId);

    event ShipHullRegistered(
        uint16 indexed hullModelId,
        IFleetState.ShipClass indexed shipClass,
        uint8 tier,
        uint8 moduleSlots,
        uint256 cargoCapacity,
        bool isSoulbound,
        bool enabled
    );
    event ShipHullEnabledUpdated(uint16 indexed hullModelId, bool enabled);

    constructor() Ownable(msg.sender) {
        // 0: 開拓者 (Pioneer — soulbound starter hull)
        _register(
            ShipHull({
                hullModelId: HULL_PIONEER,
                code: "HULL_PIONEER",
                name: unicode"開拓者號",
                shipClass: IFleetState.ShipClass.Civilian,
                tier: 0,
                moduleSlots: 1,
                hp: 500,
                shield: 100,
                attack: 20,
                speedBps: 10_000,
                fuelBurnBps: 10_000,
                cargoCapacity: 1_000,
                isSoulbound: true,
                enabled: true,
                exists: true
            })
        );

        // 101: 突擊艦 T1 (Assault — counters Disruptor at 1.4x)
        _register(
            ShipHull({
                hullModelId: HULL_ASSAULT_T1,
                code: "HULL_ASSAULT_T1",
                name: unicode"突擊艦",
                shipClass: IFleetState.ShipClass.Assault,
                tier: 1,
                moduleSlots: 2,
                hp: 1_000,
                shield: 200,
                attack: 180,
                speedBps: 11_000,
                fuelBurnBps: 10_500,
                cargoCapacity: 1_000,
                isSoulbound: false,
                enabled: true,
                exists: true
            })
        );

        // 201: 護盾艦 T1 (Shield — counters Assault at 1.4x; expanded 1,600 cargo capacity)
        _register(
            ShipHull({
                hullModelId: HULL_SHIELD_T1,
                code: "HULL_SHIELD_T1",
                name: unicode"護盾艦",
                shipClass: IFleetState.ShipClass.Shield,
                tier: 1,
                moduleSlots: 2,
                hp: 1_400,
                shield: 500,
                attack: 120,
                speedBps: 9_500,
                fuelBurnBps: 11_000,
                cargoCapacity: 1_600,
                isSoulbound: false,
                enabled: true,
                exists: true
            })
        );

        // 301: 干擾艦 T1 (Disruptor — counters Shield at 1.4x)
        _register(
            ShipHull({
                hullModelId: HULL_DISRUPTOR_T1,
                code: "HULL_DISRUPTOR_T1",
                name: unicode"干擾艦",
                shipClass: IFleetState.ShipClass.Disruptor,
                tier: 1,
                moduleSlots: 2,
                hp: 1_100,
                shield: 300,
                attack: 150,
                speedBps: 10_500,
                fuelBurnBps: 10_000,
                cargoCapacity: 1_200,
                isSoulbound: false,
                enabled: true,
                exists: true
            })
        );
    }

    function registerShipHull(ShipHull calldata hull) external onlyOwner {
        _register(hull);
    }

    function setHullEnabled(uint16 hullModelId, bool enabled) external onlyOwner {
        ShipHull storage h = _hulls[hullModelId];
        if (!h.exists) revert HullModelNotRegistered(hullModelId);
        h.enabled = enabled;
        emit ShipHullEnabledUpdated(hullModelId, enabled);
    }

    /// @notice Observable view (R-02): returns full hull definition for `modelId`.
    function getShipHull(uint16 modelId) external view returns (ShipHull memory) {
        ShipHull memory h = _hulls[modelId];
        if (!h.exists) revert HullModelNotRegistered(modelId);
        return h;
    }

    function getRegisteredHullIds() external view returns (uint16[] memory) {
        return _registeredHullIds;
    }

    function isHullEnabled(uint16 modelId) external view returns (bool) {
        ShipHull storage h = _hulls[modelId];
        return h.exists && h.enabled;
    }

    function isSoulboundHull(uint16 modelId) external view returns (bool) {
        ShipHull storage h = _hulls[modelId];
        if (!h.exists) revert HullModelNotRegistered(modelId);
        return h.isSoulbound;
    }

    function getCargoCapacity(uint16 modelId) external view returns (uint256) {
        ShipHull storage h = _hulls[modelId];
        if (!h.exists) revert HullModelNotRegistered(modelId);
        return h.cargoCapacity;
    }

    /// @notice Builds a `CombatMath.ShipUnit` snapshot directly from an enabled hull model.
    function toCombatUnit(uint16 modelId) external view returns (CombatMath.ShipUnit memory) {
        ShipHull storage h = _hulls[modelId];
        if (!h.exists) revert HullModelNotRegistered(modelId);
        if (!h.enabled) revert HullModelDisabled(modelId);
        return CombatMath.ShipUnit({
            shipClass: h.shipClass,
            hp: h.hp,
            maxHp: h.hp,
            attack: h.attack,
            shield: h.shield
        });
    }

    function _register(ShipHull memory hull) internal {
        if (hull.hp == 0 || hull.cargoCapacity == 0 || hull.speedBps == 0 || hull.fuelBurnBps == 0) {
            revert InvalidHullStats(hull.hullModelId);
        }
        if (!_hulls[hull.hullModelId].exists) {
            _registeredHullIds.push(hull.hullModelId);
        }
        hull.exists = true;
        _hulls[hull.hullModelId] = hull;
        emit ShipHullRegistered(
            hull.hullModelId,
            hull.shipClass,
            hull.tier,
            hull.moduleSlots,
            hull.cargoCapacity,
            hull.isSoulbound,
            hull.enabled
        );
    }
}
