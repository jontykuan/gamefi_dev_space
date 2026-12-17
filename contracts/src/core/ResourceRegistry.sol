// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title ResourceRegistry
/// @notice On-chain registry for Project Aether's 6 finalized resources (R-01).
///         - Reserves 10001..10003 for 3-axis movement tokens (DirectionTokens); collisions revert.
///         - Enforces `unitWeight > 0` and stores `isLootable` + `minCommForTransfer` (ID 6 requires >= 3 comm facilities).
///         - `baseValueFuel` is intentionally omitted from on-chain storage per finalized design.
contract ResourceRegistry is Ownable {
    uint16 public constant AXIS_ID_MIN = 10_001;
    uint16 public constant AXIS_ID_MAX = 10_003;

    uint16 public constant RES_SILICON_IRON = 1; // 矽鐵礦
    uint16 public constant RES_RESONANCE_CRYSTAL = 2; // 振晶
    uint16 public constant RES_SUBSPACE_ESSENCE = 3; // 亞空間原液
    uint16 public constant RES_HEX_STEEL = 4; // 海克斯鋼
    uint16 public constant RES_BARYON_CORE = 5; // 重子核
    uint16 public constant RES_AETHERIUM_ORE = 6; // 乙金晶 (legacy alias)
    uint16 public constant RES_AETHERIUM_CRYSTAL = 6; // 乙金晶
    uint16 public constant RES_SUPERCONDUCTING_CLUSTER = 7; // 超導晶簇
    uint16 public constant RES_SINGULARITY_DUST = 8; // 奇點塵 (v6.0 佔位)

    struct ResourceDef {
        uint16 id;
        string code;
        string name;
        uint256 unitWeight;
        bool isLootable;
        uint8 minCommForTransfer;
        bool exists;
    }

    mapping(uint16 => ResourceDef) private _resources;
    uint16[] private _registeredIds;

    error InvalidResourceId(uint16 id);
    error ReservedAxisIdCollision(uint16 id);
    error InvalidUnitWeight(uint16 id);
    error ResourceNotRegistered(uint16 id);

    event ResourceRegistered(
        uint16 indexed id,
        string code,
        string name,
        uint256 unitWeight,
        bool isLootable,
        uint8 minCommForTransfer
    );

    constructor() Ownable(msg.sender) {
        _register(RES_SILICON_IRON, "SILICON_IRON", unicode"矽鐵礦", 2, true, 0);
        _register(RES_RESONANCE_CRYSTAL, "RESONANCE_CRYSTAL", unicode"振晶", 1, true, 0);
        _register(RES_SUBSPACE_ESSENCE, "SUBSPACE_ESSENCE", unicode"亞空間原液", 2, true, 0);
        _register(RES_HEX_STEEL, "HEX_STEEL", unicode"海克斯鋼", 3, true, 0);
        _register(RES_BARYON_CORE, "BARYON_CORE", unicode"重子核", 5, true, 0);
        _register(RES_AETHERIUM_CRYSTAL, "AETHERIUM_CRYSTAL", unicode"乙金晶", 10, true, 3);
        _register(RES_SUPERCONDUCTING_CLUSTER, "SUPERCONDUCTING_CLUSTER", unicode"超導晶簇", 4, true, 0);
        _register(RES_SINGULARITY_DUST, "SINGULARITY_DUST", unicode"奇點塵", 8, true, 3);
    }

    function registerResource(
        uint16 id,
        string calldata code,
        string calldata name,
        uint256 unitWeight,
        bool isLootable,
        uint8 minCommForTransfer
    ) external onlyOwner {
        _register(id, code, name, unitWeight, isLootable, minCommForTransfer);
    }

    function getResource(uint16 id) external view returns (ResourceDef memory) {
        ResourceDef memory res = _resources[id];
        if (!res.exists) revert ResourceNotRegistered(id);
        return res;
    }

    function getRegisteredResourceIds() external view returns (uint16[] memory) {
        return _registeredIds;
    }

    function isAxisTokenId(uint16 id) public pure returns (bool) {
        return id >= AXIS_ID_MIN && id <= AXIS_ID_MAX;
    }

    function getUnitWeight(uint16 id) external view returns (uint256) {
        if (isAxisTokenId(id)) return 1;
        ResourceDef storage res = _resources[id];
        return res.exists ? res.unitWeight : 1;
    }

    function isLootableResource(uint16 id) external view returns (bool) {
        if (isAxisTokenId(id)) return false;
        ResourceDef storage res = _resources[id];
        return res.exists ? res.isLootable : true;
    }

    function getMinCommForTransfer(uint16 id) external view returns (uint8) {
        if (isAxisTokenId(id)) return 0;
        ResourceDef storage res = _resources[id];
        return res.exists ? res.minCommForTransfer : 0;
    }

    function _register(
        uint16 id,
        string memory code,
        string memory name,
        uint256 unitWeight,
        bool isLootable,
        uint8 minCommForTransfer
    ) internal {
        if (id == 0) revert InvalidResourceId(id);
        if (isAxisTokenId(id)) revert ReservedAxisIdCollision(id);
        if (unitWeight == 0) revert InvalidUnitWeight(id);

        if (!_resources[id].exists) {
            _registeredIds.push(id);
        }
        _resources[id] = ResourceDef({
            id: id,
            code: code,
            name: name,
            unitWeight: unitWeight,
            isLootable: isLootable,
            minCommForTransfer: minCommForTransfer,
            exists: true
        });
        emit ResourceRegistered(id, code, name, unitWeight, isLootable, minCommForTransfer);
    }
}
