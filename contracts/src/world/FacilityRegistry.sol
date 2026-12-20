// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {PlanetInfra} from "./PlanetInfra.sol";
import {DirectionTokens} from "../core/DirectionTokens.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {GameConfig} from "../core/GameConfig.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";

/// @title FacilityRegistry
/// @notice Dual-slot planet facility registry & stackable extractor system with shared vein reserves (R-04).
///         - Strictly isolates planet Infra Lv.0..3 caps:
///           berths [2, 5, 15, 40], comm slots [0, 1, 2, 3], extract slots [0, 1, 3, 5].
///           Demolishing an extractor never grants a comm slot.
///         - Registers 4 named extractors:
///           1 = EXT_SILICON (矽鐵礦場 -> ID 1)
///           2 = EXT_CRYSTAL (共鳴採集廠 -> ID 2)
///           3 = EXT_SUBSPACE (中子離心廠 -> ID 3)
///           4 = EXT_BARYON (深約束探井 -> ID 5)
///         - Multiple extractors of the same type can stack on the same vein up to `extractSlotCap`.
///         - All settlements enforce `actualYield = min(computedYield, veinRemaining[planetId][resourceId])`
///           for zero over-minting.
///         - `demolishExtractor`: planet owner only (ERC-4907 renter can maintain but cannot demolish),
///           settles unclaimed yield against shared vein reserve first, burns 20 FUEL, no material refund.
contract FacilityRegistry is Ownable {
    uint8 public constant EXT_SILICON = 1;
    uint8 public constant EXT_CRYSTAL = 2;
    uint8 public constant EXT_SUBSPACE = 3;
    uint8 public constant EXT_BARYON = 4;
    uint8 public constant EXT_SUPERCOND = 5;

    uint16 public constant RES_SILICON = 1;
    uint16 public constant RES_CRYSTAL = 2;
    uint16 public constant RES_HEX_STEEL = 4;
    uint16 public constant RES_SUPERCOND = 7;

    uint256 public constant DEMOLISH_FUEL_COST = 20e18;
    uint256 public constant DEFAULT_BUILD_COOLDOWN = 1 hours;
    uint256 public constant DEFAULT_BASE_RATE_PER_HOUR = 10;
    uint8 public constant MAX_EFFECTIVE_SCALE = 3;
    uint256 public constant BLOCKS_PER_HOUR = 1_800; // 2s/block
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant DEFAULT_VEIN_REGEN_BPS = 1_500; // 15% of extraction rate
    // S-09f Facility maintenance constants
    uint256 public constant MAINT_SILICON_PER_DAY = 5;
    uint256 public constant MAINT_FUEL_PER_DAY = 10e18;
    uint64 public constant MAINT_PERIOD = 24 hours;
    uint256 public constant CLAIM_FEE_SILICON_BPS = 200; // ceil(2%) Silicon Iron on claim
    uint256 public constant CLAIM_FEE_FUEL_BPS = 50; // ceil(0.5%) FUEL on claim
    /// @notice S-11e: Parameterized maintenance multiplier in bps (30_000 = 3.0x floor -> 15 Silicon + 30 FUEL / 24h).
    uint256 public maintenanceMultiplierBps = 30_000;
    /// @notice S-11c: Cumulative extraction multiplier where vein regen reaches 0 (default 3x initial cap).
    uint256 public veinDepletionCapFactor = 3;
    mapping(uint256 => mapping(uint16 => uint256)) public veinCumulativeExtracted;
    // S-12b: Planet-bound industrial refinery (requires own planet, survives deed transfer & vein depletion)
    mapping(uint256 => bool) public hasRefinery;
    mapping(uint256 => bool) public hasCentrifuge;

    struct FacilityDef {
        uint8 facilityType;
        string code;
        string name;
        uint16 resourceId;
        uint256 baseRatePerHour;
        bool exists;
    }

    struct ExtractorBuildCost {
        uint256 fuelCost;
        uint256 hexSteelCost;
        uint256 crystalCost;
    }

    struct CommRelayBuildCost {
        uint256 fuelCost;
        uint256 hexSteelCost;
        uint256 supercondCost;
        uint8 requiredInfraLevel;
        uint256 commRadius;
        uint256 dailyQuota;
    }

    struct ExtractorInstance {
        uint256 instanceId;
        uint256 planetId;
        uint8 facilityType;
        uint16 resourceId;
        uint8 level; // 1..3
        uint256 ratePerHour;
        uint64 lastMaintainAt;
        uint64 lastClaimAt;
        bool active;
    }

    PlanetNFT public immutable planets;
    PlanetInfra public immutable planetInfra;
    FuelToken public immutable fuelToken;
    DirectionTokens public immutable resourceTokens;
    GameConfig public gameConfig;
    ICargoLedger public cargoLedger;

    uint256 public buildCooldownSeconds = DEFAULT_BUILD_COOLDOWN;
    uint256 public maintainFuelCost;
    uint256 public nextInstanceId = 1;

    mapping(uint8 => FacilityDef) private _facilityDefs;
    // Optional explicit per-level rates (e.g. EXT_SUPERCOND: Lv.1=5, Lv.2=9, Lv.3=12)
    mapping(uint8 => mapping(uint8 => uint256)) public facilityLevelRates;
    mapping(uint256 => ExtractorInstance) private _instances;
    mapping(uint256 => uint256[]) private _planetInstanceIds;

    // Strictly isolated slot counters per planet
    mapping(uint256 => uint8) public activeExtractCount;
    mapping(uint256 => uint8) public activeCommCount;

    // Per-planet build cooldown timestamp
    mapping(uint256 => uint64) public lastBuildAt;

    // Shared vein reserve: planetId => resourceId => remaining / cap / lastUpdateBlock (R-08 lazy block-delta regen)
    mapping(uint256 => mapping(uint16 => uint256)) public veinRemaining;
    mapping(uint256 => mapping(uint16 => uint256)) public veinCap;
    mapping(uint256 => mapping(uint16 => uint256)) public veinLastUpdateBlock;
    mapping(uint256 => mapping(uint16 => bool)) public veinInitialized;

    // Authorized external modules (e.g. legacy Extractor) allowed to deduct shared vein reserve
    mapping(address => bool) public authorizedVeinConsumers;

    // Cumulative settled output per operator & resource
    mapping(address => mapping(uint16 => uint256)) public settledAccountBalance;

    // S-09f Maintenance state: instanceId => paidUntil timestamp & saved pre-delinquency output
    mapping(uint256 => uint64) public maintenancePaidUntil;
    mapping(uint256 => uint256) public savedPendingOutput;
    bool public claimMaintenanceFeeEnabled = true;
    // S-22: Zero-cost or bound-built extractors strictly credit boundBalance (never tradable ERC-1155)
    mapping(uint256 => bool) public isExtractorBound;

    error InvalidFacilityType(uint8 facilityType);
    error InvalidExtractorLevel(uint8 level);
    error ExceedsPlanetMaxScale(uint256 planetId, uint8 requestedLevel, uint8 maxScale);
    error BuildCooldownActive(uint256 planetId, uint64 nextAllowedAt);
    error NoMatchingVeinOnPlanet(uint256 planetId, uint16 resourceId);
    error ExtractSlotsFull(uint256 planetId, uint8 activeCount, uint8 slotCap);
    error CommSlotsFull(uint256 planetId, uint8 activeCount, uint8 slotCap);
    error InstanceNotActive(uint256 instanceId);
    error UnauthorizedPlanetOperator(address caller, uint256 planetId);
    error OnlyPlanetOwner(address caller, uint256 planetId);
    error RefineryAlreadyBuilt(uint256 planetId);
    error OnlyPlanetOwnerCanDemolish(address caller, uint256 planetId);
    error UnauthorizedVeinConsumer(address caller);
    error InvalidCommRelayNumber(uint8 relayNumber);
    error InvalidMaintenanceDays();

    event FacilityDefRegistered(
        uint8 indexed facilityType, string code, string name, uint16 resourceId, uint256 baseRatePerHour
    );
    event PlanetVeinSet(uint256 indexed planetId, uint16 indexed resourceId, uint256 remaining);
    event ExtractorBuilt(
        uint256 indexed instanceId,
        uint256 indexed planetId,
        uint8 indexed facilityType,
        uint16 resourceId,
        uint8 level,
        uint256 ratePerHour
    );
    event ExtractorMaintained(uint256 indexed instanceId, uint256 indexed planetId, address indexed operator, uint64 ts);
    event ExtractorOutputClaimed(
        uint256 indexed instanceId,
        uint256 indexed planetId,
        address indexed recipient,
        uint16 resourceId,
        uint256 actualYield,
        uint256 veinLeft
    );
    event ExtractorDemolished(
        uint256 indexed instanceId,
        uint256 indexed planetId,
        uint8 indexed facilityType,
        address owner,
        uint256 settledYield,
        uint256 fuelBurned
    );
    event RefineryBuilt(uint256 indexed planetId, address indexed owner);
    event CommFacilityBuilt(uint256 indexed planetId, uint8 activeCommCount, uint8 commSlotCap);
    event CommFacilityDemolished(uint256 indexed planetId, uint8 activeCommCount);
    event MaintenancePaid(
        uint256 indexed instanceId,
        uint256 indexed planetId,
        address indexed payer,
        uint256 numDays,
        uint64 newPaidUntil,
        uint256 siliconBurned,
        uint256 fuelBurned
    );
    event ClaimMaintenanceFeePaid(
        uint256 indexed instanceId,
        uint256 indexed planetId,
        address indexed payer,
        uint256 siliconFee,
        uint256 fuelFee
    );

    constructor(address _planets, address _planetInfra, address _fuelToken, address _resourceTokens)
        Ownable(msg.sender)
    {
        planets = PlanetNFT(_planets);
        planetInfra = PlanetInfra(_planetInfra);
        fuelToken = FuelToken(_fuelToken);
        resourceTokens = DirectionTokens(_resourceTokens);

        _registerFacilityDef(EXT_SILICON, "EXT_SILICON", unicode"矽鐵礦場", 1, DEFAULT_BASE_RATE_PER_HOUR);
        _registerFacilityDef(EXT_CRYSTAL, "EXT_CRYSTAL", unicode"共鳴採集廠", 2, DEFAULT_BASE_RATE_PER_HOUR);
        _registerFacilityDef(EXT_SUBSPACE, "EXT_SUBSPACE", unicode"中子離心廠", 3, DEFAULT_BASE_RATE_PER_HOUR);
        _registerFacilityDef(EXT_BARYON, "EXT_BARYON", unicode"深約束探井", 5, DEFAULT_BASE_RATE_PER_HOUR);
        _registerFacilityDef(EXT_SUPERCOND, "EXT_SUPERCOND", unicode"晶簇冷卻池", RES_SUPERCOND, 5);
        facilityLevelRates[EXT_SUPERCOND][1] = 5;
        facilityLevelRates[EXT_SUPERCOND][2] = 9;
        facilityLevelRates[EXT_SUPERCOND][3] = 12;
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
    }

    function setCargoLedger(address _cargoLedger) external onlyOwner {
        cargoLedger = ICargoLedger(_cargoLedger);
    }

    function setMaintainFuelCost(uint256 cost) external onlyOwner {
        maintainFuelCost = cost;
    }

    function setBuildCooldownSeconds(uint256 cooldown) external onlyOwner {
        buildCooldownSeconds = cooldown;
    }

    function setAuthorizedVeinConsumer(address consumer, bool allowed) external onlyOwner {
        authorizedVeinConsumers[consumer] = allowed;
    }

    function setClaimMaintenanceFeeEnabled(bool enabled) external onlyOwner {
        claimMaintenanceFeeEnabled = enabled;
    }

    /// @notice S-09f: Computes claim maintenance fee: ceil(2%) Silicon Iron + ceil(0.5%) FUEL.
    function computeClaimMaintenanceFee(uint256 yieldAmount)
        public
        pure
        returns (uint256 siliconFee, uint256 fuelFee)
    {
        if (yieldAmount == 0) return (0, 0);
        siliconFee = (yieldAmount * CLAIM_FEE_SILICON_BPS + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
        uint256 fuelUnits = (yieldAmount * CLAIM_FEE_FUEL_BPS + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
        fuelFee = fuelUnits * 1e18;
    }

    /// @notice S-09f: Returns true if an active extractor is past its maintenance paidUntil (paused, NOT demolished).
    function isMaintenanceDelinquent(uint256 instanceId) public view returns (bool) {
        ExtractorInstance memory inst = _instances[instanceId];
        if (!inst.active) return false;
        uint64 paidUntil = maintenancePaidUntil[instanceId];
        return paidUntil != 0 && block.timestamp > paidUntil;
    }

    /// @notice S-09f observable view for GameLens: returns active/delinquent flags, paidUntil & daily fee rates.
    function getMaintenanceStatus(uint256 instanceId)
        external
        view
        returns (
            bool active,
            bool delinquent,
            uint64 paidUntil,
            uint256 dailySiliconCost,
            uint256 dailyFuelCost
        )
    {
        ExtractorInstance memory inst = _instances[instanceId];
        active = inst.active;
        paidUntil = maintenancePaidUntil[instanceId];
        delinquent = active && paidUntil != 0 && block.timestamp > paidUntil;
        dailySiliconCost = (MAINT_SILICON_PER_DAY * maintenanceMultiplierBps) / BPS_DENOMINATOR;
        dailyFuelCost = (MAINT_FUEL_PER_DAY * maintenanceMultiplierBps) / BPS_DENOMINATOR;
    }

    /// @notice S-09f: Pays base maintenance (5 Silicon Iron + 10 FUEL per 24h) to extend or resume production.
    ///         Delinquent facilities pause production without being demolished; paying resumes from `block.timestamp`.
    function setMaintenanceMultiplierBps(uint256 nextMultiplierBps) external onlyOwner {
        require(nextMultiplierBps >= 30_000, "S-11e: maintenance multiplier floor is 3x (30_000 bps)");
        maintenanceMultiplierBps = nextMultiplierBps;
    }

    function payMaintenance(uint256 instanceId, uint256 numDays) external {
        if (numDays == 0) revert InvalidMaintenanceDays();
        ExtractorInstance storage inst = _instances[instanceId];
        if (!inst.active) revert InstanceNotActive(instanceId);
        if (!_isOwnerOrRenter(inst.planetId, msg.sender)) {
            revert UnauthorizedPlanetOperator(msg.sender, inst.planetId);
        }

        uint256 siliconCost = numDays * ((MAINT_SILICON_PER_DAY * maintenanceMultiplierBps) / BPS_DENOMINATOR);
        uint256 fuelCost = numDays * ((MAINT_FUEL_PER_DAY * maintenanceMultiplierBps) / BPS_DENOMINATOR);
        _burnResourceBoundFirst(msg.sender, RES_SILICON, siliconCost);
        _burnFuelBoundFirst(msg.sender, fuelCost);

        uint64 nowTs = uint64(block.timestamp);
        uint64 curPaidUntil = maintenancePaidUntil[instanceId];
        // S-15d: Always snapshot accrued output and advance lastClaimAt before updating lastMaintainAt
        savedPendingOutput[instanceId] = computedPendingOutput(instanceId);
        inst.lastClaimAt = nowTs;
        inst.lastMaintainAt = nowTs;
        uint64 newPaidUntil = (curPaidUntil == 0 || nowTs > curPaidUntil)
            ? uint64(uint256(nowTs) + numDays * MAINT_PERIOD)
            : uint64(uint256(curPaidUntil) + numDays * MAINT_PERIOD);
        maintenancePaidUntil[instanceId] = newPaidUntil;

        emit MaintenancePaid(instanceId, inst.planetId, msg.sender, numDays, newPaidUntil, siliconCost, fuelCost);
    }

    function registerFacilityDef(
        uint8 facilityType,
        string calldata code,
        string calldata name,
        uint16 resourceId,
        uint256 baseRatePerHour
    ) external onlyOwner {
        _registerFacilityDef(facilityType, code, name, resourceId, baseRatePerHour);
    }

    /// @notice Explicitly registers or updates a planet's shared vein reserve (useful for multi-vein planets).
    function setPlanetVein(uint256 planetId, uint16 resourceId, uint256 reserves) external onlyOwner {
        veinRemaining[planetId][resourceId] = reserves;
        veinCap[planetId][resourceId] = reserves;
        veinLastUpdateBlock[planetId][resourceId] = block.number;
        veinInitialized[planetId][resourceId] = true;
        emit PlanetVeinSet(planetId, resourceId, reserves);
    }

    function getFacilityDef(uint8 facilityType) external view returns (FacilityDef memory) {
        FacilityDef memory def = _facilityDefs[facilityType];
        if (!def.exists) revert InvalidFacilityType(facilityType);
        return def;
    }

    function getExtractorInstance(uint256 instanceId) external view returns (ExtractorInstance memory) {
        return _instances[instanceId];
    }

    function getPlanetInstanceIds(uint256 planetId) external view returns (uint256[] memory) {
        return _planetInstanceIds[planetId];
    }

    function getPlanetSlotUsage(uint256 planetId)
        external
        view
        returns (
            uint256 berthCap,
            uint8 commUsed,
            uint8 commCap,
            uint8 extractUsed,
            uint8 extractCap
        )
    {
        uint8 lv = planetInfra.infraLevel(planetId);
        berthCap = planetInfra.berthCapForLevel(lv);
        commUsed = activeCommCount[planetId];
        commCap = planetInfra.commSlotCapForLevel(lv);
        extractUsed = activeExtractCount[planetId];
        extractCap = planetInfra.extractSlotCapForLevel(lv);
    }

    /// @notice S-03 build cost for `facilityType` at `level` (EXT_SUPERCOND Lv.1 = 100 FUEL + 35 Hex Steel + 10 Crystal).
    function getExtractorBuildCost(uint8 facilityType, uint8 level) public pure returns (ExtractorBuildCost memory) {
        if (level == 0 || level > 3) revert InvalidExtractorLevel(level);
        if (facilityType == EXT_SUPERCOND) {
            return ExtractorBuildCost({
                fuelCost: 100e18 * uint256(level),
                hexSteelCost: 35 * uint256(level),
                crystalCost: 10 * uint256(level)
            });
        }
        return ExtractorBuildCost({fuelCost: 0, hexSteelCost: 0, crystalCost: 0});
    }

    /// @notice S-03 CommRelay build cost & capabilities for target relay #1, #2, or #3.
    function getCommRelayBuildCost(uint8 targetRelayNumber) public pure returns (CommRelayBuildCost memory) {
        if (targetRelayNumber == 1) {
            return CommRelayBuildCost({
                fuelCost: 50e18,
                hexSteelCost: 20,
                supercondCost: 0,
                requiredInfraLevel: 1,
                commRadius: 100,
                dailyQuota: 1_000
            });
        }
        if (targetRelayNumber == 2) {
            return CommRelayBuildCost({
                fuelCost: 120e18,
                hexSteelCost: 40,
                supercondCost: 12,
                requiredInfraLevel: 2,
                commRadius: 500,
                dailyQuota: 5_000
            });
        }
        if (targetRelayNumber == 3) {
            return CommRelayBuildCost({
                fuelCost: 300e18,
                hexSteelCost: 80,
                supercondCost: 30,
                requiredInfraLevel: 3,
                commRadius: 1_200,
                dailyQuota: 25_000
            });
        }
        revert InvalidCommRelayNumber(targetRelayNumber);
    }

    function dutyCycleSeconds(uint8 level) public pure returns (uint64) {
        if (level == 1) return 4 hours;
        if (level == 2) return 12 hours;
        if (level == 3) return 24 hours;
        revert InvalidExtractorLevel(level);
    }

    /// @notice Pure overflow-safe block-delta vein regeneration helper (R-08):
    ///         `min(cap, stored + floor(deltaBlocks * ratePerHour * regenBps / (BLOCKS_PER_HOUR * 10_000)))`.
    function computeRegeneratedVein(
        uint256 stored,
        uint256 cap,
        uint256 deltaBlocks,
        uint256 ratePerHour,
        uint256 regenBps
    ) public pure returns (uint256) {
        if (cap == 0) return 0;
        if (stored >= cap) return cap;
        if (deltaBlocks == 0 || ratePerHour == 0 || regenBps == 0) return stored;

        uint256 needed = cap - stored;
        uint256 denom = BLOCKS_PER_HOUR * BPS_DENOMINATOR; // 18_000_000

        if (ratePerHour <= type(uint256).max / regenBps) {
            uint256 numPerBlock = ratePerHour * regenBps;
            uint256 q = deltaBlocks / denom;
            uint256 r = deltaBlocks % denom;
            if (q > 0 && numPerBlock > needed / q) {
                return cap;
            }
            uint256 part1 = q * numPerBlock;
            uint256 part2 = Math.mulDiv(r, numPerBlock, denom);
            if (part2 >= needed - part1) {
                return cap;
            }
            return stored + part1 + part2;
        } else {
            uint256 qR = ratePerHour / denom;
            uint256 rR = ratePerHour % denom;
            if (qR > 0 && regenBps > needed / qR) {
                return cap;
            }
            uint256 perBlock = qR * regenBps;
            uint256 fracPerBlock = Math.mulDiv(rR, regenBps, denom);
            if (fracPerBlock >= needed - perBlock) {
                return cap;
            }
            perBlock += fracPerBlock;
            if (perBlock > 0 && deltaBlocks > needed / perBlock) {
                return cap;
            }
            uint256 regen = perBlock * deltaBlocks;
            return regen >= needed ? cap : stored + regen;
        }
    }

    function currentVeinRegenBps() public view returns (uint256) {
        return address(gameConfig) != address(0) ? gameConfig.veinRegenBps() : DEFAULT_VEIN_REGEN_BPS;
    }

    function veinRegenReferenceRate(uint256 planetId, uint16 resourceId) public view returns (uint256) {
        uint256 baseRate = resourceId == RES_SUPERCOND
            ? 5
            : (address(gameConfig) != address(0) ? gameConfig.getConfig().extractorBaseRatePerHour : DEFAULT_BASE_RATE_PER_HOUR);
        (,,, uint8 maxScale) = planets.planetData(planetId);
        uint256 scale = maxScale == 0 ? 1 : (maxScale > MAX_EFFECTIVE_SCALE ? MAX_EFFECTIVE_SCALE : uint256(maxScale));
        return baseRate * scale;
    }

    /// @notice S-09e observable view: returns lazy-regenerated vein remaining, cap, lastUpdateBlock, regenBps & ref rate.
    function getVeinRegenStatus(uint256 planetId, uint16 resourceId)
        external
        view
        returns (
            uint256 remaining,
            uint256 cap,
            uint256 lastUpdateBlock,
            uint256 regenBps,
            uint256 refRatePerHour
        )
    {
        remaining = getVeinRemaining(planetId, resourceId);
        if (veinInitialized[planetId][resourceId]) {
            cap = veinCap[planetId][resourceId];
            lastUpdateBlock = veinLastUpdateBlock[planetId][resourceId];
        } else {
            (, uint16 pResId, uint256 totalReserves,) = planets.planetData(planetId);
            cap = pResId == resourceId ? totalReserves : 0;
            lastUpdateBlock = block.number;
        }
        regenBps = currentVeinRegenBps();
        refRatePerHour = veinRegenReferenceRate(planetId, resourceId);
    }

    error InvalidVeinDepletionCapFactor(uint256 factor);

    function setVeinDepletionCapFactor(uint256 factor) external onlyOwner {
        if (factor > 100) revert InvalidVeinDepletionCapFactor(factor);
        veinDepletionCapFactor = factor;
    }

    /// @notice S-11c: Effective vein regen bps decaying linearly with cumulative extraction until 0 (depleted).
    function effectiveVeinRegenBps(uint256 planetId, uint16 resourceId) public view returns (uint256) {
        uint256 baseBps = currentVeinRegenBps();
        uint256 cap = veinCap[planetId][resourceId];
        if (veinDepletionCapFactor == 0 || cap == 0 || baseBps == 0) return baseBps;
        uint256 depletionCap = cap * veinDepletionCapFactor;
        uint256 extracted = veinCumulativeExtracted[planetId][resourceId];
        if (extracted >= depletionCap) return 0;
        return (baseBps * (depletionCap - extracted)) / depletionCap;
    }

    function getVeinRemaining(uint256 planetId, uint16 resourceId) public view returns (uint256) {
        if (veinInitialized[planetId][resourceId]) {
            uint256 stored = veinRemaining[planetId][resourceId];
            uint256 cap = veinCap[planetId][resourceId];
            uint256 lastBlk = veinLastUpdateBlock[planetId][resourceId];
            if (cap == 0) return 0;
            if (stored >= cap || block.number <= lastBlk) return stored >= cap ? cap : stored;
            uint256 deltaBlocks = block.number - lastBlk;
            uint256 refRate = veinRegenReferenceRate(planetId, resourceId);
            if (address(gameConfig) != address(0)) {
                uint256 bpsBlocks = gameConfig.integrateVeinRegenBps(uint64(lastBlk), uint64(block.number));
                if (veinDepletionCapFactor > 0) {
                    uint256 depletionCap = cap * veinDepletionCapFactor;
                    uint256 extracted = veinCumulativeExtracted[planetId][resourceId];
                    if (extracted >= depletionCap) return stored;
                    bpsBlocks = Math.mulDiv(bpsBlocks, depletionCap - extracted, depletionCap);
                }
                uint256 regen = Math.mulDiv(bpsBlocks, refRate, BLOCKS_PER_HOUR * BPS_DENOMINATOR);
                return regen >= cap - stored ? cap : stored + regen;
            }
            return computeRegeneratedVein(
                stored, cap, deltaBlocks, refRate, effectiveVeinRegenBps(planetId, resourceId)
            );
        }
        (, uint16 pResId, uint256 totalReserves,) = planets.planetData(planetId);
        if (pResId == resourceId) {
            return totalReserves;
        }
        return 0;
    }

    /// @notice Builds a named extractor on `planetId`, stackable on the same vein up to `extractSlotCap`.
    ///         Enforces: planet owner/renter? -> owner only for construction; level <= maxScale;
    ///         build cooldown elapsed; matching vein exists; extract slot cap not exceeded.
    function buildExtractor(uint256 planetId, uint8 facilityType, uint8 level) external returns (uint256 instanceId) {
        if (planets.ownerOf(planetId) != msg.sender) revert OnlyPlanetOwner(msg.sender, planetId);

        FacilityDef memory def = _facilityDefs[facilityType];
        if (!def.exists) revert InvalidFacilityType(facilityType);
        dutyCycleSeconds(level);

        (,,, uint8 maxScale) = planets.planetData(planetId);
        if (level > maxScale) {
            revert ExceedsPlanetMaxScale(planetId, level, maxScale);
        }

        uint64 prevBuild = lastBuildAt[planetId];
        if (prevBuild != 0 && block.timestamp < uint256(prevBuild) + buildCooldownSeconds) {
            revert BuildCooldownActive(planetId, uint64(uint256(prevBuild) + buildCooldownSeconds));
        }

        if (!_ensureVein(planetId, def.resourceId)) {
            revert NoMatchingVeinOnPlanet(planetId, def.resourceId);
        }

        uint8 extractCap = planetInfra.getExtractSlotCap(planetId);
        uint8 curExtract = activeExtractCount[planetId];
        if (curExtract >= extractCap) {
            revert ExtractSlotsFull(planetId, curExtract, extractCap);
        }

        if (maxScale > MAX_EFFECTIVE_SCALE) maxScale = MAX_EFFECTIVE_SCALE;
        bool boundOutput;
        {
            ExtractorBuildCost memory cost = getExtractorBuildCost(facilityType, level);
            bool usedBound = _burnFuelBoundFirst(msg.sender, cost.fuelCost);
            if (_burnResourceBoundFirst(msg.sender, RES_HEX_STEEL, cost.hexSteelCost)) usedBound = true;
            if (_burnResourceBoundFirst(msg.sender, RES_CRYSTAL, cost.crystalCost)) usedBound = true;
            boundOutput = usedBound || (cost.fuelCost == 0 && cost.hexSteelCost == 0 && cost.crystalCost == 0);
        }

        uint256 explicitRate = facilityLevelRates[facilityType][level];
        uint256 ratePerHour;
        if (explicitRate != 0) {
            ratePerHour = explicitRate;
        } else {
            uint256 baseRate = address(gameConfig) != address(0)
                ? gameConfig.getConfig().extractorBaseRatePerHour
                : def.baseRatePerHour;
            ratePerHour = baseRate * uint256(level);
        }

        uint64 nowTs = uint64(block.timestamp);
        instanceId = nextInstanceId++;
        _instances[instanceId] = ExtractorInstance({
            instanceId: instanceId,
            planetId: planetId,
            facilityType: facilityType,
            resourceId: def.resourceId,
            level: level,
            ratePerHour: ratePerHour,
            lastMaintainAt: nowTs,
            lastClaimAt: nowTs,
            active: true
        });
        _planetInstanceIds[planetId].push(instanceId);
        isExtractorBound[instanceId] = boundOutput;
        maintenancePaidUntil[instanceId] = uint64(uint256(nowTs) + MAINT_PERIOD);
        activeExtractCount[planetId] = curExtract + 1;
        lastBuildAt[planetId] = nowTs;

        emit ExtractorBuilt(instanceId, planetId, facilityType, def.resourceId, level, ratePerHour);
    }

    /// @notice Builds a CommRelay facility (#1/#2/#3) in the strictly isolated comm slot pool `[0, 1, 2, 3]`.
    ///         Enforces Infra level & comm slot cap and burns S-03 tiered FUEL + Hex Steel + Superconducting Cluster costs.
    function buildCommFacility(uint256 planetId) external {
        if (planets.ownerOf(planetId) != msg.sender) revert OnlyPlanetOwner(msg.sender, planetId);
        uint8 commCap = planetInfra.getCommSlotCap(planetId);
        uint8 curComm = activeCommCount[planetId];
        if (curComm >= commCap) {
            revert CommSlotsFull(planetId, curComm, commCap);
        }
        uint8 nextRelay = curComm + 1;
        CommRelayBuildCost memory cost = getCommRelayBuildCost(nextRelay);
        _burnFuelBoundFirst(msg.sender, cost.fuelCost);
        _burnResourceBoundFirst(msg.sender, RES_HEX_STEEL, cost.hexSteelCost);
        _burnResourceBoundFirst(msg.sender, RES_SUPERCOND, cost.supercondCost);

        activeCommCount[planetId] = nextRelay;
        emit CommFacilityBuilt(planetId, nextRelay, commCap);
    }

    /// @notice Demolishes a comm facility (pure Burn 20 FUEL, bound-first, no refund). Never expands extract slots.
    function demolishCommFacility(uint256 planetId) external {
        if (planets.ownerOf(planetId) != msg.sender) revert OnlyPlanetOwnerCanDemolish(msg.sender, planetId);
        uint8 curComm = activeCommCount[planetId];
        if (curComm == 0) revert CommSlotsFull(planetId, 0, 0);
        _burnFuelBoundFirst(msg.sender, DEMOLISH_FUEL_COST);
        activeCommCount[planetId] = curComm - 1;
        emit CommFacilityDemolished(planetId, curComm - 1);
    }

    /// @notice ERC-4907 renter OR planet owner can maintain an active extractor to reset duty cycle.
    ///         If `maintainFuelCost > 0`, burns FUEL bound-first.
    function maintainExtractor(uint256 instanceId) external {
        ExtractorInstance storage inst = _instances[instanceId];
        if (!inst.active) revert InstanceNotActive(instanceId);
        if (!_isOwnerOrRenter(inst.planetId, msg.sender)) {
            revert UnauthorizedPlanetOperator(msg.sender, inst.planetId);
        }
        if (maintainFuelCost > 0) {
            _burnFuelBoundFirst(msg.sender, maintainFuelCost);
        }
        // S-15d: Force settle/snapshot accrued output and advance lastClaimAt before updating lastMaintainAt
        uint64 nowTs = uint64(block.timestamp);
        savedPendingOutput[instanceId] = computedPendingOutput(instanceId);
        inst.lastClaimAt = nowTs;
        inst.lastMaintainAt = nowTs;
        emit ExtractorMaintained(instanceId, inst.planetId, msg.sender, nowTs);
    }

    /// @notice Raw computed yield for `instanceId` before shared vein cap.
    function computedPendingOutput(uint256 instanceId) public view returns (uint256) {
        ExtractorInstance memory inst = _instances[instanceId];
        if (!inst.active) return 0;
        uint64 dutyCap = inst.lastMaintainAt + dutyCycleSeconds(inst.level);
        uint64 maintCap = maintenancePaidUntil[instanceId];
        uint64 capTs = (maintCap != 0 && maintCap < dutyCap) ? maintCap : dutyCap;
        uint64 effectiveEnd = block.timestamp < capTs ? uint64(block.timestamp) : capTs;
        uint256 live = 0;
        if (effectiveEnd > inst.lastClaimAt) {
            uint256 elapsed = uint256(effectiveEnd - inst.lastClaimAt);
            live = (elapsed * inst.ratePerHour) / 1 hours;
        }
        return savedPendingOutput[instanceId] + live;
    }

    /// @notice Effective claimable yield capped by shared `veinRemaining[planetId][resourceId]`.
    function pendingOutput(uint256 instanceId) public view returns (uint256) {
        ExtractorInstance memory inst = _instances[instanceId];
        if (!inst.active) return 0;
        uint256 computed = computedPendingOutput(instanceId);
        uint256 rem = getVeinRemaining(inst.planetId, inst.resourceId);
        return computed <= rem ? computed : rem;
    }

    /// @notice Claims accrued output for `instanceId`, strictly capped by shared `veinRemaining`.
    function claimExtractorOutput(uint256 instanceId) external returns (uint256 actualYield) {
        ExtractorInstance storage inst = _instances[instanceId];
        if (!inst.active) revert InstanceNotActive(instanceId);
        if (!_isOwnerOrRenter(inst.planetId, msg.sender)) {
            revert UnauthorizedPlanetOperator(msg.sender, inst.planetId);
        }
        actualYield = _settleInstance(inst, msg.sender, true);
    }

    /// @notice Demolishes an active extractor:
    ///         1. Planet owner ONLY (ERC-4907 renter reverts `OnlyPlanetOwnerCanDemolish`).
    ///         2. Settles unclaimed yield against shared `veinRemaining` first.
    ///         3. Burns 20 FUEL with zero material refund.
    ///         4. Frees 1 extract slot (never affects comm slots).
    function demolishExtractor(uint256 instanceId) external returns (uint256 settledYield) {
        ExtractorInstance storage inst = _instances[instanceId];
        if (!inst.active) revert InstanceNotActive(instanceId);
        if (planets.ownerOf(inst.planetId) != msg.sender) {
            revert OnlyPlanetOwnerCanDemolish(msg.sender, inst.planetId);
        }

        settledYield = _settleInstance(inst, msg.sender, true);
        _burnFuelBoundFirst(msg.sender, DEMOLISH_FUEL_COST);

        inst.active = false;
        activeExtractCount[inst.planetId] -= 1;

        emit ExtractorDemolished(
            instanceId, inst.planetId, inst.facilityType, msg.sender, settledYield, DEMOLISH_FUEL_COST
        );
    }

    /// @notice Shared vein reserve deduction hook for legacy `Extractor` or authorized mining modules.
    ///         Guarantees `actualYield = min(computedYield, veinRemaining[planetId][resourceId])`.
    function consumeVeinReserve(uint256 planetId, uint16 resourceId, uint256 computedYield)
        external
        returns (uint256 actualYield)
    {
        if (!authorizedVeinConsumers[msg.sender] && msg.sender != owner()) {
            revert UnauthorizedVeinConsumer(msg.sender);
        }
        if (computedYield == 0) return 0;
        if (!_ensureVein(planetId, resourceId)) return 0;

        uint256 rem = _syncVein(planetId, resourceId);
        actualYield = computedYield <= rem ? computedYield : rem;
        if (actualYield > 0) {
            veinRemaining[planetId][resourceId] = rem - actualYield;
            veinCumulativeExtracted[planetId][resourceId] += actualYield;
        }
    }

    function _settleInstance(ExtractorInstance storage inst, address recipient, bool chargeClaimFee) internal returns (uint256 actualYield) {
        uint256 computed = computedPendingOutput(inst.instanceId);
        savedPendingOutput[inst.instanceId] = 0;
        inst.lastClaimAt = uint64(block.timestamp);

        _ensureVein(inst.planetId, inst.resourceId);
        uint256 rem = _syncVein(inst.planetId, inst.resourceId);
        actualYield = computed <= rem ? computed : rem;

        if (actualYield > 0) {
            if (chargeClaimFee && claimMaintenanceFeeEnabled) {
                (uint256 silFee, uint256 fuelFee) = computeClaimMaintenanceFee(actualYield);
                _burnResourceBoundFirst(recipient, RES_SILICON, silFee);
                _burnFuelBoundFirst(recipient, fuelFee);
                emit ClaimMaintenanceFeePaid(inst.instanceId, inst.planetId, recipient, silFee, fuelFee);
            }
            veinRemaining[inst.planetId][inst.resourceId] = rem - actualYield;
        veinCumulativeExtracted[inst.planetId][inst.resourceId] += actualYield;
            settledAccountBalance[recipient][inst.resourceId] += actualYield;
            if ((isExtractorBound[inst.instanceId] || planets.isBoundPlanet(inst.planetId)) && address(cargoLedger) != address(0)) {
                cargoLedger.creditBound(recipient, inst.resourceId, actualYield);
            } else if (address(resourceTokens) != address(0)) {
                resourceTokens.mint(recipient, uint256(inst.resourceId), actualYield);
            }
        }

        emit ExtractorOutputClaimed(
            inst.instanceId,
            inst.planetId,
            recipient,
            inst.resourceId,
            actualYield,
            veinRemaining[inst.planetId][inst.resourceId]
        );
    }

    function _syncVein(uint256 planetId, uint16 resourceId) internal returns (uint256 live) {
        live = getVeinRemaining(planetId, resourceId);
        veinRemaining[planetId][resourceId] = live;
        veinLastUpdateBlock[planetId][resourceId] = block.number;
    }

    function _ensureVein(uint256 planetId, uint16 resourceId) internal returns (bool) {
        if (veinInitialized[planetId][resourceId]) {
            return true;
        }
        (, uint16 pResId, uint256 totalReserves,) = planets.planetData(planetId);
        if (pResId == resourceId && totalReserves > 0) {
            veinRemaining[planetId][resourceId] = totalReserves;
            veinCap[planetId][resourceId] = totalReserves;
            veinLastUpdateBlock[planetId][resourceId] = block.number;
            veinInitialized[planetId][resourceId] = true;
            emit PlanetVeinSet(planetId, resourceId, totalReserves);
            return true;
        }
        return false;
    }

    function _burnFuelBoundFirst(address user, uint256 amount) internal returns (bool usedBound) {
        if (amount == 0) return false;
        if (address(cargoLedger) != address(0)) {
            (uint256 b,) = cargoLedger.consumeAssetBoundFirst(user, 0, amount);
            return b > 0;
        } else {
            fuelToken.burnFrom(user, amount);
            return false;
        }
    }

    function _burnResourceBoundFirst(address user, uint16 resourceId, uint256 amount) internal returns (bool usedBound) {
        if (amount == 0) return false;
        if (address(cargoLedger) != address(0)) {
            (uint256 b,) = cargoLedger.consumeAssetBoundFirst(user, resourceId, amount);
            return b > 0;
        } else {
            resourceTokens.burn(user, uint256(resourceId), amount);
            return false;
        }
    }

    /// @notice S-12b: Builds a planet-bound Refinery (requires planet ownership; survives deed transfer & vein depletion).
    function buildRefinery(uint256 planetId) external {
        if (planets.ownerOf(planetId) != msg.sender) revert OnlyPlanetOwner(msg.sender, planetId);
        if (hasRefinery[planetId]) revert RefineryAlreadyBuilt(planetId);
        hasRefinery[planetId] = true;
        emit RefineryBuilt(planetId, msg.sender);
    }

    /// @notice S-12b: Returns live industrial hub status — industrial facilities remain operational even after vein depletion
    ///         and dynamically follow current PlanetNFT ownership after deed/planet transfers.
    function getIndustrialHubStatus(uint256 planetId, uint16 resourceId)
        external
        view
        returns (
            address currentOwner,
            bool refineryActive,
            bool centrifugeActive,
            bool veinDepleted,
            bool hubOperational
        )
    {
        currentOwner = planets.ownerOf(planetId);
        refineryActive = hasRefinery[planetId];
        centrifugeActive = hasCentrifuge[planetId];
        veinDepleted = getVeinRemaining(planetId, resourceId) == 0 && effectiveVeinRegenBps(planetId, resourceId) == 0;
        hubOperational = refineryActive || centrifugeActive;
    }

    function _isOwnerOrRenter(uint256 planetId, address caller) internal view returns (bool) {
        return planets.ownerOf(planetId) == caller || planets.userOf(planetId) == caller;
    }

    function _registerFacilityDef(
        uint8 facilityType,
        string memory code,
        string memory name,
        uint16 resourceId,
        uint256 baseRatePerHour
    ) internal {
        if (facilityType == 0) revert InvalidFacilityType(facilityType);
        _facilityDefs[facilityType] = FacilityDef({
            facilityType: facilityType,
            code: code,
            name: name,
            resourceId: resourceId,
            baseRatePerHour: baseRatePerHour,
            exists: true
        });
        emit FacilityDefRegistered(facilityType, code, name, resourceId, baseRatePerHour);
    }
}
