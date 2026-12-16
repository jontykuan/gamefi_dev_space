// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/// @title SessionKeyAccount
/// @notice ERC-4337 style scoped Session Key executor for automated radar ZK responses (T-003).
///         Enforces validUntil, maxFuelPerAction, maxTotalFuel, and instant revoke.
contract SessionKeyAccount is Ownable {
    using ECDSA for bytes32;
    using MessageHashUtils for bytes32;

    struct SessionPolicy {
        bool active;
        uint64 validUntil;
        uint256 maxFuelPerAction;
        uint256 maxTotalFuel;
        uint256 spentFuel;
    }

    mapping(address => SessionPolicy) public sessions;
    mapping(bytes32 => bool) public usedNonces;

    error SessionInactiveOrExpired(address sessionKey);
    error SessionFuelPerActionExceeded(uint256 requested, uint256 maxPerAction);
    error SessionTotalFuelExceeded(uint256 newTotal, uint256 maxTotal);
    error InvalidSessionSignature();
    error NonceAlreadyUsed(bytes32 nonce);

    event SessionKeyRegistered(address indexed key, uint64 validUntil, uint256 maxPerAction, uint256 maxTotal);
    event SessionKeyRevoked(address indexed key);
    event RadarAutoResponded(address indexed sessionKey, uint256 indexed fleetId, uint256 fuelUsed, bytes32 nonce);

    constructor() Ownable(msg.sender) {}

    function registerSessionKey(
        address key,
        uint64 validUntil,
        uint256 maxFuelPerAction,
        uint256 maxTotalFuel
    ) external onlyOwner {
        sessions[key] = SessionPolicy({
            active: true,
            validUntil: validUntil,
            maxFuelPerAction: maxFuelPerAction,
            maxTotalFuel: maxTotalFuel,
            spentFuel: 0
        });
        emit SessionKeyRegistered(key, validUntil, maxFuelPerAction, maxTotalFuel);
    }

    function revokeSessionKey(address key) external onlyOwner {
        sessions[key].active = false;
        emit SessionKeyRevoked(key);
    }

    function executeRadarAutoResponse(
        address sessionKey,
        uint256 fleetId,
        uint256 fuelUsed,
        bytes32 nonce,
        bytes calldata signature
    ) external {
        if (usedNonces[nonce]) revert NonceAlreadyUsed(nonce);

        SessionPolicy storage policy = sessions[sessionKey];
        if (!policy.active || block.timestamp > policy.validUntil) {
            revert SessionInactiveOrExpired(sessionKey);
        }
        if (fuelUsed > policy.maxFuelPerAction) {
            revert SessionFuelPerActionExceeded(fuelUsed, policy.maxFuelPerAction);
        }
        uint256 nextSpent = policy.spentFuel + fuelUsed;
        if (nextSpent > policy.maxTotalFuel) {
            revert SessionTotalFuelExceeded(nextSpent, policy.maxTotalFuel);
        }

        bytes32 digest = keccak256(abi.encodePacked(address(this), block.chainid, fleetId, fuelUsed, nonce))
            .toEthSignedMessageHash();
        if (digest.recover(signature) != sessionKey) {
            revert InvalidSessionSignature();
        }

        usedNonces[nonce] = true;
        policy.spentFuel = nextSpent;
        emit RadarAutoResponded(sessionKey, fleetId, fuelUsed, nonce);
    }
}
