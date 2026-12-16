// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title DirectionTokens
/// @notice 6-direction ERC-1155 tokens (IDs 0..5) + uint16 placeholder resource tokens (T-103).
contract DirectionTokens is ERC1155, Ownable {
    uint256 public constant DIR_COUNT = 6;
    mapping(address => bool) public operators;

    error UnauthorizedOperator(address caller);

    constructor() ERC1155("") Ownable(msg.sender) {}

    function setOperator(address op, bool allowed) external onlyOwner {
        operators[op] = allowed;
    }

    function mint(address to, uint256 id, uint256 amount) external {
        if (msg.sender != owner() && !operators[msg.sender]) revert UnauthorizedOperator(msg.sender);
        _mint(to, id, amount, "");
    }

    function burn(address from, uint256 id, uint256 amount) external {
        if (msg.sender != owner() && !operators[msg.sender] && msg.sender != from) {
            revert UnauthorizedOperator(msg.sender);
        }
        _burn(from, id, amount);
    }
}
