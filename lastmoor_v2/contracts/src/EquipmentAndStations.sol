// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IFleetRegistry,
    IPlanetManager,
    ICombatRadar,
    IEquipmentAndStations,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";
import {IRandomnessBeacon} from "./interfaces/IRandomnessBeacon.sol";

/// @title EquipmentAndStations
/// @notice Wave 2 (E06): Ship-bound standard gear slots, Ancient Gear ERC-721 NFTs (capped <=+15%,
///         limited primary sale, combat defeat drop), Drand two-step Derelict Station exploration,
///         and Vanguard (401) special ship blueprint redemption.
contract EquipmentAndStations is ERC721, ReentrancyGuard, IEquipmentAndStations {
    struct StdGear {
        uint8 weaponLv;
        uint8 armorLv;
        uint8 condition; // 0..100
    }

    struct AncientGear {
        uint16 atkBps; // bonus bps (<= MAX_ANCIENT_BONUS_BPS)
        uint16 defBps; // bonus bps (<= MAX_ANCIENT_BONUS_BPS)
        uint8 tier;
    }

    struct ExploreSession {
        uint256 stationId;
        uint64 targetRound;
        bool active;
    }

    IWorldCore public immutable worldCore;

    uint16 public constant MAX_ANCIENT_BONUS_BPS = 1_500; // +15% max multiplicative cap
    uint8 public constant MAX_STD_LEVEL = 3;
    uint16 public constant STD_BONUS_PER_LEVEL_BPS = 200; // +2% per level
    uint256 public constant MAX_PRIMARY_SUPPLY = 100;
    uint256 public constant MAX_TOTAL_ANCIENT_SUPPLY = 500;

    uint256 public constant EXPLORE_FUEL_FEE = 25e18;
    uint64 public constant EXPLORE_DRAND_DELAY = 2;
    uint256 public constant VANGUARD_HEX_COST = 800e18;
    uint256 public constant VANGUARD_CRYSTAL_COST = 200e18;

    uint256 public nextGearId = 1;
    uint256 public primarySold;
    uint256 public primaryPriceWei = 0.05 ether;
    uint256 public treasuryBalance;

    mapping(uint256 => StdGear) public shipStdGear;
    mapping(uint256 => AncientGear) public ancientGears;
    mapping(uint256 => uint256) public equippedToShip; // gearId => shipId
    mapping(uint256 => uint256) public shipEquippedAncientGear; // shipId => gearId
    mapping(address => ExploreSession) public exploreSessions;

    bool private _inBattleDrop;

    error GamePaused();
    error Unauthorized();
    error Unavailable();
    error ShipyardRequired();
    error MaxLevelReached();
    error GearAlreadyFull();
    error GearEquipped();
    error GearNotEquipped();
    error SoldOut();
    error InvalidPayment();
    error ExploreStateInvalid();
    error RandomnessNotReady();
    error TransferFailed();

    event StdGearInstalled(uint256 indexed shipId, bool isWeapon, uint8 newLevel);
    event StdGearRepaired(uint256 indexed shipId, uint8 condition);
    event AncientGearMinted(uint256 indexed gearId, address indexed to, uint16 atkBps, uint16 defBps, uint8 source);
    event AncientGearEquipped(uint256 indexed gearId, uint256 indexed shipId);
    event AncientGearUnequipped(uint256 indexed gearId, uint256 indexed shipId);
    event AncientGearDropped(uint256 indexed challengeId, uint256 indexed gearId, address indexed from, address to);
    event StationExploreStarted(address indexed player, uint256 indexed stationId, uint64 targetRound);
    event StationExploreClaimed(address indexed player, uint256 indexed stationId, uint8 rewardType, uint256 rewardVal);
    event VanguardRedeemed(address indexed player, uint256 indexed shipId, uint256 indexed planetId);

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
        if (!worldCore.isModule(msg.sender)) revert Unauthorized();
    }

    function _mod(bytes32 key) internal view returns (address) {
        return worldCore.modules(key);
    }

    function _baseURI() internal pure override returns (string memory) {
        return "https://lastmoor.gg/meta/ancient-gear/";
    }

    constructor(address worldCore_) ERC721("Lastmoor Ancient Gear", "LMAGR") {
        worldCore = IWorldCore(worldCore_);
    }

    // ─── Standard Equipment Slots ───

    function installStandardGear(uint256 shipId, uint256 planetId, bool isWeapon) external whenNotPaused {
        _requireUnlockedShipOwner(shipId);
        _requireDockedShipyard(msg.sender, planetId, 1);

        StdGear storage sg = shipStdGear[shipId];
        uint8 curLv = isWeapon ? sg.weaponLv : sg.armorLv;
        if (curLv >= MAX_STD_LEVEL) revert MaxLevelReached();
        uint8 nextLv = curLv + 1;

        IResourceVault vault = IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT));
        vault.burnResource(msg.sender, LastmoorKeys.ID_HEX_STEEL, uint256(nextLv) * 100e18);
        vault.burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, uint256(nextLv) * 100e18);

        if (isWeapon) sg.weaponLv = nextLv;
        else sg.armorLv = nextLv;
        sg.condition = 100;
        emit StdGearInstalled(shipId, isWeapon, nextLv);
    }

    function repairStandardGear(uint256 shipId) external whenNotPaused {
        _requireUnlockedShipOwner(shipId);
        StdGear storage sg = shipStdGear[shipId];
        if ((sg.weaponLv == 0 && sg.armorLv == 0) || sg.condition >= 100) revert GearAlreadyFull();

        IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT))
            .burnResource(msg.sender, LastmoorKeys.ID_SILICON_IRON, uint256(100 - sg.condition) * 1e18);
        sg.condition = 100;
        emit StdGearRepaired(shipId, 100);
    }

    // ─── Ancient Gear NFTs (Limited Primary Sale + Equip + Combat Drop) ───

    function buyAncientGearPrimary() external payable nonReentrant whenNotPaused returns (uint256 gearId) {
        if (primarySold >= MAX_PRIMARY_SUPPLY) revert SoldOut();
        if (msg.value != primaryPriceWei) revert InvalidPayment();
        primarySold += 1;
        treasuryBalance += msg.value;
        gearId = _mintAncientGear(msg.sender, 1_000, 500, 1, 1);
    }

    function withdrawTreasury(address to) external nonReentrant {
        if (msg.sender != worldCore.owner()) revert Unauthorized();
        if (to == address(0)) revert InvalidPayment();
        uint256 bal = treasuryBalance;
        treasuryBalance = 0;
        (bool ok,) = to.call{value: bal}("");
        if (!ok) revert TransferFailed();
    }

    function equipAncientGear(uint256 gearId, uint256 shipId) external whenNotPaused {
        if (ownerOf(gearId) != msg.sender) revert Unauthorized();
        if (equippedToShip[gearId] != 0 || shipEquippedAncientGear[shipId] != 0) revert GearEquipped();
        _requireUnlockedShipOwner(shipId);
        _requireFleetUnlocked(msg.sender);

        equippedToShip[gearId] = shipId;
        shipEquippedAncientGear[shipId] = gearId;
        emit AncientGearEquipped(gearId, shipId);
    }

    function unequipAncientGear(uint256 gearId) external whenNotPaused {
        if (ownerOf(gearId) != msg.sender) revert Unauthorized();
        uint256 shipId = equippedToShip[gearId];
        if (shipId == 0) revert GearNotEquipped();
        _requireUnlockedShipOwner(shipId);
        _requireFleetUnlocked(msg.sender);

        equippedToShip[gearId] = 0;
        shipEquippedAncientGear[shipId] = 0;
        emit AncientGearUnequipped(gearId, shipId);
    }

    function getShipBonuses(uint256 shipId) external view returns (uint16 atkBps, uint16 defBps) {
        atkBps = 10_000;
        defBps = 10_000;
        StdGear storage sg = shipStdGear[shipId];
        if (sg.condition > 0) {
            atkBps += uint16(sg.weaponLv) * STD_BONUS_PER_LEVEL_BPS;
            defBps += uint16(sg.armorLv) * STD_BONUS_PER_LEVEL_BPS;
        }
        uint256 gearId = shipEquippedAncientGear[shipId];
        if (gearId != 0) {
            AncientGear storage ag = ancientGears[gearId];
            atkBps += ag.atkBps;
            defBps += ag.defBps;
        }
    }

    function onBattleSettled(
        uint256 challengeId,
        address winner,
        address loser,
        uint256[] calldata loserShipIds,
        bool isTimeout
    ) external onlyModule {
        if (isTimeout || loserShipIds.length == 0) return;

        uint256 count = 0;
        uint256[] memory candidates = new uint256[](loserShipIds.length);
        for (uint256 i = 0; i < loserShipIds.length; ++i) {
            uint256 sid = loserShipIds[i];
            StdGear storage sg = shipStdGear[sid];
            sg.condition = sg.condition > 20 ? sg.condition - 20 : 0;

            uint256 gid = shipEquippedAncientGear[sid];
            if (gid != 0 && _ownerOf(gid) == loser) candidates[count++] = gid;
        }

        if (count > 0) {
            uint256 dropGearId = candidates[uint256(keccak256(abi.encode(challengeId, loserShipIds))) % count];
            uint256 sid = equippedToShip[dropGearId];
            equippedToShip[dropGearId] = 0;
            shipEquippedAncientGear[sid] = 0;

            _inBattleDrop = true;
            _transfer(loser, winner, dropGearId);
            _inBattleDrop = false;
            emit AncientGearDropped(challengeId, dropGearId, loser, winner);
        }
    }

    // ─── Derelict Station Exploration (Drand Two-Step) ───

    function startStationExplore(uint256 stationId) external whenNotPaused {
        if (exploreSessions[msg.sender].active) revert ExploreStateInvalid();
        uint256 fid = _requireFleetUnlocked(msg.sender);
        if (IFleetRegistry(_mod(LastmoorKeys.FLEET_REGISTRY)).getFleet(fid).status != LastmoorKeys.STATUS_ACTIVE) {
            revert Unavailable();
        }

        uint64 targetRound =
            IRandomnessBeacon(_mod(LastmoorKeys.DRAND_BEACON)).targetRoundAfter(EXPLORE_DRAND_DELAY);
        exploreSessions[msg.sender] = ExploreSession({stationId: stationId, targetRound: targetRound, active: true});

        IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT))
            .burnResource(msg.sender, LastmoorKeys.ID_FUEL, EXPLORE_FUEL_FEE);
        emit StationExploreStarted(msg.sender, stationId, targetRound);
    }

    function claimStationExplore() external whenNotPaused returns (uint8 rewardType, uint256 rewardVal) {
        ExploreSession memory es = exploreSessions[msg.sender];
        if (!es.active) revert ExploreStateInvalid();
        (bytes32 rand, bool fulfilled) =
            IRandomnessBeacon(_mod(LastmoorKeys.DRAND_BEACON)).getRandomness(es.targetRound);
        if (!fulfilled) revert RandomnessNotReady();
        delete exploreSessions[msg.sender];

        uint256 roll = uint256(keccak256(abi.encode(rand, msg.sender, es.stationId))) % 100;
        IResourceVault vault = IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT));

        if (roll < 5 && nextGearId <= MAX_TOTAL_ANCIENT_SUPPLY) {
            rewardType = 1;
            rewardVal = _mintAncientGear(
                msg.sender,
                uint16(600 + (uint256(rand) % 901)),
                uint16(400 + ((uint256(rand) >> 16) % 601)),
                2,
                2
            );
        } else if (roll < 25) {
            rewardType = 2;
            rewardVal = 1;
            vault.mintResource(msg.sender, LastmoorKeys.ID_BLUEPRINT_VANGUARD, 1);
        } else if (roll < 55) {
            rewardType = 3;
            rewardVal = 1;
            vault.mintResource(msg.sender, LastmoorKeys.ID_TOW_BEACON, 1);
            vault.mintResource(msg.sender, LastmoorKeys.ID_RESONANCE_CRYSTAL, 50e18);
        } else {
            rewardType = 4;
            rewardVal = 150e18;
            vault.mintResource(msg.sender, LastmoorKeys.ID_RESONANCE_CRYSTAL, 150e18);
        }

        emit StationExploreClaimed(msg.sender, es.stationId, rewardType, rewardVal);
    }

    // ─── Special Ship Blueprint Redemption (SHIP_VANGUARD = 401) ───

    function redeemVanguardBlueprint(uint256 planetId) external whenNotPaused returns (uint256 shipId) {
        _requireDockedShipyard(msg.sender, planetId, 2);

        IResourceVault vault = IResourceVault(_mod(LastmoorKeys.RESOURCE_VAULT));
        vault.burnResource(msg.sender, LastmoorKeys.ID_BLUEPRINT_VANGUARD, 1);
        vault.burnResource(msg.sender, LastmoorKeys.ID_HEX_STEEL, VANGUARD_HEX_COST);
        vault.burnResource(msg.sender, LastmoorKeys.ID_RESONANCE_CRYSTAL, VANGUARD_CRYSTAL_COST);

        shipId = IShipRegistry(_mod(LastmoorKeys.SHIP_REGISTRY)).mintShip(msg.sender, LastmoorKeys.SHIP_VANGUARD);
        emit VanguardRedeemed(msg.sender, shipId, planetId);
    }

    // ─── Internals ───

    function _mintAncientGear(address to, uint16 atkBps, uint16 defBps, uint8 tier, uint8 source)
        internal
        returns (uint256 gearId)
    {
        if (atkBps > MAX_ANCIENT_BONUS_BPS) atkBps = MAX_ANCIENT_BONUS_BPS;
        if (defBps > MAX_ANCIENT_BONUS_BPS) defBps = MAX_ANCIENT_BONUS_BPS;
        gearId = nextGearId++;
        ancientGears[gearId] = AncientGear({atkBps: atkBps, defBps: defBps, tier: tier});
        _mint(to, gearId);
        emit AncientGearMinted(gearId, to, atkBps, defBps, source);
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        address cur = _ownerOf(tokenId);
        if (cur != address(0) && to != address(0) && !_inBattleDrop && equippedToShip[tokenId] != 0) {
            revert GearEquipped();
        }
        return super._update(to, tokenId, auth);
    }

    function _requireUnlockedShipOwner(uint256 shipId) internal view {
        IShipRegistry ships = IShipRegistry(_mod(LastmoorKeys.SHIP_REGISTRY));
        if (ships.ownerOf(shipId) != msg.sender) revert Unauthorized();
        IShipRegistry.Ship memory s = ships.getShip(shipId);
        if (s.stakedPlanetId != 0 || ships.isShipLocked(shipId)) revert Unavailable();
    }

    function _requireFleetUnlocked(address player) internal view returns (uint256 fid) {
        fid = IFleetRegistry(_mod(LastmoorKeys.FLEET_REGISTRY)).ownerFleetId(player);
        if (fid == 0) revert Unavailable();
        address radar = _mod(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fid)) revert Unavailable();
    }

    function _requireDockedShipyard(address player, uint256 planetId, uint8 minLevel) internal view {
        uint256 fid = _requireFleetUnlocked(player);
        IPlanetManager planets = IPlanetManager(_mod(LastmoorKeys.PLANET_MANAGER));
        (uint256 dockedPlanet,, bool docked) = planets.getDockSession(fid);
        if (!docked || dockedPlanet != planetId || planets.getPlanetBuildingLevel(planetId, LastmoorKeys.LINE_SHIPYARD) < minLevel) {
            revert ShipyardRequired();
        }
    }
}
