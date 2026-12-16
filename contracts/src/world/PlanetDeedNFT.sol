// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title PlanetDeedNFT
/// @notice Star-right ("星權") ERC-721 Deed redeemable once to mint a PlanetNFT at plaintext coordinates (G-05 Route A).
contract PlanetDeedNFT is ERC721, Ownable {
    struct DeedSpec {
        uint16 resourceId;
        uint256 totalReserves;
        uint8 maxScale;
        bool redeemed;
    }

    uint256 public nextDeedId = 1;
    mapping(uint256 => DeedSpec) public deedSpecs;
    mapping(address => bool) public authorizedRedeemers;

    error UnauthorizedRedeemer(address caller);
    error DeedAlreadyRedeemed(uint256 deedTokenId);

    event PlanetDeedMinted(
        uint256 indexed deedTokenId, address indexed to, uint16 resourceId, uint256 totalReserves, uint8 maxScale
    );
    event PlanetDeedRedeemed(uint256 indexed deedTokenId, address indexed redeemer);

    constructor() ERC721("Aether Planet Deed", "DEED") Ownable(msg.sender) {}

    function setAuthorizedRedeemer(address redeemer, bool allowed) external onlyOwner {
        authorizedRedeemers[redeemer] = allowed;
    }

    function mintDeed(address to, uint16 resourceId, uint256 totalReserves, uint8 maxScale)
        external
        onlyOwner
        returns (uint256 deedTokenId)
    {
        deedTokenId = nextDeedId++;
        _safeMint(to, deedTokenId);
        deedSpecs[deedTokenId] = DeedSpec({
            resourceId: resourceId,
            totalReserves: totalReserves,
            maxScale: maxScale,
            redeemed: false
        });
        emit PlanetDeedMinted(deedTokenId, to, resourceId, totalReserves, maxScale);
    }

    function isRedeemed(uint256 deedTokenId) external view returns (bool) {
        return deedSpecs[deedTokenId].redeemed;
    }

    function markRedeemed(uint256 deedTokenId) external {
        if (msg.sender != owner() && !authorizedRedeemers[msg.sender]) {
            revert UnauthorizedRedeemer(msg.sender);
        }
        DeedSpec storage spec = deedSpecs[deedTokenId];
        if (spec.redeemed) revert DeedAlreadyRedeemed(deedTokenId);
        spec.redeemed = true;
        emit PlanetDeedRedeemed(deedTokenId, msg.sender);
    }
}
