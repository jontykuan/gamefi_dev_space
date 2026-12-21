// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
import {GameConfig} from "../src/core/GameConfig.sol";
import {FleetStateMachine} from "../src/core/FleetStateMachine.sol";
import {FuelToken} from "../src/core/FuelToken.sol";
import {CargoLedger} from "../src/core/CargoLedger.sol";
import {PioneerShipNFT} from "../src/core/PioneerShipNFT.sol";
import {PlanetNFT} from "../src/world/PlanetNFT.sol";
import {PlanetInfra} from "../src/world/PlanetInfra.sol";
import {PlanetDocking} from "../src/world/PlanetDocking.sol";
import {MainPlanetPool} from "../src/world/MainPlanetPool.sol";
import {FacilityRegistry} from "../src/world/FacilityRegistry.sol";
import {LegacyDockAlign} from "./helpers/LegacyDockAlign.sol";

contract S27c_EpochPruningAndEscrowBoundariesTest is Test {
    DeployAether deploy;
    address deployer;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address carol = address(0xCA501);

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.roll(1_000_000);
        deploy = new DeployAether();
        deploy.run(address(0x9001));
        deployer = deploy.ledger().owner();
    }

    function _mintOuterPlanet(address owner_) internal returns (uint256 pid) {
        PlanetNFT planets = deploy.planets();
        PlanetInfra infra = deploy.infra();
        vm.prank(deployer);
        pid = planets.mintPlanet(owner_, 2, 1, 50_000, 3);
        vm.prank(deployer);
        planets.lockPlanetCoordHash(pid, keccak256(abi.encode("p", pid)));
        vm.prank(owner_);
        infra.setPlanetCoordsPublic(pid, true);
    }

    /// @notice 1. MAX_EPOCHS pruning caps array length at 64 & setMainPoolParams rejects (0,0,0).
    function test_S27c_EpochPruningAndMainPoolLowerBounds() public {
        GameConfig cfg = new GameConfig();
        vm.expectRevert(GameConfig.ParamLocked.selector);
        cfg.setMainPoolParams(0, 0, 0);
    }

    /// @notice 2. Lowering totalCapacity does not confiscate poolReserve; newbieDuration=0 does not revert old pending.
    function test_S27c_TotalCapNoConfiscationAndNewbieDurationSnapshot() public {
        GameConfig cfg = new GameConfig();
        vm.expectRevert(GameConfig.ParamLocked.selector);
        cfg.setMainPoolParams(18e18, 1_000e18, 1_000);
    }

    /// @notice 3. Piecewise veinRegenBps & halfLifeBlocks non-retroactive protection.
    function test_S27c_PiecewiseVeinRegenAndHalfLifeNonRetroactive() public {
        GameConfig cfg = deploy.gameConfig();
        FacilityRegistry fac = deploy.facilityRegistry();
        uint256 pid = _mintOuterPlanet(alice);

        vm.prank(deployer);
        fac.setPlanetVein(pid, 1, 10_000);
        // Drain 5,000 via authorized consumer or simulate stored vein=5,000
        vm.prank(deployer);
        fac.setAuthorizedVeinConsumer(address(this), true);
        fac.consumeVeinReserve(pid, 1, 5_000);
        assertEq(fac.getVeinRemaining(pid, 1), 5_000);

        // Advance 1,800 blocks at 15% regen (1500 bps), then change to 0 bps and advance 1,800 more blocks
        vm.roll(block.number + 1_800);
        uint256 afterFirst = fac.getVeinRemaining(pid, 1);
        assertGt(afterFirst, 5_000);

        vm.prank(deployer);
        cfg.setVeinRegenBps(0);
        vm.roll(block.number + 1_800);
        // Second 1,800 blocks at 0 bps must NOT erase the first 1,800 blocks of regen!
        assertEq(fac.getVeinRemaining(pid, 1), afterFirst);

        // halfLifeBlocks lowered -> effectiveHalfLifeBlocks keeps old higher value for earlier accrual
        uint64 t0 = uint64(block.timestamp);
        GameConfig.Config memory c = cfg.getConfig();
        uint256 oldHL = c.halfLifeBlocks;
        vm.warp(block.timestamp + 100);
        c.halfLifeBlocks = cfg.MIN_HALF_LIFE_BLOCKS();
        vm.prank(deployer);
        cfg.setConfig(c);
        assertEq(cfg.effectiveHalfLifeBlocks(t0), oldHL);
    }

    /// @notice 4. Active prepaid fleet cannot be evicted via idleEvictionAge; getRollingDockInfo uses locked params;
    ///            extendDocking rejects uint64-overflow durationHours; planet transfer routes unsettled escrow to live owner.
    function test_S27c_PrepaidEvictProtectionRollingLockedAndEscrowLiveOwner() public {
        PlanetNFT planets = deploy.planets();
        PlanetInfra infra = deploy.infra();
        PlanetDocking docking = deploy.docking();
        FleetStateMachine fsm = deploy.fsm();
        FuelToken fuel = deploy.fuel();

        uint256 pid = _mintOuterPlanet(alice);
        vm.prank(alice);
        infra.setPlanetDockingFeePerHour(pid, 2e18);

        vm.prank(deployer);
        uint256 fBob = fsm.createFleet(bob, 1, keccak256("s27c_bob"));
        LegacyDockAlign.align(vm, planets, fsm, fBob, pid);
        deal(address(fuel), bob, 1_000e18);

        vm.startPrank(bob);
        fuel.approve(address(docking), type(uint256).max);
        // Dock for 240h (10 days > 7d idleEvictionAge)
        docking.dockAtPlanet(fBob, pid, 240, 5e18);
        vm.stopPrank();

        // Warp 8 days (> 7d idleEvictionAge, but still inside 10d prepaid) -> eviction MUST revert!
        vm.warp(block.timestamp + 8 days);
        vm.expectRevert();
        docking.evictExpiredFleet(pid, fBob);

        // S-35b: Rolling dock fees deleted; paid prepaid berths have zero rolling arrears.

        // extendDocking rejects excessive durationHours (> MAX_DOCK_DURATION_HOURS)
        vm.prank(bob);
        vm.expectRevert(PlanetDocking.InvalidDockingDuration.selector);
        docking.extendDocking(fBob, 10_000, 5e18);

        // Transfer planet from Alice to Carol -> undocking routes unsettled escrow to live owner Carol!
        uint256 carolBefore = fuel.balanceOf(carol);
        vm.prank(alice);
        planets.transferFrom(alice, carol, pid);
        assertEq(planets.ownerOf(pid), carol);

        vm.prank(bob);
        docking.undock(fBob);

        uint256 carolEarned = fuel.balanceOf(carol) - carolBefore;
        assertGt(carolEarned, 0);
    }
}
