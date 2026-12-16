// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {DrandQuicknetBeacon} from "../src/beacon/DrandQuicknetBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {Extractor} from "../src/world/Extractor.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {GravityWaveRadar} from "../src/combat/GravityWaveRadar.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";
import {SessionKeyAccount} from "../src/session/SessionKeyAccount.sol";

/// @title DeployAether
/// @notice Full deployment & module authorization wiring script for Project Aether.
///         Uses authentic drand Quicknet G2 public key by default (`new DrandQuicknetBeacon("")`).
contract DeployAether is Script {
    function run(address coordHasher, address moveVerifier, address rewardPool) external {
        vm.startBroadcast();

        DrandQuicknetBeacon beacon = new DrandQuicknetBeacon("");
        FleetStateMachine fsm = new FleetStateMachine();
        FleetRoster roster = new FleetRoster(address(fsm));
        FuelToken fuel = new FuelToken();
        DirectionTokens tokens = new DirectionTokens();
        CargoLedger ledger = new CargoLedger(address(fsm), address(tokens));
        PlanetNFT planets = new PlanetNFT();

        Exploration exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), coordHasher);
        PlanetDocking docking = new PlanetDocking(address(fsm), 8);
        Extractor extractor = new Extractor(address(planets), address(fsm), address(ledger));
        PlanetInfra infra = new PlanetInfra(address(planets));
        OrderbookMarket market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));
        GravityWaveRadar radar = new GravityWaveRadar(address(beacon), address(fsm), address(ledger), address(fuel), rewardPool, moveVerifier);
        SnapshotCombat combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
        new SessionKeyAccount();

        // Authorization wiring
        fsm.setAuthorizedModule(address(exploration), true);
        fsm.setAuthorizedModule(address(docking), true);
        fsm.setAuthorizedModule(address(extractor), true);
        fsm.setAuthorizedModule(address(radar), true);
        fsm.setAuthorizedModule(address(combat), true);

        roster.setAuthorizedModule(address(combat), true);
        ledger.setAuthorizedModule(address(extractor), true);
        ledger.setAuthorizedModule(address(combat), true);

        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(market), true);
        planets.setMinter(address(exploration), true);
        fuel.setMinter(address(market), true);
        fuel.setMinter(address(radar), true);
        infra.setAuthorizedMarket(address(market), true);

        vm.stopBroadcast();
    }
}
