// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {Poseidon2CoordHasher} from "../src/verifier/Poseidon2CoordHasher.sol";
import {IFleetState} from "../src/interfaces/IFleetState.sol";
import {IMoveVerifier} from "../src/interfaces/IMoveVerifier.sol";
import {CombatMath} from "../src/libraries/CombatMath.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {Exploration} from "../src/world/Exploration.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {Extractor} from "../src/world/Extractor.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {OrderbookMarket} from "../src/world/OrderbookMarket.sol";
import {GravityWaveRadar} from "../src/combat/GravityWaveRadar.sol";
import {SnapshotCombat} from "../src/combat/SnapshotCombat.sol";
import {SessionKeyAccount} from "../src/session/SessionKeyAccount.sol";

contract E2EMoveVerifier is IMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external pure override returns (bool) {
        return proof.length >= 32 && publicInputs.length == 11 && publicInputs[0] != bytes32(0) && publicInputs[1] != bytes32(0);
    }
}

/// @title E2EFullLoopTest
/// @notice Verifies full wired beta lifecycle with real Poseidon2CoordHasher.
contract E2EFullLoopTest is Test {
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address pool = address(0x9001);

    LocalBlockhashBeacon beacon;
    FleetStateMachine fsm;
    FleetRoster roster;
    FuelToken fuel;
    DirectionTokens tokens;
    CargoLedger ledger;
    PlanetNFT planets;
    Poseidon2CoordHasher hasher;
    E2EMoveVerifier verifier;
    Exploration exploration;
    PlanetDocking docking;
    Extractor extractor;
    PlanetInfra infra;
    OrderbookMarket market;
    GravityWaveRadar radar;
    SnapshotCombat combat;

    function setUp() public {
        vm.warp(1700000000);
        beacon = new LocalBlockhashBeacon();
        fsm = new FleetStateMachine();
        roster = new FleetRoster(address(fsm));
        fuel = new FuelToken();
        tokens = new DirectionTokens();
        ledger = new CargoLedger(address(fsm), address(tokens));
        planets = new PlanetNFT();
        hasher = new Poseidon2CoordHasher();
        verifier = new E2EMoveVerifier();

        exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));
        docking = new PlanetDocking(address(fsm), 8);
        extractor = new Extractor(address(planets), address(fsm), address(ledger));
        infra = new PlanetInfra(address(planets));
        market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));
        radar = new GravityWaveRadar(address(beacon), address(fsm), address(ledger), address(fuel), pool, address(verifier));
        combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
        new SessionKeyAccount();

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

        fuel.mint(alice, 5_000e18);
        fuel.mint(bob, 5_000e18);
    }

    function test_FullBetaGameplayLoop() public {
        bytes32 salt = bytes32(uint256(12345));
        uint256 aliceFleet = fsm.createFleet(alice, 1, hasher.hashCoord(16, 32, 48, salt));
        uint256 bobFleet = fsm.createFleet(bob, 1, hasher.hashCoord(80, 96, 112, salt));

        vm.startPrank(alice);
        fuel.approve(address(exploration), 55e18);
        (bytes32 chunkId,) = exploration.exploreChunk(aliceFleet, 16, 32, 48, salt);
        vm.stopPrank();

        vm.warp(block.timestamp + 6);
        vm.prank(bob);
        exploration.finalizeExplore(chunkId, "");

        uint256 planetId = planets.mintPlanet(alice, 1, 1, 50_000, 3);

        vm.startPrank(alice);
        docking.dockAtPlanet(aliceFleet, planetId, 168, type(uint256).max);
        extractor.installExtractor(planetId, 1);
        infra.setInfraLevel(planetId, 2);
        infra.setPlanetTaxBps(planetId, 200);
        vm.stopPrank();

        vm.warp(block.timestamp + 4 hours);
        vm.startPrank(alice);
        vm.stopPrank();
        ledger.setFleetCapacity(aliceFleet, 2_000);
        vm.startPrank(alice);
        assertEq(extractor.claimToFleet(planetId, aliceFleet), 120);
        ledger.unloadCargo(aliceFleet, planetId, 1, 100);
        fuel.approve(address(market), 100e18);
        uint256 orderId = market.placeOrder(planetId, 1, 100, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        vm.startPrank(bob);
        fuel.approve(address(market), 500e18);
        market.fillOrder(orderId, 100, 300);
        vm.stopPrank();
        assertEq(tokens.balanceOf(bob, 1), 100);

        fsm.transitionState(bobFleet, IFleetState.FleetState.Stealth);
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);

        vm.startPrank(alice);
        fuel.approve(address(radar), 100e18);
        (uint256 pingId,) = radar.initiatePing(1, beacon.currentRound(), "");
        vm.stopPrank();

        bytes32 newBobHash = hasher.hashCoord(81, 96, 112, salt);
        vm.prank(bob);
        radar.respondToPing(pingId, new bytes(64), newBobHash);
        assertGt(fsm.getFleetInfo(bobFleet).immuneUntil, block.timestamp);

        CombatMath.ShipUnit[] memory attUnits = new CombatMath.ShipUnit[](1);
        attUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 60, 0);
        CombatMath.ShipUnit[] memory defUnits = new CombatMath.ShipUnit[](1);
        defUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Disruptor, 30, 100, 10, 0);
        roster.setFleetRoster(aliceFleet, attUnits);
        roster.setFleetRoster(bobFleet, defUnits);

        ledger.creditFleetCargo(bobFleet, 2, 500);
        uint8[] memory perm = new uint8[](1);
        perm[0] = 0;
        bytes32 cSalt = keccak256("combat");

        // S-16: Warp past Bob's 24h orbital safe-zone immunity after eviction before engaging
        vm.warp(block.timestamp + 25 hours);
        vm.prank(alice);
        uint256 battleId = combat.initiateCombatLock(aliceFleet, bobFleet, keccak256(abi.encodePacked(perm, cSalt)));
        combat.revealOrder(battleId, perm, cSalt);

        vm.roll(block.number + 2);
        vm.prank(alice);
        combat.claimLoot(battleId);
        assertEq(ledger.getFleetCargo(aliceFleet, 2), 250); // S-09g: 50% ceiling
    }
}
