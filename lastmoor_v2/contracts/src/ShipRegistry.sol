// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IFleetRegistry,
    IPlanetManager,
    ICombatEngine,
    ICombatRadar,
    IEquipmentAndStations,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title ShipRegistry
/// @notice Hardened v2.3.1 ERC-721 Ship NFTs with scoped module RBAC, Ancient Gear transfer lock (P0),
///         bidirectional scanner/target combat transfer lock, and strict docked shipyard checks.
contract ShipRegistry is ERC721, IShipRegistry {
    IWorldCore public immutable worldCore;

    uint256 public nextShipId = 1;
    mapping(uint256 => Ship) private _ships;
    mapping(address => uint256) public disabledActiveShipCount;
    mapping(address => uint256) public activeTotalDurability;
    mapping(address => uint256) public activeTotalMaxDurability;

    error GamePaused();
    error UnauthorizedModule();
    error InvalidShipType();
    error SoulboundPioneer();
    error ShipNotOwned();
    error ShipLocked();
    error ShipDisabled();
    error FleetLocked();
    error UnsortedOrDuplicateShipIds();
    error EmptyBatch();
    error FleetNotAtShipyard();
    error ShipNotDisabled();
    error ShipAlreadyFull();

    uint256 public constant SHIP_BUILD_COST_HEX = 500e18;
    uint256 public constant EMERGENCY_REPAIR_FUEL = 200e18;
    uint256 public constant EMERGENCY_REPAIR_SILICON = 100e18;
    uint256 public constant SHIPYARD_REPAIR_SILICON_PER_PT = 1e17;

    event ShipMinted(uint256 indexed shipId, address indexed owner, uint16 shipType);
    event ShipCombatUpdated(uint256 indexed shipId, uint32 durability, uint32 shield);
    event ShipRepaired(uint256 indexed shipId, uint32 durability, uint32 shield);
    event ShipMiningStakeChanged(uint256 indexed shipId, uint64 planetId);

    modifier whenNotPaused() {
        _checkNotPaused();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert GamePaused();
    }

    function _mod(bytes32 key) internal view returns (address) {
        return worldCore.modules(key);
    }

    function _requireModule(bytes32 key) internal view {
        if (msg.sender != _mod(key)) revert UnauthorizedModule();
    }

    function _baseURI() internal pure override returns (string memory) {
        return "https://lastmoor.gg/meta/ships/";
    }

    constructor(address worldCore_) ERC721("Lastmoor Ship", "LMSHP") {
        worldCore = IWorldCore(worldCore_);
    }

    function mintShip(address to, uint16 shipType) external returns (uint256 shipId) {
        if (msg.sender != _mod(LastmoorKeys.FLEET_REGISTRY) && msg.sender != _mod(LastmoorKeys.EQUIPMENT_AND_STATIONS)) {
            revert UnauthorizedModule();
        }
        return _mintShipInternal(to, shipType);
    }

    function buildShipAtShipyard(uint256 planetId, uint16 shipType) external whenNotPaused returns (uint256 shipId) {
        if (shipType == LastmoorKeys.SHIP_PIONEER || shipType == LastmoorKeys.SHIP_VANGUARD) revert InvalidShipType();
        _requireFleetAtShipyard(msg.sender, planetId);
        address vault = _mod(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_HEX_STEEL, SHIP_BUILD_COST_HEX);
        }
        return _mintShipInternal(msg.sender, shipType);
    }

    function _mintShipInternal(address to, uint16 shipType) internal returns (uint256 shipId) {
        (uint32 maxDur, uint32 maxShd, uint32 atk, uint32 cap) = _baseStats(shipType);
        shipId = nextShipId++;
        _ships[shipId] = Ship({
            shipType: shipType,
            maxDurability: maxDur,
            durability: maxDur,
            maxShield: maxShd,
            shield: maxShd,
            attack: atk,
            cargoCap: cap,
            stakedPlanetId: 0,
            lockedChallengeId: 0
        });
        activeTotalDurability[to] += maxDur;
        activeTotalMaxDurability[to] += maxDur;
        _mint(to, shipId);
        _syncFleetLedger(to);
        emit ShipMinted(shipId, to, shipType);
    }

    function _requireFleetAtShipyard(address player, uint256 planetId) internal view {
        address fleetMod = _mod(LastmoorKeys.FLEET_REGISTRY);
        address planetMod = _mod(LastmoorKeys.PLANET_MANAGER);
        if (fleetMod == address(0) || planetMod == address(0)) revert FleetNotAtShipyard();
        uint256 fid = IFleetRegistry(fleetMod).ownerFleetId(player);
        if (fid == 0) revert FleetNotAtShipyard();
        bytes32 ch = IFleetRegistry(fleetMod).getFleet(fid).coordHash;
        if (!IPlanetManager(planetMod).isFleetAtShipyard(fid, planetId, ch)) revert FleetNotAtShipyard();
    }

    function ownerOf(uint256 tokenId) public view override(ERC721, IShipRegistry) returns (address) {
        return super.ownerOf(tokenId);
    }

    function getShip(uint256 shipId) external view returns (Ship memory) {
        return _ships[shipId];
    }

    function hasDisabledActiveShip(address owner) external view returns (bool) {
        return disabledActiveShipCount[owner] > 0;
    }

    function isDisabled(uint256 shipId) public view returns (bool) {
        Ship storage s = _ships[shipId];
        return s.maxDurability > 0 && uint256(s.durability) * 100 <= uint256(s.maxDurability) * 20;
    }

    function isShipLocked(uint256 shipId) public view returns (bool) {
        uint64 cid = _ships[shipId].lockedChallengeId;
        if (cid == 0) return false;
        address eng = _mod(LastmoorKeys.COMBAT_ENGINE);
        if (eng == address(0)) return false;
        return ICombatEngine(eng).isChallengeActive(cid);
    }

    function lockShipsForCombat(address owner, uint256[] calldata sortedShipIds, uint64 challengeId)
        external
        returns (uint256 totalMaxDur)
    {
        _requireModule(LastmoorKeys.COMBAT_ENGINE);
        uint256 n = sortedShipIds.length;
        if (n == 0) revert EmptyBatch();
        uint256 prev = 0;
        for (uint256 i = 0; i < n; ++i) {
            uint256 sid = sortedShipIds[i];
            if (i > 0 && sid <= prev) revert UnsortedOrDuplicateShipIds();
            prev = sid;
            if (_ownerOf(sid) != owner) revert ShipNotOwned();
            Ship storage s = _ships[sid];
            if (s.stakedPlanetId != 0 || isShipLocked(sid)) revert ShipLocked();
            s.lockedChallengeId = challengeId;
            totalMaxDur += s.maxDurability;
        }
    }

    function fleetDurabilityBps(address owner) public view returns (uint16) {
        uint256 maxD = activeTotalMaxDurability[owner];
        if (maxD == 0) return 10_000;
        return uint16((activeTotalDurability[owner] * 10_000) / maxD);
    }

    function _syncFleetLedger(address owner) internal {
        address fr = _mod(LastmoorKeys.FLEET_REGISTRY);
        if (fr == address(0)) return;
        uint256 fid = IFleetRegistry(fr).ownerFleetId(owner);
        if (fid != 0) {
            IFleetRegistry(fr).syncFleetDurability(fid, fleetDurabilityBps(owner), disabledActiveShipCount[owner] > 0);
        }
    }

    function applyShipCombatResult(uint256 shipId, uint32 newDurability, uint32 newShield) external {
        _requireModule(LastmoorKeys.COMBAT_ENGINE);
        Ship storage s = _ships[shipId];
        uint32 oldDur = s.durability;
        bool wasDisabled = _isDisabledMem(oldDur, s.maxDurability);
        s.durability = newDurability > s.maxDurability ? s.maxDurability : newDurability;
        s.shield = newShield > s.maxShield ? s.maxShield : newShield;
        bool nowDisabled = _isDisabledMem(s.durability, s.maxDurability);
        if (s.stakedPlanetId == 0) {
            address owner = _ownerOf(shipId);
            activeTotalDurability[owner] = activeTotalDurability[owner] - oldDur + s.durability;
            if (wasDisabled != nowDisabled) {
                if (nowDisabled) {
                    disabledActiveShipCount[owner] += 1;
                } else if (disabledActiveShipCount[owner] > 0) {
                    disabledActiveShipCount[owner] -= 1;
                }
            }
            _syncFleetLedger(owner);
        }
        emit ShipCombatUpdated(shipId, s.durability, s.shield);
    }

    function repairShip(uint256 shipId, uint32 newDurability, uint32 newShield) external {
        _requireModule(LastmoorKeys.ITEM_CONSUMABLES);
        _applyRepair(shipId, newDurability, newShield);
    }

    function emergencyRepairShip(uint256 shipId) external whenNotPaused {
        if (_ownerOf(shipId) != msg.sender) revert ShipNotOwned();
        Ship storage s = _ships[shipId];
        if (s.stakedPlanetId != 0 || isShipLocked(shipId)) revert ShipLocked();
        if (!_isDisabledMem(s.durability, s.maxDurability)) revert ShipNotDisabled();
        address vault = _mod(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_FUEL, EMERGENCY_REPAIR_FUEL);
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, EMERGENCY_REPAIR_SILICON);
        }
        uint32 targetDur = uint32((uint256(s.maxDurability) * 21 + 99) / 100);
        _applyRepair(shipId, targetDur, s.shield);
    }

    function shipyardRepairShip(uint256 shipId, uint256 planetId) external whenNotPaused {
        if (_ownerOf(shipId) != msg.sender) revert ShipNotOwned();
        Ship storage s = _ships[shipId];
        if (s.stakedPlanetId != 0 || isShipLocked(shipId)) revert ShipLocked();
        _requireFleetAtShipyard(msg.sender, planetId);
        uint256 missing = uint256(s.maxDurability - s.durability) + uint256(s.maxShield - s.shield);
        if (missing == 0) revert ShipAlreadyFull();
        address vault = _mod(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(
                msg.sender, LastmoorKeys.ID_SILICON_IRON, missing * SHIPYARD_REPAIR_SILICON_PER_PT
            );
        }
        _applyRepair(shipId, s.maxDurability, s.maxShield);
    }

    function _applyRepair(uint256 shipId, uint32 newDurability, uint32 newShield) internal {
        Ship storage s = _ships[shipId];
        uint32 oldDur = s.durability;
        bool wasDisabled = _isDisabledMem(oldDur, s.maxDurability);
        s.durability = newDurability > s.maxDurability ? s.maxDurability : newDurability;
        s.shield = newShield > s.maxShield ? s.maxShield : newShield;
        bool nowDisabled = _isDisabledMem(s.durability, s.maxDurability);
        address owner = _ownerOf(shipId);
        if (s.stakedPlanetId == 0) {
            activeTotalDurability[owner] = activeTotalDurability[owner] - oldDur + s.durability;
            if (wasDisabled && !nowDisabled && disabledActiveShipCount[owner] > 0) {
                disabledActiveShipCount[owner] -= 1;
            }
            _syncFleetLedger(owner);
        }
        emit ShipRepaired(shipId, s.durability, s.shield);
    }

    function stakeShipForMining(address owner, uint256 shipId, uint64 planetId) external {
        _requireModule(LastmoorKeys.MINING_STAKE_MANAGER);
        if (_ownerOf(shipId) != owner) revert ShipNotOwned();
        Ship storage s = _ships[shipId];
        if (s.stakedPlanetId != 0 || isShipLocked(shipId)) revert ShipLocked();
        if (_isDisabledMem(s.durability, s.maxDurability)) revert ShipDisabled();
        s.stakedPlanetId = planetId;
        activeTotalDurability[owner] -= s.durability;
        activeTotalMaxDurability[owner] -= s.maxDurability;
        _syncFleetLedger(owner);
        emit ShipMiningStakeChanged(shipId, planetId);
    }

    function unstakeShipFromMining(address owner, uint256 shipId) external {
        _requireModule(LastmoorKeys.MINING_STAKE_MANAGER);
        if (_ownerOf(shipId) != owner) revert ShipNotOwned();
        Ship storage s = _ships[shipId];
        if (s.stakedPlanetId == 0) revert ShipLocked();
        s.stakedPlanetId = 0;
        activeTotalDurability[owner] += s.durability;
        activeTotalMaxDurability[owner] += s.maxDurability;
        if (_isDisabledMem(s.durability, s.maxDurability)) {
            disabledActiveShipCount[owner] += 1;
        }
        _syncFleetLedger(owner);
        emit ShipMiningStakeChanged(shipId, 0);
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        address cur = _ownerOf(tokenId);
        if (cur != address(0) && to != address(0)) {
            Ship storage s = _ships[tokenId];
            if (s.shipType == LastmoorKeys.SHIP_PIONEER) revert SoulboundPioneer();
            if (s.stakedPlanetId != 0 || isShipLocked(tokenId)) revert ShipLocked();
            if (_isDisabledMem(s.durability, s.maxDurability)) revert ShipDisabled();

            // P0: Prevent ship transfer while Ancient Gear is equipped
            address eqMod = _mod(LastmoorKeys.EQUIPMENT_AND_STATIONS);
            if (eqMod != address(0) && IEquipmentAndStations(eqMod).shipEquippedAncientGear(tokenId) != 0) {
                revert ShipLocked();
            }

            address fleetMod = _mod(LastmoorKeys.FLEET_REGISTRY);
            if (fleetMod != address(0)) {
                uint256 fid = IFleetRegistry(fleetMod).ownerFleetId(cur);
                if (fid != 0) {
                    IFleetRegistry.Fleet memory f = IFleetRegistry(fleetMod).getFleet(fid);
                    if (f.status == LastmoorKeys.STATUS_MOVING || f.status == LastmoorKeys.STATUS_P2P_LOCKED) {
                        revert FleetLocked();
                    }
                    address radarMod = _mod(LastmoorKeys.COMBAT_RADAR);
                    if (
                        radarMod != address(0)
                            && (
                                ICombatRadar(radarMod).hasActiveSpatialLock(fid)
                                    || ICombatRadar(radarMod).activeScannerChallengeCount(fid) > 0
                            )
                    ) {
                        revert FleetLocked();
                    }
                }
            }
        }
        from = super._update(to, tokenId, auth);
        if (cur != address(0) && to != address(0)) {
            Ship storage s2 = _ships[tokenId];
            activeTotalDurability[cur] -= s2.durability;
            activeTotalMaxDurability[cur] -= s2.maxDurability;
            activeTotalDurability[to] += s2.durability;
            activeTotalMaxDurability[to] += s2.maxDurability;
            _syncFleetLedger(cur);
            _syncFleetLedger(to);
        }
    }

    function _isDisabledMem(uint32 dur, uint32 maxDur) internal pure returns (bool) {
        return maxDur > 0 && uint256(dur) * 100 <= uint256(maxDur) * 20;
    }

    function _baseStats(uint16 shipType)
        internal
        pure
        returns (uint32 maxDur, uint32 maxShd, uint32 atk, uint32 cap)
    {
        if (shipType == LastmoorKeys.SHIP_PIONEER) return (500, 100, 20, 400);
        if (shipType == LastmoorKeys.SHIP_ASSAULT) return (1000, 200, 180, 600);
        if (shipType == LastmoorKeys.SHIP_SHIELD) return (1400, 500, 120, 1600);
        if (shipType == LastmoorKeys.SHIP_DISRUPTOR) return (1100, 300, 150, 800);
        if (shipType == LastmoorKeys.SHIP_VANGUARD) return (1800, 600, 240, 1200);
        revert InvalidShipType();
    }
}
