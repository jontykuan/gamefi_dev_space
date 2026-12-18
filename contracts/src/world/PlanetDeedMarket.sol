// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {PlanetDeedNFT} from "./PlanetDeedNFT.sol";
import {FuelToken} from "../core/FuelToken.sol";

/// @title PlanetDeedMarket
/// @notice Secondary market for unredeemed PlanetDeedNFTs (S-09d):
///         - Supports listDeed / buyDeed / cancelListing with atomic NFT + FUEL settlement.
///         - Burns 2% (`tradeTaxBps = 200`, configurable by owner) of sale FUEL on settlement.
///         - Tracks last sale price and average sale price for GameLens deed valuation.
contract PlanetDeedMarket is Ownable, IERC721Receiver {
    uint256 public constant BPS_DENOM = 10_000;
    uint256 public constant MAX_TAX_BPS = 2_000; // 20% hard cap

    struct DeedListing {
        uint256 listingId;
        uint256 deedTokenId;
        address seller;
        uint256 priceFuel;
        uint64 listedAt;
        bool active;
    }

    PlanetDeedNFT public immutable deedNFT;
    FuelToken public immutable fuel;

    uint256 public tradeTaxBps = 200; // 2% burned
    uint256 public nextListingId = 1;
    uint256 public lastSalePriceFuel;
    uint256 public totalSalesVolumeFuel;
    uint256 public totalSalesCount;

    mapping(uint256 => DeedListing) public listings;

    error InvalidPrice();
    error NotDeedOwner(uint256 deedTokenId);
    error DeedAlreadyRedeemed(uint256 deedTokenId);
    error ListingNotActive(uint256 listingId);
    error UnauthorizedSeller(uint256 listingId);
    error TaxTooHigh(uint256 bps);

    event DeedListed(uint256 indexed listingId, uint256 indexed deedTokenId, address indexed seller, uint256 priceFuel);
    event DeedSold(
        uint256 indexed listingId,
        uint256 indexed deedTokenId,
        address indexed buyer,
        address seller,
        uint256 priceFuel,
        uint256 taxBurned
    );
    event DeedListingCancelled(uint256 indexed listingId, uint256 indexed deedTokenId, address indexed seller);
    event DeedMarketTaxUpdated(uint256 newTaxBps);

    constructor(address _deedNFT, address _fuel) Ownable(msg.sender) {
        deedNFT = PlanetDeedNFT(_deedNFT);
        fuel = FuelToken(_fuel);
    }

    uint64 public constant ADMIN_TAX_TIMELOCK = 24 hours;
    uint256 public pendingTradeTaxBps;
    uint64 public pendingTradeTaxEffectiveAt;
    bool public hasPendingTradeTax;

    error NoPendingTaxChange();
    error TaxTimelockNotElapsed(uint64 effectiveAt);

    event DeedMarketTaxScheduled(uint256 nextTaxBps, uint64 effectiveAt);

    /// @notice S-16: Admin deed market tax change requires a 24h timelock before applyTradeTaxBps().
    function setTradeTaxBps(uint256 newTaxBps) external onlyOwner {
        if (newTaxBps > MAX_TAX_BPS) revert TaxTooHigh(newTaxBps);
        uint64 effectiveAt = uint64(block.timestamp) + ADMIN_TAX_TIMELOCK;
        pendingTradeTaxBps = newTaxBps;
        pendingTradeTaxEffectiveAt = effectiveAt;
        hasPendingTradeTax = true;
        emit DeedMarketTaxScheduled(newTaxBps, effectiveAt);
    }

    function applyTradeTaxBps() external onlyOwner {
        if (!hasPendingTradeTax) revert NoPendingTaxChange();
        if (block.timestamp < pendingTradeTaxEffectiveAt) {
            revert TaxTimelockNotElapsed(pendingTradeTaxEffectiveAt);
        }
        tradeTaxBps = pendingTradeTaxBps;
        hasPendingTradeTax = false;
        emit DeedMarketTaxUpdated(tradeTaxBps);
    }

    function listDeed(uint256 deedTokenId, uint256 priceFuel) external returns (uint256 listingId) {
        if (priceFuel == 0) revert InvalidPrice();
        if (deedNFT.ownerOf(deedTokenId) != msg.sender) revert NotDeedOwner(deedTokenId);
        if (deedNFT.isRedeemed(deedTokenId)) revert DeedAlreadyRedeemed(deedTokenId);

        deedNFT.transferFrom(msg.sender, address(this), deedTokenId);

        listingId = nextListingId++;
        listings[listingId] = DeedListing({
            listingId: listingId,
            deedTokenId: deedTokenId,
            seller: msg.sender,
            priceFuel: priceFuel,
            listedAt: uint64(block.timestamp),
            active: true
        });
        emit DeedListed(listingId, deedTokenId, msg.sender, priceFuel);
    }

    function buyDeed(uint256 listingId) external {
        DeedListing storage l = listings[listingId];
        if (!l.active) revert ListingNotActive(listingId);
        if (deedNFT.isRedeemed(l.deedTokenId)) revert DeedAlreadyRedeemed(l.deedTokenId);

        l.active = false;

        uint256 taxBurned = tradeTaxBps > 0 ? (l.priceFuel * tradeTaxBps + BPS_DENOM - 1) / BPS_DENOM : 0;
        uint256 sellerNet = l.priceFuel - taxBurned;

        if (taxBurned > 0) {
            fuel.burnFrom(msg.sender, taxBurned);
        }
        if (sellerNet > 0) {
            fuel.transferFrom(msg.sender, l.seller, sellerNet);
        }

        deedNFT.transferFrom(address(this), msg.sender, l.deedTokenId);

        lastSalePriceFuel = l.priceFuel;
        totalSalesVolumeFuel += l.priceFuel;
        totalSalesCount += 1;

        emit DeedSold(listingId, l.deedTokenId, msg.sender, l.seller, l.priceFuel, taxBurned);
    }

    function cancelListing(uint256 listingId) external {
        DeedListing storage l = listings[listingId];
        if (!l.active) revert ListingNotActive(listingId);
        if (l.seller != msg.sender) revert UnauthorizedSeller(listingId);

        l.active = false;
        deedNFT.transferFrom(address(this), msg.sender, l.deedTokenId);
        emit DeedListingCancelled(listingId, l.deedTokenId, msg.sender);
    }

    function getListing(uint256 listingId) external view returns (DeedListing memory) {
        return listings[listingId];
    }

    /// @notice Read-only valuation helper for GameLens: returns last sale price and average sale price.
    function getDeedValuationStats()
        external
        view
        returns (uint256 lastPrice, uint256 avgPrice, uint256 salesCount, uint256 activeTaxBps)
    {
        lastPrice = lastSalePriceFuel;
        avgPrice = totalSalesCount > 0 ? totalSalesVolumeFuel / totalSalesCount : 0;
        salesCount = totalSalesCount;
        activeTaxBps = tradeTaxBps;
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure override returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}
