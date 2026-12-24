// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;
import {Test, console} from "forge-std/Test.sol";
import {DeployAether} from "../script/DeployAether.s.sol";
contract Round3BetaTest is Test {
    DeployAether d; address pool=address(0x9001);
    function setUp() public { vm.warp(1692803367+998*3); d=new DeployAether(); d.run(pool); }
    function onboard(address p,string memory s) internal returns(uint256 f){
        vm.startPrank(p); d.pioneerShip().claimStarterPack();
        (,f)=d.pioneerShip().mintPioneerShip(0,keccak256(bytes(s)));
        d.docking().dockAtPlanet(f,1,1,1e18); vm.stopPrank();
    }
    function credit(address p,uint16 id,uint256 amt) internal {
        vm.startPrank(d.ledger().owner()); d.ledger().creditBound(p,id,amt); vm.stopPrank();
    }
    // P1 normal: bound build 2nd ship, cannot sell
    function test_P1() public {
        address p=address(0x1001); uint256 f=onboard(p,"p1");
        credit(p,0,200e18); credit(p,1,100); credit(p,4,50); credit(p,2,30);
        vm.startPrank(p); (uint256 len,)=d.shipyard().buildShip(f,101); vm.stopPrank();
        console.log("P1 roster",len,"boundBuilt",d.roster().isShipBoundBuilt(f,1));
        assertEq(len,2); assertTrue(d.roster().isShipBoundBuilt(f,1));
    }
    // P2 wash via unloadCargo bound->tradable 1:1
    function test_P2() public {
        address p=address(0x1002); uint256 f=onboard(p,"p2");
        credit(p,1,16);
        vm.startPrank(p); d.ledger().unloadCargo(f,1,1,16); vm.stopPrank();
        console.log("P2 tradable silicon after unload bound16:",d.tokens().balanceOf(p,1));
    }
    // P3 wash via craft bound crystal -> tradable axis
    function test_P3() public {
        address p=address(0x1003); uint256 f=onboard(p,"p3");
        credit(p,2,8);
        vm.startPrank(p); (uint256 out,bool ob)=d.recipeEngine().craft(1,f,8,false); vm.stopPrank();
        console.log("P3 craft out",out,"outputBound",ob);
    }
    // P4 self transferBoundAtMainPlanet 70% tax
    function test_P4() public {
        address p=address(0x1004); uint256 f=onboard(p,"p4");
        credit(p,0,100e18);
        vm.startPrank(p); (uint256 net,uint256 tax)=d.ledger().transferBoundAtMainPlanet(f,p,0,100e18); vm.stopPrank();
        console.log("P4 net",net); console.log("P4 tax",tax);
    }
    // P5 churn: abandon+reset, derelict berth
    function test_P5() public {
        address p=address(0x1005); uint256 f=onboard(p,"p5");
        vm.startPrank(p); d.fsm().abandonFleet(f); d.mainPool().abandonAndResetAccount();
        (,uint256 f2)=d.pioneerShip().mintPioneerShip(0,keccak256("p5b")); vm.stopPrank();
        console.log("P5 remint fleet",f2,"dockedAt1",d.docking().getDockedFleets(1).length);
        assertGt(f2,f);
    }
}
