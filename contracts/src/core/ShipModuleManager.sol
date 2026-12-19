// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IFleetState} from "../interfaces/IFleetState.sol";
import {IFleetRoster} from "../interfaces/IFleetRoster.sol";
import {ICoordHasher} from "../interfaces/ICoordHasher.sol";
import {CargoLedger} from "./CargoLedger.sol";
import {ShipHullRegistry} from "./ShipHullRegistry.sol";
import {FuelToken} from "./FuelToken.sol";
import {DirectionTokens} from "./DirectionTokens.sol";
import {PlanetNFT} from "../world/PlanetNFT.sol";
import {CombatMath} from "../libraries/CombatMath.sol";

/// @title ShipModuleManager
/// @notice Ship module equip/unequip (bound to fleet, outside 16-slot cargo), pre-filled emergency tow (50 FUEL,
///         bound-first), Poseidon2 origin-verified distance balance (1.3x-1.5x * shipCount), TowImpounded state
///         (occupies zero berths, blocks unload/trade/abandon until paid; Pioneer exempt from T2),
///         20-30% beacon profit-share hook, and GravityWaveRadar module enforcement (R-03, PRD v5.8).
interface IPlanetDockingBerthReleaseSMM {
    function releaseDerelictBerth(uint256 fleetId) external;
}

contract ShipModuleManager is Ownable {
    uint8 public constant MODULE_TOW = 1;
    uint8 public constant MODULE_RADAR = 2;

    uint16 public constant RES_HEX_STEEL = 4; // T2 material for warship tow balance (Pioneer exempt)
    uint256 public constant TOW_PREFILL_FUEL = 50e18;
    uint256 public constant MODULE_TOW_INSTALL_COST = 25e18;
    uint256 public constant MODULE_RADAR_INSTALL_COST = 50e18;
    uint256 public constant FUEL_PER_DISTANCE_UNIT = 5e16; // 0.05 FUEL/unit (matches FleetStateMachine)
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint16 public constant MIN_TOW_MULTIPLIER_BPS = 13_000; // 1.3x
    uint16 public constant MAX_TOW_MULTIPLIER_BPS = 15_000; // 1.5x
    uint16 public constant MIN_BEACON_SHARE_BPS = 2_000; // 20%
    uint16 public constant MAX_BEACON_SHARE_BPS = 3_000; // 30%

    struct PlanetCoord {
        int32 x;
        int32 y;
        int32 z;
        uint32 sectorId;
        bytes32 coordHash;
        bool registered;
    }

    struct ImpoundRecord {
        bool active;
        uint256 distance;
        uint256 shipCount;
        uint256 fuelDue;
        uint256 hexSteelDue;
        uint256 beaconPlanetId;
        address beaconOwner;
        uint64 impoundedAt;
        uint16 lockedEmergencyDockTaxBps;
    }

    IFleetState public immutable fleetState;
    CargoLedger public immutable cargoLedger;
    ShipHullRegistry public immutable shipHullRegistry;
    FuelToken public immutable fuelToken;
    DirectionTokens public immutable resourceTokens;

    IFleetRoster public fleetRoster;
    ICoordHasher public coordHasher;
    PlanetNFT public planets;
    address public planetDocking;

    uint16 public towBalanceMultiplierBps = 14_000; // 1.4x default (within 1.3x-1.5x)
    uint16 public beaconShareBps = 2_500; // 25% default (within 20%-30%)
    // S-16: Planet-owner customizable Emergency Docking Tax (緊急停泊稅, 0..MAX_BEACON_SHARE_BPS)
    mapping(uint256 => uint16) public planetEmergencyDockTaxBps;
    mapping(uint256 => bool) public planetEmergencyDockTaxCustom;

    // fleetId => installed slot count
    mapping(uint256 => uint8) public usedModuleSlots;
    // fleetId => moduleType => installed count
    mapping(uint256 => mapping(uint8 => uint8)) public installedModuleCount;
    // fleetId => tow module pre-filled with 50 FUEL
    mapping(uint256 => bool) public towCharged;
    // owner => count of equipped radar modules across fleets (O(1) GravityWaveRadar check)
    mapping(address => uint256) public ownerRadarCount;
    // fleetId => TowImpounded state
    mapping(uint256 => ImpoundRecord) private _impounds;
    // owner => count of currently impounded fleets
    mapping(address => uint256) public ownerImpoundedCount;
    // planetId => registered destination coordinates for distance calculation
    mapping(uint256 => PlanetCoord) public planetCoords;

    error InvalidModuleType(uint8 moduleType);
    error UnauthorizedFleetOwner(uint256 fleetId);
    error FleetMustBeDocked(uint256 fleetId);
    error ModuleSlotsExceeded(uint256 fleetId, uint8 used, uint8 maxSlots);
    error TowModuleAlreadyEquipped(uint256 fleetId);
    error PioneerCannotEquipRadar(uint256 fleetId);
    error ModuleNotInstalled(uint256 fleetId, uint8 moduleType);
    error TowModuleAlreadyCharged(uint256 fleetId);
    error TowModuleNotCharged(uint256 fleetId);
    error TowForbiddenInState(uint256 fleetId, IFleetState.FleetState currentState);
    error TowForbiddenDuringImmunity(uint256 fleetId, uint64 immuneUntil);
    error FleetAlreadyImpounded(uint256 fleetId);
    error FleetNotImpounded(uint256 fleetId);
    error FleetIsTowImpounded(uint256 fleetId);
    error InvalidOriginCoordHash(uint256 fleetId);
    error InvalidMultiplierBps(uint16 bps);
    error InvalidBeaconShareBps(uint16 bps);
    error OnlyPlanetOwner(address caller, uint256 planetId);

    event ModuleInstalled(uint256 indexed fleetId, uint8 indexed moduleType, uint8 usedSlots, uint8 maxSlots);
    event ModuleUninstalled(uint256 indexed fleetId, uint8 indexed moduleType, uint8 usedSlots);
    event TowModuleRefilled(uint256 indexed fleetId, address indexed owner, uint256 usedBound, uint256 usedUnbound);
    event EmergencyTowActivated(
        uint256 indexed fleetId,
        address indexed owner,
        uint256 indexed beaconPlanetId,
        uint256 distance,
        uint256 shipCount,
        uint256 fuelDue,
        uint256 hexSteelDue
    );
    event TowBalancePaid(
        uint256 indexed fleetId,
        address indexed owner,
        uint256 fuelPaid,
        uint256 hexSteelPaid,
        address beaconOwner,
        uint256 beaconSharePaid
    );
    event FleetAbandonedNoRefund(uint256 indexed fleetId, address indexed owner, bool forfeitedTowCharge);
    event PlanetEmergencyDockTaxUpdated(uint256 indexed planetId, uint16 taxBps);

    constructor(
        address _fleetState,
        address _cargoLedger,
        address _shipHullRegistry,
        address _fuelToken,
        address _resourceTokens
    ) Ownable(msg.sender) {
        fleetState = IFleetState(_fleetState);
        cargoLedger = CargoLedger(_cargoLedger);
        shipHullRegistry = ShipHullRegistry(_shipHullRegistry);
        fuelToken = FuelToken(_fuelToken);
        resourceTokens = DirectionTokens(_resourceTokens);

        // Default home planet (ID 1) at origin (0, 0, 0), sector 0
        planetCoords[1] = PlanetCoord({
            x: 0,
            y: 0,
            z: 0,
            sectorId: 0,
            coordHash: keccak256("AETHER_DEFAULT_HOME_PLANET_1"),
            registered: true
        });
    }

    function setFleetRoster(address _fleetRoster) external onlyOwner {
        fleetRoster = IFleetRoster(_fleetRoster);
    }

    function setCoordHasher(address _coordHasher) external onlyOwner {
        coordHasher = ICoordHasher(_coordHasher);
    }

    function setPlanetDocking(address _docking) external onlyOwner {
        planetDocking = _docking;
    }

    function setPlanets(address _planets) external onlyOwner {
        planets = PlanetNFT(_planets);
    }

    function setTowBalanceMultiplierBps(uint16 bps) external onlyOwner {
        if (bps < MIN_TOW_MULTIPLIER_BPS || bps > MAX_TOW_MULTIPLIER_BPS) revert InvalidMultiplierBps(bps);
        towBalanceMultiplierBps = bps;
    }

    function setBeaconShareBps(uint16 bps) external onlyOwner {
        if (bps < MIN_BEACON_SHARE_BPS || bps > MAX_BEACON_SHARE_BPS) revert InvalidBeaconShareBps(bps);
        beaconShareBps = bps;
    }

    /// @notice S-16: Planet owner customizes Emergency Docking Tax (緊急停泊稅, 0..3000 bps = 0%-30%).
    function setPlanetEmergencyDockTaxBps(uint256 planetId, uint16 bps) external {
        bool authorized = msg.sender == owner();
        if (!authorized && address(planets) != address(0)) {
            authorized = planets.ownerOf(planetId) == msg.sender;
        }
        if (!authorized) revert OnlyPlanetOwner(msg.sender, planetId);
        if (bps > MAX_BEACON_SHARE_BPS) revert InvalidBeaconShareBps(bps);
        planetEmergencyDockTaxBps[planetId] = bps;
        planetEmergencyDockTaxCustom[planetId] = true;
        emit PlanetEmergencyDockTaxUpdated(planetId, bps);
    }

    /// @notice S-16: Active Emergency Docking Tax (緊急停泊稅) for `planetId` (defaults to global `beaconShareBps`).
    function getPlanetEmergencyDockTaxBps(uint256 planetId) public view returns (uint16) {
        if (planetEmergencyDockTaxCustom[planetId]) {
            return planetEmergencyDockTaxBps[planetId];
        }
        return beaconShareBps;
    }

    function setPlanetCoord(uint256 planetId, int32 x, int32 y, int32 z, uint32 sectorId, bytes32 coordHash)
        external
        onlyOwner
    {
        planetCoords[planetId] =
            PlanetCoord({x: x, y: y, z: z, sectorId: sectorId, coordHash: coordHash, registered: true});
    }

    function hasTowModule(uint256 fleetId) public view returns (bool) {
        return installedModuleCount[fleetId][MODULE_TOW] > 0;
    }

    function hasRadarModule(uint256 fleetId) public view returns (bool) {
        return installedModuleCount[fleetId][MODULE_RADAR] > 0;
    }

    function hasRadarEquipped(address user) external view returns (bool) {
        return ownerRadarCount[user] > 0;
    }

    function isTowImpounded(uint256 fleetId) external view returns (bool) {
        return _impounds[fleetId].active;
    }

    function hasAnyImpoundedFleet(address user) external view returns (bool) {
        return ownerImpoundedCount[user] > 0;
    }

    function getImpoundRecord(uint256 fleetId) external view returns (ImpoundRecord memory) {
        return _impounds[fleetId];
    }

    function getFleetHullModel(uint256 fleetId) public view returns (uint16) {
        if (cargoLedger.hasFleetHullModel(fleetId)) {
            return cargoLedger.fleetHullModel(fleetId);
        }
        return shipHullRegistry.HULL_PIONEER();
    }

    function getMaxModuleSlots(uint256 fleetId) public view returns (uint8) {
        uint16 modelId = getFleetHullModel(fleetId);
        return shipHullRegistry.getShipHull(modelId).moduleSlots;
    }

    /// @notice Installs a ship module while physically docked; consumes hull `moduleSlots` (never 16-slot cargo).
    function installModule(uint256 fleetId, uint8 moduleType) external {
        if (moduleType != MODULE_TOW && moduleType != MODULE_RADAR) revert InvalidModuleType(moduleType);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.dockedPlanetId == 0) revert FleetMustBeDocked(fleetId);
        if (_impounds[fleetId].active) revert FleetIsTowImpounded(fleetId);

        uint16 modelId = getFleetHullModel(fleetId);
        if (moduleType == MODULE_RADAR && modelId == shipHullRegistry.HULL_PIONEER()) {
            revert PioneerCannotEquipRadar(fleetId);
        }
        if (moduleType == MODULE_TOW && installedModuleCount[fleetId][MODULE_TOW] >= 1) {
            revert TowModuleAlreadyEquipped(fleetId);
        }

        uint8 maxSlots = shipHullRegistry.getShipHull(modelId).moduleSlots;
        uint8 curUsed = usedModuleSlots[fleetId];
        if (curUsed >= maxSlots) revert ModuleSlotsExceeded(fleetId, curUsed, maxSlots);

        uint256 installCost = moduleType == MODULE_TOW ? MODULE_TOW_INSTALL_COST : MODULE_RADAR_INSTALL_COST;
        cargoLedger.consumeAssetBoundFirst(msg.sender, 0, installCost);

        usedModuleSlots[fleetId] = curUsed + 1;
        installedModuleCount[fleetId][moduleType] += 1;
        if (moduleType == MODULE_RADAR) {
            ownerRadarCount[msg.sender] += 1;
        }

        emit ModuleInstalled(fleetId, moduleType, curUsed + 1, maxSlots);
    }

    /// @notice Uninstalls a module while docked. Uninstalling a charged tow module forfeits the 50 FUEL (no refund).
    function uninstallModule(uint256 fleetId, uint8 moduleType) external {
        if (moduleType != MODULE_TOW && moduleType != MODULE_RADAR) revert InvalidModuleType(moduleType);
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.dockedPlanetId == 0) revert FleetMustBeDocked(fleetId);
        if (_impounds[fleetId].active) revert FleetIsTowImpounded(fleetId);
        if (installedModuleCount[fleetId][moduleType] == 0) revert ModuleNotInstalled(fleetId, moduleType);

        installedModuleCount[fleetId][moduleType] -= 1;
        usedModuleSlots[fleetId] -= 1;
        if (moduleType == MODULE_TOW && towCharged[fleetId]) {
            towCharged[fleetId] = false;
        }
        if (moduleType == MODULE_RADAR && ownerRadarCount[msg.sender] > 0) {
            ownerRadarCount[msg.sender] -= 1;
        }

        emit ModuleUninstalled(fleetId, moduleType, usedModuleSlots[fleetId]);
    }

    /// @notice Pre-fills the equipped tow module while docked: burns 50 FUEL (bound FUEL allowed, priority bound).
    function refillTowModule(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (info.dockedPlanetId == 0) revert FleetMustBeDocked(fleetId);
        if (!hasTowModule(fleetId)) revert ModuleNotInstalled(fleetId, MODULE_TOW);
        if (towCharged[fleetId]) revert TowModuleAlreadyCharged(fleetId);

        (uint256 usedBound, uint256 usedUnbound) =
            cargoLedger.consumeAssetBoundFirst(msg.sender, 0, TOW_PREFILL_FUEL);
        towCharged[fleetId] = true;

        emit TowModuleRefilled(fleetId, msg.sender, usedBound, usedUnbound);
    }

    /// @notice Computes the tow balance due from `(startX,startY,startZ)` to `destPlanetId` for `fleetId`.
    function previewTowBalance(uint256 fleetId, int32 startX, int32 startY, int32 startZ, uint256 destPlanetId)
        public
        view
        returns (uint256 distance, uint256 shipCount, uint256 fuelDue, uint256 hexSteelDue)
    {
        {
            PlanetCoord memory dest = planetCoords[destPlanetId == 0 ? 1 : destPlanetId];
            int256 dx = int256(startX) - int256(dest.x);
            int256 dy = int256(startY) - int256(dest.y);
            int256 dz = int256(startZ) - int256(dest.z);
            distance = Math.sqrt(uint256(dx * dx + dy * dy + dz * dz));
        }

        shipCount = _getShipCount(fleetId);
        fuelDue = (distance * FUEL_PER_DISTANCE_UNIT * uint256(towBalanceMultiplierBps) * shipCount) / BPS_DENOMINATOR;

        if (getFleetHullModel(fleetId) == shipHullRegistry.HULL_PIONEER()) {
            // PRD v5.8: Pioneer hull exempt from T2 balance surcharge
            hexSteelDue = 0;
        } else {
            hexSteelDue = ((distance / 100) + 1) * shipCount;
        }
    }

    /// @notice Activates emergency tow from deep space (0 fuel required on hand):
    ///         - Requires charged tow module; forbidden in InTransit/CombatLocked/InBattle/SignalLost/Derelict
    ///           and during active immunity cooldown.
    ///         - Verifies origin `(startX, startY, startZ, salt)` against `info.coordHash` via Poseidon2.
    ///         - Clears `towCharged`, moves fleet to destination without occupying a berth (`TowImpounded`),
    ///           and sets `LootLocked` until `payTowBalance` settles the distance balance.
    function activateEmergencyTow(
        uint256 fleetId,
        int32 startX,
        int32 startY,
        int32 startZ,
        bytes32 salt,
        uint256 beaconPlanetId
    ) external returns (uint256 fuelDue, uint256 hexSteelDue) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (!hasTowModule(fleetId) || !towCharged[fleetId]) revert TowModuleNotCharged(fleetId);
        if (_impounds[fleetId].active) revert FleetAlreadyImpounded(fleetId);

        if (
            info.state == IFleetState.FleetState.InTransit || info.state == IFleetState.FleetState.CombatLocked
                || info.state == IFleetState.FleetState.InBattle || info.state == IFleetState.FleetState.SignalLost
                || info.state == IFleetState.FleetState.Derelict
        ) {
            revert TowForbiddenInState(fleetId, info.state);
        }
        if (block.timestamp < info.immuneUntil) {
            revert TowForbiddenDuringImmunity(fleetId, info.immuneUntil);
        }

        if (address(coordHasher) != address(0)) {
            if (coordHasher.hashCoord(startX, startY, startZ, salt) != info.coordHash) {
                revert InvalidOriginCoordHash(fleetId);
            }
        }

        uint256 distance;
        uint256 shipCount;
        (distance, shipCount, fuelDue, hexSteelDue) =
            previewTowBalance(fleetId, startX, startY, startZ, beaconPlanetId == 0 ? 1 : beaconPlanetId);
        _finalizeTowImpound(fleetId, info, beaconPlanetId, distance, shipCount, fuelDue, hexSteelDue);
    }

    function _finalizeTowImpound(
        uint256 fleetId,
        IFleetState.FleetInfo memory info,
        uint256 beaconPlanetId,
        uint256 distance,
        uint256 shipCount,
        uint256 fuelDue,
        uint256 hexSteelDue
    ) internal {
        towCharged[fleetId] = false;

        if (info.state != IFleetState.FleetState.IdleExposed) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.IdleExposed);
        }
        uint256 destPlanetId = beaconPlanetId == 0 ? 1 : beaconPlanetId;
        PlanetCoord memory dest = planetCoords[destPlanetId];
        bytes32 destHash =
            dest.coordHash != bytes32(0) ? dest.coordHash : keccak256(abi.encodePacked("TOW_DEST", destPlanetId));
        fleetState.setStealthCoord(fleetId, dest.sectorId, destHash, info.moveNonce + 1);
        // TowImpounded occupies ZERO berths
        fleetState.setDockedPlanet(fleetId, 0);
        fleetState.touchAction(fleetId);

        address beaconOwner = address(0);
        if (beaconPlanetId != 0 && address(planets) != address(0)) {
            try planets.ownerOf(beaconPlanetId) returns (address pOwner) {
                beaconOwner = pOwner;
            } catch {}
        }

        _impounds[fleetId] = ImpoundRecord({
            active: true,
            distance: distance,
            shipCount: shipCount,
            fuelDue: fuelDue,
            hexSteelDue: hexSteelDue,
            beaconPlanetId: beaconPlanetId,
            beaconOwner: beaconOwner,
            impoundedAt: uint64(block.timestamp),
            lockedEmergencyDockTaxBps: beaconPlanetId != 0 ? getPlanetEmergencyDockTaxBps(beaconPlanetId) : 0
        });
        ownerImpoundedCount[msg.sender] += 1;

        // Lock cargo & trading until distance balance is settled
        cargoLedger.setLootLocked(fleetId, true);

        emit EmergencyTowActivated(fleetId, msg.sender, beaconPlanetId, distance, shipCount, fuelDue, hexSteelDue);
    }

    /// @notice Pays the distance tow balance to release `TowImpounded` & unlock cargo/trading/abandonment.
    ///         Routes 20-30% (`beaconShareBps`) of FUEL balance to the beacon planet owner when applicable.
    function payTowBalance(uint256 fleetId) external returns (uint256 beaconSharePaid) {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        ImpoundRecord memory rec = _impounds[fleetId];
        if (!rec.active) revert FleetNotImpounded(fleetId);

        if (rec.fuelDue > 0) {
            if (rec.beaconOwner != address(0) && rec.beaconOwner != msg.sender) {
                uint256 taxBps = uint256(rec.lockedEmergencyDockTaxBps);
                beaconSharePaid = taxBps > 0 ? (rec.fuelDue * taxBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR : 0;
                if (beaconSharePaid > rec.fuelDue) beaconSharePaid = rec.fuelDue;
                uint256 burnPortion = rec.fuelDue - beaconSharePaid;
                if (beaconSharePaid > 0) {
                    if (address(planets) != address(0) && rec.beaconPlanetId != 0 && planets.isBoundPlanet(rec.beaconPlanetId)) {
                        fuelToken.burnFrom(msg.sender, beaconSharePaid);
                        cargoLedger.creditBound(rec.beaconOwner, 0, beaconSharePaid);
                    } else {
                        fuelToken.transferFrom(msg.sender, rec.beaconOwner, beaconSharePaid);
                    }
                }
                if (burnPortion > 0) {
                    cargoLedger.consumeAssetBoundFirst(msg.sender, 0, burnPortion);
                }
            } else {
                cargoLedger.consumeAssetBoundFirst(msg.sender, 0, rec.fuelDue);
            }
        }

        if (rec.hexSteelDue > 0) {
            cargoLedger.consumeAssetBoundFirst(msg.sender, RES_HEX_STEEL, rec.hexSteelDue);
        }

        delete _impounds[fleetId];
        if (ownerImpoundedCount[msg.sender] > 0) {
            ownerImpoundedCount[msg.sender] -= 1;
        }
        cargoLedger.setLootLocked(fleetId, false);
        fleetState.touchAction(fleetId);

        emit TowBalancePaid(fleetId, msg.sender, rec.fuelDue, rec.hexSteelDue, rec.beaconOwner, beaconSharePaid);
    }

    /// @notice Abandons a non-impounded fleet: NEVER refunds pre-filled 50 FUEL tow charge.
    ///         Reverts `FleetIsTowImpounded` if tow balance is still unpaid.
    function abandonFleet(uint256 fleetId) external {
        IFleetState.FleetInfo memory info = fleetState.getFleetInfo(fleetId);
        if (info.owner != msg.sender) revert UnauthorizedFleetOwner(fleetId);
        if (_impounds[fleetId].active) revert FleetIsTowImpounded(fleetId);
        if (cargoLedger.isLootLocked(fleetId)) revert TowForbiddenInState(fleetId, info.state);
        if (
            info.state == IFleetState.FleetState.Derelict || info.state == IFleetState.FleetState.CombatLocked
                || info.state == IFleetState.FleetState.InBattle || info.state == IFleetState.FleetState.InTransit
        ) {
            revert TowForbiddenInState(fleetId, info.state);
        }

        bool hadCharge = towCharged[fleetId];
        towCharged[fleetId] = false;

        uint8 radarCnt = installedModuleCount[fleetId][MODULE_RADAR];
        if (radarCnt > 0) {
            ownerRadarCount[msg.sender] = ownerRadarCount[msg.sender] > radarCnt ? ownerRadarCount[msg.sender] - radarCnt : 0;
            installedModuleCount[fleetId][MODULE_RADAR] = 0;
        }
        installedModuleCount[fleetId][MODULE_TOW] = 0;
        usedModuleSlots[fleetId] = 0;

        cargoLedger.clearFleetCargo(fleetId);
        if (info.state != IFleetState.FleetState.Derelict) {
            fleetState.transitionState(fleetId, IFleetState.FleetState.Derelict);
        }
        if (info.dockedPlanetId != 0) {
            fleetState.setDockedPlanet(fleetId, 0);
        }
        if (planetDocking != address(0)) {
            IPlanetDockingBerthReleaseSMM(planetDocking).releaseDerelictBerth(fleetId);
        }

        emit FleetAbandonedNoRefund(fleetId, msg.sender, hadCharge);
    }

    function _getShipCount(uint256 fleetId) internal view returns (uint256) {
        if (address(fleetRoster) == address(0)) return 1;
        try fleetRoster.getFleetRoster(fleetId) returns (CombatMath.ShipUnit[] memory units) {
            return units.length == 0 ? 1 : units.length;
        } catch {
            return 1;
        }
    }
}
