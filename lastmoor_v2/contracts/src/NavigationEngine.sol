// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IVerifier} from "./interfaces/IVerifier.sol";
import {IWorldCore, IFleetRegistry, IPlanetManager, LastmoorKeys} from "./interfaces/ILastmoorV2.sol";

/// @title NavigationEngine
/// @notice Movement (`move_abs.nr`), buy-and-burn 3-axis fuel pricing, per-intent EIP-712 authorization,
///         Gas Escrow with same-tx ETH refund, and permissionless `drand` exploration finalization.
contract NavigationEngine is EIP712 {
    using ECDSA for bytes32;

    enum ExploreOutcome {
        EMPTY,
        NEW_PLANET,
        DERELICT_FLEET,
        ABANDONED_PLANET,
        ABANDONED_STATION // Reserved; weight = 0 at launch
    }

    // allowedSteps bitmask
    uint8 public constant STEP_COMPLETE_MOVE = 1 << 0;
    uint8 public constant STEP_COMMIT_EXPLORE = 1 << 1;
    uint8 public constant STEP_FINALIZE_EXPLORE = 1 << 2;

    struct MoveExploreIntent {
        address account;
        uint256 fleetId;
        uint32 moveNonce;
        bytes32 targetCoordHash;
        uint8 allowedSteps;
        uint256 maxFuelCost;
        uint256 maxGasPrice;
        uint64 deadline; // Checked against WorldCore.gameTime()
    }

    struct PendingMove {
        address player;
        bytes32 newCoordHash;
        uint64 newSectorId;
        uint64 arrivalGameTime;
        uint64 targetDrandRound; // Derived from REAL block.timestamp (never gameTime)
        uint256 gasEscrowWei;
        uint256 maxGasPrice;
        uint64 intentDeadline;
        uint8 allowedSteps;
        bool moveCompleted;
        bool exploreFinalized;
        bool active;
    }

    bytes32 public constant MOVE_EXPLORE_INTENT_TYPEHASH = keccak256(
        "MoveExploreIntent(address account,uint256 fleetId,uint32 moveNonce,bytes32 targetCoordHash,uint8 allowedSteps,uint256 maxFuelCost,uint256 maxGasPrice,uint64 deadline)"
    );

    // drand quicknet genesis & period (3s) — ALWAYS uses real block.timestamp
    uint64 public constant DRAND_GENESIS = 1692803367;
    uint64 public constant DRAND_PERIOD = 3;

    IWorldCore public immutable worldCore;

    // 3-axis spot rates (buy-and-burn FUEL per unit per axis, no axis token balances held)
    uint256[3] public axisFuelRate = [1e17, 1e17, 1e17];
    uint64 public secondsPerUnit = 10;
    uint256 public keeperTipWei = 1e13; // 0.00001 ETH modest keeper incentive

    // Explore weights out of 10000 (ABANDONED_STATION = 0 at launch)
    uint16 public weightNewPlanet = 2000;
    uint16 public weightDerelictFleet = 1000;
    uint16 public weightAbandonedPlanet = 500;
    uint16 public weightAbandonedStation = 0;

    mapping(uint256 => PendingMove) public pendingMoves;

    error GamePaused();
    error NotFleetOwner();
    error FleetNotActive();
    error DurabilityTooLow();
    error ZeroDistanceMove();
    error InvalidMoveProof();
    error FuelCostExceedsMax();
    error InvalidIntentSignature();
    error IntentExpired();
    error IntentMismatch();
    error MoveNotActive();
    error MoveAlreadyCompleted();
    error ArrivalNotReached();
    error MoveNotCompleted();
    error ExploreAlreadyFinalized();
    error StepNotAllowed();
    error GasPriceExceedsMax();
    error DrandRoundNotReached();
    error InvalidDrandSig();
    error EthTransferFailed();

    event MoveInitiated(
        uint256 indexed fleetId,
        address indexed player,
        bytes32 newCoordHash,
        uint64 newSectorId,
        uint32[3] absDelta,
        uint256 fuelBurned,
        bool usedFreeDeparture,
        uint64 arrivalGameTime,
        uint256 gasEscrowWei
    );
    event MoveCompleted(uint256 indexed fleetId, bytes32 newCoordHash, uint64 newSectorId, address indexed executor);
    event ExploreFinalized(
        uint256 indexed fleetId,
        ExploreOutcome outcome,
        uint256 discoveredId,
        uint256 purgedDerelicts,
        address indexed executor,
        uint256 keeperPaidWei,
        uint256 playerRefundWei
    );

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    constructor(address worldCore_) EIP712("LastmoorNavigation", "2.0") {
        worldCore = IWorldCore(worldCore_);
    }

    /// @notice Initiates a hidden-direction move verified by `move_abs.nr` with optional EIP-712 auto-settle intent.
    function initiateMove(
        uint256 fleetId,
        bytes calldata proof,
        bytes32 newCoordHash,
        uint64 newSectorId,
        uint32[3] calldata absDelta,
        MoveExploreIntent calldata intent,
        bytes calldata sig
    ) external payable whenNotPaused {
        (bool useFreeDeparture, uint256 fuelBurned, uint32 moveNonce) =
            _verifyAndQuoteMove(fleetId, proof, newCoordHash, newSectorId, absDelta);

        if (sig.length > 0) {
            if (fuelBurned > intent.maxFuelCost) revert FuelCostExceedsMax();
            _validateIntent(intent, sig, fleetId, moveNonce, newCoordHash, worldCore.gameTime());
        }

        IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).setFleetMoving(fleetId, useFreeDeparture);
        uint64 arrivalGameTime = _storePendingMove(
            fleetId,
            newCoordHash,
            newSectorId,
            uint64(uint256(absDelta[0]) + uint256(absDelta[1]) + uint256(absDelta[2])) * secondsPerUnit,
            worldCore.gameTime(),
            intent,
            sig.length > 0
        );

        emit MoveInitiated(
            fleetId,
            msg.sender,
            newCoordHash,
            newSectorId,
            absDelta,
            fuelBurned,
            useFreeDeparture,
            arrivalGameTime,
            msg.value
        );
    }

    /// @notice Permissionlessly completes a fleet's arrival once `gameTime() >= arrivalGameTime`.
    function completeMove(uint256 fleetId) external whenNotPaused {
        PendingMove storage pm = pendingMoves[fleetId];
        if (!pm.active) revert MoveNotActive();
        if (pm.moveCompleted) revert MoveAlreadyCompleted();

        uint64 gt = worldCore.gameTime();
        if (gt < pm.arrivalGameTime) revert ArrivalNotReached();

        if (msg.sender != pm.player) {
            if ((pm.allowedSteps & STEP_COMPLETE_MOVE) == 0) revert StepNotAllowed();
            if (gt > pm.intentDeadline) revert IntentExpired();
        }

        pm.moveCompleted = true;
        IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY))
            .completeFleetMove(fleetId, pm.newCoordHash, pm.newSectorId);

        emit MoveCompleted(fleetId, pm.newCoordHash, pm.newSectorId, msg.sender);
    }

    /// @notice Permissionlessly finalizes deep-space exploration using `drand` (real `block.timestamp`),
    ///         reimburses keeper gas + tip from Escrow, and refunds remaining ETH to the player in the same tx.
    function finalizeExplore(uint256 fleetId, bytes calldata drandSig) external whenNotPaused {
        uint256 gasStart = gasleft();
        PendingMove storage pm = pendingMoves[fleetId];
        if (!pm.active) revert MoveNotActive();
        if (!pm.moveCompleted) revert MoveNotCompleted();
        if (pm.exploreFinalized) revert ExploreAlreadyFinalized();
        if (drandSig.length == 0) revert InvalidDrandSig();

        // drand round check ALWAYS uses real block.timestamp
        uint64 currentRound = block.timestamp > DRAND_GENESIS
            ? uint64((block.timestamp - DRAND_GENESIS) / DRAND_PERIOD)
            : 0;
        if (currentRound < pm.targetDrandRound) revert DrandRoundNotReached();

        bool isKeeper = msg.sender != pm.player;
        if (isKeeper) {
            if ((pm.allowedSteps & STEP_FINALIZE_EXPLORE) == 0) revert StepNotAllowed();
            if (worldCore.gameTime() > pm.intentDeadline) revert IntentExpired();
            if (tx.gasprice > pm.maxGasPrice) revert GasPriceExceedsMax();
        }

        (ExploreOutcome outcome, uint256 discoveredId, uint256 purgedCount) = _resolveExplore(pm, drandSig);

        pm.exploreFinalized = true;
        pm.active = false;
        uint256 escrow = pm.gasEscrowWei;
        pm.gasEscrowWei = 0;

        uint256 keeperPaid = 0;
        uint256 playerRefund = escrow;
        if (isKeeper && escrow > 0) {
            uint256 gasUsed = gasStart - gasleft() + 35_000;
            uint256 reimbursement = gasUsed * tx.gasprice + keeperTipWei;
            keeperPaid = reimbursement > escrow ? escrow : reimbursement;
            playerRefund = escrow - keeperPaid;
            _sendEth(msg.sender, keeperPaid);
        }
        if (playerRefund > 0) {
            _sendEth(pm.player, playerRefund);
        }

        emit ExploreFinalized(fleetId, outcome, discoveredId, purgedCount, msg.sender, keeperPaid, playerRefund);
    }

    /// @notice Allows the fleet owner to self-finalize and reclaim 100% of their Gas Escrow.
    function selfFinalize(uint256 fleetId) external whenNotPaused {
        PendingMove storage pm = pendingMoves[fleetId];
        if (!pm.active) revert MoveNotActive();
        if (pm.player != msg.sender) revert NotFleetOwner();

        if (!pm.moveCompleted) {
            if (worldCore.gameTime() < pm.arrivalGameTime) revert ArrivalNotReached();
            pm.moveCompleted = true;
            IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY))
                .completeFleetMove(fleetId, pm.newCoordHash, pm.newSectorId);
            emit MoveCompleted(fleetId, pm.newCoordHash, pm.newSectorId, msg.sender);
        }

        pm.exploreFinalized = true;
        pm.active = false;
        uint256 escrow = pm.gasEscrowWei;
        pm.gasEscrowWei = 0;

        if (escrow > 0) {
            _sendEth(msg.sender, escrow);
        }
        emit ExploreFinalized(fleetId, ExploreOutcome.EMPTY, 0, 0, msg.sender, 0, escrow);
    }

    // ─── Views & Helpers ───

    function quoteMoveFuel(uint32[3] calldata absDelta) public view returns (uint256) {
        return uint256(absDelta[0]) * axisFuelRate[0]
            + uint256(absDelta[1]) * axisFuelRate[1]
            + uint256(absDelta[2]) * axisFuelRate[2];
    }

    function hashIntent(MoveExploreIntent calldata intent) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    MOVE_EXPLORE_INTENT_TYPEHASH,
                    intent.account,
                    intent.fleetId,
                    intent.moveNonce,
                    intent.targetCoordHash,
                    intent.allowedSteps,
                    intent.maxFuelCost,
                    intent.maxGasPrice,
                    intent.deadline
                )
            )
        );
    }

    function _verifyAndQuoteMove(
        uint256 fleetId,
        bytes calldata proof,
        bytes32 newCoordHash,
        uint64 newSectorId,
        uint32[3] calldata absDelta
    ) internal view returns (bool useFreeDeparture, uint256 fuelBurned, uint32 moveNonce) {
        IFleetRegistry.Fleet memory f =
            IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status != LastmoorKeys.STATUS_ACTIVE) revert FleetNotActive();
        if (f.durabilityBps < 2000) revert DurabilityTooLow();
        if (uint256(absDelta[0]) + uint256(absDelta[1]) + uint256(absDelta[2]) == 0) revert ZeroDistanceMove();

        _verifyMoveProof(proof, f.coordHash, newCoordHash, newSectorId, absDelta);

        useFreeDeparture = (
            f.sectorId == LastmoorKeys.MAIN_SECTOR_ID && newSectorId != LastmoorKeys.MAIN_SECTOR_ID
                && f.freeDepartures > 0
        );
        fuelBurned = useFreeDeparture ? 0 : quoteMoveFuel(absDelta);
        moveNonce = f.moveNonce;
    }

    function _storePendingMove(
        uint256 fleetId,
        bytes32 newCoordHash,
        uint64 newSectorId,
        uint64 travelDuration,
        uint64 gt,
        MoveExploreIntent calldata intent,
        bool hasIntent
    ) internal returns (uint64 arrivalGameTime) {
        arrivalGameTime = gt + travelDuration;
        uint64 targetRealTs = uint64(block.timestamp) + travelDuration + DRAND_PERIOD;
        uint64 targetDrandRound =
            targetRealTs > DRAND_GENESIS ? ((targetRealTs - DRAND_GENESIS) / DRAND_PERIOD) + 1 : 1;

        pendingMoves[fleetId] = PendingMove({
            player: msg.sender,
            newCoordHash: newCoordHash,
            newSectorId: newSectorId,
            arrivalGameTime: arrivalGameTime,
            targetDrandRound: targetDrandRound,
            gasEscrowWei: msg.value,
            maxGasPrice: hasIntent ? intent.maxGasPrice : 0,
            intentDeadline: hasIntent ? intent.deadline : 0,
            allowedSteps: hasIntent ? intent.allowedSteps : 0,
            moveCompleted: false,
            exploreFinalized: false,
            active: true
        });
    }

    function _verifyMoveProof(
        bytes calldata proof,
        bytes32 oldCoordHash,
        bytes32 newCoordHash,
        uint64 newSectorId,
        uint32[3] calldata absDelta
    ) internal view {
        address verifier = worldCore.modules(LastmoorKeys.MOVE_ABS_VERIFIER);
        bytes32[] memory pubInputs = new bytes32[](6);
        pubInputs[0] = oldCoordHash;
        pubInputs[1] = newCoordHash;
        pubInputs[2] = bytes32(uint256(newSectorId));
        pubInputs[3] = bytes32(uint256(absDelta[0]));
        pubInputs[4] = bytes32(uint256(absDelta[1]));
        pubInputs[5] = bytes32(uint256(absDelta[2]));
        if (!IVerifier(verifier).verify(proof, pubInputs)) revert InvalidMoveProof();
    }

    function _validateIntent(
        MoveExploreIntent calldata intent,
        bytes calldata sig,
        uint256 expectedFleetId,
        uint32 expectedNonce,
        bytes32 expectedCoordHash,
        uint64 gt
    ) internal view {
        if (
            intent.account != msg.sender || intent.fleetId != expectedFleetId
                || intent.moveNonce != expectedNonce || intent.targetCoordHash != expectedCoordHash
        ) {
            revert IntentMismatch();
        }
        if (gt > intent.deadline) revert IntentExpired();
        address signer = hashIntent(intent).recover(sig);
        if (signer != msg.sender) revert InvalidIntentSignature();
    }

    function _resolveExplore(PendingMove storage pm, bytes calldata drandSig)
        internal
        returns (ExploreOutcome outcome, uint256 discoveredId, uint256 purgedCount)
    {
        if (pm.newSectorId == LastmoorKeys.MAIN_SECTOR_ID) {
            return (ExploreOutcome.EMPTY, 0, 0);
        }
        uint256 roll = uint256(keccak256(abi.encodePacked(drandSig, pm.newCoordHash, pm.targetDrandRound))) % 10_000;

        uint256 t1 = weightNewPlanet;
        uint256 t2 = t1 + weightDerelictFleet;
        uint256 t3 = t2 + weightAbandonedPlanet;
        uint256 t4 = t3 + weightAbandonedStation;

        if (roll < t1) {
            address pmAddr = worldCore.modules(LastmoorKeys.PLANET_MANAGER);
            if (pmAddr != address(0)) {
                discoveredId = IPlanetManager(pmAddr).discoverPlanet(pm.player, pm.newCoordHash, pm.newSectorId);
            }
            return (ExploreOutcome.NEW_PLANET, discoveredId, 0);
        }
        if (roll < t2) {
            (discoveredId, purgedCount) =
                IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).popNextValidDerelict();
            return (discoveredId != 0 ? ExploreOutcome.DERELICT_FLEET : ExploreOutcome.EMPTY, discoveredId, purgedCount);
        }
        if (roll < t3) {
            return (ExploreOutcome.ABANDONED_PLANET, 0, 0);
        }
        if (roll < t4) {
            return (ExploreOutcome.ABANDONED_STATION, 0, 0);
        }
        return (ExploreOutcome.EMPTY, 0, 0);
    }

    function _sendEth(address to, uint256 amount) internal {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }
}
