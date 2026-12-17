// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IRepairBayProvider} from "../interfaces/IRepairBayProvider.sol";
import {CargoLedger} from "../core/CargoLedger.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {PlanetInfra} from "./PlanetInfra.sol";

interface ITowImpoundReader {
    function isTowImpounded(uint256 fleetId) external view returns (bool);
}

/// @title PlanetVaultAndRepairBay
/// @notice S-05a Outer-planet Repair Bay Lv.1-3 in isolated `auxSlots` (implements `IRepairBayProvider`)
///         + PlanetVault (requires Infra Lv.2, docked deposit/withdraw, excluded from combat loot snapshot,
///         bound assets strictly forbidden, LootLocked/TowImpounded deposits revert, blacklist blocks deposit
///         while ALWAYS allowing withdraw).
contract PlanetVaultAndRepairBay is IRepairBayProvider, Ownable {
    uint16 public constant ASSET_FUEL = 0;
    uint16 public constant RES_HEX_STEEL = 4;
    uint16 public constant RES_SUPERCOND = 7;

    struct RepairBayBuildCost {
        uint256 fuelCost;
        uint256 hexSteelCost;
        uint256 supercondCost;
        uint8 requiredInfraLevel;
    }

    PlanetNFT public immutable planets;
    PlanetInfra public immutable planetInfra;
    IFleetState public immutable fleetState;
    CargoLedger public immutable cargoLedger;
    DirectionTokens public immutable resourceTokens;

    ITowImpoundReader public shipModuleManager;

    // planetId => Repair Bay level (0 = none, 1..3)
    mapping(uint256 => uint8) public repairBayLevel;
    // planetId => active auxiliary facility count (bounded by PlanetInfra.getAuxSlotCap)
    mapping(uint256 => uint8) public activeAuxCount;
    // planetId => user => resourceId => escrowed vault balance (NEVER enters CargoLedger fleetCargo / loot snapshots)
    mapping(uint256 => mapping(address => mapping(uint16 => uint256))) public vaultBalance;

    error OnlyPlanetOwner(address caller, uint256 planetId);
    error InvalidRepairBayTargetLevel(uint8 targetLevel);
    error RepairBayRequiresInfraLevel(uint256 planetId, uint8 currentInfra, uint8 requiredInfra);
    error AuxSlotsFull(uint256 planetId, uint8 used, uint8 cap);
    error VaultRequiresInfraLevel2(uint256 planetId, uint8 currentInfra);
    error UnauthorizedFleetOwner(uint256 fleetId);
    error FleetMustBeDockedAtPlanet(uint256 fleetId, uint256 planetId);
    error BlacklistedByPlanet(uint256 planetId, address user);
    error VaultDepositLootLocked(uint256 fleetId);
    error VaultDepositTowImpounded(uint256 fleetId);
    error BoundAssetForbiddenInVault(address user, uint16 resourceId);
    error ZeroAmount();
    error InsufficientVaultBalance(uint256 planetId, address user, uint16 resourceId, uint256 available, uint256 requested);

    event RepairBayUpgraded(uint256 indexed planetId, uint8 newLevel, uint8 activeAuxCount);
    event PlanetVaultDeposited(
        uint256 indexed planetId, uint256 indexed fleetId, address indexed user, uint16 resourceId, uint256 amount
    );
    event PlanetVaultWithdrawn(
        uint256 indexed planetId, uint256 indexed fleetId, address indexed user, uint16 resourceId, uint256 amount
    );

    constructor(
        address _planets,
        address _planetInfra,
        address _fleetState,
        address _cargoLedger,
        address _resourceTokens
    ) Ownable(msg.sender) {
        planets = PlanetNFT(_planets);
        planetInfra = PlanetInfra(_planetInfra);
        fleetState = IFleetState(_fleetState);
        cargoLedger = CargoLedger(_cargoLedger);
        resourceTokens = DirectionTokens(_resourceTokens);
    }

    function setShipModuleManager(address _shipModuleManager) external onlyOwner {
        shipModuleManager = ITowImpoundReader(_shipModuleManager);
    }

    /// @inheritdoc IRepairBayProvider
    function hasRepairBay(uint256 planetId) external view override returns (bool) {
        return repairBayLevel[planetId] > 0;
    }

    /// @inheritdoc IRepairBayProvider
    function getRepairBayLevel(uint256 planetId) external view override returns (uint8) {
        return repairBayLevel[planetId];
    }

    /// @notice Tiered build/upgrade costs for outer-planet Repair Bay Lv.1..3.
    function getRepairBayBuildCost(uint8 targetLevel) public pure returns (RepairBayBuildCost memory) {
        if (targetLevel == 1) {
            return RepairBayBuildCost({fuelCost: 80e18, hexSteelCost: 30, supercondCost: 0, requiredInfraLevel: 1});
        }
        if (targetLevel == 2) {
            return RepairBayBuildCost({fuelCost: 160e18, hexSteelCost: 60, supercondCost: 10, requiredInfraLevel: 2});
        }
        if (targetLevel == 3) {
            return RepairBayBuildCost({fuelCost: 320e18, hexSteelCost: 100, supercondCost: 25, requiredInfraLevel: 3});
        }
        revert InvalidRepairBayTargetLevel(targetLevel);
    }

    /// @notice Builds (Lv.1 in `auxSlots`) or upgrades (Lv.2/Lv.3) an outer-planet Repair Bay.
    function buildOrUpgradeRepairBay(uint256 planetId) external returns (uint8 newLevel) {
        if (planets.ownerOf(planetId) != msg.sender) revert OnlyPlanetOwner(msg.sender, planetId);

        uint8 curLevel = repairBayLevel[planetId];
        if (curLevel >= 3) revert InvalidRepairBayTargetLevel(curLevel + 1);
        newLevel = curLevel + 1;

        RepairBayBuildCost memory cost = getRepairBayBuildCost(newLevel);
        uint8 curInfra = planetInfra.infraLevel(planetId);
        if (curInfra < cost.requiredInfraLevel) {
            revert RepairBayRequiresInfraLevel(planetId, curInfra, cost.requiredInfraLevel);
        }

        // Building Lv.1 consumes 1 isolated aux slot
        if (curLevel == 0) {
            uint8 auxCap = planetInfra.getAuxSlotCap(planetId);
            uint8 curAux = activeAuxCount[planetId];
            if (curAux >= auxCap) revert AuxSlotsFull(planetId, curAux, auxCap);
            activeAuxCount[planetId] = curAux + 1;
        }

        if (cost.fuelCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, ASSET_FUEL, cost.fuelCost);
        if (cost.hexSteelCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_HEX_STEEL, cost.hexSteelCost);
        if (cost.supercondCost > 0) cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SUPERCOND, cost.supercondCost);

        repairBayLevel[planetId] = newLevel;
        emit RepairBayUpgraded(planetId, newLevel, activeAuxCount[planetId]);
    }

    /// @notice S-05a PlanetVault deposit:
    ///         - Requires Planet Infra Lv.2+
    ///         - Requires fleet docked at `planetId`
    ///         - Blocked if blacklisted, `LootLocked`, or `TowImpounded`
    ///         - Strictly forbids account-bound assets (burns ONLY unbound `DirectionTokens`)
    ///         - Vault balances are stored outside `CargoLedger.fleetCargo` and NEVER enter combat loot snapshots
    function depositToVault(uint256 planetId, uint256 fleetId, uint16 resourceId, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        uint8 infraLv = planetInfra.infraLevel(planetId);
        if (infraLv < 2) revert VaultRequiresInfraLevel2(planetId, infraLv);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.dockedPlanetId != planetId) revert FleetMustBeDockedAtPlanet(fleetId, planetId);

        if (planetInfra.isBlacklisted(planetId, msg.sender)) {
            revert BlacklistedByPlanet(planetId, msg.sender);
        }
        if (address(shipModuleManager) != address(0) && shipModuleManager.isTowImpounded(fleetId)) {
            revert VaultDepositTowImpounded(fleetId);
        }
        if (cargoLedger.isLootLocked(fleetId)) {
            revert VaultDepositLootLocked(fleetId);
        }

        uint256 unboundBal = resourceTokens.balanceOf(msg.sender, uint256(resourceId));
        if (unboundBal < amount) {
            if (cargoLedger.getBoundBalance(msg.sender, resourceId) > 0) {
                revert BoundAssetForbiddenInVault(msg.sender, resourceId);
            }
        }

        resourceTokens.burn(msg.sender, uint256(resourceId), amount);
        vaultBalance[planetId][msg.sender][resourceId] += amount;

        fleetState.touchAction(fleetId);
        emit PlanetVaultDeposited(planetId, fleetId, msg.sender, resourceId, amount);
    }

    /// @notice S-05a PlanetVault withdrawal:
    ///         - ALWAYS allowed even if caller is blacklisted (Grandfathered: blacklisted users can withdraw
    ///           even after undocking/eviction so funds are never trapped).
    ///         - Non-blacklisted users must have their fleet docked at `planetId`.
    function withdrawFromVault(uint256 planetId, uint256 fleetId, uint16 resourceId, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();

        bool blacklisted = planetInfra.isBlacklisted(planetId, msg.sender);
        if (!blacklisted) {
            IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
            if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
            if (info.dockedPlanetId != planetId) revert FleetMustBeDockedAtPlanet(fleetId, planetId);
            fleetState.touchAction(fleetId);
        }

        uint256 cur = vaultBalance[planetId][msg.sender][resourceId];
        if (cur < amount) {
            revert InsufficientVaultBalance(planetId, msg.sender, resourceId, cur, amount);
        }

        vaultBalance[planetId][msg.sender][resourceId] = cur - amount;
        resourceTokens.mint(msg.sender, uint256(resourceId), amount);

        emit PlanetVaultWithdrawn(planetId, fleetId, msg.sender, resourceId, amount);
    }
}
