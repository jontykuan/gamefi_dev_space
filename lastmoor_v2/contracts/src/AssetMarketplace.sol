// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IEquipmentAndStations,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title AssetMarketplace
/// @notice Wave 2 (E06): Non-custodial approval-based secondary marketplace for Ships, Planets, and Ancient Gear.
///         In-game market tax only (no royalties), anti-self-trade, live ownership/lock re-verification at buy,
///         and pull-withdrawal for ETH proceeds & treasury tax.
contract AssetMarketplace is ReentrancyGuard {
    uint8 public constant PAY_ETH = 0;
    uint8 public constant PAY_FUEL = 1;
    uint8 public constant PAY_HEX_STEEL = 2;

    uint16 public constant MAX_MARKET_TAX_BPS = 1_000; // 10% hard cap

    struct Listing {
        address seller;
        address nft;
        uint256 tokenId;
        uint256 price;
        uint8 payMode;
        bool active;
    }

    IWorldCore public immutable worldCore;

    uint16 public marketTaxBps = 500; // 5% default in-game market tax
    uint256 public nextListingId = 1;
    mapping(uint256 => Listing) public listings;
    mapping(address => uint256) public pendingEth;

    error GamePaused();
    error Unauthorized();
    error UnsupportedCollection();
    error InvalidPrice();
    error InvalidPayMode();
    error NotAssetOwner();
    error NotApproved();
    error AssetNotTradeable();
    error ListingNotActive();
    error SelfTradeForbidden();
    error InvalidPayment();
    error NothingToWithdraw();
    error TransferFailed();

    event AssetListed(uint256 indexed listingId, address indexed seller, address indexed nft, uint256 tokenId, uint256 price, uint8 payMode);
    event ListingCancelled(uint256 indexed listingId);
    event AssetSold(uint256 indexed listingId, address indexed buyer, address indexed seller, uint256 price, uint256 taxPaid);
    event EthWithdrawn(address indexed account, uint256 amount);

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
    }

    function setMarketTaxBps(uint16 newTaxBps) external {
        if (msg.sender != worldCore.owner()) revert Unauthorized();
        if (newTaxBps > MAX_MARKET_TAX_BPS) revert InvalidPrice();
        marketTaxBps = newTaxBps;
    }

    function listAsset(address nft, uint256 tokenId, uint256 price, uint8 payMode)
        external
        whenNotPaused
        returns (uint256 listingId)
    {
        if (price == 0) revert InvalidPrice();
        if (payMode > PAY_HEX_STEEL) revert InvalidPayMode();
        _validateAssetTradeable(nft, tokenId, msg.sender);

        listingId = nextListingId++;
        listings[listingId] = Listing({
            seller: msg.sender,
            nft: nft,
            tokenId: tokenId,
            price: price,
            payMode: payMode,
            active: true
        });
        emit AssetListed(listingId, msg.sender, nft, tokenId, price, payMode);
    }

    function cancelListing(uint256 listingId) external whenNotPaused {
        Listing storage l = listings[listingId];
        if (!l.active) revert ListingNotActive();
        if (msg.sender != l.seller && msg.sender != worldCore.owner()) revert Unauthorized();
        l.active = false;
        emit ListingCancelled(listingId);
    }

    function buyAsset(uint256 listingId) external payable whenNotPaused nonReentrant {
        Listing storage l = listings[listingId];
        if (!l.active) revert ListingNotActive();
        if (msg.sender == l.seller) revert SelfTradeForbidden();

        // Live re-verification of ownership, approval, and non-locked/non-equipped state
        _validateAssetTradeable(l.nft, l.tokenId, l.seller);
        l.active = false;

        uint256 tax = (l.price * marketTaxBps) / 10_000;
        uint256 sellerNet = l.price - tax;
        address treasury = worldCore.owner();

        if (l.payMode == PAY_ETH) {
            if (msg.value != l.price) revert InvalidPayment();
            pendingEth[l.seller] += sellerNet;
            if (tax > 0) pendingEth[treasury] += tax;
        } else {
            if (msg.value != 0) revert InvalidPayment();
            uint256 rid = l.payMode == PAY_FUEL ? LastmoorKeys.ID_FUEL : LastmoorKeys.ID_HEX_STEEL;
            IResourceVault vault = IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT));
            vault.transferResource(msg.sender, l.seller, rid, sellerNet);
            if (tax > 0) vault.transferResource(msg.sender, treasury, rid, tax);
        }

        IERC721(l.nft).safeTransferFrom(l.seller, msg.sender, l.tokenId);
        emit AssetSold(listingId, msg.sender, l.seller, l.price, tax);
    }

    function withdrawEth() external nonReentrant {
        uint256 amt = pendingEth[msg.sender];
        if (amt == 0) revert NothingToWithdraw();
        pendingEth[msg.sender] = 0;
        (bool ok,) = msg.sender.call{value: amt}("");
        if (!ok) revert TransferFailed();
        emit EthWithdrawn(msg.sender, amt);
    }

    function _validateAssetTradeable(address nft, uint256 tokenId, address expectedSeller) internal view {
        address shipMod = worldCore.modules(LastmoorKeys.SHIP_REGISTRY);
        address planetMod = worldCore.modules(LastmoorKeys.PLANET_MANAGER);
        address eqMod = worldCore.modules(LastmoorKeys.EQUIPMENT_AND_STATIONS);

        if (nft != shipMod && nft != planetMod && nft != eqMod) revert UnsupportedCollection();
        IERC721 col = IERC721(nft);
        if (col.ownerOf(tokenId) != expectedSeller) revert NotAssetOwner();
        if (col.getApproved(tokenId) != address(this) && !col.isApprovedForAll(expectedSeller, address(this))) {
            revert NotApproved();
        }

        if (nft == shipMod) {
            IShipRegistry ships = IShipRegistry(shipMod);
            IShipRegistry.Ship memory s = ships.getShip(tokenId);
            if (s.shipType == LastmoorKeys.SHIP_PIONEER || s.stakedPlanetId != 0 || ships.isShipLocked(tokenId) || ships.isDisabled(tokenId)) {
                revert AssetNotTradeable();
            }
            if (eqMod != address(0) && IEquipmentAndStations(eqMod).shipEquippedAncientGear(tokenId) != 0) {
                revert AssetNotTradeable();
            }
        } else if (nft == eqMod) {
            if (IEquipmentAndStations(eqMod).equippedToShip(tokenId) != 0) revert AssetNotTradeable();
        }
    }
}
