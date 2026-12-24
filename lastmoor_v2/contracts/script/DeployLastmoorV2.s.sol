// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {ResourceVault} from "../src/ResourceVault.sol";
import {ShipRegistry} from "../src/ShipRegistry.sol";
import {FleetRegistry} from "../src/FleetRegistry.sol";
import {NavigationEngine} from "../src/NavigationEngine.sol";
import {PlanetManager} from "../src/PlanetManager.sol";
import {CombatRadar} from "../src/CombatRadar.sol";
import {CombatEngine} from "../src/CombatEngine.sol";
import {MarketExchange} from "../src/MarketExchange.sol";
import {DrandQuicknetBeacon} from "../src/beacon/DrandQuicknetBeacon.sol";
import {SpawnVerifier} from "../src/verifier/SpawnVerifier.sol";
import {MoveAbsVerifier} from "../src/verifier/MoveAbsVerifier.sol";
import {RadarEvadeVerifier} from "../src/verifier/RadarEvadeVerifier.sol";
import {LastmoorKeys} from "../src/interfaces/ILastmoorV2.sol";

contract DeployLastmoorV2 is Script {
    struct Deployment {
        address worldCore;
        address resourceVault;
        address shipRegistry;
        address fleetRegistry;
        address navigationEngine;
        address planetManager;
        address combatRadar;
        address combatEngine;
        address marketExchange;
        address randomnessBeacon;
        address spawnVerifier;
        address moveAbsVerifier;
        address radarEvadeVerifier;
    }

    function run() external returns (Deployment memory d) {
        vm.startBroadcast();
        address deployer = tx.origin;

        WorldCore world = new WorldCore(deployer);
        ResourceVault vault = new ResourceVault(address(world));
        ShipRegistry ships = new ShipRegistry(address(world));
        FleetRegistry fleets = new FleetRegistry(address(world));
        NavigationEngine nav = new NavigationEngine(address(world));
        PlanetManager planets = new PlanetManager(address(world));
        CombatRadar radar = new CombatRadar(address(world));
        CombatEngine combat = new CombatEngine(address(world));
        MarketExchange market = new MarketExchange(address(world));
        DrandQuicknetBeacon beacon = new DrandQuicknetBeacon(new bytes(256));

        SpawnVerifier spawnV = new SpawnVerifier();
        MoveAbsVerifier moveV = new MoveAbsVerifier();
        RadarEvadeVerifier radarV = new RadarEvadeVerifier();

        world.pause();
        world.setModule(LastmoorKeys.RESOURCE_VAULT, address(vault));
        world.setModule(LastmoorKeys.SHIP_REGISTRY, address(ships));
        world.setModule(LastmoorKeys.FLEET_REGISTRY, address(fleets));
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, address(nav));
        world.setModule(LastmoorKeys.PLANET_MANAGER, address(planets));
        world.setModule(LastmoorKeys.COMBAT_RADAR, address(radar));
        world.setModule(LastmoorKeys.COMBAT_ENGINE, address(combat));
        world.setModule(LastmoorKeys.MARKET_EXCHANGE, address(market));
        world.setModule(LastmoorKeys.DRAND_BEACON, address(beacon));
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, address(spawnV));
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, address(moveV));
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, address(radarV));
        world.unpause();

        vm.stopBroadcast();

        d = Deployment({
            worldCore: address(world),
            resourceVault: address(vault),
            shipRegistry: address(ships),
            fleetRegistry: address(fleets),
            navigationEngine: address(nav),
            planetManager: address(planets),
            combatRadar: address(radar),
            combatEngine: address(combat),
            marketExchange: address(market),
            randomnessBeacon: address(beacon),
            spawnVerifier: address(spawnV),
            moveAbsVerifier: address(moveV),
            radarEvadeVerifier: address(radarV)
        });
    }
}
