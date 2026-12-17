// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {FleetStateMachine} from "./FleetStateMachine.sol";
import {FuelToken} from "./FuelToken.sol";
import {ShipHullRegistry} from "./ShipHullRegistry.sol";
import {CargoLedger} from "./CargoLedger.sol";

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

    /// @notice Proposed Pioneer Ship mint cost (pending owner confirmation).
    uint256 public constant PIONEER_MINT_COST = 20e18;
    uint16 public constant PIONEER_HULL_MODEL_ID = 0;

    FleetStateMachine public immutable fleetState;
    FuelToken public immutable fuel;
    ShipHullRegistry public shipHullRegistry;
    CargoLedger public cargoLedger;

    uint256 public nextTokenId = 1;
    mapping(address => bool) public starterClaimed;
    mapping(address => uint256) public pioneerTokenOf;
    mapping(address => uint256) public pioneerFleetOf;

    error StarterPackAlreadyClaimed(address player);
    error StarterPackNotClaimed(address player);
    error PioneerAlreadyMinted(address player, uint256 existingTokenId);
    error PioneerNonTransferable();

    event ShipHullRegistryUpdated(address indexed shipHullRegistry);
    event StarterPackClaimed(address indexed player, uint256 fuelAmount);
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

    /// @notice Tutorial Step 1: claim one-time starter FUEL pack per address.
    function claimStarterPack() external {
        if (starterClaimed[msg.sender]) revert StarterPackAlreadyClaimed(msg.sender);
        starterClaimed[msg.sender] = true;
        if (address(cargoLedger) != address(0)) {
            cargoLedger.creditBound(msg.sender, 0, STARTER_FUEL_GRANT);
        } else {
            fuel.mint(msg.sender, STARTER_FUEL_GRANT);
        }
        emit StarterPackClaimed(msg.sender, STARTER_FUEL_GRANT);
    }

    /// @notice Tutorial Step 2: burn starter FUEL to mint one lifetime Pioneer Ship NFT and create the first fleet.
    function mintPioneerShip(uint32 sectorId, bytes32 coordHash)
        external
        returns (uint256 tokenId, uint256 fleetId)
    {
        if (!starterClaimed[msg.sender]) revert StarterPackNotClaimed(msg.sender);
        uint256 existing = pioneerTokenOf[msg.sender];
        if (existing != 0) revert PioneerAlreadyMinted(msg.sender, existing);

        if (address(cargoLedger) != address(0)) {
            cargoLedger.consumeAssetBoundFirst(msg.sender, 0, PIONEER_MINT_COST);
        } else {
            fuel.burnFrom(msg.sender, PIONEER_MINT_COST);
        }

        tokenId = nextTokenId++;
        pioneerTokenOf[msg.sender] = tokenId;
        _safeMint(msg.sender, tokenId);

        fleetId = fleetState.createFleet(msg.sender, sectorId, coordHash);
        pioneerFleetOf[msg.sender] = fleetId;
        if (address(cargoLedger) != address(0)) {
            cargoLedger.setFleetHullModel(fleetId, PIONEER_HULL_MODEL_ID);
        }

        emit PioneerShipMinted(msg.sender, tokenId, fleetId, sectorId, coordHash);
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
