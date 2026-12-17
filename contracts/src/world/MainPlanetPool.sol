// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {ICargoLedger} from "../interfaces/ICargoLedger.sol";
import {CargoLedger} from "../core/CargoLedger.sol";
import {PioneerShipNFT} from "../core/PioneerShipNFT.sol";
import {FuelToken} from "../core/FuelToken.sol";
import {GameConfig} from "../core/GameConfig.sol";

/// @title MainPlanetPool
/// @notice Starting home-planet finite resource pool with Pioneer-only single-ship mining,
///         lazy 10% pool regeneration, integer age-decay formula, and guarded abandon-reset (G-04b).
///         - One ship per wallet, strictly restricted to the wallet's Pioneer Ship fleet.
///         - Integer age decay (PRD v5.7.2): `rate = baseRate * H / (H + ageBlocks)`, H = 1,296,000.
///         - Abandon-reset precondition: caller must have zero Active/InTransit (non-Derelict) fleets;
///           all fleet cargo and unclaimed main-pool rewards are zeroed before resetting `createdBlock`.
contract MainPlanetPool is Ownable {
    struct MinerSession {
        uint256 fleetId;
        uint64 startedAt;
        uint64 lastClaimAt;
        bool active;
    }

    uint256 public constant BPS_DENOMINATOR = 10_000;

    PioneerShipNFT public immutable pioneerShip;
    IFleetState public immutable fleetState;
    FuelToken public immutable fuel;
    ICargoLedger public immutable cargoLedger;
    GameConfig public immutable gameConfig;

    uint256 public poolReserve;
    uint64 public lastPoolUpdateAt;
    bool public boundOutputEnabled;

    mapping(address => uint256) public accountCreatedBlock;
    mapping(address => MinerSession) public miners;

    error UnauthorizedFleetOwner(uint256 fleetId);
    error OnlyPioneerFleetAllowed(uint256 fleetId);
    error AlreadyMiningInMainPool(address player);
    error NotMiningInMainPool(address player);
    error FleetNotEligibleToMine(uint256 fleetId, IFleetState.FleetState currentState);
    error ActiveFleetsRemaining(address player, uint256 activeCount);

    event MainPoolMiningStarted(address indexed player, uint256 indexed fleetId, uint256 createdBlock);
    event MainPoolMiningStopped(address indexed player, uint256 indexed fleetId);
    event MainPoolRewardClaimed(
        address indexed player, uint256 indexed fleetId, uint256 reward, uint256 remainingPoolReserve
    );
    event AccountAbandonedAndReset(address indexed player, uint256 newCreatedBlock, uint256 forfeitedPendingReward);

    constructor(
        address _pioneerShip,
        address _fleetState,
        address _fuel,
        address _cargoLedger,
        address _gameConfig
    ) Ownable(msg.sender) {
        pioneerShip = PioneerShipNFT(_pioneerShip);
        fleetState = IFleetState(_fleetState);
        fuel = FuelToken(_fuel);
        cargoLedger = ICargoLedger(_cargoLedger);
        gameConfig = GameConfig(_gameConfig);

        poolReserve = gameConfig.mainPoolTotalCapacity();
        lastPoolUpdateAt = uint64(block.timestamp);
    }

    /// @notice Pure lazy view of current main-pool reserve including 10% base-rate regeneration.
    function setBoundOutputEnabled(bool enabled) external onlyOwner {
        boundOutputEnabled = enabled;
    }

    function currentPoolReserve() public view returns (uint256) {
        uint256 totalCap = gameConfig.mainPoolTotalCapacity();
        if (block.timestamp <= lastPoolUpdateAt) {
            return Math.min(poolReserve, totalCap);
        }
        uint256 elapsed = block.timestamp - uint256(lastPoolUpdateAt);
        uint256 baseRate = gameConfig.mainPoolBaseRatePerHour();
        uint256 regenBps = gameConfig.mainPoolRegenBps();
        uint256 regenPerHour = (baseRate * regenBps) / BPS_DENOMINATOR;
        uint256 regenerated = (regenPerHour * elapsed) / 1 hours;
        return Math.min(totalCap, poolReserve + regenerated);
    }

    /// @notice Observable view (PRD v5.7.2): `rate = baseRate * H / (H + ageBlocks)` using pure integer math.
    function getCurrentMainPoolRate(address player) public view returns (uint256) {
        uint256 baseRate = gameConfig.mainPoolBaseRatePerHour();
        uint256 halfLife = gameConfig.getConfig().halfLifeBlocks;
        uint256 created = accountCreatedBlock[player];
        if (created == 0 || block.number <= created || halfLife == 0) {
            return baseRate;
        }
        uint256 ageBlocks = block.number - created;
        return (baseRate * halfLife) / (halfLife + ageBlocks);
    }

    /// @notice Pure lazy view of pending main-pool reward for `player`, capped by live pool reserve.
    function pendingMainPoolReward(address player) public view returns (uint256) {
        MinerSession memory s = miners[player];
        if (!s.active || block.timestamp <= s.lastClaimAt) return 0;
        uint256 elapsed = block.timestamp - uint256(s.lastClaimAt);
        uint256 rate = getCurrentMainPoolRate(player);
        uint256 rawReward = (rate * elapsed) / 1 hours;
        return Math.min(rawReward, currentPoolReserve());
    }

    /// @notice Starts main-pool mining: one ship per wallet, strictly restricted to the caller's Pioneer Ship fleet.
    function startMining(uint256 fleetId) external {
        if (miners[msg.sender].active) revert AlreadyMiningInMainPool(msg.sender);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);

        uint256 pioneerToken = pioneerShip.pioneerTokenOf(msg.sender);
        uint256 pioneerFleet = pioneerShip.pioneerFleetOf(msg.sender);
        if (pioneerToken == 0 || fleetId != pioneerFleet) {
            revert OnlyPioneerFleetAllowed(fleetId);
        }

        if (info.state == IFleetState.FleetState.Stealth) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        } else if (info.state != IFleetState.FleetState.IdleExposed) {
            revert FleetNotEligibleToMine(fleetId, info.state);
        }

        _syncPool();

        if (accountCreatedBlock[msg.sender] == 0) {
            accountCreatedBlock[msg.sender] = block.number;
        }

        uint64 nowTs = uint64(block.timestamp);
        miners[msg.sender] = MinerSession({
            fleetId: fleetId,
            startedAt: nowTs,
            lastClaimAt: nowTs,
            active: true
        });

        fleetState.touchAction(fleetId);
        emit MainPoolMiningStarted(msg.sender, fleetId, accountCreatedBlock[msg.sender]);
    }

    /// @notice Claims accrued main-pool yield (minted as FUEL representing ~18 FUEL/hr mixed value).
    function claimMainPoolReward() external returns (uint256 reward) {
        MinerSession storage s = miners[msg.sender];
        if (!s.active) revert NotMiningInMainPool(msg.sender);

        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(s.fleetId);
        if (info.state != IFleetState.FleetState.IdleExposed) {
            revert FleetNotEligibleToMine(s.fleetId, info.state);
        }

        _syncPool();
        uint256 elapsed = block.timestamp > s.lastClaimAt ? block.timestamp - uint256(s.lastClaimAt) : 0;
        uint256 rate = getCurrentMainPoolRate(msg.sender);
        uint256 rawReward = (rate * elapsed) / 1 hours;
        reward = Math.min(rawReward, poolReserve);

        s.lastClaimAt = uint64(block.timestamp);
        if (reward > 0) {
            poolReserve -= reward;
            if (boundOutputEnabled) {
                CargoLedger(address(cargoLedger)).creditBound(msg.sender, 0, reward);
            } else {
                fuel.mint(msg.sender, reward);
            }
        }

        fleetState.touchAction(s.fleetId);
        emit MainPoolRewardClaimed(msg.sender, s.fleetId, reward, poolReserve);
    }

    function stopMining() external {
        MinerSession storage s = miners[msg.sender];
        if (!s.active) revert NotMiningInMainPool(msg.sender);
        uint256 fid = s.fleetId;
        delete miners[msg.sender];
        emit MainPoolMiningStopped(msg.sender, fid);
    }

    /// @notice Abandon-reset (PRD v5.7.2): resets `accountCreatedBlock` to recover base rate ONLY when
    ///         caller has zero Active/InTransit (non-Derelict) fleets; zeroes all fleet cargo & forfeits unclaimed yield.
    function abandonAndResetAccount() external {
        uint256 activeCount = fleetState.getActiveFleetCount(msg.sender);
        if (activeCount > 0) {
            revert ActiveFleetsRemaining(msg.sender, activeCount);
        }

        // Zero all remaining internal fleet cargo across all owned fleets
        uint256[] memory fleetIds = fleetState.getOwnerFleets(msg.sender);
        for (uint256 i = 0; i < fleetIds.length; ++i) {
            cargoLedger.clearFleetCargo(fleetIds[i]);
        }

        // Forfeit / zero any unclaimed main-pool reward
        uint256 forfeited = pendingMainPoolReward(msg.sender);
        if (miners[msg.sender].active) {
            delete miners[msg.sender];
        }

        // Reset account age to current block
        accountCreatedBlock[msg.sender] = block.number;
        emit AccountAbandonedAndReset(msg.sender, block.number, forfeited);
    }

    function _syncPool() internal {
        poolReserve = currentPoolReserve();
        lastPoolUpdateAt = uint64(block.timestamp);
    }
}
