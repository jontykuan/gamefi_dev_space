// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IFleetState} from "../interfaces/IFleetState.sol";
import {FuelToken} from "../core/FuelToken.sol";

/// @title PaymentEscrow
/// @notice Standalone FUEL settlement escrow (S-09h):
///         - Escrows FUEL with `(payer, payee, targetPlanetId, deadline)`.
///         - Releases to `payee` once any fleet owned by `payee` is docked at `targetPlanetId`
///           (does NOT verify off-chain/arbitrary fulfillment).
///         - Refunds to `payer` once `block.timestamp > deadline`.
interface IFleetStateLockGuard {
    function requireActiveAndNotLocked(uint256 fleetId) external view;
}

contract PaymentEscrow {
    enum EscrowStatus {
        Open,
        Released,
        Refunded
    }

    struct EscrowOrder {
        uint256 escrowId;
        address payer;
        address payee;
        uint256 targetPlanetId;
        uint256 amountFuel;
        uint64 deadline;
        EscrowStatus status;
    }

    IFleetState public immutable fleetState;
    FuelToken public immutable fuel;

    uint256 public nextEscrowId = 1;
    mapping(uint256 => EscrowOrder) public escrows;

    error InvalidEscrowParams();
    error EscrowNotOpen(uint256 escrowId);
    error UnauthorizedEscrowCaller(address caller);
    error PayeeFleetNotDockedAtTarget(uint256 fleetId, uint256 currentPlanet, uint256 targetPlanet);
    error DeadlineNotPassed(uint64 deadline, uint64 currentTimestamp);
    error DeadlineAlreadyPassed(uint64 deadline, uint64 currentTimestamp);

    event EscrowCreated(
        uint256 indexed escrowId,
        address indexed payer,
        address indexed payee,
        uint256 targetPlanetId,
        uint256 amountFuel,
        uint64 deadline
    );
    event EscrowReleased(uint256 indexed escrowId, address indexed payee, uint256 indexed fleetId, uint256 amountFuel);
    event EscrowRefunded(uint256 indexed escrowId, address indexed payer, uint256 amountFuel);

    constructor(address _fleetState, address _fuel) {
        fleetState = IFleetState(_fleetState);
        fuel = FuelToken(_fuel);
    }

    function createEscrow(address payee, uint256 targetPlanetId, uint256 amountFuel, uint64 deadline)
        external
        returns (uint256 escrowId)
    {
        if (payee == address(0) || payee == msg.sender || targetPlanetId == 0 || amountFuel == 0 || deadline <= block.timestamp) {
            revert InvalidEscrowParams();
        }
        fuel.transferFrom(msg.sender, address(this), amountFuel);

        escrowId = nextEscrowId++;
        escrows[escrowId] = EscrowOrder({
            escrowId: escrowId,
            payer: msg.sender,
            payee: payee,
            targetPlanetId: targetPlanetId,
            amountFuel: amountFuel,
            deadline: deadline,
            status: EscrowStatus.Open
        });

        emit EscrowCreated(escrowId, msg.sender, payee, targetPlanetId, amountFuel, deadline);
    }

    /// @notice Releases escrowed FUEL to `payee` when `payeeFleetId` (owned by `payee`) is physically docked at `targetPlanetId`.
    function releaseEscrow(uint256 escrowId, uint256 payeeFleetId) external {
        EscrowOrder storage e = escrows[escrowId];
        if (e.status != EscrowStatus.Open) revert EscrowNotOpen(escrowId);
        if (block.timestamp > e.deadline) revert DeadlineAlreadyPassed(e.deadline, uint64(block.timestamp));

        IFleetStateLockGuard(address(fleetState)).requireActiveAndNotLocked(payeeFleetId);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(payeeFleetId);
        if (info.owner != e.payee) revert UnauthorizedEscrowCaller(info.owner);
        if (info.dockedPlanetId != e.targetPlanetId) {
            revert PayeeFleetNotDockedAtTarget(payeeFleetId, info.dockedPlanetId, e.targetPlanetId);
        }

        e.status = EscrowStatus.Released;
        fuel.transfer(e.payee, e.amountFuel);
        emit EscrowReleased(escrowId, e.payee, payeeFleetId, e.amountFuel);
    }

    /// @notice Refunds escrowed FUEL to `payer` after `deadline` has passed.
    function refundEscrow(uint256 escrowId) external {
        EscrowOrder storage e = escrows[escrowId];
        if (e.status != EscrowStatus.Open) revert EscrowNotOpen(escrowId);
        if (msg.sender != e.payer) revert UnauthorizedEscrowCaller(msg.sender);
        if (block.timestamp <= e.deadline) revert DeadlineNotPassed(e.deadline, uint64(block.timestamp));

        e.status = EscrowStatus.Refunded;
        fuel.transfer(e.payer, e.amountFuel);
        emit EscrowRefunded(escrowId, e.payer, e.amountFuel);
    }

    function getEscrow(uint256 escrowId) external view returns (EscrowOrder memory) {
        return escrows[escrowId];
    }
}
