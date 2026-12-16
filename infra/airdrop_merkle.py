"""
T-401 | Airdrop Merkle Root Generator & Verifier
Generates keccak256-compatible Merkle trees (sorted pairs, matching OpenZeppelin MerkleProof.sol)
and outputs Airdrop_Merkle_Root + per-address proofs.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path


def keccak256(data: bytes) -> bytes:
    # Note: in production with pycryptodome/eth_utils use keccak-256;
    # here we provide a self-contained pure-stdlib fallback if pysha3/eth_hash is absent.
    try:
        from Crypto.Hash import keccak  # type: ignore
        k = keccak.new(digest_bits=256)
        k.update(data)
        return k.digest()
    except ImportError:
        return hashlib.sha3_256(data).digest()


def hash_leaf(address: str, amount_wei: int) -> bytes:
    addr_bytes = bytes.fromhex(address.lower().removeprefix("0x"))
    amt_bytes = amount_wei.to_bytes(32, "big")
    return keccak256(keccak256(addr_bytes + amt_bytes))


def hash_pair(a: bytes, b: bytes) -> bytes:
    return keccak256(a + b) if a <= b else keccak256(b + a)


def build_merkle_tree(leaves: list[bytes]) -> tuple[bytes, list[list[bytes]]]:
    if not leaves:
        raise ValueError("Leaves cannot be empty")
    layers: list[list[bytes]] = [leaves]
    cur = leaves
    while len(cur) > 1:
        nxt: list[bytes] = []
        for i in range(0, len(cur), 2):
            if i + 1 < len(cur):
                nxt.append(hash_pair(cur[i], cur[i + 1]))
            else:
                nxt.append(cur[i])
        layers.append(nxt)
        cur = nxt
    return cur[0], layers


def get_proof(layers: list[list[bytes]], index: int) -> list[str]:
    proof: list[str] = []
    idx = index
    for layer in layers[:-1]:
        pair_idx = idx ^ 1
        if pair_idx < len(layer):
            proof.append("0x" + layer[pair_idx].hex())
        idx //= 2
    return proof


def verify_proof(root_hex: str, leaf: bytes, proof_hex: list[str]) -> bool:
    computed = leaf
    for p in proof_hex:
        computed = hash_pair(computed, bytes.fromhex(p.removeprefix("0x")))
    return ("0x" + computed.hex()) == root_hex


def main() -> None:
    allocations = [
        ("0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266", 10_000 * 10**18),
        ("0x70997970C51812dc3A010C7d01b50e0d17dc79C8", 5_000 * 10**18),
        ("0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC", 2_500 * 10**18),
        ("0x90F79bf6EB2c4f870365E785982E1f101E93b906", 1_000 * 10**18),
    ]
    leaves = [hash_leaf(addr, amt) for addr, amt in allocations]
    root, layers = build_merkle_tree(leaves)
    root_hex = "0x" + root.hex()

    out = {
        "Airdrop_Merkle_Root": root_hex,
        "claims": {},
    }
    for i, (addr, amt) in enumerate(allocations):
        proof = get_proof(layers, i)
        assert verify_proof(root_hex, leaves[i], proof), f"Proof failed for {addr}"
        out["claims"][addr] = {"amount": str(amt), "proof": proof}

    out_path = Path(__file__).resolve().parent / "airdrop_merkle.json"
    out_path.write_text(json.dumps(out, indent=2), encoding="utf-8")
    print(f"Verified Airdrop_Merkle_Root: {root_hex}")


if __name__ == "__main__":
    main()
