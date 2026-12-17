// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";

contract S09f_FacilityMaintenanceTest is Test {
    GameConfig config;
    FuelToken fuel;
    DirectionTokens tokens;
    PlanetNFT planets;
    PlanetInfra infra;
    FacilityRegistry facilities;

    address owner = makeAddr("planetOwner");
    address stranger = makeAddr("stranger");
    uint256 planetId;

    function setUp() public {
        vm.warp(1_700_000_000);
        config = new GameConfig();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));

        fuel.setMinter(address(facilities), true);
        tokens.setOperator(address(facilities), true);
        facilities.setGameConfig(address(config));

        planetId = planets.mintPlanet(owner, 77, 1, 100_000, 3); // Silicon Iron, maxScale=3
        vm.prank(owner);
        infra.setInfraLevel(planetId, 2); // 3 extract slots
    }

    function test_S09f_DelinquentPausesProductionWithoutDemolishingAndPayResumes() public {
        uint8 extSil = facilities.EXT_SILICON();
        vm.prank(owner);
        uint256 instId = facilities.buildExtractor(planetId, extSil, 3); // Lv.3 duty=24h, rate=10*3*3=90/hr

        // Initial 24h maintenance window is active
        assertFalse(facilities.isMaintenanceDelinquent(instId));
        (bool active, bool delinquent, uint64 paidUntil, uint256 dailySil, uint256 dailyFuel) =
            facilities.getMaintenanceStatus(instId);
        assertTrue(active);
        assertFalse(delinquent);
        assertEq(paidUntil, uint64(block.timestamp + 24 hours));
        assertEq(dailySil, 15);
        assertEq(dailyFuel, 30e18);

        // Warp 24h -> produces 24 * 90 = 2160; warp another 48h (total 72h, delinquent for 48h)
        vm.warp(block.timestamp + 72 hours);
        assertTrue(facilities.isMaintenanceDelinquent(instId));

        // Facility is NOT demolished (still active, still occupies extract slot)
        assertTrue(facilities.getExtractorInstance(instId).active);
        assertEq(facilities.activeExtractCount(planetId), 1);

        // Production froze at 24h mark (2160), zero accrual during 48h delinquency
        assertEq(facilities.computedPendingOutput(instId), 2_160);

        // Stranger cannot pay maintenance
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(FacilityRegistry.UnauthorizedPlanetOperator.selector, stranger, planetId));
        facilities.payMaintenance(instId, 1);

        // Owner pays 2 days maintenance: 10 Silicon Iron + 20 FUEL
        tokens.mint(owner, 1, 30);
        fuel.mint(owner, 60e18);
        vm.prank(owner);
        facilities.payMaintenance(instId, 2);

        assertEq(tokens.balanceOf(owner, 1), 0);
        assertEq(fuel.balanceOf(owner), 0);
        assertFalse(facilities.isMaintenanceDelinquent(instId));
        assertEq(facilities.maintenancePaidUntil(instId), uint64(block.timestamp + 48 hours));

        // Pre-delinquency 2160 is preserved; 2 more hours adds 180 -> 2340 total
        vm.warp(block.timestamp + 2 hours);
        assertEq(facilities.computedPendingOutput(instId), 2_340);
    }

    function test_S09f_ClaimFeeCeil2PercentSiliconAndCeil05PercentFuel() public {
        // Pure math verification: ceil(2%) Silicon + ceil(0.5%) FUEL
        (uint256 s1, uint256 f1) = facilities.computeClaimMaintenanceFee(1);
        assertEq(s1, 1);
        assertEq(f1, 1e18);

        (uint256 s100, uint256 f100) = facilities.computeClaimMaintenanceFee(100);
        assertEq(s100, 2);
        assertEq(f100, 1e18);

        (uint256 s101, uint256 f101) = facilities.computeClaimMaintenanceFee(101);
        assertEq(s101, 3);
        assertEq(f101, 1e18);

        (uint256 s201, uint256 f201) = facilities.computeClaimMaintenanceFee(201);
        assertEq(s201, 5);
        assertEq(f201, 2e18);

        // Live claim deduction check
        uint8 extSil = facilities.EXT_SILICON();
        vm.prank(owner);
        uint256 instId = facilities.buildExtractor(planetId, extSil, 3); // 90/hr

        vm.warp(block.timestamp + 3 hours); // 270 yield -> ceil(2%)=6 Silicon, ceil(0.5%)=2 FUEL

        // Without Silicon / FUEL, claim reverts
        vm.prank(owner);
        vm.expectRevert();
        facilities.claimExtractorOutput(instId);

        // Mint exact fee (6 Silicon + 2 FUEL) -> claim succeeds, fees burned, 270 minted
        tokens.mint(owner, 1, 6);
        fuel.mint(owner, 2e18);

        vm.prank(owner);
        uint256 claimed = facilities.claimExtractorOutput(instId);
        assertEq(claimed, 270);
        assertEq(tokens.balanceOf(owner, 1), 270); // 6 burned, 270 minted
        assertEq(fuel.balanceOf(owner), 0); // 2 FUEL burned
    }
}
