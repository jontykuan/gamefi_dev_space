// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {ResourceRegistry} from "../core/ResourceRegistry.sol";
import {PlanetNFT} from "./PlanetNFT.sol";

interface IFacilityCommCount {
    function activeCommCount(uint256 planetId) external view returns (uint8);
}

/// @title PlanetInfra
/// @notice Planet infrastructure Lv.0–Lv.3, per-address daily CargoWeight quota,
///         comm-radius tiers, and O(1) blacklistEpoch-keyed blacklist unlocked at Lv.3 (T-204, G-06a).
///         - Comm radii [50, 100, 500, 1200] and daily quotas [0, 1000, 5000, 25000] are read from GameConfig.
///         - `consumeDailyQuota` / `refundDailyQuota` restricted to authorized market modules (anti-griefing).
///         - Per-resource unit weight (`resourceUnitWeight[resourceId]`, default 1) and same-day refund on cancel.
contract PlanetInfra is Ownable {
    PlanetNFT public immutable planets;
    GameConfig public gameConfig;
    ResourceRegistry public resourceRegistry;
    IFacilityCommCount public facilityRegistry;
    /// @notice S-09c: Main Planet #1 starts with 2 CommRelays floor (radius 500, quota 5000, standard inter-planet unlocked).
    uint256 public mainPlanetId = 1;
    uint8 public mainPlanetInitialComm = 0;

    mapping(address => bool) public authorizedMarkets;
    mapping(uint16 => uint256) public resourceUnitWeight;
    mapping(uint256 => uint8) public infraLevel;
    // S-12g/S-12r2: Planet public commercial-port toggle (on-chain coords remain readable;
    // false = stealth base: hidden from GameLens, blocks external docking & Orderbook).
    mapping(uint256 => bool) private _planetHidden;
    // S-16: Incremented on every visibility toggle so private->public never resurrects stale PlanetMarket listings
    mapping(uint256 => uint256) public visibilityEpoch;
    mapping(uint256 => uint16) public planetTaxBps;
    mapping(uint256 => uint256) public planetDockingFeePerHour;

    // planetId => epoch => user => blacklisted
    mapping(uint256 => mapping(uint256 => mapping(address => bool))) private _blacklist;
    // planetId => day => user => used CargoWeight
    mapping(uint256 => mapping(uint256 => mapping(address => uint256))) public dailyQuotaUsed;

    error OnlyPlanetOwner(address caller, uint256 planetId);
    error MainPlanetAlwaysPublic();
    error MainPlanetBlacklistForbidden(uint256 planetId);
    error CannotBlacklistSelf(address owner);
    error UnauthorizedPlanetOwner();
    error UnauthorizedQuotaCaller(address caller);
    error InvalidInfraLevel(uint8 level);
    error BlacklistRequiresLevel3(uint256 planetId);
    error DailyCargoQuotaExceeded(uint256 planetId, address user, uint256 used, uint256 limit);
    error TaxTooHigh(uint16 bps);
    error DockingFeeTooHigh(uint256 feePerHour, uint256 maxAllowed);
    error InsufficientCommForResourceTransfer(uint256 planetId, uint16 resourceId, uint8 currentComm, uint8 requiredComm);

    event GameConfigUpdated(address indexed gameConfig);
    event ResourceRegistryUpdated(address indexed resourceRegistry);
    event FacilityRegistryUpdated(address indexed facilityRegistry);
    event InfraUpgraded(uint256 indexed planetId, uint8 level);
    event PlanetCoordVisibilityUpdated(uint256 indexed planetId, bool isPublic);
    event PlanetTaxUpdated(uint256 indexed planetId, uint16 taxBps);
    event PlanetDockingFeeUpdated(uint256 indexed planetId, uint256 feePerHour);
    event BlacklistUpdated(uint256 indexed planetId, uint256 indexed epoch, address indexed user, bool blocked);

    constructor(address _planets) Ownable(msg.sender) {
        planets = PlanetNFT(_planets);
    }

    modifier onlyAuthorizedMarket() {
        if (!authorizedMarkets[msg.sender]) revert UnauthorizedQuotaCaller(msg.sender);
        _;
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
        emit GameConfigUpdated(_gameConfig);
    }

    function setResourceRegistry(address _resourceRegistry) external onlyOwner {
        resourceRegistry = ResourceRegistry(_resourceRegistry);
        emit ResourceRegistryUpdated(_resourceRegistry);
    }

    function setFacilityRegistry(address _facilityRegistry) external onlyOwner {
        facilityRegistry = IFacilityCommCount(_facilityRegistry);
        emit FacilityRegistryUpdated(_facilityRegistry);
    }

    /// @notice Effective comm tier for `planetId`: uses built CommRelay count when `facilityRegistry`
    ///         is wired (S-03), or falls back to `infraLevel[planetId]` when unwired.
    error ParamLocked();
    bool public mainPlanetCommFloorLocked;

    function setMainPlanetCommFloor(uint256 _mainPlanetId, uint8 _initialComm) external onlyOwner {
        if (mainPlanetCommFloorLocked) revert ParamLocked();
        require(_mainPlanetId == 1, "invalid mainPlanetId");
        if (_initialComm > 3) revert InvalidInfraLevel(_initialComm);
        mainPlanetCommFloorLocked = true;
        mainPlanetId = _mainPlanetId;
        mainPlanetInitialComm = _initialComm;
    }

    function effectiveCommTier(uint256 planetId) public view returns (uint8) {
        uint8 tier = address(facilityRegistry) != address(0)
            ? facilityRegistry.activeCommCount(planetId)
            : infraLevel[planetId];
        if (planetId == mainPlanetId && tier < mainPlanetInitialComm) {
            return mainPlanetInitialComm;
        }
        return tier;
    }

    function setAuthorizedMarket(address market, bool allowed) external onlyOwner {
        authorizedMarkets[market] = allowed;
    }

    function setResourceUnitWeight(uint16 resourceId, uint256 unitWeight) external onlyOwner {
        resourceUnitWeight[resourceId] = unitWeight;
    }

    function getUnitWeight(uint16 resourceId) public view returns (uint256) {
        uint256 w = resourceUnitWeight[resourceId];
        if (w != 0) return w;
        if (address(resourceRegistry) != address(0)) {
            return resourceRegistry.getUnitWeight(resourceId);
        }
        return 1;
    }

    function canTransferResource(uint256 planetId, uint16 resourceId) public view returns (bool) {
        if (address(resourceRegistry) == address(0)) return true;
        uint8 req = resourceRegistry.getMinCommForTransfer(resourceId);
        return effectiveCommTier(planetId) >= req;
    }

    /// @notice S-03 inter-planet transfer comm threshold:
    ///         2 CommRelays unlock standard resources (ID1-5/7); 3 CommRelays unlock rare resources (ID6/8).
    function requiredCommForInterPlanetTransfer(uint16 resourceId) public view returns (uint8) {
        if (address(resourceRegistry) != address(0)) {
            uint8 req = resourceRegistry.getMinCommForTransfer(resourceId);
            return req >= 3 ? req : 2;
        }
        return 2;
    }

    function canInterPlanetTransfer(uint256 planetId, uint16 resourceId) public view returns (bool) {
        return effectiveCommTier(planetId) >= requiredCommForInterPlanetTransfer(resourceId);
    }

    function getCommTierCapabilities(uint256 planetId)
        external
        view
        returns (
            uint8 commCount,
            uint256 commRadius,
            uint256 dailyQuota,
            bool interPlanetStandardUnlocked,
            bool interPlanetRareUnlocked
        )
    {
        commCount = effectiveCommTier(planetId);
        commRadius = commRadiusForLevel(commCount);
        dailyQuota = dailyQuotaLimit(commCount);
        interPlanetStandardUnlocked = commCount >= 2;
        interPlanetRareUnlocked = commCount >= 3;
    }

    function dailyQuotaLimit(uint8 level) public view returns (uint256) {
        if (level > 3) revert InvalidInfraLevel(level);
        if (address(gameConfig) != address(0)) {
            return gameConfig.dailyQuotaForLevel(level);
        }
        if (level == 0) return 0;
        if (level == 1) return 1_000;
        if (level == 2) return 5_000;
        return 25_000;
    }

    function commRadiusForLevel(uint8 level) public view returns (uint256) {
        if (level > 3) revert InvalidInfraLevel(level);
        if (address(gameConfig) != address(0)) {
            return gameConfig.commRadiusForLevel(level);
        }
        if (level == 0) return 50;
        if (level == 1) return 100;
        if (level == 2) return 500;
        return 1_200;
    }

    function getCommRadius(uint256 planetId) external view returns (uint256) {
        return commRadiusForLevel(effectiveCommTier(planetId));
    }

    /// @notice Infra Lv.0..3 berth capacity [2, 5, 15, 40] (R-04).
    function berthCapForLevel(uint8 level) public pure returns (uint256) {
        if (level > 3) revert InvalidInfraLevel(level);
        if (level == 0) return 2;
        if (level == 1) return 5;
        if (level == 2) return 15;
        return 40;
    }

    /// @notice Infra Lv.0..3 comm facility slot cap [0, 1, 2, 3] — strictly isolated from extract slots (R-04).
    function commSlotCapForLevel(uint8 level) public pure returns (uint8) {
        if (level > 3) revert InvalidInfraLevel(level);
        return level;
    }

    /// @notice Infra Lv.0..3 extractor slot cap [0, 1, 3, 5] — strictly isolated from comm slots (R-04).
    function extractSlotCapForLevel(uint8 level) public pure returns (uint8) {
        if (level > 3) revert InvalidInfraLevel(level);
        if (level == 0) return 0;
        if (level == 1) return 1;
        if (level == 2) return 3;
        return 5;
    }

    function getBerthCap(uint256 planetId) external view returns (uint256) {
        return berthCapForLevel(infraLevel[planetId]);
    }

    function getCommSlotCap(uint256 planetId) external view returns (uint8) {
        return commSlotCapForLevel(infraLevel[planetId]);
    }

    /// @notice S-05a auxiliary facility slot cap by Infra Lv.0-3: [0, 1, 2, 3] (strictly isolated from comm/extract).
    function auxSlotCapForLevel(uint8 level) public pure returns (uint8) {
        if (level > 3) revert InvalidInfraLevel(level);
        if (level == 0) return 0;
        if (level == 1) return 1;
        if (level == 2) return 2;
        return 3;
    }

    function getAuxSlotCap(uint256 planetId) external view returns (uint8) {
        return auxSlotCapForLevel(infraLevel[planetId]);
    }

    function getExtractSlotCap(uint256 planetId) external view returns (uint8) {
        return extractSlotCapForLevel(infraLevel[planetId]);
    }

    /// @notice Observable view (G-06a): remaining daily CargoWeight transfer quota for `user` at `planetId` today.
    function getRemainingDailyQuota(uint256 planetId, address user) external view returns (uint256) {
        uint256 limit = dailyQuotaLimit(effectiveCommTier(planetId));
        uint256 day = block.timestamp / 1 days;
        uint256 used = dailyQuotaUsed[planetId][day][user];
        return limit > used ? limit - used : 0;
    }

    function setInfraLevel(uint256 planetId, uint8 level) external {
        if (planets.ownerOf(planetId) != msg.sender) revert UnauthorizedPlanetOwner();
        if (level > 3) revert InvalidInfraLevel(level);
        infraLevel[planetId] = level;
        emit InfraUpgraded(planetId, level);
    }

    /// @notice S-12g/S-12r2: True when planet is open as a public commercial port (listed in GameLens, open for external docking & Orderbook).
    function isPlanetCoordsPublic(uint256 planetId) public view returns (bool) {
        if (planetId == mainPlanetId) return true;
        return !_planetHidden[planetId];
    }

    /// @notice S-12g/S-12r2: Planet owner toggles between public commercial port (true) and private stealth base (false).
    function setPlanetCoordsPublic(uint256 planetId, bool isPublic) external {
        if (planets.ownerOf(planetId) != msg.sender) revert OnlyPlanetOwner(msg.sender, planetId);
        if (planetId == mainPlanetId && !isPublic) revert MainPlanetAlwaysPublic();
        bool wasHidden = _planetHidden[planetId];
        bool nextHidden = !isPublic;
        if (wasHidden != nextHidden) {
            _planetHidden[planetId] = nextHidden;
            visibilityEpoch[planetId] += 1;
        }
        emit PlanetCoordVisibilityUpdated(planetId, isPublic);
    }

    function setPlanetTaxBps(uint256 planetId, uint16 taxBps) external {
        if (planets.ownerOf(planetId) != msg.sender) revert UnauthorizedPlanetOwner();
        if (taxBps > 1_500) revert TaxTooHigh(taxBps);
        planetTaxBps[planetId] = taxBps;
        emit PlanetTaxUpdated(planetId, taxBps);
    }

    function maxDockingFeePerHour() public view returns (uint256) {
        return address(gameConfig) != address(0) ? gameConfig.maxDockingFeePerHour() : 10e18;
    }

    uint256 public constant MIN_MAIN_PLANET_DOCKING_FEE = 1e17;
    error MainPlanetDockingFeeTooLow(uint256 feePerHour, uint256 minFee);

    function setPlanetDockingFeePerHour(uint256 planetId, uint256 feePerHour) external {
        if (planets.ownerOf(planetId) != msg.sender) revert UnauthorizedPlanetOwner();
        if (planetId == mainPlanetId && feePerHour < MIN_MAIN_PLANET_DOCKING_FEE) {
            revert MainPlanetDockingFeeTooLow(feePerHour, MIN_MAIN_PLANET_DOCKING_FEE);
        }
        uint256 maxAllowed = maxDockingFeePerHour();
        if (feePerHour > maxAllowed) revert DockingFeeTooHigh(feePerHour, maxAllowed);
        planetDockingFeePerHour[planetId] = feePerHour;
        emit PlanetDockingFeeUpdated(planetId, feePerHour);
    }

    /// @notice S-16 Planet Blacklist (封鎖名單): planet-owner managed, forbidden on main planet & self.
    function setBlacklisted(uint256 planetId, address user, bool blocked) external {
        if (planetId == mainPlanetId) revert MainPlanetBlacklistForbidden(planetId);
        if (planets.ownerOf(planetId) != msg.sender) revert UnauthorizedPlanetOwner();
        if (blocked && user == msg.sender) revert CannotBlacklistSelf(msg.sender);
        if (infraLevel[planetId] < 3) revert BlacklistRequiresLevel3(planetId);
        uint256 epoch = planets.blacklistEpoch(planetId);
        _blacklist[planetId][epoch][user] = blocked;
        emit BlacklistUpdated(planetId, epoch, user, blocked);
    }

    function isBlacklisted(uint256 planetId, address user) public view returns (bool) {
        uint256 epoch = planets.blacklistEpoch(planetId);
        return _blacklist[planetId][epoch][user];
    }

    function consumeDailyQuota(uint256 planetId, address user, uint16 resourceId, uint256 amount)
        external
        onlyAuthorizedMarket
        returns (uint256 weight, uint256 day)
    {
        uint8 commTier = effectiveCommTier(planetId);
        if (address(resourceRegistry) != address(0)) {
            uint8 reqComm = resourceRegistry.getMinCommForTransfer(resourceId);
            if (commTier < reqComm) {
                revert InsufficientCommForResourceTransfer(planetId, resourceId, commTier, reqComm);
            }
        }
        uint256 limit = dailyQuotaLimit(commTier);
        day = block.timestamp / 1 days;
        weight = amount * getUnitWeight(resourceId);
        uint256 nextUsed = dailyQuotaUsed[planetId][day][user] + weight;
        if (nextUsed > limit) {
            revert DailyCargoQuotaExceeded(planetId, user, nextUsed, limit);
        }
        dailyQuotaUsed[planetId][day][user] = nextUsed;
    }

    function refundDailyQuota(uint256 planetId, address user, uint256 day, uint256 weight)
        external
        onlyAuthorizedMarket
    {
        uint256 current = dailyQuotaUsed[planetId][day][user];
        dailyQuotaUsed[planetId][day][user] = current > weight ? current - weight : 0;
    }
}
