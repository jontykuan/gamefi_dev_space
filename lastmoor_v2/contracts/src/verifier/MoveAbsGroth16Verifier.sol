// SPDX-License-Identifier: GPL-3.0
/*
    Copyright 2021 0KIMS association.

    This file is generated with [snarkJS](https://github.com/iden3/snarkjs).

    snarkJS is a free software: you can redistribute it and/or modify it
    under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    snarkJS is distributed in the hope that it will be useful, but WITHOUT
    ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
    or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public
    License for more details.

    You should have received a copy of the GNU General Public License
    along with snarkJS. If not, see <https://www.gnu.org/licenses/>.
*/

pragma solidity ^0.8.24;

import {IVerifier} from "../interfaces/IVerifier.sol";

contract MoveAbsGroth16Verifier is IVerifier {
    // Scalar field size
    uint256 constant r    = 21888242871839275222246405745257275088548364400416034343698204186575808495617;
    // Base field size
    uint256 constant q   = 21888242871839275222246405745257275088696311157297823662689037894645226208583;

    // Verification Key data
    uint256 constant alphax  = 16428432848801857252194528405604668803277877773566238944394625302971855135431;
    uint256 constant alphay  = 16846502678714586896801519656441059708016666274385668027902869494772365009666;
    uint256 constant betax1  = 3182164110458002340215786955198810119980427837186618912744689678939861918171;
    uint256 constant betax2  = 16348171800823588416173124589066524623406261996681292662100840445103873053252;
    uint256 constant betay1  = 4920802715848186258981584729175884379674325733638798907835771393452862684714;
    uint256 constant betay2  = 19687132236965066906216944365591810874384658708175106803089633851114028275753;
    uint256 constant gammax1 = 11559732032986387107991004021392285783925812861821192530917403151452391805634;
    uint256 constant gammax2 = 10857046999023057135944570762232829481370756359578518086990519993285655852781;
    uint256 constant gammay1 = 4082367875863433681332203403145435568316851327593401208105741076214120093531;
    uint256 constant gammay2 = 8495653923123431417604973247489272438418190587263600148770280649306958101930;
    uint256 constant deltax1 = 20334236902659811184372673916386037920582486706950176149629770805192479529832;
    uint256 constant deltax2 = 15778906918513263997628440255604752366266298543264260593695439334231391690226;
    uint256 constant deltay1 = 14060482703598768827970625769864008738142949796757159996347376098632863898218;
    uint256 constant deltay2 = 8137616454795236113296776747565735833975417558473759812623022552034205321128;

    
    uint256 constant IC0x = 7199851155395536010612298938968822791604342066659511867818206200072708251771;
    uint256 constant IC0y = 1874329774669901866042321381221569435096519448505975899678596490037004787028;
    
    uint256 constant IC1x = 19351549940871924694156972488090836801779283017945167070253666794227157308174;
    uint256 constant IC1y = 4369335157306856611777124067143222366948754308717487365969247499611021508921;
    
    uint256 constant IC2x = 17783561079282219587339117940557262714826277079006197537717408525404147176992;
    uint256 constant IC2y = 20814963887081535324983358107760671481098982661742024221720301576307870359599;
    
    uint256 constant IC3x = 2489768883281926229952321535499014971188135789077330530023104953304636909186;
    uint256 constant IC3y = 4627581080600958894578550353567598942353506935014316665335988095251446928213;
    
    uint256 constant IC4x = 1937769399547851022974904803251487338489326818406655056667400961358618293927;
    uint256 constant IC4y = 20416836051161757060150292410211088019749100652053405665667736953063204694244;
    
    uint256 constant IC5x = 4769541618770624274512932044289173467500949884946273522154604330603431153505;
    uint256 constant IC5y = 10365427638537129056136768919491444469859219650831001787262582016848579275598;
    
    uint256 constant IC6x = 21555727900672427974521625521991497849452988240609550065530096486109679460950;
    uint256 constant IC6y = 9262378048373506082902090049047408504055151891063621336787721175759140313103;
    
    uint256 constant IC7x = 14593627042348005768622649460972094290976988341447435635071958442210444600516;
    uint256 constant IC7y = 12605380314524255857328204833071880919121124621344845798950957859473518845625;
    
    uint256 constant IC8x = 14965540595231177677653919233164797721307169309303708859174831817803074163247;
    uint256 constant IC8y = 13509630617187758238152449591286932175876534913036421919494196443097153944499;
    
 
    // Memory data
    uint16 constant pVk = 0;
    uint16 constant pPairing = 128;

    uint16 constant pLastMem = 896;

    function verifyProof(uint[2] calldata _pA, uint[2][2] calldata _pB, uint[2] calldata _pC, uint[8] calldata _pubSignals) public view returns (bool) {
        assembly {
            function checkField(v) {
                if iszero(lt(v, r)) {
                    mstore(0, 0)
                    return(0, 0x20)
                }
            }
            
            // G1 function to multiply a G1 value(x,y) to value in an address
            function g1_mulAccC(pR, x, y, s) {
                let success
                let mIn := mload(0x40)
                mstore(mIn, x)
                mstore(add(mIn, 32), y)
                mstore(add(mIn, 64), s)

                success := staticcall(sub(gas(), 2000), 7, mIn, 96, mIn, 64)

                if iszero(success) {
                    mstore(0, 0)
                    return(0, 0x20)
                }

                mstore(add(mIn, 64), mload(pR))
                mstore(add(mIn, 96), mload(add(pR, 32)))

                success := staticcall(sub(gas(), 2000), 6, mIn, 128, pR, 64)

                if iszero(success) {
                    mstore(0, 0)
                    return(0, 0x20)
                }
            }

            function checkPairing(pA, pB, pC, pubSignals, pMem) -> isOk {
                let _pPairing := add(pMem, pPairing)
                let _pVk := add(pMem, pVk)

                mstore(_pVk, IC0x)
                mstore(add(_pVk, 32), IC0y)

                // Compute the linear combination vk_x
                
                g1_mulAccC(_pVk, IC1x, IC1y, calldataload(add(pubSignals, 0)))
                
                g1_mulAccC(_pVk, IC2x, IC2y, calldataload(add(pubSignals, 32)))
                
                g1_mulAccC(_pVk, IC3x, IC3y, calldataload(add(pubSignals, 64)))
                
                g1_mulAccC(_pVk, IC4x, IC4y, calldataload(add(pubSignals, 96)))
                
                g1_mulAccC(_pVk, IC5x, IC5y, calldataload(add(pubSignals, 128)))
                
                g1_mulAccC(_pVk, IC6x, IC6y, calldataload(add(pubSignals, 160)))
                
                g1_mulAccC(_pVk, IC7x, IC7y, calldataload(add(pubSignals, 192)))
                
                g1_mulAccC(_pVk, IC8x, IC8y, calldataload(add(pubSignals, 224)))
                

                // -A
                mstore(_pPairing, calldataload(pA))
                mstore(add(_pPairing, 32), mod(sub(q, calldataload(add(pA, 32))), q))

                // B
                mstore(add(_pPairing, 64), calldataload(pB))
                mstore(add(_pPairing, 96), calldataload(add(pB, 32)))
                mstore(add(_pPairing, 128), calldataload(add(pB, 64)))
                mstore(add(_pPairing, 160), calldataload(add(pB, 96)))

                // alpha1
                mstore(add(_pPairing, 192), alphax)
                mstore(add(_pPairing, 224), alphay)

                // beta2
                mstore(add(_pPairing, 256), betax1)
                mstore(add(_pPairing, 288), betax2)
                mstore(add(_pPairing, 320), betay1)
                mstore(add(_pPairing, 352), betay2)

                // vk_x
                mstore(add(_pPairing, 384), mload(add(pMem, pVk)))
                mstore(add(_pPairing, 416), mload(add(pMem, add(pVk, 32))))


                // gamma2
                mstore(add(_pPairing, 448), gammax1)
                mstore(add(_pPairing, 480), gammax2)
                mstore(add(_pPairing, 512), gammay1)
                mstore(add(_pPairing, 544), gammay2)

                // C
                mstore(add(_pPairing, 576), calldataload(pC))
                mstore(add(_pPairing, 608), calldataload(add(pC, 32)))

                // delta2
                mstore(add(_pPairing, 640), deltax1)
                mstore(add(_pPairing, 672), deltax2)
                mstore(add(_pPairing, 704), deltay1)
                mstore(add(_pPairing, 736), deltay2)


                let success := staticcall(sub(gas(), 2000), 8, _pPairing, 768, _pPairing, 0x20)

                isOk := and(success, mload(_pPairing))
            }

            let pMem := mload(0x40)
            mstore(0x40, add(pMem, pLastMem))

            // Validate that all evaluations ∈ F
            
            checkField(calldataload(add(_pubSignals, 0)))
            
            checkField(calldataload(add(_pubSignals, 32)))
            
            checkField(calldataload(add(_pubSignals, 64)))
            
            checkField(calldataload(add(_pubSignals, 96)))
            
            checkField(calldataload(add(_pubSignals, 128)))
            
            checkField(calldataload(add(_pubSignals, 160)))
            
            checkField(calldataload(add(_pubSignals, 192)))
            
            checkField(calldataload(add(_pubSignals, 224)))
            

            // Validate all evaluations
            let isValid := checkPairing(_pA, _pB, _pC, _pubSignals, pMem)

            mstore(0, isValid)
             return(0, 0x20)
         }
     }
 
    /// @notice IVerifier-compatible entrypoint decoding 256-byte Groth16 proof = abi.encode(pA, pB, pC).
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external view override returns (bool) {
        if (proof.length != 256 || publicInputs.length != 8) return false;
        (uint256[2] memory pA, uint256[2][2] memory pB, uint256[2] memory pC) =
            abi.decode(proof, (uint256[2], uint256[2][2], uint256[2]));
        uint256[8] memory pubSignals;
        pubSignals[0] = uint256(publicInputs[0]);
        pubSignals[1] = uint256(publicInputs[1]);
        pubSignals[2] = uint256(publicInputs[2]);
        pubSignals[3] = uint256(publicInputs[3]);
        pubSignals[4] = uint256(publicInputs[4]);
        pubSignals[5] = uint256(publicInputs[5]);
        pubSignals[6] = uint256(publicInputs[6]);
        pubSignals[7] = uint256(publicInputs[7]);
        return this.verifyProof(pA, pB, pC, pubSignals);
    }
}
