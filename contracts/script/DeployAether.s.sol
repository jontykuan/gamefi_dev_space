// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {DrandQuicknetBeacon} from "../src/beacon/DrandQuicknetBeacon.sol";
import {Poseidon2CoordHasher} from "../src/verifier/Poseidon2CoordHasher.sol";
import {HonkVerifier} from "../src/verifier/MoveVerifier.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {ResourceRegistry} from "../src/core/ResourceRegistry.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {ShipModuleManager} from "../src/core/ShipModuleManager.sol";
import {RecipeEngine} from "../src/core/RecipeEngine.sol";
import {Shipyard} from "../src/core/Shipyard.sol";
import {ShipRepair} from "../src/core/ShipRepair.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetDeedNFT} from "../src/world/PlanetDeedNFT.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {YieldRegistry} from "../src/world/YieldRegistry.sol";
import {PlanetVaultAndRepairBay} from "../src/world/PlanetVaultAndRepairBay.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {DeepSpaceTrade} from "../src/world/DeepSpaceTrade.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";
import {PlanetDeedMarket} from "../src/world/PlanetDeedMarket.sol";
import {PlanetMarket} from "../src/world/PlanetMarket.sol";
import {PaymentEscrow} from "../src/world/PaymentEscrow.sol";
import {GravityWaveRadar} from "../src/combat/GravityWaveRadar.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";
import {SessionKeyAccount} from "../src/session/SessionKeyAccount.sol";
import {GameLens} from "../src/lens/GameLens.sol";

/// @title DeployAether
/// @notice Full deployment & authorization wiring script for Project Aether.
///         Deploys authentic DrandQuicknetBeacon, Poseidon2CoordHasher, UltraHonk MoveVerifier,
///         all core/world/combat contracts, Genesis Main Planet #1, and read-only GameLens.
contract DeployAether is Script {
    DrandQuicknetBeacon public beacon;
    Poseidon2CoordHasher public coordHasher;
    HonkVerifier public moveVerifier;
    GameConfig public gameConfig;
    ResourceRegistry public resourceRegistry;
    ShipHullRegistry public shipHullRegistry;
    ShipModuleManager public shipModuleManager;
    RecipeEngine public recipeEngine;
    Shipyard public shipyard;
    ShipRepair public shipRepair;
    FleetStateMachine public fsm;
    PioneerShipNFT public pioneerShip;
    FleetRoster public roster;
    FuelToken public fuel;
    DirectionTokens public tokens;
    CargoLedger public ledger;
    PlanetNFT public planets;
    PlanetDeedNFT public planetDeeds;
    Exploration public exploration;
    PlanetDocking public docking;
    MainPlanetPool public mainPool;
    PlanetInfra public infra;
    FacilityRegistry public facilityRegistry;
    YieldRegistry public yieldRegistry;
    PlanetVaultAndRepairBay public planetVaultAndRepairBay;
    OrderbookMarket public market;
    DeepSpaceTrade public deepSpaceTrade;
    DerelictSalvage public derelictSalvage;
    PlanetDeedMarket public deedMarket;
    PlanetMarket public planetMarket;
    PaymentEscrow public paymentEscrow;
    GravityWaveRadar public radar;
    SnapshotCombat public combat;
    SessionKeyAccount public sessionAccount;
    GameLens public gameLens;

    function run(address rewardPool) external {
        _run(rewardPool, address(0));
    }

    function runWithVerifier(address rewardPool, address customVerifier) external {
        _run(rewardPool, customVerifier);
    }

    function _run(address rewardPool, address customVerifier) internal {
        vm.startBroadcast();

        beacon = new DrandQuicknetBeacon("");
        coordHasher = new Poseidon2CoordHasher();
        moveVerifier = new HonkVerifier();

        gameConfig = new GameConfig();
        resourceRegistry = new ResourceRegistry();
        shipHullRegistry = new ShipHullRegistry();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        planetDeeds = new PlanetDeedNFT();
        pioneerShip = new PioneerShipNFT(address(fsm), address(fuel));

        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(coordHasher));
        docking = new PlanetDocking(address(fsm), 8);
        mainPool = new MainPlanetPool(address(pioneerShip), address(fsm), address(fuel), address(ledger), address(gameConfig));
        infra = new PlanetInfra(address(planets));
        facilityRegistry = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));
        yieldRegistry = new YieldRegistry();
        planetVaultAndRepairBay = new PlanetVaultAndRepairBay(
            address(planets),
            address(infra),
            address(fsm),
            address(ledger),
            address(tokens)
        );
        shipModuleManager = new ShipModuleManager(
            address(fsm),
            address(ledger),
            address(shipHullRegistry),
            address(fuel),
            address(tokens)
        );
        shipyard = new Shipyard(
            address(fsm),
            address(shipHullRegistry),
            address(roster),
            address(ledger),
            address(gameConfig)
        );
        shipRepair = new ShipRepair(
            address(fsm),
            address(roster),
            address(ledger),
            address(fuel),
            address(planets)
        );
        recipeEngine = new RecipeEngine(
            address(fsm),
            address(ledger),
            address(fuel),
            address(tokens),
            address(infra)
        );
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));
        deepSpaceTrade = new DeepSpaceTrade(address(fsm), address(ledger), address(fuel), address(gameConfig));
        derelictSalvage = new DerelictSalvage(address(fsm), address(ledger), address(fuel), address(gameConfig));
        deedMarket = new PlanetDeedMarket(address(planetDeeds), address(fuel));
        paymentEscrow = new PaymentEscrow(address(fsm), address(fuel));
        radar = new GravityWaveRadar(address(beacon), address(fsm), address(ledger), address(fuel), rewardPool, address(moveVerifier));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
        sessionAccount = new SessionKeyAccount();

        // FSM & Radar & Modules
        fsm.setAuthorizedModule(address(exploration), true);
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(radar), true);
        fsm.setAuthorizedModule(address(combat), true);
        fsm.setAuthorizedModule(address(shipModuleManager), true);
        fsm.setAuthorizedModule(address(recipeEngine), true);
        fsm.setRadar(address(radar));
        radar.setShipModuleManager(address(shipModuleManager));

        shipModuleManager.setFleetRoster(address(roster));
        shipModuleManager.setCoordHasher(address(coordHasher));
        shipModuleManager.setPlanets(address(planets));
        ledger.setAuthorizedModule(address(fsm), true);
        fsm.setLockReaders(address(ledger), address(shipModuleManager));
        ledger.setAuthorizedModule(address(shipModuleManager), true);
        tokens.setOperator(address(shipModuleManager), true);
        fuel.setMinter(address(shipModuleManager), true);

        ledger.setAuthorizedModule(address(recipeEngine), true);
        fuel.setMinter(address(recipeEngine), true);
        tokens.setOperator(address(recipeEngine), true);
        recipeEngine.setFacilityRegistry(address(facilityRegistry));
        fuel.setMinter(address(deedMarket), true);

        // Docking, Infra, Facilities, Yield
        docking.setPlanets(address(planets));
        docking.setCargoLedger(address(ledger));
        docking.setGameConfig(address(gameConfig));
        docking.setPlanetInfra(address(infra));
        docking.setFuelToken(address(fuel));
        docking.setResourceTokens(address(tokens));
        docking.setFacilityRegistry(address(facilityRegistry));
        docking.setFleetRoster(address(roster));
        docking.setOuterStakingLimitsEnabled(true);
        tokens.setOperator(address(docking), true);
        fuel.setMinter(address(docking), true);
        ledger.setAuthorizedModule(address(docking), true);
        facilityRegistry.setAuthorizedVeinConsumer(address(docking), true);
        yieldRegistry.setFacilityRegistry(address(facilityRegistry));

        // Main Pool
        fsm.setAuthorizedModule(address(mainPool), true);
        fsm.setMainPlanetPool(address(mainPool));
        fsm.setPlanetDocking(address(docking));
        ledger.setPlanetDocking(address(docking));
        shipModuleManager.setPlanetDocking(address(docking));
        mainPool.setPlanetDocking(address(docking));
        docking.setMainPlanetPool(address(mainPool));
        derelictSalvage.setPlanetDocking(address(docking));
        pioneerShip.setMainPlanetPool(address(mainPool));
        fuel.setMinter(address(mainPool), true);
        ledger.setAuthorizedModule(address(mainPool), true);
        mainPool.setBoundOutputEnabled(true);
        mainPool.setTriSplitBoundEnabled(true);

        tokens.setOperator(address(facilityRegistry), true);
        fuel.setMinter(address(facilityRegistry), true);
        facilityRegistry.setGameConfig(address(gameConfig));
        facilityRegistry.setCargoLedger(address(ledger));
        ledger.setAuthorizedModule(address(facilityRegistry), true);

        // FSM & PioneerShip
        fsm.setFuelToken(address(fuel));
        fsm.setDirectionTokens(address(tokens));
        fsm.setGameConfig(address(gameConfig));
        fsm.setMoveVerifier(customVerifier != address(0) ? customVerifier : address(moveVerifier));
        fsm.setFuelBurnProviders(address(roster), address(shipHullRegistry));
        fsm.setAuthorizedModule(address(pioneerShip), true);
        fuel.setMinter(address(fsm), true);
        fuel.setMinter(address(pioneerShip), true);

        // Roster, Shipyard, ShipRepair, Vault/RepairBay, Combat, Trade, Salvage
        roster.setAuthorizedModule(address(combat), true);
        roster.setAuthorizedModule(address(shipyard), true);
        roster.setGameConfig(address(gameConfig));
        roster.setShipHullRegistry(address(shipHullRegistry));
        roster.setCargoLedger(address(ledger));
        roster.setShipModuleManager(address(shipModuleManager));
        ledger.setFleetRoster(address(roster));
        ledger.setAuthorizedModule(address(shipyard), true);
        fsm.setAuthorizedModule(address(shipyard), true);
        fsm.setAuthorizedModule(address(shipRepair), true);
        fsm.setAuthorizedModule(address(planetVaultAndRepairBay), true);
        roster.setAuthorizedModule(address(shipRepair), true);
        ledger.setAuthorizedModule(address(shipRepair), true);
        ledger.setAuthorizedModule(address(planetVaultAndRepairBay), true);
        tokens.setOperator(address(planetVaultAndRepairBay), true);
        planetVaultAndRepairBay.setShipModuleManager(address(shipModuleManager));
        shipyard.setRepairBayProvider(address(planetVaultAndRepairBay));
        shipyard.setFuelToken(address(fuel));
        shipyard.setPlanets(address(planets));
        shipyard.setResourceTokens(address(tokens));
        fuel.setMinter(address(shipyard), true);
        tokens.setOperator(address(shipyard), true);
        shipRepair.setRepairBayProvider(address(planetVaultAndRepairBay));
        combat.setPlanetDocking(address(docking));
        ledger.setAuthorizedModule(address(combat), true);
        fsm.setAuthorizedModule(address(deepSpaceTrade), true);
        ledger.setAuthorizedModule(address(deepSpaceTrade), true);
        fuel.setMinter(address(deepSpaceTrade), true);
        fsm.setAuthorizedModule(address(derelictSalvage), true);
        ledger.setAuthorizedModule(address(derelictSalvage), true);
        fuel.setMinter(address(derelictSalvage), true);
        derelictSalvage.setDecayEnabled(true);
        derelictSalvage.setShipHullRegistry(address(shipHullRegistry));

        // CargoLedger, Exploration, Market, Planets, Infra
        ledger.setGameConfig(address(gameConfig));
        ledger.setResourceRegistry(address(resourceRegistry));
        ledger.setShipHullRegistry(address(shipHullRegistry));
        pioneerShip.setShipHullRegistry(address(shipHullRegistry));
        pioneerShip.setCargoLedger(address(ledger));
        ledger.setAuthorizedModule(address(pioneerShip), true);
        ledger.setAuthorizedModule(address(exploration), true);
        exploration.setCargoLedger(address(ledger));
        fuel.setMinter(address(exploration), true);
        market.setCargoLedger(address(ledger));
        market.setGameConfig(address(gameConfig));
        market.setPlanetDocking(address(docking));
        market.setPioneerShip(address(pioneerShip));
        ledger.setAuthorizedModule(address(market), true);
        fuel.setMinter(address(market), true);
        ledger.setFuelToken(address(fuel));
        ledger.setCoordHasher(address(coordHasher));
        fuel.setMinter(address(ledger), true);
        fsm.setAuthorizedModule(address(ledger), true);

        tokens.setOperator(address(fsm), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(market), true);
        planets.setMinter(address(exploration), true);
        planets.setDeedNFT(address(planetDeeds));
        planetDeeds.setAuthorizedRedeemer(address(planets), true);
        fuel.setMinter(address(market), true);
        fuel.setMinter(address(radar), true);
        infra.setGameConfig(address(gameConfig));
        infra.setResourceRegistry(address(resourceRegistry));
        infra.setFacilityRegistry(address(facilityRegistry));
        infra.setAuthorizedMarket(address(market), true);

        // Genesis Main Planet #1 (Silent Harbor): locked real coordHash + non-zero sectorId, wired across Onboarding/Ledger/DeepSpaceTrade
        uint32 mainSectorId = planets.computeSectorId(0, 0, 0);
        bytes32 mainCoordHash = coordHasher.hashCoord(0, 0, 0, bytes32(0));
        require(mainSectorId != 0, "mainSectorId must be non-zero");
        uint256 mainPlanetId = planets.mintPlanetWithCoordHash(planets.owner(), 0, mainSectorId, 1, 129_600, 3, mainCoordHash);
        require(planets.planetCoordHash(mainPlanetId) == mainCoordHash && mainCoordHash != bytes32(0), "mainPlanet coordHash not locked");
        pioneerShip.setSpawnLocation(mainSectorId, mainCoordHash);
        fsm.setSpawnLocation(mainSectorId, mainCoordHash);
        shipModuleManager.setPlanetCoord(1, 0, 0, 0, mainSectorId, mainCoordHash);
        ledger.setDefaultHomePlanet(mainPlanetId, mainSectorId, mainCoordHash);
        deepSpaceTrade.setMainPlanetSectorId(mainSectorId);
        require(deepSpaceTrade.mainPlanetSectorId() == mainSectorId, "deepSpaceTrade mainSectorId mismatch");
        infra.setInfraLevel(mainPlanetId, 3);
        infra.setMainPlanetCommFloor(mainPlanetId, 2);
        docking.setPublicPlanet(mainPlanetId, true);

        // S-13a Non-custodial PlanetNFT Secondary Market
        planetMarket = new PlanetMarket(
            address(planets),
            address(infra),
            address(fuel),
            address(facilityRegistry),
            address(shipyard)
        );

        // S-07 Read-only GameLens
        gameLens = new GameLens(
            GameLens.LensConfig({
                fleetState: address(fsm),
                fleetRoster: address(roster),
                cargoLedger: address(ledger),
                shipModuleManager: address(shipModuleManager),
                planets: address(planets),
                planetInfra: address(infra),
                planetDocking: address(docking),
                facilityRegistry: address(facilityRegistry),
                planetVaultAndRepairBay: address(planetVaultAndRepairBay),
                market: address(market),
                fuel: address(fuel),
                resourceTokens: address(tokens),
                deedMarket: address(deedMarket),
                mainPlanetPool: address(mainPool)
            })
        );
        gameLens.setPlanetMarket(address(planetMarket));

        // T6 / S-20 deployment wiring assertions (forbid silent skip)
        require(derelictSalvage.planetDocking() == address(docking), "T6: derelictSalvage.planetDocking not wired");
        require(mainPool.tradableOutputEnabled(), "S20: mainPool.tradableOutputEnabled must be true");

        vm.stopBroadcast();
    }
}
