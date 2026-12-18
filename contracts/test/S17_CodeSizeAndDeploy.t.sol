// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";

/// @title S17_CodeSizeAndDeployTest
/// @notice Verifies EIP-170 runtime bytecode limit (< 24,576 B) for every contract deployed by DeployAether.
contract S17_CodeSizeAndDeployTest is Test {
    uint256 internal constant EIP170_LIMIT = 24_576;

    function _assertUnderEip170(string memory name, address target) internal view {
        uint256 size;
        assembly {
            size := extcodesize(target)
        }
        assertGt(size, 0, string.concat(name, " has zero extcodesize"));
        assertLt(size, EIP170_LIMIT, string.concat(name, " exceeds EIP-170 24,576 B limit"));
    }

    function test_S17_AllDeployedContractsStrictlyUnderEIP170() public {
        DeployAether deployer = new DeployAether();
        deployer.run(address(0xBEEF));

        _assertUnderEip170("DrandQuicknetBeacon", address(deployer.beacon()));
        _assertUnderEip170("Poseidon2CoordHasher", address(deployer.coordHasher()));
        _assertUnderEip170("HonkVerifier", address(deployer.moveVerifier()));
        _assertUnderEip170("GameConfig", address(deployer.gameConfig()));
        _assertUnderEip170("ResourceRegistry", address(deployer.resourceRegistry()));
        _assertUnderEip170("ShipHullRegistry", address(deployer.shipHullRegistry()));
        _assertUnderEip170("ShipModuleManager", address(deployer.shipModuleManager()));
        _assertUnderEip170("RecipeEngine", address(deployer.recipeEngine()));
        _assertUnderEip170("Shipyard", address(deployer.shipyard()));
        _assertUnderEip170("ShipRepair", address(deployer.shipRepair()));
        _assertUnderEip170("FleetStateMachine", address(deployer.fsm()));
        _assertUnderEip170("PioneerShipNFT", address(deployer.pioneerShip()));
        _assertUnderEip170("FleetRoster", address(deployer.roster()));
        _assertUnderEip170("FuelToken", address(deployer.fuel()));
        _assertUnderEip170("DirectionTokens", address(deployer.tokens()));
        _assertUnderEip170("CargoLedger", address(deployer.ledger()));
        _assertUnderEip170("PlanetNFT", address(deployer.planets()));
        _assertUnderEip170("PlanetDeedNFT", address(deployer.planetDeeds()));
        _assertUnderEip170("Exploration", address(deployer.exploration()));
        _assertUnderEip170("PlanetDocking", address(deployer.docking()));
        _assertUnderEip170("MainPlanetPool", address(deployer.mainPool()));
        _assertUnderEip170("Extractor", address(deployer.extractor()));
        _assertUnderEip170("PlanetInfra", address(deployer.infra()));
        _assertUnderEip170("FacilityRegistry", address(deployer.facilityRegistry()));
        _assertUnderEip170("YieldRegistry", address(deployer.yieldRegistry()));
        _assertUnderEip170("PlanetVaultAndRepairBay", address(deployer.planetVaultAndRepairBay()));
        _assertUnderEip170("OrderbookMarket", address(deployer.market()));
        _assertUnderEip170("DeepSpaceTrade", address(deployer.deepSpaceTrade()));
        _assertUnderEip170("DerelictSalvage", address(deployer.derelictSalvage()));
        _assertUnderEip170("PlanetDeedMarket", address(deployer.deedMarket()));
        _assertUnderEip170("PlanetMarket", address(deployer.planetMarket()));
        _assertUnderEip170("PaymentEscrow", address(deployer.paymentEscrow()));
        _assertUnderEip170("GravityWaveRadar", address(deployer.radar()));
        _assertUnderEip170("SnapshotCombat", address(deployer.combat()));
        _assertUnderEip170("SessionKeyAccount", address(deployer.sessionAccount()));
        _assertUnderEip170("GameLens", address(deployer.gameLens()));

        // Verify PlanetDocking stays <= 21,000 B target for headroom
        address dockingAddr = address(deployer.docking());
        uint256 dockingSize;
        assembly {
            dockingSize := extcodesize(dockingAddr)
        }
        assertLe(dockingSize, 21_000, "PlanetDocking exceeds 21,000 B headroom target");
    }
}
