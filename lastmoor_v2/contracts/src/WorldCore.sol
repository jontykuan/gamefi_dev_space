// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title WorldCore
/// @notice Virtual game clock (`gameTime`), maintenance pause gate, and refcounted module registry for Lastmoor v2.3.1.
contract WorldCore is Ownable {
    bool public paused;
    uint64 public pausedAt;
    uint64 public totalPausedTime;
    address public gm;

    mapping(bytes32 => address) public modules;
    mapping(address => bool) public isModule;
    mapping(address => uint256) public moduleRefCount;

    error AlreadyPaused();
    error NotPaused();
    error ZeroAddress();
    error MustBePaused();

    event Paused(uint64 pausedAt);
    event Unpaused(uint64 resumedAt, uint64 pauseDuration, uint64 totalPausedTime);
    event ModuleSet(bytes32 indexed key, address indexed previousImpl, address indexed newImpl);
    event GMUpdated(address indexed previousGM, address indexed newGM);

    modifier whenPaused() {
        if (!paused) revert MustBePaused();
        _;
    }

    constructor(address initialOwner) Ownable(initialOwner) {
        gm = initialOwner;
    }

    function isGM(address addr) external view returns (bool) {
        return addr == gm || addr == owner();
    }

    function setGM(address newGM) external onlyOwner {
        if (newGM == address(0)) revert ZeroAddress();
        address prev = gm;
        gm = newGM;
        emit GMUpdated(prev, newGM);
    }

    function gameTime() external view returns (uint64) {
        if (paused) {
            return pausedAt - totalPausedTime;
        }
        return uint64(block.timestamp) - totalPausedTime;
    }

    function pause() external onlyOwner {
        if (paused) revert AlreadyPaused();
        paused = true;
        pausedAt = uint64(block.timestamp);
        emit Paused(pausedAt);
    }

    function unpause() external onlyOwner {
        if (!paused) revert NotPaused();
        uint64 nowTs = uint64(block.timestamp);
        uint64 delta = nowTs - pausedAt;
        totalPausedTime += delta;
        paused = false;
        pausedAt = 0;
        emit Unpaused(nowTs, delta, totalPausedTime);
    }

    /// @notice Registers or updates a core module address with reference counting so multi-key sharing never mis-deregisters.
    function setModule(bytes32 key, address impl) external onlyOwner whenPaused {
        if (impl == address(0)) revert ZeroAddress();
        address prev = modules[key];
        if (prev == impl) return;
        if (prev != address(0)) {
            uint256 prevCount = moduleRefCount[prev];
            if (prevCount <= 1) {
                moduleRefCount[prev] = 0;
                isModule[prev] = false;
            } else {
                moduleRefCount[prev] = prevCount - 1;
            }
        }
        modules[key] = impl;
        moduleRefCount[impl] += 1;
        isModule[impl] = true;
        emit ModuleSet(key, prev, impl);
    }
}
