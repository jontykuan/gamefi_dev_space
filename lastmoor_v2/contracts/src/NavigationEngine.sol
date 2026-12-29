// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IVerifier} from "./interfaces/IVerifier.sol";
import {IRandomnessBeacon} from "./interfaces/IRandomnessBeacon.sol";
import {
    IWorldCore,
    IResourceVault,
    IFleetRegistry,
    IPlanetManager,
    ICombatRadar,
    IEquipmentAndStations,
    INavigationEngine,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title NavigationEngine
/// @notice Hardened v2.3.1 Movement (`move_abs.nr`, 8 public inputs), spatial-lock gate, buy-and-burn 3-axis fuel,
///         EIP-712 intent, basefee-capped keeper gas escrow, pause/grace-gated selfFinalize, and drand explore
///         (including one-time Derelict Station spawns).
contract NavigationEngine is EIP712, INavigationEngine {
    using ECDSA for bytes32;

    enum ExploreOutcome {
        EMPTY,
        NEW_PLANET,
        DERELICT_FLEET,
        ABANDONED_PLANET,
        ABANDONED_STATION
    }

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
        uint256 maxEscrowWei;
        uint64 drandTargetOffset;
        uint64 deadline;
    }

    struct PendingMove {
        address player;
        bytes32 newCoordHash;
        uint64 newSectorId;
        uint64 arrivalGameTime;
        uint64 targetDrandRound;
        uint256 gasEscrowWei;
        uint256 maxGasPrice;
        uint64 intentDeadline;
        uint8 allowedSteps;
        bool moveCompleted;
        bool exploreFinalized;
        bool active;
    }

    bytes32 public constant MOVE_EXPLORE_INTENT_TYPEHASH = keccak256(
        "MoveExploreIntent(address account,uint256 fleetId,uint32 moveNonce,bytes32 targetCoordHash,uint8 allowedSteps,uint256 maxFuelCost,uint256 maxGasPrice,uint256 maxEscrowWei,uint64 drandTargetOffset,uint64 deadline)"
    );

    uint64 public constant DRAND_GENESIS = 1692803367;
    uint64 public constant DRAND_PERIOD = 3;
    uint64 public constant SELF_FINALIZE_GRACE = 1 hours;
    uint256 internal constant MAX_KEEPER_PRIORITY_FEE = 2 gwei;

    IWorldCore public immutable worldCore;

    uint64 public secondsPerUnit = 10;
    uint256 public keeperTipWei = 1e13;
    uint16 public weightNewPlanet = 3500;
    uint16 public weightDerelictFleet = 1000;
    uint16 public weightAbandonedPlanet = 500;
    uint16 public weightAbandonedStation = 500;

    mapping(uint256 => PendingMove) public pendingMoves;

    error GamePaused();
    error NotFleetOwner();
    error FleetNotActive();
    error FleetSpatiallyLocked();
    error PendingMoveAlreadyActive();
    error DurabilityTooLow();
    error ZeroDistanceMove();
    error InvalidMoveProof();
    error FuelCostExceedsMax();
    error EscrowRequiresIntent();
    error EscrowExceedsMax();
    error InvalidIntentSignature();
    error IntentExpired();
    error IntentMismatch();
    error MoveNotActive();
    error MoveAlreadyCompleted();
    error ArrivalNotReached();
    error MoveNotCompleted();
    error ExploreAlreadyFinalized();
    error OwnershipChanged();
    error EscrowNotStale();
    error StepNotAllowed();
    error GasPriceExceedsMax();
    error DrandRoundNotReached();
    error InvalidDrandSig();
    error EthTransferFailed();
    error SelfFinalizeTooEarly();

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
    event StaleEscrowRefunded(uint256 indexed fleetId, address indexed player, uint256 amountWei);

    modifier whenNotPaused() {
        _checkNotPaused();
        _;
    }

    function _checkNotPaused() internal view {
        if (worldCore.paused()) revert GamePaused();
    }

    constructor(address worldCore_) EIP712("LastmoorNavigation", "2.1") {
        worldCore = IWorldCore(worldCore_);
    }

    function hasPendingMove(uint256 fleetId) external view returns (bool) {
        return pendingMoves[fleetId].active;
    }

    function initiateMove(
        uint256 fleetId,
        bytes calldata proof,
        bytes32 newCoordHash,
        uint64 newSectorId,
        uint32[3] calldata absDelta,
        MoveExploreIntent calldata intent,
        bytes calldata sig
    ) external payable whenNotPaused {
        if (pendingMoves[fleetId].active) revert PendingMoveAlreadyActive();
        if (sig.length == 0 && msg.value > 0) revert EscrowRequiresIntent();
        (bool useFreeDeparture, uint256 fuelBurned, uint32 moveNonce) =
            _verifyAndChargeMove(fleetId, proof, newCoordHash, newSectorId, absDelta);

        if (sig.length > 0) {
            if (fuelBurned > intent.maxFuelCost) revert FuelCostExceedsMax();
            if (msg.value > intent.maxEscrowWei) revert EscrowExceedsMax();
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

    function completeMove(uint256 fleetId) external whenNotPaused {
        PendingMove storage pm = pendingMoves[fleetId];
        if (!pm.active) revert MoveNotActive();
        if (pm.moveCompleted) revert MoveAlreadyCompleted();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        if (fleets.getFleet(fleetId).owner != pm.player) revert OwnershipChanged();

        uint64 gt = worldCore.gameTime();
        if (gt < pm.arrivalGameTime) revert ArrivalNotReached();

        if (msg.sender != pm.player) {
            if ((pm.allowedSteps & STEP_COMPLETE_MOVE) == 0) revert StepNotAllowed();
            if (gt > pm.intentDeadline) revert IntentExpired();
        }

        pm.moveCompleted = true;
        fleets.completeFleetMove(fleetId, pm.newCoordHash, pm.newSectorId);

        emit MoveCompleted(fleetId, pm.newCoordHash, pm.newSectorId, msg.sender);
    }

    function finalizeExplore(uint256 fleetId, bytes calldata drandSig) external whenNotPaused {
        uint256 gasStart = gasleft();
        PendingMove storage pm = pendingMoves[fleetId];
        if (!pm.active) revert MoveNotActive();
        if (!pm.moveCompleted) revert MoveNotCompleted();
        if (pm.exploreFinalized) revert ExploreAlreadyFinalized();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        if (fleets.getFleet(fleetId).owner != pm.player) revert OwnershipChanged();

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

        bytes32 randomness = _obtainDrandRandomness(pm.targetDrandRound, drandSig);
        (ExploreOutcome outcome, uint256 discoveredId, uint256 purgedCount) = _resolveExplore(fleetId, pm, randomness);

        pm.exploreFinalized = true;
        pm.active = false;
        uint256 escrow = pm.gasEscrowWei;
        pm.gasEscrowWei = 0;

        (uint256 keeperPaid, uint256 playerRefund) =
            _settleEscrow(isKeeper, gasStart, escrow, pm.maxGasPrice, pm.player);

        emit ExploreFinalized(fleetId, outcome, discoveredId, purgedCount, msg.sender, keeperPaid, playerRefund);
    }

    /// @notice Safety exit: player settles own pending move/explore after grace window (not while paused).
    function selfFinalize(uint256 fleetId) external whenNotPaused {
        PendingMove storage pm = pendingMoves[fleetId];
        if (!pm.active) revert MoveNotActive();
        if (pm.player != msg.sender) revert NotFleetOwner();

        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        if (fleets.getFleet(fleetId).owner != pm.player) revert OwnershipChanged();

        uint64 gt = worldCore.gameTime();
        if (gt < pm.arrivalGameTime + SELF_FINALIZE_GRACE) revert SelfFinalizeTooEarly();

        if (!pm.moveCompleted) {
            pm.moveCompleted = true;
            fleets.completeFleetMove(fleetId, pm.newCoordHash, pm.newSectorId);
            emit MoveCompleted(fleetId, pm.newCoordHash, pm.newSectorId, msg.sender);
        }

        pm.exploreFinalized = true;
        pm.active = false;
        uint256 escrow = pm.gasEscrowWei;
        pm.gasEscrowWei = 0;

        // Burn forfeited escrow to dead address (always accepts ETH, avoids non-payable owner DoS)
        if (escrow > 0) {
            _sendEth(address(0x000000000000000000000000000000000000dEaD), escrow);
        }
        emit ExploreFinalized(fleetId, ExploreOutcome.EMPTY, 0, 0, msg.sender, escrow, 0);
    }

    event GMPendingMoveFinalized(uint256 indexed fleetId, address indexed player, uint256 escrowRefunded);

    /// @notice GM rescue: forcefully settles a stuck pendingMove, completes relocation, and refunds any ETH escrow to player.
    function gmForceFinalizePendingMove(uint256 fleetId) external {
        if (!worldCore.isGM(msg.sender)) revert NotFleetOwner();
        PendingMove storage pm = pendingMoves[fleetId];
        if (!pm.active) revert MoveNotActive();
        if (!pm.moveCompleted) {
            pm.moveCompleted = true;
            IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).completeFleetMove(
                fleetId, pm.newCoordHash, pm.newSectorId
            );
            emit MoveCompleted(fleetId, pm.newCoordHash, pm.newSectorId, msg.sender);
        }
        pm.exploreFinalized = true;
        pm.active = false;
        uint256 escrow = pm.gasEscrowWei;
        pm.gasEscrowWei = 0;
        if (escrow > 0) {
            _sendEth(pm.player, escrow);
        }
        emit GMPendingMoveFinalized(fleetId, pm.player, escrow);
    }

    /// @notice Reclaims 100% ETH escrow if fleet became derelict or ownership changed.
    function cancelStaleEscrow(uint256 fleetId) external {
        PendingMove storage pm = pendingMoves[fleetId];
        if (!pm.active) revert MoveNotActive();
        if (pm.player != msg.sender) revert NotFleetOwner();

        {
            address radar = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
            if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fleetId)) {
                revert FleetSpatiallyLocked();
            }
        }
        IFleetRegistry.Fleet memory f =
            IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(fleetId);
        if (f.owner == pm.player && f.status != LastmoorKeys.STATUS_DERELICT) revert EscrowNotStale();

        pm.active = false;
        uint256 escrow = pm.gasEscrowWei;
        pm.gasEscrowWei = 0;
        if (escrow > 0) {
            _sendEth(msg.sender, escrow);
        }
        emit StaleEscrowRefunded(fleetId, msg.sender, escrow);
    }

    function quoteMoveFuel(uint32[3] calldata absDelta) public view returns (uint256) {
        address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
        if (vault != address(0)) {
            return IResourceVault(vault).quoteAxisFuel(absDelta);
        }
        return (uint256(absDelta[0]) + uint256(absDelta[1]) + uint256(absDelta[2])) * 1e17;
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
                    intent.maxEscrowWei,
                    intent.drandTargetOffset,
                    intent.deadline
                )
            )
        );
    }

    function _settleEscrow(bool isKeeper, uint256 gasStart, uint256 escrow, uint256 maxGasPrice, address player)
        internal
        returns (uint256 keeperPaid, uint256 playerRefund)
    {
        playerRefund = escrow;
        if (isKeeper && escrow > 0) {
            uint256 gasUsed = gasStart - gasleft() + 35_000;
            if (gasUsed > 450_000) gasUsed = 450_000;
            uint256 cap = block.basefee + MAX_KEEPER_PRIORITY_FEE;
            if (maxGasPrice < cap) cap = maxGasPrice;
            uint256 effPrice = tx.gasprice < cap ? tx.gasprice : cap;
            uint256 reimbursement = gasUsed * effPrice + keeperTipWei;
            keeperPaid = reimbursement > escrow ? escrow : reimbursement;
            playerRefund = escrow - keeperPaid;
            _sendEth(msg.sender, keeperPaid);
        }
        if (playerRefund > 0) {
            _sendEth(player, playerRefund);
        }
    }

    function _verifyAndChargeMove(
        uint256 fleetId,
        bytes calldata proof,
        bytes32 newCoordHash,
        uint64 newSectorId,
        uint32[3] calldata absDelta
    ) internal returns (bool useFreeDeparture, uint256 fuelBurned, uint32 moveNonce) {
        IFleetRegistry.Fleet memory f =
            IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).getFleet(fleetId);
        if (f.owner != msg.sender) revert NotFleetOwner();
        if (f.status != LastmoorKeys.STATUS_ACTIVE) revert FleetNotActive();
        if (f.durabilityBps < 2000) revert DurabilityTooLow();
        {
            address radarAddr = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
            if (radarAddr != address(0) && ICombatRadar(radarAddr).hasActiveSpatialLock(fleetId)) {
                revert FleetSpatiallyLocked();
            }
        }

        uint256 manhattan = uint256(absDelta[0]) + uint256(absDelta[1]) + uint256(absDelta[2]);
        if (manhattan == 0) revert ZeroDistanceMove();

        {
            bytes32[] memory pubInputs = new bytes32[](8);
            pubInputs[0] = f.coordHash;
            pubInputs[1] = newCoordHash;
            pubInputs[2] = bytes32(uint256(newSectorId));
            pubInputs[3] = bytes32(uint256(absDelta[0]));
            pubInputs[4] = bytes32(uint256(absDelta[1]));
            pubInputs[5] = bytes32(uint256(absDelta[2]));
            pubInputs[6] = bytes32(fleetId);
            pubInputs[7] = bytes32(uint256(f.moveNonce));
            if (!IVerifier(worldCore.modules(LastmoorKeys.MOVE_ABS_VERIFIER)).verify(proof, pubInputs)) {
                revert InvalidMoveProof();
            }
        }

        useFreeDeparture = (f.freeDepartures > 0 && manhattan <= LastmoorKeys.MAX_FREE_DEPARTURE_MANHATTAN);
        if (!useFreeDeparture) {
            address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
            if (vault != address(0)) {
                fuelBurned = IResourceVault(vault).buyAndBurnAxes(msg.sender, absDelta);
            } else {
                fuelBurned = quoteMoveFuel(absDelta);
            }
        }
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
        uint64 baseRound = targetRealTs > DRAND_GENESIS ? ((targetRealTs - DRAND_GENESIS) / DRAND_PERIOD) + 1 : 1;
        uint64 targetDrandRound = hasIntent ? baseRound + intent.drandTargetOffset : baseRound;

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
        if (hashIntent(intent).recover(sig) != msg.sender) revert InvalidIntentSignature();
    }

    function _obtainDrandRandomness(uint64 round, bytes calldata drandSig) internal returns (bytes32) {
        address beacon = worldCore.modules(LastmoorKeys.DRAND_BEACON);
        if (beacon != address(0)) {
            (bytes32 rand, bool fulfilled) = IRandomnessBeacon(beacon).getRandomness(round);
            if (fulfilled) return rand;
            return IRandomnessBeacon(beacon).fulfillOrGet(round, drandSig);
        }
        if (drandSig.length == 0) revert InvalidDrandSig();
        return keccak256(abi.encodePacked(drandSig, round));
    }

    function _resolveExplore(uint256 fleetId, PendingMove storage pm, bytes32 randomness)
        internal
        returns (ExploreOutcome outcome, uint256 discoveredId, uint256 purgedCount)
    {
        if (pm.newSectorId == LastmoorKeys.MAIN_SECTOR_ID) {
            return (ExploreOutcome.EMPTY, 0, 0);
        }
        uint256 roll = uint256(keccak256(abi.encodePacked(randomness, pm.newCoordHash))) % 10_000;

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
            uint8 foundTier;
            (discoveredId, foundTier, purgedCount) =
                IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).popNextValidDerelict();
            address vault = worldCore.modules(LastmoorKeys.RESOURCE_VAULT);
            if (discoveredId != 0 && foundTier >= 2 && vault != address(0)) {
                IResourceVault(vault).creditFleetCargo(fleetId, LastmoorKeys.ID_HEX_STEEL, uint256(foundTier) * 50e18);
            }
            return (discoveredId != 0 ? ExploreOutcome.DERELICT_FLEET : ExploreOutcome.EMPTY, discoveredId, purgedCount);
        }
        if (roll < t3) {
            return (ExploreOutcome.ABANDONED_PLANET, 0, 0);
        }
        if (roll < t4) {
            address eqAddr = worldCore.modules(LastmoorKeys.EQUIPMENT_AND_STATIONS);
            if (eqAddr != address(0)) {
                discoveredId = IEquipmentAndStations(eqAddr).spawnDerelictStation(pm.newCoordHash, pm.newSectorId);
            }
            return (ExploreOutcome.ABANDONED_STATION, discoveredId, 0);
        }
        return (ExploreOutcome.EMPTY, 0, 0);
    }

    function _sendEth(address to, uint256 amount) internal {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }
}
