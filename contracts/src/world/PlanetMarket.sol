// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {PlanetNFT} from "./PlanetNFT.sol";
import {PlanetInfra} from "./PlanetInfra.sol";
import {FacilityRegistry} from "./FacilityRegistry.sol";
import {FuelToken} from "../core/FuelToken.sol";

interface IProShipyardLevel {
    function proShipyards(uint256 planetId)
        external
        view
        returns (
            bool built,
            uint8 level,
            address operator,
            uint64 paidUntilTimestamp
        );
}

/// @title PlanetMarket
/// @notice S-13a non-custodial secondary market for developed PlanetNFTs.
///         Design decisions:
///         - Non-custodial: listing checks ERC-721 approval only; `ownerOf(planetId)` stays with seller until `buyPlanet`.
///         - Public planets only (`infra.isPlanetCoordsPublic(planetId) == true`); Main Planet (`mainPlanetId`) is forbidden.
///         - Privacy policy during listing: enforces `isPlanetCoordsPublic(planetId) == true` at `buyPlanet` time
///           (chosen over locking `setPlanetCoordsPublic`). If a seller toggles private after listing, `buyPlanet`
///           reverts atomically (`PlanetNotPublic`), `GameLens.getPlanetListings` filters it out, and anyone may call `pruneListing`.
///         - Anti-frontrun stripping: `buyPlanet` verifies `minShipyardLevel` and `minActiveFacilities` so sellers
///           cannot demolish facilities or downgrade infrastructure right before buyer execution.
///         - 2% sale tax (`tradeTaxBps = 200`, configurable) is burned in FUEL.
contract PlanetMarket is Ownable {
    uint256 public constant BPS_DENOM = 10_000;
    uint256 public constant MAX_TAX_BPS = 2_000; // 20% hard cap

    struct PlanetListing {
        uint256 listingId;
        uint256 planetId;
        address seller;
        uint256 priceFuel;
        uint64 listedAt;
        bool active;
    }

    PlanetNFT public immutable planets;
    PlanetInfra public immutable infra;
    FuelToken public immutable fuel;
    FacilityRegistry public facilityRegistry;
    IProShipyardLevel public shipyard;

    uint256 public mainPlanetId = 1;
    uint256 public tradeTaxBps = 200; // 2% burned
    uint256 public nextListingId = 1;

    mapping(uint256 => PlanetListing) public listings;
    mapping(uint256 => uint256) public activeListingByPlanet;
    mapping(uint256 => uint256) public listingVisibilityEpoch;

    error InvalidPrice();
    error MainPlanetNotListable(uint256 planetId);
    error NotPlanetOwner(uint256 planetId, address caller);
    error MarketNotApproved(uint256 planetId, address owner);
    error PlanetNotPublic(uint256 planetId);
    error ListingVisibilityEpochStale(uint256 listingId);
    error PlanetAlreadyListed(uint256 planetId, uint256 existingListingId);
    error ListingNotActive(uint256 listingId);
    error UnauthorizedSeller(uint256 listingId);
    error SellerNoLongerOwner(uint256 planetId, address expectedSeller, address currentOwner);
    error ListingStillValid(uint256 listingId);
    error ShipyardLevelBelowMin(uint256 planetId, uint8 actualLevel, uint8 minLevel);
    error ActiveFacilitiesBelowMin(uint256 planetId, uint256 actualCount, uint256 minCount);
    error TaxTooHigh(uint256 bps);

    event PlanetListed(uint256 indexed listingId, uint256 indexed planetId, address indexed seller, uint256 priceFuel);
    event PlanetSold(
        uint256 indexed listingId,
        uint256 indexed planetId,
        address indexed buyer,
        address seller,
        uint256 priceFuel,
        uint256 taxBurned
    );
    event PlanetListingCancelled(uint256 indexed listingId, uint256 indexed planetId, address indexed seller);
    event PlanetListingPruned(uint256 indexed listingId, uint256 indexed planetId, address indexed pruner);
    event PlanetMarketTaxUpdated(uint256 newTaxBps);

    constructor(
        address _planets,
        address _infra,
        address _fuel,
        address _facilityRegistry,
        address _shipyard
    ) Ownable(msg.sender) {
        planets = PlanetNFT(_planets);
        infra = PlanetInfra(_infra);
        fuel = FuelToken(_fuel);
        facilityRegistry = FacilityRegistry(_facilityRegistry);
        shipyard = IProShipyardLevel(_shipyard);
    }

    uint64 public constant ADMIN_TAX_TIMELOCK = 24 hours;
    uint256 public pendingTradeTaxBps;
    uint64 public pendingTradeTaxEffectiveAt;
    bool public hasPendingTradeTax;

    error NoPendingTaxChange();
    error TaxTimelockNotElapsed(uint64 effectiveAt);

    event PlanetMarketTaxScheduled(uint256 nextTaxBps, uint64 effectiveAt);

    /// @notice S-16: Admin planet market tax change requires a 24h timelock before applyTradeTaxBps().
    function setTradeTaxBps(uint256 newTaxBps) external onlyOwner {
        if (newTaxBps > MAX_TAX_BPS) revert TaxTooHigh(newTaxBps);
        uint64 effectiveAt = uint64(block.timestamp) + ADMIN_TAX_TIMELOCK;
        pendingTradeTaxBps = newTaxBps;
        pendingTradeTaxEffectiveAt = effectiveAt;
        hasPendingTradeTax = true;
        emit PlanetMarketTaxScheduled(newTaxBps, effectiveAt);
    }

    function applyTradeTaxBps() external onlyOwner {
        if (!hasPendingTradeTax) revert NoPendingTaxChange();
        if (block.timestamp < pendingTradeTaxEffectiveAt) {
            revert TaxTimelockNotElapsed(pendingTradeTaxEffectiveAt);
        }
        tradeTaxBps = pendingTradeTaxBps;
        hasPendingTradeTax = false;
        emit PlanetMarketTaxUpdated(tradeTaxBps);
    }

    function setMainPlanetId(uint256 newMainPlanetId) external onlyOwner {
        require(newMainPlanetId == 1, "invalid mainPlanetId");
        mainPlanetId = newMainPlanetId;
    }

    function isApprovedForMarket(uint256 planetId, address ownerAddr) public view returns (bool) {
        return planets.getApproved(planetId) == address(this) || planets.isApprovedForAll(ownerAddr, address(this));
    }

    function getPlanetShipyardLevel(uint256 planetId) public view returns (uint8) {
        if (address(shipyard) == address(0)) return 0;
        (bool built, uint8 level,,) = shipyard.proShipyards(planetId);
        return built ? level : 0;
    }

    function getPlanetActiveFacilityCount(uint256 planetId) public view returns (uint256 count) {
        if (address(facilityRegistry) == address(0)) return 0;
        (, uint8 commUsed,, uint8 extractUsed,) = facilityRegistry.getPlanetSlotUsage(planetId);
        return uint256(commUsed) + uint256(extractUsed);
    }

    /// @notice Returns true iff a listing is currently active AND still valid (owner matches, approved, planet public).
    function isListingValid(uint256 listingId) public view returns (bool) {
        PlanetListing memory l = listings[listingId];
        if (!l.active) return false;
        if (planets.ownerOf(l.planetId) != l.seller) return false;
        if (!isApprovedForMarket(l.planetId, l.seller)) return false;
        if (!infra.isPlanetCoordsPublic(l.planetId)) return false;
        if (infra.visibilityEpoch(l.planetId) != listingVisibilityEpoch[listingId]) return false;
        return true;
    }

    /// @notice Non-custodial planet listing. If an existing listing on `planetId` is a zombie
    ///         (previous seller != current owner, approval revoked, or planet toggled private),
    ///         it is automatically invalidated and overwritten so the current owner can list cleanly.
    function listPlanet(uint256 planetId, uint256 priceFuel) external returns (uint256 listingId) {
        if (priceFuel == 0) revert InvalidPrice();
        if (planetId == mainPlanetId) revert MainPlanetNotListable(planetId);

        address currentOwner = planets.ownerOf(planetId);
        if (currentOwner != msg.sender) revert NotPlanetOwner(planetId, msg.sender);
        if (!isApprovedForMarket(planetId, msg.sender)) revert MarketNotApproved(planetId, msg.sender);
        if (!infra.isPlanetCoordsPublic(planetId)) revert PlanetNotPublic(planetId);

        uint256 existingId = activeListingByPlanet[planetId];
        if (existingId != 0) {
            PlanetListing storage oldL = listings[existingId];
            if (oldL.active) {
                bool oldZombie = oldL.seller != currentOwner || !isApprovedForMarket(planetId, oldL.seller) || infra.visibilityEpoch(planetId) != listingVisibilityEpoch[existingId];
                if (!oldZombie) {
                    revert PlanetAlreadyListed(planetId, existingId);
                }
                oldL.active = false;
                emit PlanetListingPruned(existingId, planetId, msg.sender);
            }
        }

        listingId = nextListingId++;
        listings[listingId] = PlanetListing({
            listingId: listingId,
            planetId: planetId,
            seller: msg.sender,
            priceFuel: priceFuel,
            listedAt: uint64(block.timestamp),
            active: true
        });
        activeListingByPlanet[planetId] = listingId;
        listingVisibilityEpoch[listingId] = infra.visibilityEpoch(planetId);

        emit PlanetListed(listingId, planetId, msg.sender, priceFuel);
    }

    /// @notice Convenience overload for buying a planet with shipyard level protection (`minActiveFacilities = 0`).
    function buyPlanet(uint256 listingId, uint8 minShipyardLevel) external {
        _buyPlanet(listingId, minShipyardLevel, 0);
    }

    /// @notice Buys a listed planet atomically with anti-frontrun checks (`minShipyardLevel`, `minActiveFacilities`).
    ///         Any stale condition (owner changed, approval revoked, planet toggled private) reverts atomically.
    function buyPlanet(uint256 listingId, uint8 minShipyardLevel, uint256 minActiveFacilities) external {
        _buyPlanet(listingId, minShipyardLevel, minActiveFacilities);
    }

    function _buyPlanet(uint256 listingId, uint8 minShipyardLevel, uint256 minActiveFacilities) internal {
        PlanetListing storage l = listings[listingId];
        if (!l.active) revert ListingNotActive(listingId);

        uint256 planetId = l.planetId;
        address seller = l.seller;

        address currentOwner = planets.ownerOf(planetId);
        if (currentOwner != seller) revert SellerNoLongerOwner(planetId, seller, currentOwner);
        if (!isApprovedForMarket(planetId, seller)) revert MarketNotApproved(planetId, seller);
        if (!infra.isPlanetCoordsPublic(planetId)) revert PlanetNotPublic(planetId);
        if (infra.visibilityEpoch(planetId) != listingVisibilityEpoch[listingId]) revert ListingVisibilityEpochStale(listingId);

        uint8 actualShipyardLv = getPlanetShipyardLevel(planetId);
        if (actualShipyardLv < minShipyardLevel) {
            revert ShipyardLevelBelowMin(planetId, actualShipyardLv, minShipyardLevel);
        }

        uint256 actualFacilities = getPlanetActiveFacilityCount(planetId);
        if (actualFacilities < minActiveFacilities) {
            revert ActiveFacilitiesBelowMin(planetId, actualFacilities, minActiveFacilities);
        }

        uint256 price = l.priceFuel;
        l.active = false;
        if (activeListingByPlanet[planetId] == listingId) {
            activeListingByPlanet[planetId] = 0;
        }

        uint256 tax = tradeTaxBps > 0 ? (price * tradeTaxBps + BPS_DENOM - 1) / BPS_DENOM : 0;
        uint256 net = price - tax;

        if (tax > 0) {
            fuel.burnFrom(msg.sender, tax);
        }
        if (net > 0) {
            fuel.transferFrom(msg.sender, seller, net);
        }

        planets.safeTransferFrom(seller, msg.sender, planetId);

        emit PlanetSold(listingId, planetId, msg.sender, seller, price, tax);
    }

    function cancelPlanetListing(uint256 listingId) external {
        PlanetListing storage l = listings[listingId];
        if (!l.active) revert ListingNotActive(listingId);
        if (l.seller != msg.sender) revert UnauthorizedSeller(listingId);

        l.active = false;
        if (activeListingByPlanet[l.planetId] == listingId) {
            activeListingByPlanet[l.planetId] = 0;
        }

        emit PlanetListingCancelled(listingId, l.planetId, msg.sender);
    }

    /// @notice Permissionless zombie-listing cleanup when seller no longer owns planet, revoked approval, or made planet private.
    function pruneListing(uint256 listingId) external {
        PlanetListing storage l = listings[listingId];
        if (!l.active) revert ListingNotActive(listingId);
        if (isListingValid(listingId)) revert ListingStillValid(listingId);

        l.active = false;
        if (activeListingByPlanet[l.planetId] == listingId) {
            activeListingByPlanet[l.planetId] = 0;
        }

        emit PlanetListingPruned(listingId, l.planetId, msg.sender);
    }
}
