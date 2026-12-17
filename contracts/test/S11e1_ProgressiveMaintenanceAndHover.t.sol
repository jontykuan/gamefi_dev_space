// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {ShipHullRegistry} from "../src/core/ShipHullRegistry.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";

contract S11e1_ProgressiveMaintenanceAndHoverTest is Test {
    FleetStateMachine fsm;
    FleetRoster roster;
    ShipHullRegistry hullRegistry;
    FuelToken fuel;
    DirectionTokens tokens;
    PlanetNFT planets;
    PlanetInfra infra;
    FacilityRegistry facilities;

    address alice = makeAddr("alice");
    address sybilA = makeAddr("sybilA");
    address sybilB = makeAddr("sybilB");
    address sybilC = makeAddr("sybilC");
    address stranger = makeAddr("stranger");

    function setUp() public {
        vm.warp(1_700_000_000);
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        hullRegistry = new ShipHullRegistry();
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        planets = new PlanetNFT();
        infra = new PlanetInfra(address(planets));
        facilities = new FacilityRegistry(address(planets), address(infra), address(fuel), address(tokens));

        fsm.setFuelToken(address(fuel));
        fsm.setFuelBurnProviders(address(roster), address(hullRegistry));
        roster.setAuthorizedModule(address(this), true);
    }

    function _appendShips(uint256 fleetId, uint256 count) internal {
        // Use hull 0 (Pioneer, fuelBurnBps = 10_000 = 1.0x) so scale factor is isolated cleanly
        CombatMath.ShipUnit memory u = CombatMath.ShipUnit({
            shipClass: IFleetState.ShipClass.Civilian, hp: 100, maxHp: 100, attack: 10, shield: 10
        });
        for (uint256 i = 0; i < count; ++i) {
            roster.appendShipUnit(fleetId, 0, u);
        }
    }

    function test_S11e1_MaintenanceAndHover3xFloorAndScaleTiers() public {
        // 1. Facility maintenance 3x floor: 15 Silicon + 30 FUEL / 24h; cannot lower below 3x
        assertEq(facilities.maintenanceMultiplierBps(), 30_000);
        vm.expectRevert();
        facilities.setMaintenanceMultiplierBps(29_999);
        facilities.setMaintenanceMultiplierBps(40_000);
        assertEq(facilities.maintenanceMultiplierBps(), 40_000);

        // 2. Hover fuel 3x floor: 3 FUEL / hr
        assertEq(fsm.hoverFuelPerHour(), 3e18);

        // 3. Fleet scale progressive tiers: 1-3 ships = 1.0x, 4-7 ships = 1.5x, 8-10 ships = 2.5x
        uint256 f3 = fsm.createFleet(alice, 1, keccak256("f3"));
        uint256 f4 = fsm.createFleet(alice, 1, keccak256("f4"));
        uint256 f7 = fsm.createFleet(alice, 1, keccak256("f7"));
        uint256 f8 = fsm.createFleet(alice, 1, keccak256("f8"));
        uint256 f10 = fsm.createFleet(alice, 1, keccak256("f10"));

        _appendShips(f3, 3);
        _appendShips(f4, 4);
        _appendShips(f7, 7);
        _appendShips(f8, 8);
        _appendShips(f10, 10);

        assertEq(fsm.getFleetScaleMaintenanceBps(f3), 10_000); // 1.0x
        assertEq(fsm.getFleetScaleMaintenanceBps(f4), 15_000); // 1.5x (boundary 3->4)
        assertEq(fsm.getFleetScaleMaintenanceBps(f7), 15_000); // 1.5x
        assertEq(fsm.getFleetScaleMaintenanceBps(f8), 25_000); // 2.5x (boundary 7->8)
        assertEq(fsm.getFleetScaleMaintenanceBps(f10), 25_000); // 2.5x

        vm.warp(block.timestamp + 1 hours);
        assertEq(fsm.pendingHoverFuel(f3), 3e18); // 3 * 1.0
        assertEq(fsm.pendingHoverFuel(f4), 45e17); // 3 * 1.5 = 4.5 FUEL
        assertEq(fsm.pendingHoverFuel(f7), 45e17); // 3 * 1.5 = 4.5 FUEL
        assertEq(fsm.pendingHoverFuel(f8), 75e17); // 3 * 2.5 = 7.5 FUEL
        assertEq(fsm.pendingHoverFuel(f10), 75e17); // 3 * 2.5 = 7.5 FUEL
    }

    /// @notice Adversarial: Progressive maintenance sybil/split-fleet evasion boundary check.
    ///         Splitting an 8-ship fleet into 3 sybil fleets (3+3+2) drops each fleet to 1.0x (3 FUEL/hr),
    ///         but total burn across 3 fleets is 9.0 FUEL/hr > 7.5 FUEL/hr for 1 unified 8-ship fleet (negative arbitrage!).
    function test_S11e1_AdversarialSybilSplitFleetEvasionBoundary() public {
        uint256 unified8 = fsm.createFleet(alice, 1, keccak256("unified8"));
        uint256 split1 = fsm.createFleet(sybilA, 1, keccak256("split1"));
        uint256 split2 = fsm.createFleet(sybilB, 1, keccak256("split2"));
        uint256 split3 = fsm.createFleet(sybilC, 1, keccak256("split3"));

        _appendShips(unified8, 8);
        _appendShips(split1, 3);
        _appendShips(split2, 3);
        _appendShips(split3, 2);

        vm.warp(block.timestamp + 10 hours);
        uint256 unifiedCost = fsm.pendingHoverFuel(unified8); // 75 FUEL
        uint256 sybilTotalCost = fsm.pendingHoverFuel(split1)
            + fsm.pendingHoverFuel(split2)
            + fsm.pendingHoverFuel(split3); // 30 + 30 + 30 = 90 FUEL

        assertEq(unifiedCost, 75e18);
        assertEq(sybilTotalCost, 90e18);
        assertGt(sybilTotalCost, unifiedCost);

        // Non-owner cannot tamper with progressive scale bps
        vm.prank(stranger);
        vm.expectRevert();
        fsm.setFleetScaleMaintenanceBps(10_000, 10_000);
    }
}
