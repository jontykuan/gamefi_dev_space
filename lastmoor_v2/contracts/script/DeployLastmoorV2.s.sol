// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {WorldCore} from "../src/WorldCore.sol";
import {ResourceVault} from "../src/ResourceVault.sol";
import {ShipRegistry} from "../src/ShipRegistry.sol";
import {FleetRegistry} from "../src/FleetRegistry.sol";
import {NavigationEngine} from "../src/NavigationEngine.sol";
import {PlanetManager} from "../src/PlanetManager.sol";
import {FuelEconomy} from "../src/FuelEconomy.sol";
import {CombatRadar} from "../src/CombatRadar.sol";
import {CombatEngine} from "../src/CombatEngine.sol";
import {MarketExchange} from "../src/MarketExchange.sol";
import {MiningStakeManager} from "../src/MiningStakeManager.sol";
import {ItemConsumables} from "../src/ItemConsumables.sol";
import {EquipmentAndStations} from "../src/EquipmentAndStations.sol";
import {AssetMarketplace} from "../src/AssetMarketplace.sol";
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
        address fuelEconomy;
        address combatRadar;
        address combatEngine;
        address marketExchange;
        address miningStakeManager;
        address itemConsumables;
        address equipmentAndStations;
        address assetMarketplace;
        address randomnessBeacon;
        address spawnVerifier;
        address moveAbsVerifier;
        address radarEvadeVerifier;
    }

    function run() external returns (Deployment memory d) {
        bytes memory drandPubKey = vm.envOr("DRAND_QUICKNET_PUBKEY", new bytes(256));
        require(drandPubKey.length == 256, "DRAND_PUBKEY_MUST_BE_256_BYTES");
        if (block.chainid != 31337) {
            bool nonZero = false;
            for (uint256 i = 0; i < drandPubKey.length; i++) {
                if (drandPubKey[i] != 0) {
                    nonZero = true;
                    break;
                }
            }
            require(nonZero, "NON_LOCAL_REQUIRES_REAL_DRAND_PUBKEY");
        }

        vm.startBroadcast();
        WorldCore world = new WorldCore(tx.origin);
        d.worldCore = address(world);
        d.resourceVault = address(new ResourceVault(d.worldCore));
        d.shipRegistry = address(new ShipRegistry(d.worldCore));
        d.fleetRegistry = address(new FleetRegistry(d.worldCore));
        d.navigationEngine = address(new NavigationEngine(d.worldCore));
        d.planetManager = address(new PlanetManager(d.worldCore));
        d.fuelEconomy = address(new FuelEconomy(d.worldCore));
        d.combatRadar = address(new CombatRadar(d.worldCore));
        d.combatEngine = address(new CombatEngine(d.worldCore));
        d.marketExchange = address(new MarketExchange(d.worldCore));
        d.miningStakeManager = address(new MiningStakeManager(d.worldCore));
        d.itemConsumables = address(new ItemConsumables(d.worldCore));
        d.equipmentAndStations = address(new EquipmentAndStations(d.worldCore));
        d.assetMarketplace = address(new AssetMarketplace(d.worldCore));
        d.randomnessBeacon = address(new DrandQuicknetBeacon(drandPubKey));
        d.spawnVerifier = address(new SpawnVerifier());
        d.moveAbsVerifier = address(new MoveAbsVerifier());
        d.radarEvadeVerifier = address(new RadarEvadeVerifier());

        world.pause();
        world.setModule(LastmoorKeys.RESOURCE_VAULT, d.resourceVault);
        world.setModule(LastmoorKeys.SHIP_REGISTRY, d.shipRegistry);
        world.setModule(LastmoorKeys.FLEET_REGISTRY, d.fleetRegistry);
        world.setModule(LastmoorKeys.NAVIGATION_ENGINE, d.navigationEngine);
        world.setModule(LastmoorKeys.PLANET_MANAGER, d.planetManager);
        world.setModule(LastmoorKeys.FUEL_ECONOMY, d.fuelEconomy);
        world.setModule(LastmoorKeys.COMBAT_RADAR, d.combatRadar);
        world.setModule(LastmoorKeys.COMBAT_ENGINE, d.combatEngine);
        world.setModule(LastmoorKeys.MARKET_EXCHANGE, d.marketExchange);
        world.setModule(LastmoorKeys.MINING_STAKE_MANAGER, d.miningStakeManager);
        world.setModule(LastmoorKeys.ITEM_CONSUMABLES, d.itemConsumables);
        world.setModule(LastmoorKeys.EQUIPMENT_AND_STATIONS, d.equipmentAndStations);
        world.setModule(LastmoorKeys.ASSET_MARKETPLACE, d.assetMarketplace);
        world.setModule(LastmoorKeys.DRAND_BEACON, d.randomnessBeacon);
        world.setModule(LastmoorKeys.SPAWN_VERIFIER, d.spawnVerifier);
        world.setModule(LastmoorKeys.MOVE_ABS_VERIFIER, d.moveAbsVerifier);
        world.setModule(LastmoorKeys.RADAR_EVADE_VERIFIER, d.radarEvadeVerifier);
        world.unpause();

        vm.stopBroadcast();
    }
}
