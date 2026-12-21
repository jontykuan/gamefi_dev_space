// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {CargoLedger} from "./CargoLedger.sol";
import {FuelToken} from "./FuelToken.sol";
import {DirectionTokens} from "./DirectionTokens.sol";
import {PlanetInfra} from "../world/PlanetInfra.sol";
import {FacilityRegistry} from "../world/FacilityRegistry.sol";

/// @title RecipeEngine
/// @notice Queue-free instantaneous (`time = 0`) crafting engine for REC-01..08 (R-05, PRD v5.8).
///         - Enforces physical docking (`requiresDocked`) before refining.
///         - Bound inheritance: all inputs are consumed bound-first via `CargoLedger.consumeAssetBoundFirst`;
///           if ANY input consumes a non-zero bound amount, the crafted output inherits bound status
///           (`CargoLedger.creditBound`), preventing bound-asset laundering.
///         - REC-01..07 are available at the main planet (ID 1) and any docked planet;
///           REC-08 (Radar Module, consuming Superconducting Cluster ID 7 + Baryon Core ID 5) requires an
///           outer planet (`planetId != mainPlanetId`) with `Infra >= Lv.2`.
///         - Crafting directly into `fleetCargo` atomically enforces hull weight capacity and 16-slot limit.
interface IFleetStateCraftGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
}

contract RecipeEngine is Ownable {
    uint16 public constant REC_AXIS_X = 1;
    uint16 public constant REC_AXIS_Y = 2;
    uint16 public constant REC_AXIS_Z = 3;
    uint16 public constant REC_ESSENCE_TO_FUEL = 4;
    uint16 public constant REC_HEX_STEEL = 5;
    uint16 public constant REC_AETHERIUM_CRYSTAL = 6;
    uint16 public constant REC_TOW_MODULE = 7;
    uint16 public constant REC_RADAR_MODULE = 8;

    uint16 public constant ASSET_FUEL = 0;
    uint16 public constant RES_SILICON = 1;
    uint16 public constant RES_CRYSTAL = 2;
    uint16 public constant RES_ESSENCE = 3;
    uint16 public constant RES_HEX_STEEL = 4;
    uint16 public constant RES_BARYON = 5;
    uint16 public constant RES_AETHERIUM = 6;
    uint16 public constant RES_SUPERCOND = 7;
    uint16 public constant AXIS_X = 10_001;
    uint16 public constant AXIS_Y = 10_002;
    uint16 public constant AXIS_Z = 10_003;
    uint16 public constant ITEM_TOW_MODULE = 20_001;
    uint16 public constant ITEM_RADAR_MODULE = 20_002;

    struct Recipe {
        uint16 recipeId;
        string code;
        uint16[] inputAssetIds;
        uint256[] inputAmounts;
        uint16 outputAssetId;
        uint256 outputAmount;
        bool requiresDocked;
        bool outerPlanetOnly;
        uint8 minInfraLevel;
        bool exists;
    }

    IFleetState public immutable fleetState;
    CargoLedger public immutable cargoLedger;
    FuelToken public immutable fuelToken;
    DirectionTokens public immutable resourceTokens;
    PlanetInfra public immutable planetInfra;

    uint256 public mainPlanetId = 1;
    /// @notice S-09b: unified output per Resonance Crystal for REC-01..03 (default 100 axis units).
    uint256 public axisRefineOutputPerCrystal = 100;
    /// @notice S-09b: FacilityRegistry used to verify EXT_SUBSPACE (中子離心廠, type 3) for REC-04.
    FacilityRegistry public facilityRegistry;
    uint8 public constant EXT_SUBSPACE = 3;
    uint256 public constant REC04_SILICON_FEE_NUM = 15;
    uint256 public constant REC04_SILICON_FEE_DEN = 100;

    mapping(uint16 => Recipe) private _recipes;
    uint16[] private _recipeIds;

    error InvalidRecipeId(uint16 recipeId);
    error RecipeNotRegistered(uint16 recipeId);
    error EmptyRecipeInputs();
    error InvalidRecipeOutput();
    error InputLengthMismatch();
    error ZeroBatchCount();
    error UnauthorizedFleetOwner(uint256 fleetId);
    error FleetMustBeDocked(uint256 fleetId);
    error RecipeForbiddenOnMainPlanet(uint16 recipeId, uint256 planetId);
    error InsufficientInfraForRecipe(uint16 recipeId, uint256 planetId, uint8 currentLevel, uint8 requiredLevel);
    error CentrifugeFacilityRequired(uint256 planetId);
    error InvalidAxisRefineRate();

    event RecipeRegistered(uint16 indexed recipeId, string code, uint16 outputAssetId, uint256 outputAmount);
    event AxisRefineOutputRateUpdated(uint256 newOutputPerCrystal);
    event FacilityRegistryUpdated(address indexed facilityRegistry);
    event RecipeCrafted(
        uint16 indexed recipeId,
        uint256 indexed fleetId,
        address indexed crafter,
        uint256 planetId,
        uint256 batches,
        uint16 outputAssetId,
        uint256 outputAmount,
        bool outputBound
    );

    constructor(
        address _fleetState,
        address _cargoLedger,
        address _fuelToken,
        address _resourceTokens,
        address _planetInfra
    ) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        cargoLedger = CargoLedger(_cargoLedger);
        fuelToken = FuelToken(_fuelToken);
        resourceTokens = DirectionTokens(_resourceTokens);
        planetInfra = PlanetInfra(_planetInfra);

        _initDefaultRecipes();
    }

    function setMainPlanetId(uint256 _mainPlanetId) external onlyOwner {
        require(_mainPlanetId == 1, "invalid mainPlanetId");
        mainPlanetId = _mainPlanetId;
    }

    function setFacilityRegistry(address _facilityRegistry) external onlyOwner {
        facilityRegistry = FacilityRegistry(_facilityRegistry);
        emit FacilityRegistryUpdated(_facilityRegistry);
    }

    /// @notice S-09b: Updates REC-01..03 axis output per Resonance Crystal uniformly.
    function setAxisRefineOutputPerCrystal(uint256 newOutputPerCrystal) external onlyOwner {
        if (newOutputPerCrystal == 0) revert InvalidAxisRefineRate();
        axisRefineOutputPerCrystal = newOutputPerCrystal;
        _recipes[REC_AXIS_X].outputAmount = newOutputPerCrystal;
        _recipes[REC_AXIS_Y].outputAmount = newOutputPerCrystal;
        _recipes[REC_AXIS_Z].outputAmount = newOutputPerCrystal;
        emit AxisRefineOutputRateUpdated(newOutputPerCrystal);
    }

    /// @notice S-09b: Returns true if `planetId` has at least one active EXT_SUBSPACE (中子離心廠).
    function hasActiveCentrifuge(uint256 planetId) public view returns (bool) {
        if (address(facilityRegistry) == address(0)) return true;
        uint256[] memory ids = facilityRegistry.getPlanetInstanceIds(planetId);
        for (uint256 i = 0; i < ids.length; ++i) {
            FacilityRegistry.ExtractorInstance memory inst = facilityRegistry.getExtractorInstance(ids[i]);
            if (inst.active && inst.facilityType == EXT_SUBSPACE) {
                return true;
            }
        }
        return false;
    }

    /// @notice S-09b: Computes extra Silicon Iron fee for REC-04: ceil(amount * 15 / 100).
    function computeRec04SiliconFee(uint256 batches) public pure returns (uint256) {
        if (batches == 0) return 0;
        return (batches * REC04_SILICON_FEE_NUM + (REC04_SILICON_FEE_DEN - 1)) / REC04_SILICON_FEE_DEN;
    }

    function registerRecipe(
        uint16 recipeId,
        string calldata code,
        uint16[] calldata inputAssetIds,
        uint256[] calldata inputAmounts,
        uint16 outputAssetId,
        uint256 outputAmount,
        bool requiresDocked,
        bool outerPlanetOnly,
        uint8 minInfraLevel
    ) external onlyOwner {
        _registerRecipe(
            recipeId,
            code,
            inputAssetIds,
            inputAmounts,
            outputAssetId,
            outputAmount,
            requiresDocked,
            outerPlanetOnly,
            minInfraLevel
        );
    }

    function getRecipe(uint16 recipeId) external view returns (Recipe memory) {
        Recipe memory r = _recipes[recipeId];
        if (!r.exists) revert RecipeNotRegistered(recipeId);
        return r;
    }

    function getRegisteredRecipeIds() external view returns (uint16[] memory) {
        return _recipeIds;
    }

    /// @notice Instantaneously (`time = 0`) crafts `batches` of `recipeId` for `fleetId`.
    ///         - If any input consumes bound balance, output inherits bound status (`CargoLedger.creditBound`).
    ///         - Otherwise, if `toFleetCargo` is true (and output is non-FUEL), credits `fleetCargo[fleetId]`
    ///           (atomically enforcing cargo weight cap and 16-slot limit); else mints to caller wallet.
    function craft(uint16 recipeId, uint256 fleetId, uint256 batches, bool toFleetCargo)
        external
        returns (uint256 totalOutput, bool outputBound)
    {
        if (batches == 0) revert ZeroBatchCount();
        Recipe storage r = _recipes[recipeId];
        if (!r.exists) revert RecipeNotRegistered(recipeId);

        IFleetStateCraftGuard(address(fleetState)).requireActiveAndNotLocked(fleetId);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);

        uint256 planetId = info.dockedPlanetId;
        if (r.requiresDocked && planetId == 0) {
            revert FleetMustBeDocked(fleetId);
        }
        if (r.outerPlanetOnly && planetId == mainPlanetId) {
            revert RecipeForbiddenOnMainPlanet(recipeId, planetId);
        }
        if (r.minInfraLevel > 0) {
            uint8 curLv = planetInfra.infraLevel(planetId);
            if (curLv < r.minInfraLevel) {
                revert InsufficientInfraForRecipe(recipeId, planetId, curLv, r.minInfraLevel);
            }
        }

        // S-09b: REC-04 requires an active Neutron Centrifuge (EXT_SUBSPACE) on the docked planet
        if (recipeId == REC_ESSENCE_TO_FUEL && !hasActiveCentrifuge(planetId)) {
            revert CentrifugeFacilityRequired(planetId);
        }

        // S-20: boolean bound contamination — if ANY input consumes bound balance, entire output is bound.
        bool anyBound = false;
        uint256 len = r.inputAssetIds.length;
        for (uint256 i = 0; i < len; ++i) {
            uint256 reqAmt = r.inputAmounts[i] * batches;
            (uint256 usedBound,) = cargoLedger.consumeAssetBoundFirst(msg.sender, r.inputAssetIds[i], reqAmt);
            if (usedBound > 0) anyBound = true;
        }

        // S-09b: REC-04 additionally burns ceil(batches * 15 / 100) Silicon Iron.
        if (recipeId == REC_ESSENCE_TO_FUEL) {
            uint256 extraSilicon = computeRec04SiliconFee(batches);
            if (extraSilicon > 0) {
                (uint256 usedExtraBound,) = cargoLedger.consumeAssetBoundFirst(msg.sender, RES_SILICON, extraSilicon);
                if (usedExtraBound > 0) anyBound = true;
            }
        }

        outputBound = anyBound;
        totalOutput = r.outputAmount * batches;
        if (outputBound) {
            cargoLedger.creditBound(msg.sender, r.outputAssetId, totalOutput);
        } else if (toFleetCargo && r.outputAssetId != ASSET_FUEL) {
            cargoLedger.creditFleetCargo(fleetId, r.outputAssetId, totalOutput);
        } else if (r.outputAssetId == ASSET_FUEL) {
            fuelToken.mint(msg.sender, totalOutput);
        } else {
            resourceTokens.mint(msg.sender, uint256(r.outputAssetId), totalOutput);
        }

        fleetState.touchAction(fleetId);
        emit RecipeCrafted(recipeId, fleetId, msg.sender, planetId, batches, r.outputAssetId, totalOutput, outputBound);
    }

    function _initDefaultRecipes() internal {
        // S-09b REC-01..03: Axis tokens X/Y/Z (1 Resonance Crystal -> axisRefineOutputPerCrystal axis units, NO FUEL)
        uint16[] memory axisIn = new uint16[](1);
        uint256[] memory axisAmt = new uint256[](1);
        axisIn[0] = RES_CRYSTAL;
        axisAmt[0] = 1;
        _registerRecipe(REC_AXIS_X, "REC-01", axisIn, axisAmt, AXIS_X, axisRefineOutputPerCrystal, true, false, 0);
        _registerRecipe(REC_AXIS_Y, "REC-02", axisIn, axisAmt, AXIS_Y, axisRefineOutputPerCrystal, true, false, 0);
        _registerRecipe(REC_AXIS_Z, "REC-03", axisIn, axisAmt, AXIS_Z, axisRefineOutputPerCrystal, true, false, 0);

        // REC-04: Subspace Essence -> FUEL (1 Essence -> 10 FUEL; S-08 keeps REC-04 at 10 FUEL, only extraction rate is reduced 10x)
        uint16[] memory fuelIn = new uint16[](1);
        uint256[] memory fuelAmt = new uint256[](1);
        fuelIn[0] = RES_ESSENCE;
        fuelAmt[0] = 1;
        _registerRecipe(REC_ESSENCE_TO_FUEL, "REC-04", fuelIn, fuelAmt, ASSET_FUEL, 10e18, true, false, 0);

        // REC-05: Hex Steel (3 Silicon + 1 Crystal + 2 FUEL -> 1 Hex Steel)
        uint16[] memory hexIn = new uint16[](3);
        uint256[] memory hexAmt = new uint256[](3);
        hexIn[0] = RES_SILICON;
        hexAmt[0] = 3;
        hexIn[1] = RES_CRYSTAL;
        hexAmt[1] = 1;
        hexIn[2] = ASSET_FUEL;
        hexAmt[2] = 2e18;
        _registerRecipe(REC_HEX_STEEL, "REC-05", hexIn, hexAmt, RES_HEX_STEEL, 1, true, false, 0);

        // REC-06: Aetherium Crystal (4 Crystal + 4 Subspace Essence + 4 FUEL -> 1 ID 6)
        uint16[] memory aethIn = new uint16[](3);
        uint256[] memory aethAmt = new uint256[](3);
        aethIn[0] = RES_CRYSTAL;
        aethAmt[0] = 4;
        aethIn[1] = RES_ESSENCE;
        aethAmt[1] = 4;
        aethIn[2] = ASSET_FUEL;
        aethAmt[2] = 4e18;
        _registerRecipe(REC_AETHERIUM_CRYSTAL, "REC-06", aethIn, aethAmt, RES_AETHERIUM, 1, true, false, 0);

        // REC-07: Tow Module (15 Hex Steel + 10 Crystal + 30 FUEL -> 1 Tow Module)
        uint16[] memory towIn = new uint16[](3);
        uint256[] memory towAmt = new uint256[](3);
        towIn[0] = RES_HEX_STEEL;
        towAmt[0] = 15;
        towIn[1] = RES_CRYSTAL;
        towAmt[1] = 10;
        towIn[2] = ASSET_FUEL;
        towAmt[2] = 30e18;
        _registerRecipe(REC_TOW_MODULE, "REC-07", towIn, towAmt, ITEM_TOW_MODULE, 1, true, false, 0);

        // REC-08: Radar Module (20 Hex Steel + 10 Superconducting Cluster + 5 Baryon Core + 50 FUEL -> 1 Radar Module)
        // Strictly outer-planet only & Infra >= Lv.2
        uint16[] memory radIn = new uint16[](4);
        uint256[] memory radAmt = new uint256[](4);
        radIn[0] = RES_HEX_STEEL;
        radAmt[0] = 20;
        radIn[1] = RES_SUPERCOND;
        radAmt[1] = 10;
        radIn[2] = RES_BARYON;
        radAmt[2] = 5;
        radIn[3] = ASSET_FUEL;
        radAmt[3] = 50e18;
        _registerRecipe(REC_RADAR_MODULE, "REC-08", radIn, radAmt, ITEM_RADAR_MODULE, 1, true, true, 2);
    }

    function _registerRecipe(
        uint16 recipeId,
        string memory code,
        uint16[] memory inputAssetIds,
        uint256[] memory inputAmounts,
        uint16 outputAssetId,
        uint256 outputAmount,
        bool requiresDocked,
        bool outerPlanetOnly,
        uint8 minInfraLevel
    ) internal {
        if (recipeId == 0) revert InvalidRecipeId(recipeId);
        if (inputAssetIds.length == 0) revert EmptyRecipeInputs();
        if (inputAssetIds.length != inputAmounts.length) revert InputLengthMismatch();
        for (uint256 i = 0; i < inputAmounts.length; ++i) {
            if (inputAmounts[i] == 0) revert EmptyRecipeInputs();
        }
        if (outputAmount == 0) revert InvalidRecipeOutput();

        if (!_recipes[recipeId].exists) {
            _recipeIds.push(recipeId);
        }
        _recipes[recipeId] = Recipe({
            recipeId: recipeId,
            code: code,
            inputAssetIds: inputAssetIds,
            inputAmounts: inputAmounts,
            outputAssetId: outputAssetId,
            outputAmount: outputAmount,
            requiresDocked: requiresDocked,
            outerPlanetOnly: outerPlanetOnly,
            minInfraLevel: minInfraLevel,
            exists: true
        });
        emit RecipeRegistered(recipeId, code, outputAssetId, outputAmount);
    }
}
