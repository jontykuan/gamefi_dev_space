// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {FleetStateMachine} from "./FleetStateMachine.sol";
import {FuelToken} from "./FuelToken.sol";
import {ShipHullRegistry} from "./ShipHullRegistry.sol";
import {CargoLedger} from "./CargoLedger.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {GameConfig} from "./GameConfig.sol";

/// @title PioneerShipNFT
/// @notice Onboarding Pioneer Ship ("開拓者號") Soulbound NFT & starter resource grant.
///         - Each address can claim the starter FUEL pack once (tied to onboarding Step 1).
///         - Each address can mint exactly one Pioneer Ship NFT (Step 2), consuming starter FUEL
///           and creating their first fleet (owner = msg.sender).
///         - Soulbound (non-transferable): prevents sybil farming and consolidation of subsidized starter ships.
///         - Economic constants below are proposed defaults pending owner finalization.
contract PioneerShipNFT is ERC721, Ownable {
    /// @notice Proposed starter grant (pending owner confirmation):
    ///         20 FUEL (Pioneer mint) + 55 FUEL (first exploreChunk) + 25 FUEL (SignalLost recovery / ping buffer).
    uint256 public constant STARTER_FUEL_GRANT = 100e18;
    uint256 public constant STARTER_AXIS_GRANT = 10e18;

    /// @notice Proposed Pioneer Ship mint cost (pending owner confirmation).
    uint256 public constant PIONEER_MINT_COST = 20e18;
    uint16 public constant PIONEER_HULL_MODEL_ID = 0;

    FleetStateMachine public immutable fleetState;
    FuelToken public immutable fuel;
    ShipHullRegistry public shipHullRegistry;
    CargoLedger public cargoLedger;
    GameConfig public gameConfig;
    address public mainPlanetPool;

    // S-10b: Starter pack price-index switch (default ON), anchored to 20 FUEL mint cost, clamped [50, 300] FUEL
    bool public starterPriceIndexEnabled = true;
    uint256 public currentAnchorMintCost = PIONEER_MINT_COST;
    uint256 public starterGrantMin = 50e18;
    uint256 public starterGrantMax = 300e18;

    uint256 public nextTokenId = 1;
    mapping(address => bool) public starterClaimed;
    mapping(address => uint256) public pioneerTokenOf;
    mapping(address => uint256) public pioneerFleetOf;

    error StarterPackAlreadyClaimed(address player);
    error StarterPackNotClaimed(address player);
    error PioneerAlreadyMinted(address player, uint256 existingTokenId);
    error PioneerNonTransferable();
    error InvalidSpawnCoord(uint32 sectorId, bytes32 coordHash);
    error FirstSeenHookFailed();

    uint32 public spawnSectorId;
    bytes32 public spawnCoordHash;

    event SpawnLocationUpdated(uint32 sectorId, bytes32 coordHash);
    error InvalidStarterGrantBounds(uint256 minGrant, uint256 maxGrant);
    error UnauthorizedOnboardingReset(address caller);
    error ActiveFleetsStillExist(address player, uint256 activeCount);

    event ShipHullRegistryUpdated(address indexed shipHullRegistry);
    event StarterPackClaimed(address indexed player, uint256 fuelAmount);
    event StarterPriceIndexUpdated(bool enabled, uint256 anchorMintCost, uint256 minGrant, uint256 maxGrant);
    event OnboardingResetAfterAbandon(address indexed player, uint256 burnedTokenId, uint256 boundFuelTopUp);
    event PioneerShipMinted(
        address indexed player,
        uint256 indexed tokenId,
        uint256 indexed fleetId,
        uint32 sectorId,
        bytes32 coordHash
    );

    constructor(address _fleetState, address _fuel) ERC721("Aether Pioneer Ship", "PIONEER") Ownable(msg.sender) {
        fleetState = FleetStateMachine(_fleetState);
        fuel = FuelToken(_fuel);
    }

    function setShipHullRegistry(address _shipHullRegistry) external onlyOwner {
        shipHullRegistry = ShipHullRegistry(_shipHullRegistry);
        emit ShipHullRegistryUpdated(_shipHullRegistry);
    }

    function setCargoLedger(address _cargoLedger) external onlyOwner {
        cargoLedger = CargoLedger(_cargoLedger);
    }

    function setMainPlanetPool(address _mainPlanetPool) external onlyOwner {
        mainPlanetPool = _mainPlanetPool;
    }

    function setGameConfig(address _gameConfig) external onlyOwner {
        gameConfig = GameConfig(_gameConfig);
    }

    function setStarterPriceIndexEnabled(bool enabled) external onlyOwner {
        starterPriceIndexEnabled = enabled;
        emit StarterPriceIndexUpdated(enabled, currentAnchorMintCost, starterGrantMin, starterGrantMax);
    }

    function setCurrentAnchorMintCost(uint256 nextMintCost) external onlyOwner {
        currentAnchorMintCost = nextMintCost;
        emit StarterPriceIndexUpdated(starterPriceIndexEnabled, nextMintCost, starterGrantMin, starterGrantMax);
    }

    function setStarterGrantBounds(uint256 minGrant, uint256 maxGrant) external onlyOwner {
        if (minGrant > maxGrant) revert InvalidStarterGrantBounds(minGrant, maxGrant);
        starterGrantMin = minGrant;
        starterGrantMax = maxGrant;
        emit StarterPriceIndexUpdated(starterPriceIndexEnabled, currentAnchorMintCost, minGrant, maxGrant);
    }

    /// @notice Effective Pioneer mint cost used for price-index anchoring (default 20 FUEL).
    function effectivePioneerMintCost() public view returns (uint256) {
        if (address(gameConfig) != address(0)) {
            return gameConfig.getConfig().pioneerMintCost;
        }
        return currentAnchorMintCost;
    }

    /// @notice Price index in bps relative to the 20 FUEL base anchor (10_000 = 1.0x).
    function currentPriceIndexBps() public view returns (uint256) {
        return Math.mulDiv(effectivePioneerMintCost(), 10_000, PIONEER_MINT_COST);
    }

    /// @notice S-10b: Returns starter FUEL grant.
    ///         When `starterPriceIndexEnabled` is true: clamp(100 FUEL * (mintCost / 20 FUEL), 50 FUEL, 300 FUEL).
    ///         When disabled: fixed 100 FUEL (`STARTER_FUEL_GRANT`).
    function currentStarterFuelGrant() public view returns (uint256) {
        if (!starterPriceIndexEnabled) {
            return STARTER_FUEL_GRANT;
        }
        uint256 raw = Math.mulDiv(STARTER_FUEL_GRANT, effectivePioneerMintCost(), PIONEER_MINT_COST);
        if (raw < starterGrantMin) return starterGrantMin;
        if (raw > starterGrantMax) return starterGrantMax;
        return raw;
    }

    /// @notice S-23: Locks on-chain spawn location (Silent Harbor) so players cannot self-fill target coords at mint.
    function setSpawnLocation(uint32 _sectorId, bytes32 _coordHash) external onlyOwner {
        if (_sectorId == 0 || _coordHash == bytes32(0)) revert InvalidSpawnCoord(_sectorId, _coordHash);
        spawnSectorId = _sectorId;
        spawnCoordHash = _coordHash;
        emit SpawnLocationUpdated(_sectorId, _coordHash);
    }

    /// @notice Tutorial Step 1: claim one-time starter FUEL pack per address.
    function claimStarterPack() external {
        if (starterClaimed[msg.sender]) revert StarterPackAlreadyClaimed(msg.sender);
        starterClaimed[msg.sender] = true;
        uint256 grant = currentStarterFuelGrant();
        if (address(cargoLedger) != address(0)) {
            cargoLedger.creditBound(msg.sender, 0, grant);
            cargoLedger.creditBound(msg.sender, 10_001, STARTER_AXIS_GRANT);
            cargoLedger.creditBound(msg.sender, 10_002, STARTER_AXIS_GRANT);
            cargoLedger.creditBound(msg.sender, 10_003, STARTER_AXIS_GRANT);
        } else {
            fuel.mint(msg.sender, grant);
        }
        emit StarterPackClaimed(msg.sender, grant);
    }

    /// @notice Tutorial Step 2: burn starter FUEL to mint one lifetime Pioneer Ship NFT and create the first fleet.
    function mintPioneerShip(uint32 sectorId, bytes32 coordHash)
        external
        returns (uint256 tokenId, uint256 fleetId)
    {
        if (!starterClaimed[msg.sender]) revert StarterPackNotClaimed(msg.sender);
        uint256 existing = pioneerTokenOf[msg.sender];
        if (existing != 0) revert PioneerAlreadyMinted(msg.sender, existing);

        uint256 mintCost = effectivePioneerMintCost();
        if (address(cargoLedger) != address(0)) {
            cargoLedger.consumeAssetBoundFirst(msg.sender, 0, mintCost);
        } else {
            fuel.burnFrom(msg.sender, mintCost);
        }

        tokenId = nextTokenId++;
        pioneerTokenOf[msg.sender] = tokenId;
        _safeMint(msg.sender, tokenId);

        uint32 effSectorId = sectorId;
        bytes32 effCoordHash = coordHash;
        if (spawnCoordHash != bytes32(0)) {
            if ((coordHash != bytes32(0) && coordHash != spawnCoordHash) || (sectorId != 0 && sectorId != spawnSectorId)) {
                revert InvalidSpawnCoord(sectorId, coordHash);
            }
            effSectorId = spawnSectorId;
            effCoordHash = spawnCoordHash;
        }

        fleetId = fleetState.createFleet(msg.sender, effSectorId, effCoordHash);
        pioneerFleetOf[msg.sender] = fleetId;
        if (address(cargoLedger) != address(0)) {
            cargoLedger.setFleetHullModel(fleetId, PIONEER_HULL_MODEL_ID);
        }

        if (mainPlanetPool != address(0)) {
            (bool okFirst,) = mainPlanetPool.call(abi.encodeWithSignature("recordAccountFirstSeen(address)", msg.sender));
            if (!okFirst) revert FirstSeenHookFailed();
        }

        emit PioneerShipMinted(msg.sender, tokenId, fleetId, effSectorId, effCoordHash);
    }

    /// @notice S-19: Resets onboarding state after a player abandons all fleets & calls `abandonAndResetAccount`,
    ///         allowing wiped-out / returning players to mint a fresh Pioneer Ship without permanent bricking.
    ///         Anti-sybil: requires 0 active fleets and tops up ONLY the deficit to `effectivePioneerMintCost()` (20 FUEL bound).
    function resetOnboardingAfterAbandon(address player) external {
        if (msg.sender != owner() && msg.sender != mainPlanetPool) {
            revert UnauthorizedOnboardingReset(msg.sender);
        }
        uint256 activeCount = fleetState.getActiveFleetCount(player);
        if (activeCount > 0) {
            revert ActiveFleetsStillExist(player, activeCount);
        }

        uint256 oldToken = pioneerTokenOf[player];
        if (oldToken != 0) {
            delete pioneerTokenOf[player];
            delete pioneerFleetOf[player];
            _burn(oldToken);
        } else if (pioneerFleetOf[player] != 0) {
            delete pioneerFleetOf[player];
        }

        starterClaimed[player] = true;
        uint256 mintCost = effectivePioneerMintCost();
        uint256 topUp = 0;
        if (address(cargoLedger) != address(0)) {
            uint256 avail = cargoLedger.getBoundBalance(player, 0) + fuel.balanceOf(player);
            if (avail < mintCost) {
                topUp = mintCost - avail;
                cargoLedger.creditBound(player, 0, topUp);
            }
        }
        emit OnboardingResetAfterAbandon(player, oldToken, topUp);
    }

    /// @dev Soulbound transfer guard: allows minting (from == address(0)) and blocks peer-to-peer transfers.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = super._update(to, tokenId, auth);
        if (from != address(0) && to != address(0)) {
            bool soulbound = address(shipHullRegistry) == address(0)
                || shipHullRegistry.isSoulboundHull(PIONEER_HULL_MODEL_ID);
            if (soulbound) {
                revert PioneerNonTransferable();
            }
        }
    }
}
