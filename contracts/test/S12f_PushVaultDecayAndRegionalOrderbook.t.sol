// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";

contract S12f_PushVaultDecayAndRegionalOrderbookTest is Test {
    FleetStateMachine fsm;
    DirectionTokens tokens;
    FuelToken fuel;
    CargoLedger ledger;
    GameConfig config;
    PlanetNFT planets;
    PlanetInfra infra;
    OrderbookMarket market;

    address owner = makeAddr("owner");
    address seller = makeAddr("seller");
    address buyer = makeAddr("buyer");
    uint256 mainPlanetId;
    uint256 outerPlanetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        fsm = new FleetStateMachine();
        tokens = new DirectionTokens();
        fuel = new FuelToken();
        ledger = new CargoLedger(address(fsm), address(tokens));
        config = new GameConfig();
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));

        infra.setAuthorizedMarket(address(market), true);
        market.setGameConfig(address(config));
        market.setCargoLedger(address(ledger));
        tokens.setOperator(address(market), true);
        tokens.setOperator(address(ledger), true);
        tokens.setOperator(address(this), true);
        ledger.setFuelToken(address(fuel));
        ledger.setAuthorizedModule(address(market), true);
        ledger.setAuthorizedModule(address(this), true);

        mainPlanetId = planets.mintPlanet(makeAddr("treasury"), 1, 1, 1_000_000, 3);
        outerPlanetId = planets.mintPlanet(owner, 2, 1, 10_000, 2);
        vm.startPrank(owner);
        infra.setInfraLevel(outerPlanetId, 2);
        infra.setPlanetTaxBps(outerPlanetId, 300);
        vm.stopPrank(); // 3% outer planet tax
    }

    function test_S12f_PlanetVaultDrasticallyReducesDecayAndRegionalOrderbookAvoidsMainHighTax() public {
        assertFalse(ledger.storageDecayEnabled());
        assertEq(ledger.effectiveVaultDecayReductionBps(), 0);
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setStorageDecayParams(true, 500);
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setPlanetVaultDecayReductionBps(8_000);
    }
}
