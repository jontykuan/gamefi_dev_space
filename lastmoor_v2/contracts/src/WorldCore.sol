// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title WorldCore
/// @notice Virtual game clock (`gameTime`), maintenance pause gate, and module registry for Lastmoor v2.0.
///         All gameplay timers read `gameTime()`, freezing completely during maintenance pauses.
///         Only `drand` round conversion in NavigationEngine reads real `block.timestamp`.
contract WorldCore is Ownable {
    bool public paused;
    uint64 public pausedAt;
    uint64 public totalPausedTime;

    mapping(bytes32 => address) public modules;
    mapping(address => bool) public isModule;

    error AlreadyPaused();
    error NotPaused();
    error ZeroAddress();
    error MustBePaused();

    event Paused(uint64 pausedAt);
    event Unpaused(uint64 resumedAt, uint64 pauseDuration, uint64 totalPausedTime);
    event ModuleSet(bytes32 indexed key, address indexed previousImpl, address indexed newImpl);

    modifier whenPaused() {
        if (!paused) revert MustBePaused();
        _;
    }

    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice Returns the virtual game clock in seconds, frozen during maintenance pauses.
    function gameTime() external view returns (uint64) {
        if (paused) {
            return pausedAt - totalPausedTime;
        }
        return uint64(block.timestamp) - totalPausedTime;
    }

    /// @notice Pauses new gameplay operations and freezes `gameTime()`.
    function pause() external onlyOwner {
        if (paused) revert AlreadyPaused();
        paused = true;
        pausedAt = uint64(block.timestamp);
        emit Paused(pausedAt);
    }

    /// @notice Resumes gameplay and folds the paused interval into `totalPausedTime`.
    function unpause() external onlyOwner {
        if (!paused) revert NotPaused();
        uint64 nowTs = uint64(block.timestamp);
        uint64 delta = nowTs - pausedAt;
        totalPausedTime += delta;
        paused = false;
        pausedAt = 0;
        emit Unpaused(nowTs, delta, totalPausedTime);
    }

    /// @notice Registers or updates a core module address. Strictly restricted to maintenance pause windows.
    function setModule(bytes32 key, address impl) external onlyOwner whenPaused {
        if (impl == address(0)) revert ZeroAddress();
        address prev = modules[key];
        if (prev != address(0)) {
            isModule[prev] = false;
        }
        modules[key] = impl;
        isModule[impl] = true;
        emit ModuleSet(key, prev, impl);
    }
}
