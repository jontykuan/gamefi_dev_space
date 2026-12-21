// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {DerelictSalvage} from "../src/world/DerelictSalvage.sol";

contract NonTrivialVerifierS34a {
    function verify(bytes calldata proof, bytes32[] calldata) external pure returns (bool) {
        return !(proof.length == 1 && proof[0] == 0x00);
    }
}

contract BoundMintCallbackProbeS34a is IERC721Receiver {
    PlanetNFT public immutable planets;
    bool public sawBoundInCallback;
    uint256 public receivedPlanetId;

    constructor(PlanetNFT _planets) {
        planets = _planets;
    }

    function onERC721Received(address, address, uint256 tokenId, bytes calldata) external override returns (bytes4) {
        receivedPlanetId = tokenId;
        sawBoundInCallback = planets.isBoundPlanet(tokenId);
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract S34a_SlimLockAndIOUTest is Test {
    DeployAether internal deploy;
    address internal deployer;
    address internal alice = makeAddr("s34a_alice");
    address internal bob = makeAddr("s34a_bob");

    function setUp() public {
        vm.warp(1_700_000_000);
        NonTrivialVerifierS34a v = new NonTrivialVerifierS34a();
        deploy = new DeployAether();
        deploy.runWithVerifier(address(0x9001), address(v));
        deployer = deploy.fsm().owner();
    }

    /// @notice Invariant #3: All 6 closed-beta parameter groups revert ParamLocked on runtime mutation,
    ///         and MainPlanetPool.stopMining settles/credits accrued pending without confiscation.
    function test_S34a_Inv3_AllSixParamGroupsLockedAndStopMiningNeverConfiscates() public {
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();
        MainPlanetPool pool = deploy.mainPool();
        DerelictSalvage salvage = deploy.derelictSalvage();
        GameConfig cfg = deploy.gameConfig();

        // 1. moveVerifier locked after deploy
        NonTrivialVerifierS34a v2 = new NonTrivialVerifierS34a();
        vm.prank(deployer);
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setMoveVerifier(address(v2));

        // 2. hover rate & scale multipliers locked after one-time init
        vm.startPrank(deployer);
        fsm.setHoverFuelPerHour(2e18);
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setHoverFuelPerHour(50e18);
        fsm.setFleetScaleMaintenanceBps(15_000, 25_000);
        vm.expectRevert(FleetStateMachine.ParamLocked.selector);
        fsm.setFleetScaleMaintenanceBps(20_000, 30_000);

        // 3. storage decay locked after one-time init
        ledger.setStorageDecayParams(true, 100);
        vm.expectRevert(CargoLedger.ParamLocked.selector);
        ledger.setStorageDecayParams(true, 5_000);

        // 4. derelict toggle & derelictIdleDays locked
        vm.expectRevert(DerelictSalvage.ParamLocked.selector);
        salvage.setDecayEnabled(false);
        GameConfig.Config memory nextCfg = cfg.getConfig();
        nextCfg.derelictIdleDays = 30;
        vm.expectRevert(GameConfig.ParamLocked.selector);
        cfg.setConfig(nextCfg);

        // 5. all 7 mainPlanetId setters locked
        address[6] memory singleSetters = [
            address(pool),
            address(deploy.recipeEngine()),
            address(deploy.shipRepair()),
            address(deploy.shipyard()),
            address(deploy.market()),
            address(deploy.planetMarket())
        ];
        for (uint256 i = 0; i < singleSetters.length; i++) {
            (bool ok,) = singleSetters[i].call(abi.encodeWithSignature("setMainPlanetId(uint256)", 1));
            assertFalse(ok, "setMainPlanetId must revert ParamLocked");
        }
        (bool okInfra,) = address(deploy.infra()).call(abi.encodeWithSignature("setMainPlanetCommFloor(uint256,uint8)", 1, 2));
        assertFalse(okInfra, "setMainPlanetCommFloor must revert ParamLocked");
        vm.stopPrank();

        // 6. hardCutoff locked & stopMining settles accrued pending without confiscation
        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(fsm.spawnSectorId(), fsm.spawnCoordHash());
        pool.startMining(fid);
        vm.stopPrank();

        vm.prank(deployer);
        vm.expectRevert(MainPlanetPool.ParamLocked.selector);
        pool.setHardAgeCutoffEnabled(false);

        vm.warp(block.timestamp + 3 hours);
        uint256 pendingBefore = pool.pendingMainPoolReward(alice);
        assertGt(pendingBefore, 0, "must have accrued pending before stopMining");
        uint256 boundFuelBefore = ledger.boundBalance(alice, 0);

        vm.prank(alice);
        pool.stopMining();

        assertGt(ledger.boundBalance(alice, 0), boundFuelBefore, "stopMining must credit accrued pending, never confiscate");
        assertEq(pool.pendingMainPoolReward(alice), 0, "pending settled on stopMining");
    }

    /// @notice Invariant #1a: mintPlanetWithCoordHashAndBound sets isBoundPlanet BEFORE _safeMint callback.
    function test_S34a_Inv1_AtomicBoundMarkBeforeSafeMintCallback() public {
        PlanetNFT planets = deploy.planets();
        BoundMintCallbackProbeS34a probe = new BoundMintCallbackProbeS34a(planets);
        bytes32 pHash = deploy.coordHasher().hashCoord(11, 2, 0, bytes32(uint256(112)));
        uint32 pSec = deploy.fsm().computeSectorId(11, 2, 0);

        vm.prank(address(deploy.exploration()));
        uint256 pid = planets.mintPlanetWithCoordHashAndBound(address(probe), 1, pSec, 1, 10_000, 2, pHash, true);

        assertEq(probe.receivedPlanetId(), pid, "callback must fire");
        assertTrue(probe.sawBoundInCallback(), "isBoundPlanet MUST already be true inside onERC721Received");
        assertTrue(planets.isBoundPlanet(pid), "planet remains bound after mint");
    }

    /// @notice Invariant #1b: IOU buckets isolate (isBoundPlanet, taxBps) and cargo-full eviction reserves vein
    ///         atomically so 100% of legal IOU is claimable even if planet vein is later drained to 0.
    function test_S34a_Inv1_IOUIsolatesTaxBucketsAndClaims100PctAfterVeinDrained() public {
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        CargoLedger ledger = deploy.ledger();

        // Mint outer planet owned by bob with 1000 vein reserve
        bytes32 pHash = deploy.coordHasher().hashCoord(9, 0, 0, bytes32(uint256(99)));
        uint32 pSec = fsm.computeSectorId(9, 0, 0);
        PlanetNFT planets = deploy.planets();
        vm.prank(address(deploy.exploration()));
        uint256 pid = planets.mintPlanetWithCoordHashAndBound(bob, 1, pSec, 1, 1_000, 3, pHash, false);

        vm.startPrank(bob);
        deploy.infra().setPlanetCoordsPublic(pid, true);
        docking.scheduleOwnerMiningTaxBps(pid, 500);
        vm.stopPrank();
        vm.warp(block.timestamp + 25 hours);

        // Alice spawns, moves to pid, fills cargo hold completely, docks & harvests
        vm.startPrank(deployer);
        deploy.fuel().mint(alice, 500e18);
        deploy.tokens().mint(alice, 10_001, 50e18);
        ledger.setAuthorizedModule(deployer, true);
        vm.stopPrank();

        vm.startPrank(alice);
        deploy.pioneerShip().claimStarterPack();
        (, uint256 fid) = deploy.pioneerShip().mintPioneerShip(fsm.spawnSectorId(), fsm.spawnCoordHash());
        fsm.initiateMove(fid, pSec, pHash, 9, 0, 0, hex"01");
        vm.stopPrank();

        vm.warp(block.timestamp + 2 hours);
        vm.startPrank(alice);
        fsm.completeMove(fid);
        docking.dockAtPlanet(fid, pid, 48, 0, 0);
        docking.startDockedHarvest(fid);
        vm.stopPrank();

        // Fill Alice's cargo to 100% capacity so undock/evict stores IOU with atomic vein reservation
        uint256 freeCap = ledger.maxCreditableUnits(fid, 1);
        vm.prank(deployer);
        ledger.creditFleetCargo(fid, 1, freeCap);
        assertEq(ledger.maxCreditableUnits(fid, 1), 0, "cargo must be 100% full");

        // Harvest 2 hours at 500 bps tax, then undock -> bucket #1 (tax=500, veinReserved=true)
        vm.warp(block.timestamp + 2 hours);
        vm.prank(alice);
        docking.undock(fid);
        (uint256 iou1,) = docking.getEvictedHarvestPending(fid, pid);
        assertGt(iou1, 0, "bucket #1 must store full uncredited harvest");

        // Bob raises tax to 1500 bps -> Alice redocks, harvests 2 more hours, undocks -> bucket #2 (tax=1500, veinReserved=true)
        vm.prank(bob);
        docking.scheduleOwnerMiningTaxBps(pid, 1500);
        vm.warp(block.timestamp + 25 hours);
        vm.startPrank(alice);
        docking.dockAtPlanet(fid, pid, 48, 0, 0);
        docking.startDockedHarvest(fid);
        vm.stopPrank();
        vm.warp(block.timestamp + 2 hours);
        vm.prank(alice);
        docking.undock(fid);

        (uint256 iouTotal,) = docking.getEvictedHarvestPending(fid, pid);
        uint256 iou2 = iouTotal - iou1;
        assertGt(iou2, 0, "bucket #2 must accumulate separately without overwriting bucket #1");

        // Drain ALL remaining vein on pid to 0!
        vm.startPrank(deployer);
        deploy.facilityRegistry().setAuthorizedVeinConsumer(deployer, true);
        uint256 rem = deploy.facilityRegistry().getVeinRemaining(pid, 1);
        if (rem > 0) deploy.facilityRegistry().consumeVeinReserve(pid, 1, rem);
        assertEq(deploy.facilityRegistry().getVeinRemaining(pid, 1), 0, "vein completely drained to 0");
        // Empty Alice's cargo so she can claim 100% of both IOU buckets
        ledger.debitFleetCargoForCombat(fid, 1, freeCap);
        vm.stopPrank();

        uint256 bobTaxBefore = deploy.tokens().balanceOf(bob, 1);
        vm.prank(alice);
        uint256 claimed = docking.claimEvictedHarvestPending(fid, pid);

        (uint256 iouAfter,) = docking.getEvictedHarvestPending(fid, pid);
        assertEq(iouAfter, 0, "100% of reserved IOU must be claimable with zero stranding even when vein == 0");
        assertGt(claimed, 0, "claimed amount must be positive");

        // Verify exact per-bucket tax isolation: bucket #1 @ 500 bps + bucket #2 @ 1500 bps
        uint256 expectedTax1 = (iou1 * 500 + 9_999) / 10_000;
        uint256 expectedTax2 = (iou2 * 1500 + 9_999) / 10_000;
        assertEq(
            deploy.tokens().balanceOf(bob, 1) - bobTaxBefore,
            expectedTax1 + expectedTax2,
            "owner tax must equal exact sum of isolated 500bps + 1500bps buckets"
        );
    }
}
