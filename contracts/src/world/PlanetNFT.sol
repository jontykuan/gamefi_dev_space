// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {PlanetDeedNFT} from "./PlanetDeedNFT.sol";
import {ICoordHasher} from "../interfaces/ICoordHasher.sol";

/// @title PlanetNFT
/// @notice ERC-721 + ERC-4907 rentable Planet NFT for Project Aether (T-201, T-203, T-204, G-05).
///         - Tracks `blacklistEpoch[planetId]` incremented O(1) on every transfer.
///         - G-05 Route A: `mintPlanetWithDeed(deedTokenId, x, y, z)` deterministically derives `sectorId`,
///           enforces `occupiedCoord` anti-remint, marks deed redeemed, and emits `sectorId` in event.
contract PlanetNFT is ERC721, Ownable {
    uint64 public constant OFFSET_2_31 = 2147483648;
    uint64 public constant SECTOR_WIDTH = 20_000; // Matches SECTOR_HALF_SPAN = 10,000
    uint8 public constant MAX_PLANET_SCALE = 3;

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

    struct PlanetCoord {
        int32 x;
        int32 y;
        int32 z;
        uint32 sectorId;
        bool hasCoord;
    }

    uint256 public nextPlanetId = 1;
    PlanetDeedNFT public deedNFT;

    mapping(address => bool) public minters;
    mapping(uint256 => UserInfo) private _users;
    mapping(uint256 => PlanetData) public planetData;
    mapping(uint256 => PlanetCoord) public planetCoord;
    mapping(bytes32 => bool) public occupiedCoord;
    mapping(uint256 => uint256) public blacklistEpoch;
    // S-13b: Exploration-minted planets lock their private coordinate commitment hash immutably (no post-hoc coordinate picking).
    mapping(uint256 => bytes32) public planetCoordHash;
    mapping(bytes32 => bool) public occupiedCoordHash;
    // S-25a: Planets minted from bound-FUEL exploration are non-transferable and yield strictly bound outputs.
    mapping(uint256 => bool) public isBoundPlanet;

    event UpdateUser(uint256 indexed tokenId, address indexed user, uint64 expires);
    event DeedNFTUpdated(address indexed deedNFT);
    event PlanetMintedWithCoordHash(
        uint256 indexed planetId,
        address indexed owner,
        uint32 zoneId,
        uint32 sectorId,
        bytes32 coordHash
    );
    event PlanetMintedWithDeed(
        uint256 indexed planetId,
        uint256 indexed deedTokenId,
        address indexed owner,
        uint32 sectorId,
        int32 x,
        int32 y,
        int32 z
    );

    error UnauthorizedMinter(address caller);
    error DeedNFTNotConfigured();
    error UnauthorizedDeedHolder(uint256 deedTokenId, address caller);
    error DeedAlreadyRedeemed(uint256 deedTokenId);
    error CoordinateAlreadyOccupied(int32 x, int32 y, int32 z);
    error InvalidCoordHash();
    error CoordHashAlreadyOccupied(bytes32 coordHash);
    error CoordHashAlreadyLocked(uint256 planetId);
    error BoundPlanetNonTransferable(uint256 planetId);
    error CoordHashMismatch(uint256 planetId, bytes32 expected, bytes32 actual);

    constructor() ERC721("Aether Planet", "PLANET") Ownable(msg.sender) {}

    function setMinter(address minter, bool allowed) external onlyOwner {
        minters[minter] = allowed;
    }

    function setDeedNFT(address _deedNFT) external onlyOwner {
        deedNFT = PlanetDeedNFT(_deedNFT);
        emit DeedNFTUpdated(_deedNFT);
    }

    function computeCoordKey(int32 x, int32 y, int32 z) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(x, y, z));
    }

    /// @notice Deterministically computes 20,000-unit sector ID from plaintext planet anchor coordinates.
    function computeSectorId(int32 x, int32 y, int32 z) public pure returns (uint32) {
        uint64 sx = uint64(int64(x) + int64(OFFSET_2_31)) / SECTOR_WIDTH;
        uint64 sy = uint64(int64(y) + int64(OFFSET_2_31)) / SECTOR_WIDTH;
        uint64 sz = uint64(int64(z) + int64(OFFSET_2_31)) / SECTOR_WIDTH;
        return uint32(1 + ((sx * 73_856_093 + sy * 19_349_663 + sz * 83_492_791) % 999_999_999));
    }

    /// @notice Deterministic 256x256x256 zone ID matching Exploration.computeZoneId.
    function computeZoneId(int32 x, int32 y, int32 z) public pure returns (uint32) {
        return uint32(uint256(keccak256(abi.encodePacked(x >> 8, y >> 8, z >> 8))));
    }

    function mintPlanet(
        address to,
        uint32 zoneId,
        uint16 resourceId,
        uint256 totalReserves,
        uint8 maxScale
    ) external returns (uint256 planetId) {
        if (msg.sender != owner() && !minters[msg.sender]) revert UnauthorizedMinter(msg.sender);
        if (maxScale > MAX_PLANET_SCALE) maxScale = MAX_PLANET_SCALE;
        planetId = nextPlanetId++;
        _safeMint(to, planetId);
        planetData[planetId] = PlanetData({
            zoneId: zoneId,
            resourceId: resourceId,
            totalReserves: totalReserves,
            maxScale: maxScale
        });
    }

    /// @notice S-13b: Mints an explored planet with an immutably locked `coordHash` commitment.
    ///         Plaintext `(x, y, z)` are NOT stored on-chain (privacy preserved; public toggle governs port access only).
    function mintPlanetWithCoordHash(
        address to,
        uint32 zoneId,
        uint32 sectorId,
        uint16 resourceId,
        uint256 totalReserves,
        uint8 maxScale,
        bytes32 coordHash
    ) external returns (uint256 planetId) {
        return _mintPlanetWithCoordHash(to, zoneId, sectorId, resourceId, totalReserves, maxScale, coordHash, false);
    }

    function mintPlanetWithCoordHashAndBound(
        address to,
        uint32 zoneId,
        uint32 sectorId,
        uint16 resourceId,
        uint256 totalReserves,
        uint8 maxScale,
        bytes32 coordHash,
        bool bound
    ) external returns (uint256 planetId) {
        return _mintPlanetWithCoordHash(to, zoneId, sectorId, resourceId, totalReserves, maxScale, coordHash, bound);
    }

    function _mintPlanetWithCoordHash(
        address to,
        uint32 zoneId,
        uint32 sectorId,
        uint16 resourceId,
        uint256 totalReserves,
        uint8 maxScale,
        bytes32 coordHash,
        bool bound
    ) internal returns (uint256 planetId) {
        if (msg.sender != owner() && !minters[msg.sender]) revert UnauthorizedMinter(msg.sender);
        if (coordHash == bytes32(0)) revert InvalidCoordHash();
        if (occupiedCoordHash[coordHash]) revert CoordHashAlreadyOccupied(coordHash);

        if (maxScale > MAX_PLANET_SCALE) maxScale = MAX_PLANET_SCALE;
        occupiedCoordHash[coordHash] = true;
        planetId = nextPlanetId++;
        planetData[planetId] = PlanetData({
            zoneId: zoneId,
            resourceId: resourceId,
            totalReserves: totalReserves,
            maxScale: maxScale
        });
        planetCoord[planetId].sectorId = sectorId;
        planetCoordHash[planetId] = coordHash;
        if (bound) {
            isBoundPlanet[planetId] = true;
        }
        _safeMint(to, planetId);

        emit PlanetMintedWithCoordHash(planetId, to, zoneId, sectorId, coordHash);
    }

    /// @notice S-13b: One-time coordHash lock for legacy planets; strictly reverts once locked (no post-hoc coordinate picking).
    /// @notice S-25a: Single source of truth for deed planet coordHash derivation.
    function computeCoordHash(int32 x, int32 y, int32 z) public pure returns (bytes32) {
        return keccak256(abi.encodePacked("AETHER_DEED_COORD", x, y, z));
    }

    function markBoundPlanet(uint256 planetId) external {
        if (msg.sender != owner() && !minters[msg.sender]) revert UnauthorizedMinter(msg.sender);
        isBoundPlanet[planetId] = true;
    }

    function lockPlanetCoordHash(uint256 planetId, bytes32 coordHash) external {
        if (msg.sender != owner() && !minters[msg.sender]) revert UnauthorizedMinter(msg.sender);
        if (planetCoordHash[planetId] != bytes32(0)) revert CoordHashAlreadyLocked(planetId);
        if (coordHash == bytes32(0)) revert InvalidCoordHash();
        if (occupiedCoordHash[coordHash]) revert CoordHashAlreadyOccupied(coordHash);
        occupiedCoordHash[coordHash] = true;
        planetCoordHash[planetId] = coordHash;
    }

    /// @notice S-13b: Pure verification of plaintext `(x, y, z, salt)` against the planet's locked `coordHash`.
    function verifyPlanetCoord(
        uint256 planetId,
        int32 x,
        int32 y,
        int32 z,
        bytes32 salt,
        address coordHasher
    ) public view returns (bool) {
        bytes32 locked = planetCoordHash[planetId];
        if (locked == bytes32(0)) return false;
        return ICoordHasher(coordHasher).hashCoord(x, y, z, salt) == locked;
    }

    /// @notice S-13b: Reverts if `(x, y, z, salt)` does not match the planet's immutably locked `coordHash`.
    function requireValidPlanetCoord(
        uint256 planetId,
        int32 x,
        int32 y,
        int32 z,
        bytes32 salt,
        address coordHasher
    ) external view {
        bytes32 locked = planetCoordHash[planetId];
        bytes32 actual = ICoordHasher(coordHasher).hashCoord(x, y, z, salt);
        if (locked == bytes32(0) || actual != locked) {
            revert CoordHashMismatch(planetId, locked, actual);
        }
    }

    /// @notice G-05 Route A: redeems a PlanetDeedNFT at plaintext anchor coordinates `(x, y, z)`.
    ///         Computes `sectorId` on-chain, enforces `occupiedCoord` anti-remint, marks deed redeemed,
    ///         and emits `PlanetMintedWithDeed` containing `sectorId`.
    function mintPlanetWithDeed(uint256 deedTokenId, int32 x, int32 y, int32 z)
        external
        returns (uint256 planetId, uint32 sectorId)
    {
        if (address(deedNFT) == address(0)) revert DeedNFTNotConfigured();
        if (deedNFT.ownerOf(deedTokenId) != msg.sender) {
            revert UnauthorizedDeedHolder(deedTokenId, msg.sender);
        }
        if (deedNFT.isRedeemed(deedTokenId)) {
            revert DeedAlreadyRedeemed(deedTokenId);
        }

        bytes32 coordKey = computeCoordKey(x, y, z);
        if (occupiedCoord[coordKey]) {
            revert CoordinateAlreadyOccupied(x, y, z);
        }

        occupiedCoord[coordKey] = true;
        deedNFT.markRedeemed(deedTokenId);

        (uint16 resourceId, uint256 totalReserves, uint8 maxScale,) = deedNFT.deedSpecs(deedTokenId);
        if (maxScale > MAX_PLANET_SCALE) maxScale = MAX_PLANET_SCALE;
        sectorId = computeSectorId(x, y, z);
        uint32 zoneId = computeZoneId(x, y, z);

        planetId = nextPlanetId++;
        _safeMint(msg.sender, planetId);
        planetData[planetId] = PlanetData({
            zoneId: zoneId,
            resourceId: resourceId,
            totalReserves: totalReserves,
            maxScale: maxScale
        });
        planetCoord[planetId] = PlanetCoord({x: x, y: y, z: z, sectorId: sectorId, hasCoord: true});
        bytes32 deedCoordHash = computeCoordHash(x, y, z);
        planetCoordHash[planetId] = deedCoordHash;
        occupiedCoordHash[deedCoordHash] = true;

        emit PlanetMintedWithDeed(planetId, deedTokenId, msg.sender, sectorId, x, y, z);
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
        address curOwner = _ownerOf(tokenId);
        if (curOwner != address(0) && to != address(0) && isBoundPlanet[tokenId]) {
            revert BoundPlanetNonTransferable(tokenId);
        }
        from = super._update(to, tokenId, auth);
        if (from != address(0) && from != to) {
            blacklistEpoch[tokenId]++;
            delete _users[tokenId];
            emit UpdateUser(tokenId, address(0), 0);
        }
    }
}
