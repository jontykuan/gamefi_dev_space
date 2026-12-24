// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import {IWorldCore, IFleetRegistry, ICombatRadar, LastmoorKeys} from "./interfaces/ILastmoorV2.sol";

/// @title ResourceVault
/// @notice Unified v2.3 ERC-1155 asset ledger, fleet cargo hold <-> wallet bridge, buy-and-burn 3-axis virtual AMM pools,
///         and non-FUEL combat loot snapshot locking (strictly excludes ID_FUEL from raid loot).
contract ResourceVault is ERC1155 {
    uint256 public constant ID_FUEL = 0;
    uint256 public constant ID_SILICON_IRON = 1;
    uint256 public constant ID_RESONANCE_CRYSTAL = 2;
    uint256 public constant ID_HEX_STEEL = 3;
    uint256 public constant ID_TOW_BEACON = 10;

    uint256 public constant BASE_VIRTUAL_RESERVE = 10_000;
    uint256 public constant BASE_FUEL_PER_UNIT = 1e17;

    IWorldCore public immutable worldCore;

    // Fleet internal cargo & combat-locked snapshot amounts
    mapping(uint256 => mapping(uint256 => uint256)) public fleetCargo;
    mapping(uint256 => mapping(uint256 => uint256)) public lockedFleetCargo;
    mapping(uint256 => uint256) public snapshotFleet;
    mapping(uint256 => mapping(uint256 => uint256)) public snapshotAmount;

    // 3-axis virtual pressure pools (buy-and-burn only)
    uint256[3] public axisDemand;
    uint64[3] public axisLastUpdated;
    uint256 public demandDecayPerHour = 100;

    error GamePaused();
    error UnauthorizedModule();
    error InsufficientBalance();
    error InsufficientCargo();
    error InvalidLootBps();
    error NotFleetOwner();
    error FleetCannotTransferCargo();
    error DirectTransferForbidden();

    event AxesBoughtAndBurned(address indexed payer, uint32[3] absDelta, uint256 totalFuelBurned);
    event FleetCargoLooted(
        uint256 indexed victimFleetId, uint256 indexed attackerFleetId, uint256 resourceId, uint256 amount
    );
    event LootSnapshotLocked(uint256 indexed challengeId, uint256 indexed victimFleetId);
    event LootSnapshotSettled(uint256 indexed challengeId, uint256 indexed attackerFleetId, uint16 lootBps, uint256 totalLooted);
    event CargoUnloaded(uint256 indexed fleetId, address indexed owner, uint256 id, uint256 amount);
    event CargoLoaded(uint256 indexed fleetId, address indexed owner, uint256 id, uint256 amount);

    modifier onlyModule() {
        _checkModule();
        _;
    }

    function _checkModule() internal view {
        if (!worldCore.isModule(msg.sender)) revert UnauthorizedModule();
    }

    constructor(address worldCore_) ERC1155("https://lastmoor.gg/meta/resources/{id}.json") {
        worldCore = IWorldCore(worldCore_);
    }

    function quoteAxisFuel(uint32[3] calldata absDelta) public view returns (uint256 totalFuel) {
        uint64 gt = worldCore.gameTime();
        for (uint256 i = 0; i < 3; ++i) {
            uint256 d = uint256(absDelta[i]);
            if (d == 0) continue;
            uint256 effDemand = _decayedDemand(i, gt);
            uint256 avgMultiplierBps = 10_000 + ((effDemand * 2 + d) * 5_000) / BASE_VIRTUAL_RESERVE;
            totalFuel += (d * BASE_FUEL_PER_UNIT * avgMultiplierBps) / 10_000;
        }
    }

    function buyAndBurnAxes(address payer, uint32[3] calldata absDelta)
        external
        onlyModule
        returns (uint256 totalFuel)
    {
        totalFuel = quoteAxisFuel(absDelta);
        if (totalFuel > 0) {
            _burnResource(payer, ID_FUEL, totalFuel);
        }
        uint64 gt = worldCore.gameTime();
        for (uint256 i = 0; i < 3; ++i) {
            uint256 d = uint256(absDelta[i]);
            if (d == 0) continue;
            axisDemand[i] = _decayedDemand(i, gt) + d;
            axisLastUpdated[i] = gt;
        }
        emit AxesBoughtAndBurned(payer, absDelta, totalFuel);
    }

    function mintResource(address to, uint256 id, uint256 amount) external onlyModule {
        if (amount == 0) return;
        _mint(to, id, amount, "");
    }

    function burnResource(address from, uint256 id, uint256 amount) external onlyModule {
        _burnResource(from, id, amount);
    }

    function transferResource(address from, address to, uint256 id, uint256 amount) external onlyModule {
        if (amount == 0) return;
        if (balanceOf(from, id) < amount) revert InsufficientBalance();
        _safeTransferFrom(from, to, id, amount, "");
    }

    function creditFleetCargo(uint256 fleetId, uint256 id, uint256 amount) external onlyModule {
        if (amount == 0) return;
        fleetCargo[fleetId][id] += amount;
    }

    /// @notice Debits only un-locked fleet cargo (prevents draining loot snapshot mid-combat).
    function debitFleetCargo(uint256 fleetId, uint256 id, uint256 amount) external onlyModule {
        if (amount == 0) return;
        uint256 bal = fleetCargo[fleetId][id];
        uint256 locked = lockedFleetCargo[fleetId][id];
        if (bal < locked || bal - locked < amount) revert InsufficientCargo();
        fleetCargo[fleetId][id] = bal - amount;
    }

    /// @notice Captures & locks un-escrowed NON-FUEL cargo snapshot at challenge creation (strictly excludes ID_FUEL).
    function lockLootSnapshot(uint256 challengeId, uint256 victimFleetId) external onlyModule {
        if (snapshotFleet[challengeId] != 0) return;
        snapshotFleet[challengeId] = victimFleetId;
        uint256[3] memory ids = [ID_SILICON_IRON, ID_RESONANCE_CRYSTAL, ID_HEX_STEEL];
        for (uint256 i = 0; i < 3; ++i) {
            uint256 rid = ids[i];
            uint256 bal = fleetCargo[victimFleetId][rid];
            uint256 locked = lockedFleetCargo[victimFleetId][rid];
            uint256 avail = bal > locked ? bal - locked : 0;
            if (avail > 0) {
                lockedFleetCargo[victimFleetId][rid] = locked + avail;
                snapshotAmount[challengeId][rid] = avail;
            }
        }
        emit LootSnapshotLocked(challengeId, victimFleetId);
    }

    /// @notice Transfers `lootBps` (0..5000, no floor) of snapshotted NON-FUEL cargo to attacker and unlocks remainder.
    function settleLootSnapshot(uint256 challengeId, uint256 attackerFleetId, uint16 lootBps)
        external
        onlyModule
        returns (uint256 totalLooted)
    {
        if (lootBps > 5_000) revert InvalidLootBps();
        uint256 victimFleetId = snapshotFleet[challengeId];
        if (victimFleetId == 0) return 0;
        snapshotFleet[challengeId] = 0;

        uint256[3] memory ids = [ID_SILICON_IRON, ID_RESONANCE_CRYSTAL, ID_HEX_STEEL];
        for (uint256 i = 0; i < 3; ++i) {
            uint256 rid = ids[i];
            uint256 snap = snapshotAmount[challengeId][rid];
            if (snap == 0) continue;
            snapshotAmount[challengeId][rid] = 0;
            lockedFleetCargo[victimFleetId][rid] -= snap;

            if (lootBps > 0) {
                uint256 take = (snap * lootBps) / 10_000;
                if (take > 0) {
                    fleetCargo[victimFleetId][rid] -= take;
                    fleetCargo[attackerFleetId][rid] += take;
                    totalLooted += take;
                    emit FleetCargoLooted(victimFleetId, attackerFleetId, rid, take);
                }
            }
        }
        emit LootSnapshotSettled(challengeId, attackerFleetId, lootBps, totalLooted);
    }

    function unlockLootSnapshot(uint256 challengeId) external onlyModule {
        uint256 victimFleetId = snapshotFleet[challengeId];
        if (victimFleetId == 0) return;
        snapshotFleet[challengeId] = 0;

        uint256[3] memory ids = [ID_SILICON_IRON, ID_RESONANCE_CRYSTAL, ID_HEX_STEEL];
        for (uint256 i = 0; i < 3; ++i) {
            uint256 rid = ids[i];
            uint256 snap = snapshotAmount[challengeId][rid];
            if (snap == 0) continue;
            snapshotAmount[challengeId][rid] = 0;
            lockedFleetCargo[victimFleetId][rid] -= snap;
        }
    }

    /// @notice Legacy v2.1 fallback loot (excludes ID_FUEL).
    function lootFleetCargo(uint256 victimFleetId, uint256 attackerFleetId, uint16 lootBps)
        external
        onlyModule
        returns (uint256 totalLooted)
    {
        uint256[3] memory ids = [ID_SILICON_IRON, ID_RESONANCE_CRYSTAL, ID_HEX_STEEL];
        for (uint256 i = 0; i < 3; ++i) {
            uint256 rid = ids[i];
            uint256 bal = fleetCargo[victimFleetId][rid];
            if (bal == 0) continue;
            uint256 take = (bal * lootBps) / 10_000;
            if (take == 0) continue;
            fleetCargo[victimFleetId][rid] = bal - take;
            fleetCargo[attackerFleetId][rid] += take;
            totalLooted += take;
            emit FleetCargoLooted(victimFleetId, attackerFleetId, rid, take);
        }
    }

    /// @notice Bridges fleet cargo hold -> wallet ERC-1155 balance (docked or Silentport, excludes combat-locked loot).
    function unloadCargoToWallet(uint256 fleetId, uint256 id, uint256 amount) external {
        if (worldCore.paused()) revert GamePaused();
        if (amount == 0) return;
        _requireDockedOrSafeAndUnlocked(fleetId);
        uint256 bal = fleetCargo[fleetId][id];
        uint256 locked = lockedFleetCargo[fleetId][id];
        if (bal < locked || bal - locked < amount) revert InsufficientCargo();
        fleetCargo[fleetId][id] = bal - amount;
        _mint(msg.sender, id, amount, "");
        emit CargoUnloaded(fleetId, msg.sender, id, amount);
    }

    /// @notice Bridges wallet ERC-1155 balance -> fleet cargo hold (docked or Silentport, not spatially locked).
    function loadCargoFromWallet(uint256 fleetId, uint256 id, uint256 amount) external {
        if (worldCore.paused()) revert GamePaused();
        if (amount == 0) return;
        _requireDockedOrSafeAndUnlocked(fleetId);
        _burnResource(msg.sender, id, amount);
        fleetCargo[fleetId][id] += amount;
        emit CargoLoaded(fleetId, msg.sender, id, amount);
    }

    function _requireDockedOrSafeAndUnlocked(uint256 fleetId) internal view {
        IFleetRegistry.Fleet memory f = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        bool atSafePort = (
            f.sectorId == LastmoorKeys.MAIN_SECTOR_ID
                && (f.status == LastmoorKeys.STATUS_ACTIVE || f.status == LastmoorKeys.STATUS_DISABLED)
        );
        if (f.status != LastmoorKeys.STATUS_DOCKED && !atSafePort) revert FleetCannotTransferCargo();
        address radar = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fleetId)) revert FleetCannotTransferCargo();
    }

    /// @notice Blocks direct player-to-player ERC-1155 transfers to prevent tax/coordinate bypass; modules only.
    function _update(address from, address to, uint256[] memory ids, uint256[] memory values) internal override {
        if (from != address(0) && to != address(0) && !worldCore.isModule(msg.sender)) {
            revert DirectTransferForbidden();
        }
        super._update(from, to, ids, values);
    }

    function _burnResource(address from, uint256 id, uint256 amount) internal {
        if (amount == 0) return;
        if (balanceOf(from, id) < amount) revert InsufficientBalance();
        _burn(from, id, amount);
    }

    function _decayedDemand(uint256 axisIdx, uint64 gt) internal view returns (uint256) {
        uint256 cur = axisDemand[axisIdx];
        if (cur == 0) return 0;
        uint64 last = axisLastUpdated[axisIdx];
        if (gt <= last) return cur;
        uint256 decay = (uint256(gt - last) * demandDecayPerHour) / 3600;
        return decay >= cur ? 0 : cur - decay;
    }
}
