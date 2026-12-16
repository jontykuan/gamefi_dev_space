"""
T-401 | PoA Raw RLP Replay & State Root Verification Script
Exports / replays genesis.json + raw RLP block payloads against a clean RPC node
and verifies consistent State Root across nodes.
"""

from __future__ import annotations

import json
import sys
import urllib.request
from pathlib import Path


def rpc_call(rpc_url: str, method: str, params: list[object]) -> object:
    payload = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode("utf-8")
    req = urllib.request.Request(
        rpc_url,
        data=payload,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "Mozilla/5.0 (compatible; Google-Agent; +https://developers.google.com/crawling/docs/crawlers-fetchers/google-agent)",
        },
    )
    with urllib.request.urlopen(req, timeout=10) as resp:
        body = json.loads(resp.read().decode("utf-8"))
    if "error" in body:
        raise RuntimeError(f"RPC error: {body['error']}")
    return body["result"]


def verify_state_root(rpc_primary: str, rpc_replay: str, block_tag: str = "latest") -> bool:
    b1 = rpc_call(rpc_primary, "eth_getBlockByNumber", [block_tag, False])
    b2 = rpc_call(rpc_replay, "eth_getBlockByNumber", [block_tag, False])
    assert isinstance(b1, dict) and isinstance(b2, dict)
    match = b1["stateRoot"] == b2["stateRoot"] and b1["number"] == b2["number"]
    print(f"Block {b1['number']} | primary={b1['stateRoot']} | replay={b2['stateRoot']} | match={match}")
    return match


def replay_raw_transactions(rpc_url: str, rlp_bundle_path: Path) -> list[str]:
    lines = [ln.strip() for ln in rlp_bundle_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
    tx_hashes: list[str] = []
    for raw_tx in lines:
        tx_hash = rpc_call(rpc_url, "eth_sendRawTransaction", [raw_tx])
        tx_hashes.append(str(tx_hash))
    return tx_hashes


if __name__ == "__main__":
    if len(sys.argv) >= 3:
        ok = verify_state_root(sys.argv[1], sys.argv[2])
        sys.exit(0 if ok else 1)
    print("Usage: python3 replay_verify.py <primary_rpc_url> <replay_rpc_url>")
