// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title FuelToken
/// @notice $FUEL ERC-20 token for Project Aether (T-103).
contract FuelToken is ERC20, Ownable {
    mapping(address => bool) public minters;

    error UnauthorizedMinter(address caller);

    constructor() ERC20("Aether Fuel", "FUEL") Ownable(msg.sender) {}

    function setMinter(address minter, bool allowed) external onlyOwner {
        minters[minter] = allowed;
    }

    function mint(address to, uint256 amount) external {
        if (msg.sender != owner() && !minters[msg.sender]) revert UnauthorizedMinter(msg.sender);
        _mint(to, amount);
    }

    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }

    function burnFrom(address from, uint256 amount) external {
        if (msg.sender != owner() && !minters[msg.sender]) {
            _spendAllowance(from, msg.sender, amount);
        }
        _burn(from, amount);
    }
}
