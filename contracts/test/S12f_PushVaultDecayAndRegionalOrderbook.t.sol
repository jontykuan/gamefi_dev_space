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
        // 0. Default OFF: storage decay is 0 and planet vault push force is strictly 0
        assertFalse(ledger.storageDecayEnabled());
        assertEq(ledger.effectiveVaultDecayReductionBps(), 0);
        assertEq(ledger.computeVaultStorageDecay(1_000, 10 days), 0);

        // 1. Enable storage decay at 5%/day (500 bps) -> vault 80% push force activates
        ledger.setStorageDecayParams(true, 500);
        uint256 fleetId = fsm.createFleet(seller, 2, keccak256("s12f_f"));
        ledger.creditFleetCargo(fleetId, 1, 1_000);
        ledger.touchStorageDecayTimestamp(fleetId, 1);

        // After 10 days: fleet cargo decays 50% (5,000), while planet vault (80% reduction) decays only 10% (1,000)!
        vm.warp(block.timestamp + 10 days);
        uint256 fleetDecay = ledger.pendingStorageDecay(fleetId, 1);
        uint256 vaultDecay = ledger.computeVaultStorageDecay(1_000, 10 days);
        assertEq(fleetDecay, 500);
        assertEq(ledger.effectiveVaultDecayReductionBps(), 8_000);
        assertEq(vaultDecay, 100); // exact 80% reduction!
        assertLt(vaultDecay * 4, fleetDecay);

        // 2. Regional outer-planet Orderbook avoids main-planet 70% high tax completely
        (uint256 mBase,, uint256 mHigh, bool mAvoids) = market.quoteRegionalOrderTax(mainPlanetId, true);
        assertEq(mBase, 200);
        assertEq(mHigh, 7_000); // 70% on main planet bound trade
        assertFalse(mAvoids);

        (uint256 oBase, uint256 oPlanet, uint256 oHigh, bool oAvoids) = market.quoteRegionalOrderTax(outerPlanetId, false);
        assertEq(oBase, 200);   // 2% base burn
        assertEq(oPlanet, 300); // 3% outer planet tax
        assertEq(oHigh, 0);     // ZERO 70% high tax
        assertTrue(oAvoids);

        // Live fill on outer planet confirms 0 high tax, 2% base burn + 3% owner tax = 5% total
        fuel.mint(seller, 100e18);
        fuel.mint(buyer, 2_000e18);
        tokens.mint(seller, 1, 100);
        vm.prank(seller);
        fuel.approve(address(ledger), type(uint256).max);
        vm.prank(buyer);
        fuel.approve(address(market), type(uint256).max);

        vm.prank(seller);
        uint256 orderId = market.placeOrder(outerPlanetId, 1, 100, 10e18, uint64(block.number + 100));
        uint256 sellerBefore = fuel.balanceOf(seller);
        uint256 ownerBefore = fuel.balanceOf(owner);
        vm.prank(buyer);
        market.fillOrder(orderId, 100, 500);

        // Gross = 1,000 FUEL; 2% base burn = 20 FUEL; 3% planet owner = 30 FUEL; seller nets 950 FUEL (95%)
        assertEq(fuel.balanceOf(owner) - ownerBefore, 60e18); // 3% seller + 3% buyer planet tax
        assertEq(fuel.balanceOf(seller) - sellerBefore, 950e18);
        assertEq(tokens.balanceOf(buyer, 1), 100);
    }
}
