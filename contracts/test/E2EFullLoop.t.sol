// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {LocalBlockhashBeacon} from "../src/beacon/LocalBlockhashBeacon.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FleetRoster} from "../src/core/FleetRoster.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {DirectionTokens} from "../src/core/DirectionTokens.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {ICoordHasher} from "../src/interfaces/ICoordHasher.sol";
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

contract E2ECoordHasher is ICoordHasher {
    function hashCoord(int32 x, int32 y, int32 z, bytes32 salt) external pure override returns (bytes32) {
        return keccak256(abi.encodePacked(x, y, z, salt));
    }
}

contract E2EMoveVerifier is IMoveVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external pure override returns (bool) {
        return proof.length >= 32 && publicInputs.length == 10 && publicInputs[0] != bytes32(0) && publicInputs[1] != bytes32(0);
    }
}

/// @title E2EFullLoopTest
/// @notice Verifies full wired beta lifecycle:
///         Deploy & Wire -> Explore -> Mint Planet -> Dock -> Install/Claim Extractor
///         -> Unload Cargo -> Orderbook Trade -> Stealth Radar Ping & Respond -> Snapshot Combat Loot Settlement.
contract E2EFullLoopTest is Test {
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address pool = address(0x9001);

    function test_FullBetaGameplayLoop() public {
        vm.warp(1700000000);

        // 1. Deploy & wire all modules
        LocalBlockhashBeacon beacon = new LocalBlockhashBeacon();
        FleetStateMachine fsm = new FleetStateMachine();
        FleetRoster roster = new FleetRoster(address(fsm));
        FuelToken fuel = new FuelToken();
        DirectionTokens tokens = new DirectionTokens();
        CargoLedger ledger = new CargoLedger(address(fsm), address(tokens));
        PlanetNFT planets = new PlanetNFT();
        E2ECoordHasher hasher = new E2ECoordHasher();
        E2EMoveVerifier verifier = new E2EMoveVerifier();

        Exploration exploration = new Exploration(address(beacon), address(fsm), address(fuel), address(planets), address(hasher));
        PlanetDocking docking = new PlanetDocking(address(fsm), 8);
        Extractor extractor = new Extractor(address(planets), address(fsm), address(ledger));
        PlanetInfra infra = new PlanetInfra(address(planets));
        OrderbookMarket market = new OrderbookMarket(address(fuel), address(tokens), address(infra), address(planets));
        GravityWaveRadar radar = new GravityWaveRadar(address(beacon), address(fsm), address(ledger), address(fuel), pool, address(verifier));
        SnapshotCombat combat = new SnapshotCombat(address(fsm), address(roster), address(ledger), address(fuel));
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

        // 2. Create fleets & explore chunk
        bytes32 salt = keccak256("e2e-salt");
        uint256 aliceFleet = fsm.createFleet(alice, 1, hasher.hashCoord(16, 32, 48, salt));
        uint256 bobFleet = fsm.createFleet(bob, 1, hasher.hashCoord(80, 96, 112, salt));

        vm.startPrank(alice);
        fuel.approve(address(exploration), 55e18);
        (bytes32 chunkId,) = exploration.exploreChunk(aliceFleet, 16, 32, 48, salt);
        vm.stopPrank();

        vm.warp(block.timestamp + 6);
        vm.prank(bob);
        exploration.finalizeExplore(chunkId, "");

        // Mint a guaranteed planet for deterministic downstream loop verification
        uint256 planetId = planets.mintPlanet(alice, 1, 1, 50_000, 3);

        // 3. Dock -> Install Extractor -> Mine -> Unload to wallet -> Trade on Orderbook
        vm.startPrank(alice);
        docking.dockAtPlanet(aliceFleet, planetId, 0);
        extractor.installExtractor(planetId, 1, 100);
        infra.setInfraLevel(planetId, 2);
        infra.setPlanetTaxBps(planetId, 200);
        vm.stopPrank();

        vm.warp(block.timestamp + 4 hours);
        vm.startPrank(alice);
        uint256 mined = extractor.claimToFleet(planetId, aliceFleet);
        assertEq(mined, 400);
        ledger.unloadCargo(aliceFleet, planetId, 1, 200);
        fuel.approve(address(market), 100e18);
        uint256 orderId = market.placeOrder(planetId, 1, 200, 1e18, uint64(block.number + 100));
        vm.stopPrank();

        vm.startPrank(bob);
        fuel.approve(address(market), 500e18);
        market.fillOrder(orderId, 100, 300);
        vm.stopPrank();
        assertEq(tokens.balanceOf(bob, 1), 100);

        // 4. Radar Ping -> Valid 10-input ZK Respond (8h immunity)
        fsm.transitionState(bobFleet, IFleetState.FleetState.Stealth);
        vm.prank(bob);
        radar.registerStealth(1, bobFleet);

        vm.startPrank(alice);
        fuel.approve(address(radar), 100e18);
        (uint256 pingId,) = radar.initiatePing(1, beacon.currentRound(), "");
        vm.stopPrank();

        vm.prank(bob);
        radar.respondToPing(pingId, new bytes(64), keccak256("bob-new-coord"));
        assertGt(fsm.getFleetInfo(bobFleet).immuneUntil, block.timestamp);

        // 5. Two-phase Snapshot Combat -> Claim Loot
        CombatMath.ShipUnit[] memory attUnits = new CombatMath.ShipUnit[](1);
        attUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Assault, 100, 100, 60, 0);
        CombatMath.ShipUnit[] memory defUnits = new CombatMath.ShipUnit[](1);
        defUnits[0] = CombatMath.ShipUnit(IFleetState.ShipClass.Disruptor, 30, 100, 10, 0);
        vm.prank(alice);
        roster.setFleetRoster(aliceFleet, attUnits);
        vm.prank(bob);
        roster.setFleetRoster(bobFleet, defUnits);

        ledger.creditFleetCargo(bobFleet, 2, 500);
        uint8[] memory perm = new uint8[](1);
        perm[0] = 0;
        bytes32 cSalt = keccak256("combat");

        vm.prank(alice);
        uint256 battleId = combat.initiateCombatLock(aliceFleet, bobFleet, keccak256(abi.encodePacked(perm, cSalt)));
        combat.revealOrder(battleId, perm, cSalt);

        vm.roll(block.number + 2);
        vm.prank(alice);
        combat.claimLoot(battleId);
        assertEq(ledger.getFleetCargo(aliceFleet, 2), 500);
    }
}
