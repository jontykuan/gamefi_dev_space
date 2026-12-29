// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    IWorldCore,
    IResourceVault,
    IShipRegistry,
    IFleetRegistry,
    IPlanetManager,
    IFuelEconomy,
    ICombatRadar,
    IMiningStakeManager,
    LastmoorKeys
} from "./interfaces/ILastmoorV2.sol";

/// @title MiningStakeManager
/// @notice Hardened v2.3.1 Planet FUEL-Reserve Auto-Mining + Staking Efficiency Boost & Tax (K Rulings #3 & #4):
///         - Planet owner funds `planetFuelReserve[planetId]` (NO hard minimum gate for staking; inspect before staking)
///         - Planet burns FUEL from reserve to auto-mine mineral vein; halts cleanly when reserve == 0
///         - Staked non-Pioneer ships boost planet efficiency (+20% each, max 20 ships), share boosted output minus
///           `miningTaxBps`, while own-planet base output & tax credit directly via `claimPlanetAutoMine`
///         - `recallShip` ALWAYS charges FUEL fee (even on own planet!) and requires fleet at planet (no teleportation).
contract MiningStakeManager is IMiningStakeManager {
    struct StakeInfo {
        address owner;
        uint256 planetId;
        uint256 resourceId;
        uint256 weight;
        uint256 rewardDebt;
        uint64 startedAt;
        bool active;
    }

    IWorldCore public immutable worldCore;

    uint256 public constant BASE_AUTO_RATE_PER_SEC = 1e15; // 3.6e18 / hour per miningLv
    uint256 public constant BASE_FUEL_BURN_PER_SEC = 1e15; // 3.6e18 FUEL / hour per miningLv
    uint256 public constant BOOST_PER_SHIP_BPS = 2_000; // +20% efficiency per staked ship
    uint256 public constant MAX_STAKED_SHIPS_PER_PLANET = 20;
    uint256 public constant RECALL_BASE_FUEL = 10e18;
    uint256 public constant RECALL_FUEL_PER_HOUR = 1e18;
    uint256 public constant MAX_RECALL_FUEL = 200e18;
    uint256 internal constant ACC_PRECISION = 1e18;

    mapping(uint256 => uint256) public planetFuelReserve;
    mapping(uint256 => uint64) public lastAutoMineAt;
    mapping(uint256 => uint256) public accMineralPerShare;
    mapping(uint256 => uint256) public pendingAutoMine;
    mapping(uint256 => uint256) public planetStakedShipCount;
    mapping(uint256 => uint256) public planetTotalStakeWeight;
    mapping(uint256 => StakeInfo) private _stakes;

    error GamePaused();
    error Unauthorized();
    error InvalidAmount();
    error NotShipOwner();
    error PioneerCannotStake();
    error ShipUnavailable();
    error FleetNotAtPlanet();
    error FleetSpatiallyLocked();
    error FuelExtractorRequired();
    error PlanetStakeFull();
    error NotStaked();

    event PlanetFuelDeposited(uint256 indexed planetId, address indexed owner, uint256 amount, uint256 newReserve);
    event PlanetFuelWithdrawn(uint256 indexed planetId, address indexed owner, uint256 amount, uint256 newReserve);
    event PlanetAutoMineClaimed(uint256 indexed planetId, address indexed owner, uint256 resourceId, uint256 amount);
    event ShipStaked(uint256 indexed shipId, address indexed owner, uint256 indexed planetId, uint256 weight);
    event ShipRecalled(
        uint256 indexed shipId,
        address indexed owner,
        uint256 indexed planetId,
        uint256 netYield,
        uint256 fuelFeePaid,
        address feeRecipient
    );

    modifier whenNotPaused() {
        if (worldCore.paused()) revert GamePaused();
        _;
    }

    constructor(address worldCore_) {
        worldCore = IWorldCore(worldCore_);
    }

    function getStake(uint256 shipId) external view returns (StakeInfo memory) {
        return _stakes[shipId];
    }

    function checkpointPlanet(uint256 planetId) external {
        _checkpointPlanet(planetId);
    }

    /// @notice Planet owner deposits FUEL into planet auto-mining reserve (no hard minimum).
    function depositPlanetFuel(uint256 planetId, uint256 amount) external whenNotPaused {
        if (amount == 0) revert InvalidAmount();
        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        if (planets.ownerOf(planetId) != msg.sender) revert Unauthorized();
        _checkpointPlanet(planetId);

        IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
            .burnResource(msg.sender, LastmoorKeys.ID_FUEL, amount);
        planetFuelReserve[planetId] += amount;
        emit PlanetFuelDeposited(planetId, msg.sender, amount, planetFuelReserve[planetId]);
    }

    /// @notice Planet owner withdraws unused FUEL from planet reserve.
    function withdrawPlanetFuel(uint256 planetId, uint256 amount) external whenNotPaused {
        if (amount == 0) revert InvalidAmount();
        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        if (planets.ownerOf(planetId) != msg.sender) revert Unauthorized();
        _checkpointPlanet(planetId);
        if (planetFuelReserve[planetId] < amount) revert InvalidAmount();

        planetFuelReserve[planetId] -= amount;
        IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT))
            .mintResource(msg.sender, LastmoorKeys.ID_FUEL, amount);
        emit PlanetFuelWithdrawn(planetId, msg.sender, amount, planetFuelReserve[planetId]);
    }

    /// @notice Planet owner claims accrued auto-mined minerals + staking mining tax directly to wallet (K Ruling #3 & #4).
    function claimPlanetAutoMine(uint256 planetId) external whenNotPaused returns (uint256 claimed) {
        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        if (planets.ownerOf(planetId) != msg.sender) revert Unauthorized();
        _checkpointPlanet(planetId);

        claimed = pendingAutoMine[planetId];
        if (claimed == 0) return 0;
        pendingAutoMine[planetId] = 0;

        uint256 rid = _planetMineralId(planetId);
        IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT)).mintResource(msg.sender, rid, claimed);
        emit PlanetAutoMineClaimed(planetId, msg.sender, rid, claimed);
    }

    /// @notice Stake non-Pioneer ship to boost planet auto-mining efficiency & earn taxed share.
    ///         NO hard minimum FUEL reserve gate — players inspect `planetFuelReserve(planetId)` themselves (K Ruling #4).
    function stakeShip(uint256 shipId, uint256 planetId) external whenNotPaused {
        IShipRegistry ships = IShipRegistry(worldCore.modules(LastmoorKeys.SHIP_REGISTRY));
        if (ships.ownerOf(shipId) != msg.sender) revert NotShipOwner();
        IShipRegistry.Ship memory s = ships.getShip(shipId);
        if (s.shipType == LastmoorKeys.SHIP_PIONEER) revert PioneerCannotStake();
        if (s.stakedPlanetId != 0 || ships.isShipLocked(shipId) || ships.isDisabled(shipId)) revert ShipUnavailable();
        if (planetStakedShipCount[planetId] >= MAX_STAKED_SHIPS_PER_PLANET) revert PlanetStakeFull();

        uint256 fid = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY)).ownerFleetId(msg.sender);
        if (fid == 0) revert FleetNotAtPlanet();
        address radar = worldCore.modules(LastmoorKeys.COMBAT_RADAR);
        if (radar != address(0) && ICombatRadar(radar).hasActiveSpatialLock(fid)) revert FleetSpatiallyLocked();

        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        (uint256 dockedPlanet,, bool docked) = planets.getDockSession(fid);
        if (!docked || dockedPlanet != planetId) revert FleetNotAtPlanet();

        IFuelEconomy fuelEco = IFuelEconomy(worldCore.modules(LastmoorKeys.FUEL_ECONOMY));
        if (address(fuelEco) == address(0) || fuelEco.fuelExtractorLevel(planetId) == 0) {
            revert FuelExtractorRequired();
        }

        _checkpointPlanet(planetId);

        uint256 weight = 1 + uint256(s.cargoCap) / 800;
        planetStakedShipCount[planetId] += 1;
        planetTotalStakeWeight[planetId] += weight;

        uint256 rid = _planetMineralId(planetId);
        _stakes[shipId] = StakeInfo({
            owner: msg.sender,
            planetId: planetId,
            resourceId: rid,
            weight: weight,
            rewardDebt: (weight * accMineralPerShare[planetId]) / ACC_PRECISION,
            startedAt: worldCore.gameTime(),
            active: true
        });

        ships.stakeShipForMining(msg.sender, shipId, uint64(planetId));
        emit ShipStaked(shipId, msg.sender, planetId, weight);
    }

    /// @notice Recall staked ship back to fleet: ALWAYS pays FUEL fee (even on own planet! K Ruling #3)
    ///         and requires caller's fleet to be docked at (or at same coordHash as) the planet (no cargo teleport).
    event GMShipUnstaked(uint256 indexed shipId, address indexed owner, uint256 planetId);

    /// @notice GM rescue: forcefully unstakes a stuck mining ship with zero FUEL fee.
    function gmForceUnstakeShip(uint256 shipId) external {
        if (!worldCore.isGM(msg.sender)) revert NotStaked();
        StakeInfo memory st = _stakes[shipId];
        if (!st.active) revert NotStaked();
        delete _stakes[shipId];
        if (planetStakedShipCount[st.planetId] > 0) planetStakedShipCount[st.planetId] -= 1;
        if (planetTotalStakeWeight[st.planetId] >= st.weight) {
            planetTotalStakeWeight[st.planetId] -= st.weight;
        } else {
            planetTotalStakeWeight[st.planetId] = 0;
        }
        IShipRegistry(worldCore.modules(LastmoorKeys.SHIP_REGISTRY)).unstakeShipFromMining(st.owner, shipId);
        emit GMShipUnstaked(shipId, st.owner, st.planetId);
    }

    function recallShip(uint256 shipId) external whenNotPaused returns (uint256 netYield, uint256 fuelFee) {
        StakeInfo memory st = _stakes[shipId];
        if (!st.active || st.owner != msg.sender) revert NotStaked();

        uint256 fid = _requireFleetAtPlanetForRecall(msg.sender, st.planetId);
        _checkpointPlanet(st.planetId);

        uint256 accumulated = (st.weight * accMineralPerShare[st.planetId]) / ACC_PRECISION;
        netYield = accumulated > st.rewardDebt ? accumulated - st.rewardDebt : 0;

        delete _stakes[shipId];
        if (planetStakedShipCount[st.planetId] > 0) planetStakedShipCount[st.planetId] -= 1;
        if (planetTotalStakeWeight[st.planetId] >= st.weight) {
            planetTotalStakeWeight[st.planetId] -= st.weight;
        } else {
            planetTotalStakeWeight[st.planetId] = 0;
        }

        uint64 gt = worldCore.gameTime();
        uint256 elapsed = gt > st.startedAt ? uint256(gt - st.startedAt) : 0;
        fuelFee = RECALL_BASE_FUEL + (elapsed / 3600) * RECALL_FUEL_PER_HOUR;
        if (fuelFee > MAX_RECALL_FUEL) fuelFee = MAX_RECALL_FUEL;

        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        address planetOwner = planets.ownerOf(st.planetId);
        IResourceVault vault = IResourceVault(worldCore.modules(LastmoorKeys.RESOURCE_VAULT));

        // K Ruling #3: Own-planet recall STILL pays FUEL fee (burned); external recall pays planet owner
        if (planetOwner == msg.sender) {
            vault.burnResource(msg.sender, LastmoorKeys.ID_FUEL, fuelFee);
        } else {
            vault.transferResource(msg.sender, planetOwner, LastmoorKeys.ID_FUEL, fuelFee);
        }

        IShipRegistry(worldCore.modules(LastmoorKeys.SHIP_REGISTRY)).unstakeShipFromMining(msg.sender, shipId);

        if (netYield > 0) {
            vault.creditFleetCargo(fid, st.resourceId, netYield);
        }

        emit ShipRecalled(shipId, msg.sender, st.planetId, netYield, fuelFee, planetOwner);
    }

    // ─── Internal Helpers (Decomposed for via_ir = false stack safety) ───

    function _checkpointPlanet(uint256 planetId) internal {
        uint64 gt = worldCore.gameTime();
        uint64 last = lastAutoMineAt[planetId];
        lastAutoMineAt[planetId] = gt;
        if (last == 0 || gt <= last) return;

        uint256 reserve = planetFuelReserve[planetId];
        if (reserve == 0) return;

        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        uint8 miningLv = planets.getPlanetBuildingLevel(planetId, LastmoorKeys.LINE_MINING);
        if (miningLv == 0) return;

        uint256 burnRate = BASE_FUEL_BURN_PER_SEC * uint256(miningLv);
        uint256 actualDt = uint256(gt - last);
        uint256 maxDt = reserve / burnRate;
        if (maxDt < actualDt) actualDt = maxDt;
        if (actualDt == 0) return;

        uint256 effBps = 10_000 + planetStakedShipCount[planetId] * BOOST_PER_SHIP_BPS;
        uint256 rawTotal = (BASE_AUTO_RATE_PER_SEC * uint256(miningLv) * actualDt * effBps) / 10_000;
        if (rawTotal == 0) return;

        uint256 totalYield = planets.consumeVein(planetId, rawTotal);
        if (totalYield == 0) return;

        _deductFuelReserve(planetId, actualDt * burnRate, totalYield, rawTotal);
        _distributeAutoMineYield(planetId, planets, totalYield, effBps);
    }

    function _deductFuelReserve(uint256 planetId, uint256 fullFuel, uint256 totalYield, uint256 rawTotal) internal {
        uint256 reserve = planetFuelReserve[planetId];
        uint256 fuelUsed = totalYield == rawTotal ? fullFuel : (fullFuel * totalYield + rawTotal - 1) / rawTotal;
        planetFuelReserve[planetId] = fuelUsed >= reserve ? 0 : reserve - fuelUsed;
    }

    function _distributeAutoMineYield(uint256 planetId, IPlanetManager planets, uint256 totalYield, uint256 effBps) internal {
        uint256 ownerBase = (totalYield * 10_000) / effBps;
        uint256 stakerGross = totalYield - ownerBase;
        uint256 tax = (stakerGross * planets.getPlanetMiningTaxBps(planetId)) / 10_000;
        pendingAutoMine[planetId] += ownerBase + tax;

        uint256 totalWeight = planetTotalStakeWeight[planetId];
        if (totalWeight > 0 && stakerGross > tax) {
            accMineralPerShare[planetId] += ((stakerGross - tax) * ACC_PRECISION) / totalWeight;
        }
    }

    function _requireFleetAtPlanetForRecall(address player, uint256 planetId) internal view returns (uint256 fid) {
        IFleetRegistry fleets = IFleetRegistry(worldCore.modules(LastmoorKeys.FLEET_REGISTRY));
        fid = fleets.ownerFleetId(player);
        if (fid == 0) revert FleetNotAtPlanet();
        IPlanetManager planets = IPlanetManager(worldCore.modules(LastmoorKeys.PLANET_MANAGER));
        (uint256 dockedPid,, bool docked) = planets.getDockSession(fid);
        if (docked && dockedPid == planetId) return fid;
        // Deadlock safety when berths are full: allow recall if fleet is hovering at exact planet coordHash
        IFleetRegistry.Fleet memory f = fleets.getFleet(fid);
        bytes32 pHash = planets.getPlanetCoordHash(planetId);
        if (pHash != bytes32(0) && f.coordHash == pHash && f.status != LastmoorKeys.STATUS_MOVING) {
            return fid;
        }
        revert FleetNotAtPlanet();
    }

    function _planetMineralId(uint256 planetId) internal view returns (uint256 rid) {
        address fuelMod = worldCore.modules(LastmoorKeys.FUEL_ECONOMY);
        rid = fuelMod != address(0) ? IFuelEconomy(fuelMod).planetResourceType(planetId) : LastmoorKeys.ID_SILICON_IRON;
        if (rid == 0) rid = LastmoorKeys.ID_SILICON_IRON;
    }
}
