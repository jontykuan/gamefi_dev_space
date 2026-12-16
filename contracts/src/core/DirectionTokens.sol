// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title DirectionTokens
/// @notice 3-axis ERC-1155 movement tokens (AXIS_X=10001, AXIS_Y=10002, AXIS_Z=10003) + uint16 resource tokens (1..16).
///         Axis IDs live strictly outside the resource ID namespace to prevent collision with CargoLedger/OrderbookMarket.
///         No 80/20 supply split, no public trading post, and no auto-buy on move (G-02).
contract DirectionTokens is ERC1155, Ownable {
    uint256 public constant AXIS_ID_BASE = 10_001;
    uint256 public constant AXIS_X = 10_001;
    uint256 public constant AXIS_Y = 10_002;
    uint256 public constant AXIS_Z = 10_003;
    uint256 public constant AXIS_COUNT = 3;

    mapping(address => bool) public operators;

    error UnauthorizedOperator(address caller);
    error InvalidAxisId(uint256 axisId);

    constructor() ERC1155("") Ownable(msg.sender) {}

    function setOperator(address op, bool allowed) external onlyOwner {
        operators[op] = allowed;
    }

    function mint(address to, uint256 id, uint256 amount) external {
        if (msg.sender != owner() && !operators[msg.sender]) revert UnauthorizedOperator(msg.sender);
        _mint(to, id, amount, "");
    }

    function mintAxis(address to, uint256 axisId, uint256 amount) external {
        if (msg.sender != owner() && !operators[msg.sender]) revert UnauthorizedOperator(msg.sender);
        if (axisId < AXIS_X || axisId > AXIS_Z) revert InvalidAxisId(axisId);
        _mint(to, axisId, amount, "");
    }

    function burn(address from, uint256 id, uint256 amount) external {
        if (msg.sender != owner() && !operators[msg.sender] && msg.sender != from) {
            revert UnauthorizedOperator(msg.sender);
        }
        _burn(from, id, amount);
    }

    /// @notice Burns X/Y/Z axis tokens for 3-axis movement; reverts if any axis balance is insufficient.
    function burnAxes(address from, uint256 amountX, uint256 amountY, uint256 amountZ) external {
        if (msg.sender != owner() && !operators[msg.sender] && msg.sender != from) {
            revert UnauthorizedOperator(msg.sender);
        }
        if (amountX > 0) _burn(from, AXIS_X, amountX);
        if (amountY > 0) _burn(from, AXIS_Y, amountY);
        if (amountZ > 0) _burn(from, AXIS_Z, amountZ);
    }
}
