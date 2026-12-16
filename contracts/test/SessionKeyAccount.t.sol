// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {SessionKeyAccount} from "../src/session/SessionKeyAccount.sol";

contract SessionKeyAccountTest is Test {
    using MessageHashUtils for bytes32;

    SessionKeyAccount public account;
    uint256 public sessionPrivKey = 0xBEEF;
    address public sessionAddr;

    function setUp() public {
        account = new SessionKeyAccount();
        sessionAddr = vm.addr(sessionPrivKey);
        account.registerSessionKey(sessionAddr, uint64(block.timestamp + 1 days), 10e18, 500e18);
    }

    function test_FiftyConsecutiveRadarAutoResponsesAndCapRevert() public {
        uint256 successCount = 0;
        for (uint256 i = 0; i < 50; ++i) {
            bytes32 nonce = keccak256(abi.encodePacked("ping", i));
            bytes32 digest = keccak256(
                abi.encodePacked(address(account), block.chainid, uint256(1), uint256(10e18), nonce)
            ).toEthSignedMessageHash();
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(sessionPrivKey, digest);
            bytes memory sig = abi.encodePacked(r, s, v);

            account.executeRadarAutoResponse(sessionAddr, 1, 10e18, nonce, sig);
            successCount++;
        }
        assertEq(successCount, 50); // 100% > 98% DoD

        // 51st action exceeds maxTotalFuel (500e18) -> must revert
        bytes32 nonce51 = keccak256("ping51");
        bytes32 digest51 = keccak256(
            abi.encodePacked(address(account), block.chainid, uint256(1), uint256(10e18), nonce51)
        ).toEthSignedMessageHash();
        (uint8 v51, bytes32 r51, bytes32 s51) = vm.sign(sessionPrivKey, digest51);

        vm.expectRevert(
            abi.encodeWithSelector(SessionKeyAccount.SessionTotalFuelExceeded.selector, 510e18, 500e18)
        );
        account.executeRadarAutoResponse(sessionAddr, 1, 10e18, nonce51, abi.encodePacked(r51, s51, v51));
    }
}
