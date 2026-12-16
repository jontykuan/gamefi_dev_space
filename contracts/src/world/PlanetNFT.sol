// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title PlanetNFT
/// @notice ERC-721 + ERC-4907 rentable Planet NFT for Project Aether (T-201, T-203, T-204).
///         Tracks `blacklistEpoch[planetId]` incremented O(1) on every transfer.
contract PlanetNFT is ERC721, Ownable {
    struct UserInfo {
        address user;
        uint64 expires;
    }

    struct PlanetData {
        uint32 zoneId;
        uint16 resourceId;
        uint256 totalReserves;
        uint8 maxScale;
    }

    uint256 public nextPlanetId = 1;
    mapping(address => bool) public minters;
    mapping(uint256 => UserInfo) private _users;
    mapping(uint256 => PlanetData) public planetData;
    mapping(uint256 => uint256) public blacklistEpoch;

    event UpdateUser(uint256 indexed tokenId, address indexed user, uint64 expires);

    error UnauthorizedMinter(address caller);

    constructor() ERC721("Aether Planet", "PLANET") Ownable(msg.sender) {}

    function setMinter(address minter, bool allowed) external onlyOwner {
        minters[minter] = allowed;
    }

    function mintPlanet(
        address to,
        uint32 zoneId,
        uint16 resourceId,
        uint256 totalReserves,
        uint8 maxScale
    ) external returns (uint256 planetId) {
        if (msg.sender != owner() && !minters[msg.sender]) revert UnauthorizedMinter(msg.sender);
        planetId = nextPlanetId++;
        _safeMint(to, planetId);
        planetData[planetId] = PlanetData({
            zoneId: zoneId,
            resourceId: resourceId,
            totalReserves: totalReserves,
            maxScale: maxScale
        });
    }

    /// @notice ERC-4907 setUser
    function setUser(uint256 tokenId, address user, uint64 expires) external {
        require(_isAuthorized(_ownerOf(tokenId), msg.sender, tokenId), "ERC4907: not owner nor approved");
        _users[tokenId] = UserInfo(user, expires);
        emit UpdateUser(tokenId, user, expires);
    }

    /// @notice ERC-4907 userOf
    function userOf(uint256 tokenId) public view returns (address) {
        if (uint256(_users[tokenId].expires) >= block.timestamp) {
            return _users[tokenId].user;
        }
        return address(0);
    }

    function userExpires(uint256 tokenId) external view returns (uint256) {
        return _users[tokenId].expires;
    }

    /// @dev O(1) blacklist epoch reset and ERC-4907 user clear on NFT transfer (T-204).
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = super._update(to, tokenId, auth);
        if (from != address(0) && from != to) {
            blacklistEpoch[tokenId]++;
            delete _users[tokenId];
            emit UpdateUser(tokenId, address(0), 0);
        }
    }
}
