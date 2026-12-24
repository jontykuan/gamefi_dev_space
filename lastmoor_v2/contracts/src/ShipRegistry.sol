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
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title ShipRegistry
/// @notice Independent ERC-721 Ship NFTs (0=Pioneer Soulbound, 101=Assault, 201=Shield, 301=Disruptor, 401=Vanguard),
///         O(1) disabledActiveShipCount tracking, lazy O(1) combat unlock, and transfer/staking guards.
contract ShipRegistry is ERC721, IShipRegistry {
    IWorldCore public immutable worldCore;

    uint256 public nextShipId = 1;
    mapping(uint256 => Ship) private _ships;
    mapping(address => uint256) public disabledActiveShipCount;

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

    modifier onlyModule() {
        _checkModule();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert GamePaused();
    }

    function _checkModule() internal view {
        if (!worldCore.isModule(msg.sender)) revert UnauthorizedModule();
    }

    function _baseURI() internal pure override returns (string memory) {
        return "https://lastmoor.gg/meta/ships/";
    }

    constructor(address worldCore_) ERC721("Lastmoor Ship", "LMSHP") {
        worldCore = IWorldCore(worldCore_);
    }

    function mintShip(address to, uint16 shipType) external onlyModule returns (uint256 shipId) {
        return _mintShipInternal(to, shipType);
    }

    /// @notice Player-callable warship minting: requires caller's fleet to be at a planet with Shipyard >= 1.
    function buildShipAtShipyard(uint256 planetId, uint16 shipType) external whenNotPaused returns (uint256 shipId) {
        if (shipType == LastmoorKeys.SHIP_PIONEER || shipType == LastmoorKeys.SHIP_VANGUARD) revert InvalidShipType();
        _requireFleetAtShipyard(msg.sender, planetId);
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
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
        _mint(to, shipId);
        emit ShipMinted(shipId, to, shipType);
    }

    function _requireFleetAtShipyard(address player, uint256 planetId) internal view {
        address fleetMod = worldCore.modules(LastmoorKeys.FLEET_REGISTRY);
        address planetMod = worldCore.modules(LastmoorKeys.PLANET_MANAGER);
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

    /// @notice Lazy O(1) combat lock check: flipping challenge status in CombatEngine unlocks all ships in O(1).
    function isShipLocked(uint256 shipId) public view returns (bool) {
        uint64 cid = _ships[shipId].lockedChallengeId;
        if (cid == 0) return false;
        address eng = worldCore.modules(LastmoorKeys.COMBAT_ENGINE);
        if (eng == address(0)) return false;
        return ICombatEngine(eng).isChallengeActive(cid);
    }

    /// @notice Locks strictly-ascending unique active ships for a combat challenge in a single call.
    function lockShipsForCombat(address owner, uint256[] calldata sortedShipIds, uint64 challengeId)
        external
        onlyModule
        returns (uint256 totalMaxDur)
    {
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

    function applyShipCombatResult(uint256 shipId, uint32 newDurability, uint32 newShield) external onlyModule {
        Ship storage s = _ships[shipId];
        bool wasDisabled = _isDisabledMem(s.durability, s.maxDurability);
        s.durability = newDurability > s.maxDurability ? s.maxDurability : newDurability;
        s.shield = newShield > s.maxShield ? s.maxShield : newShield;
        bool nowDisabled = _isDisabledMem(s.durability, s.maxDurability);
        if (s.stakedPlanetId == 0 && wasDisabled != nowDisabled) {
            address owner = _ownerOf(shipId);
            if (nowDisabled) {
                disabledActiveShipCount[owner] += 1;
            } else if (disabledActiveShipCount[owner] > 0) {
                disabledActiveShipCount[owner] -= 1;
            }
        }
        emit ShipCombatUpdated(shipId, s.durability, s.shield);
    }

    function repairShip(uint256 shipId, uint32 newDurability, uint32 newShield) external onlyModule {
        _applyRepair(shipId, newDurability, newShield);
    }

    /// @notice Expensive deep-space emergency repair: lifts a disabled ship (<=20%) to 21% durability (no shield regen).
    function emergencyRepairShip(uint256 shipId) external whenNotPaused {
        if (_ownerOf(shipId) != msg.sender) revert ShipNotOwned();
        Ship storage s = _ships[shipId];
        if (s.stakedPlanetId != 0 || isShipLocked(shipId)) revert ShipLocked();
        if (!_isDisabledMem(s.durability, s.maxDurability)) revert ShipNotDisabled();
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_FUEL, EMERGENCY_REPAIR_FUEL);
            IResourceVault(vault).burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, EMERGENCY_REPAIR_SILICON);
        }
        uint32 targetDur = uint32((uint256(s.maxDurability) * 21 + 99) / 100);
        _applyRepair(shipId, targetDur, s.shield);
    }

    /// @notice Full durability + shield restoration at a planet with a Shipyard where caller's fleet is located/docked.
    function shipyardRepairShip(uint256 shipId, uint256 planetId) external whenNotPaused {
        if (_ownerOf(shipId) != msg.sender) revert ShipNotOwned();
        Ship storage s = _ships[shipId];
        if (s.stakedPlanetId != 0 || isShipLocked(shipId)) revert ShipLocked();
        _requireFleetAtShipyard(msg.sender, planetId);
        uint256 missing = uint256(s.maxDurability - s.durability) + uint256(s.maxShield - s.shield);
        if (missing == 0) revert ShipAlreadyFull();
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            IResourceVault(vault).burnResource(
                msg.sender, LastmoorKeys.ID_SILICON_IRON, missing * SHIPYARD_REPAIR_SILICON_PER_PT
            );
        }
        _applyRepair(shipId, s.maxDurability, s.maxShield);
    }

    function _applyRepair(uint256 shipId, uint32 newDurability, uint32 newShield) internal {
        Ship storage s = _ships[shipId];
        bool wasDisabled = _isDisabledMem(s.durability, s.maxDurability);
        s.durability = newDurability > s.maxDurability ? s.maxDurability : newDurability;
        s.shield = newShield > s.maxShield ? s.maxShield : newShield;
        bool nowDisabled = _isDisabledMem(s.durability, s.maxDurability);
        if (s.stakedPlanetId == 0 && wasDisabled && !nowDisabled) {
            address owner = _ownerOf(shipId);
            if (disabledActiveShipCount[owner] > 0) {
                disabledActiveShipCount[owner] -= 1;
            }
        }
        emit ShipRepaired(shipId, s.durability, s.shield);
    }

    function stakeShipForMining(address owner, uint256 shipId, uint64 planetId) external onlyModule {
        if (_ownerOf(shipId) != owner) revert ShipNotOwned();
        Ship storage s = _ships[shipId];
        if (s.stakedPlanetId != 0 || isShipLocked(shipId)) revert ShipLocked();
        if (_isDisabledMem(s.durability, s.maxDurability)) revert ShipDisabled();
        s.stakedPlanetId = planetId;
        emit ShipMiningStakeChanged(shipId, planetId);
    }

    function unstakeShipFromMining(address owner, uint256 shipId) external onlyModule {
        if (_ownerOf(shipId) != owner) revert ShipNotOwned();
        Ship storage s = _ships[shipId];
        if (s.stakedPlanetId == 0) revert ShipLocked();
        s.stakedPlanetId = 0;
        if (_isDisabledMem(s.durability, s.maxDurability)) {
            disabledActiveShipCount[owner] += 1;
        }
        emit ShipMiningStakeChanged(shipId, 0);
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        address cur = _ownerOf(tokenId);
        if (cur != address(0) && to != address(0)) {
            Ship storage s = _ships[tokenId];
            if (s.shipType == LastmoorKeys.SHIP_PIONEER) revert SoulboundPioneer();
            if (s.stakedPlanetId != 0 || isShipLocked(tokenId)) revert ShipLocked();
            if (_isDisabledMem(s.durability, s.maxDurability)) revert ShipDisabled();

            address fleetMod = worldCore.modules(LastmoorKeys.FLEET_REGISTRY);
            if (fleetMod != address(0)) {
                uint256 fid = IFleetRegistry(fleetMod).ownerFleetId(cur);
                if (fid != 0) {
                    IFleetRegistry.Fleet memory f = IFleetRegistry(fleetMod).getFleet(fid);
                    if (f.status == LastmoorKeys.STATUS_MOVING || f.status == LastmoorKeys.STATUS_P2P_LOCKED) {
                        revert FleetLocked();
                    }
                    address radarMod = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
                    if (radarMod != address(0) && ICombatRadar(radarMod).hasActiveSpatialLock(fid)) {
                        revert FleetLocked();
                    }
                }
            }
        }
        from = super._update(to, tokenId, auth);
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
